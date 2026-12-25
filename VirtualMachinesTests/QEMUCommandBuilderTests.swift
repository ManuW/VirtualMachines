//
//  QEMUCommandBuilderTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
struct QEMUCommandBuilderTests {
    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "QEMUBuilderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeInstallation(in root: URL) throws -> QEMUInstallation {
        let firmware = root.appending(path: "firmware", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: firmware, withIntermediateDirectories: true)
        for name in ["edk2-aarch64-code.fd", "edk2-aarch64-vars.fd", "edk2-x86_64-code.fd"] {
            FileManager.default.createFile(atPath: firmware.appending(path: name).path, contents: Data())
        }
        let binary = root.appending(path: "bin/qemu-system")
        return QEMUInstallation(
            prefixURL: root,
            binaryURL: binary,
            qemuImgURL: root.appending(path: "bin/qemu-img"),
            firmwareDirectoryURL: firmware
        )
    }

    private func makeConfiguration(
        qemu: QEMUConfiguration,
        media: [VMMedia] = [],
        networks: [NetworkConfiguration] = [
            NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01")
        ]
    ) -> VMConfiguration {
        VMConfiguration(
            name: "QEMU Test",
            engine: .qemu,
            qemu: qemu,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824,
            networks: networks,
            media: media
        )
    }

    private func createFile(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: Data("test".utf8))
    }

    private func containsSequence(_ arguments: [String], _ sequence: [String]) -> Bool {
        guard !sequence.isEmpty, arguments.count >= sequence.count else { return false }
        for index in 0...(arguments.count - sequence.count) {
            if Array(arguments[index..<(index + sequence.count)]) == sequence {
                return true
            }
        }
        return false
    }

    @Test func arm64HeadlessDefaults() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try makeInstallation(in: root)

        let directory = root.appending(path: "vm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        createFile(directory.appending(path: "disk.qcow2"))
        createFile(directory.appending(path: "efi-vars.fd"))

        let qemu = QEMUConfiguration(
            architecture: .arm64,
            acceleration: .auto,
            displayMode: .headless,
            disks: [QEMUDisk(fileName: "disk.qcow2", bus: .virtio, sizeBytes: 8 * 1_073_741_824)]
        )
        let configuration = makeConfiguration(
            qemu: qemu,
            networks: [
                NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01", qemuHostForwardPort: 2222)
            ]
        )

        let arguments = try QEMUCommandBuilder.makeArguments(
            for: configuration,
            directory: directory,
            installation: installation,
            qmpSocketPath: "/tmp/test-qmp.sock",
            serialSocketPath: "/tmp/test-serial.sock"
        )

        #expect(containsSequence(arguments, ["-machine", "virt"]))
        #expect(containsSequence(arguments, ["-accel", "hvf"]))
        #expect(containsSequence(arguments, ["-cpu", "host"]))
        #expect(containsSequence(arguments, ["-display", "none"]))
        #expect(containsSequence(arguments, ["-smp", "2"]))
        #expect(containsSequence(arguments, ["-m", "2048M"]))
        #expect(arguments.contains { $0.contains("if=pflash") && $0.contains("edk2-aarch64-code.fd") && $0.contains("readonly=on") })
        #expect(arguments.contains { $0.contains("if=pflash") && $0.contains("efi-vars.fd") })
        #expect(arguments.contains { $0.contains("disk.qcow2") && $0.contains("if=virtio") })
        #expect(containsSequence(arguments, ["-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22"]))
        #expect(arguments.contains("virtio-net-pci,netdev=net0,mac=02:00:00:00:00:01"))
        #expect(containsSequence(arguments, ["-device", "virtio-rng-pci"]))
        #expect(containsSequence(arguments, ["-qmp", "unix:/tmp/test-qmp.sock,server=on,wait=off"]))
        #expect(containsSequence(arguments, ["-serial", "unix:/tmp/test-serial.sock,server=on,wait=off"]))
        #expect(containsSequence(arguments, ["-monitor", "none"]))
    }

    @Test func x86GraphicalIDEWithISOAndAudio() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try makeInstallation(in: root)

        let directory = root.appending(path: "vm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        createFile(directory.appending(path: "disk.qcow2"))
        let isoURL = root.appending(path: "installer.iso")
        createFile(isoURL)

        let qemu = QEMUConfiguration(
            architecture: .x86_64,
            acceleration: .tcg,
            displayMode: .graphical,
            disks: [QEMUDisk(fileName: "disk.qcow2", bus: .ide, sizeBytes: 8 * 1_073_741_824)],
            bootOrder: .cdrom,
            audioEnabled: true,
            usbEnabled: true,
            extraArguments: ["-device", "virtio-rng-pci"]
        )
        let configuration = makeConfiguration(
            qemu: qemu,
            media: [VMMedia(path: isoURL.path, kind: .iso, isReadOnly: true)]
        )

        let arguments = try QEMUCommandBuilder.makeArguments(
            for: configuration,
            directory: directory,
            installation: installation,
            qmpSocketPath: "/tmp/qmp.sock",
            serialSocketPath: "/tmp/serial.sock"
        )

        #expect(containsSequence(arguments, ["-machine", "pc"]))
        #expect(containsSequence(arguments, ["-accel", "tcg,thread=multi"]))
        #expect(containsSequence(arguments, ["-cpu", "max"]))
        #expect(containsSequence(arguments, ["-display", "cocoa"]))
        #expect(!arguments.contains { $0.contains("if=pflash") })
        #expect(arguments.contains { $0.contains("disk.qcow2") && $0.contains("if=ide,index=0") })
        #expect(arguments.contains { $0.contains("installer.iso") && $0.contains("media=cdrom,readonly=on") })
        #expect(containsSequence(arguments, ["-boot", "order=d"]))
        #expect(containsSequence(arguments, ["-audio", "coreaudio,model=hda"]))
        #expect(containsSequence(arguments, ["-device", "qemu-xhci,id=usb0"]))
        #expect(arguments.contains("e1000") == false)
        #expect(arguments.suffix(2) == ["-device", "virtio-rng-pci"])
    }

    @Test func x86SATAAndUEFI() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try makeInstallation(in: root)

        let directory = root.appending(path: "vm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        createFile(directory.appending(path: "data.raw"))

        let qemu = QEMUConfiguration(
            architecture: .x86_64,
            uefiEnabled: true,
            displayMode: .headless,
            nicModel: .e1000,
            disks: [QEMUDisk(fileName: "data.raw", format: .raw, bus: .sata, sizeBytes: 8 * 1_073_741_824)]
        )
        let configuration = makeConfiguration(qemu: qemu)

        let arguments = try QEMUCommandBuilder.makeArguments(
            for: configuration,
            directory: directory,
            installation: installation,
            qmpSocketPath: "/tmp/qmp.sock",
            serialSocketPath: "/tmp/serial.sock"
        )

        #expect(arguments.contains { $0.contains("if=pflash") && $0.contains("edk2-x86_64-code.fd") && $0.contains("readonly=on") })
        #expect(containsSequence(arguments, ["-device", "ich9-ahci,id=sata"]))
        #expect(arguments.contains { $0.contains("data.raw") && $0.contains("if=none,id=hd0") })
        #expect(arguments.contains("ide-hd,drive=hd0,bus=sata.0"))
        #expect(arguments.contains("e1000,netdev=net0,mac=02:00:00:00:00:01"))
    }

    @Test func vmnetdUsesDataSocket() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try makeInstallation(in: root)

        let directory = root.appending(path: "vm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        createFile(directory.appending(path: "disk.qcow2"))
        createFile(directory.appending(path: "efi-vars.fd"))

        let dataSocket = root.appending(path: "lab.sock")
        createFile(dataSocket)
        let controlSocket = root.appending(path: "lab.ctl.sock")

        let qemu = QEMUConfiguration(
            architecture: .arm64,
            displayMode: .headless,
            disks: [QEMUDisk(fileName: "disk.qcow2", bus: .virtio, sizeBytes: 8 * 1_073_741_824)]
        )
        let configuration = makeConfiguration(
            qemu: qemu,
            networks: [
                NetworkConfiguration(
                    mode: .hostOnly,
                    interfaceIdentifier: "lab",
                    macAddress: "02:00:00:00:00:02",
                    vmnetdSocketPath: controlSocket.path
                )
            ]
        )

        let arguments = try QEMUCommandBuilder.makeArguments(
            for: configuration,
            directory: directory,
            installation: installation,
            qmpSocketPath: "/tmp/qmp.sock",
            serialSocketPath: "/tmp/serial.sock"
        )

        #expect(containsSequence(arguments, ["-netdev", "stream,id=net0,server=off,addr.type=unix,addr.path=\(dataSocket.path)"]))
    }

    @Test func directKernelBootSkipsFirmware() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try makeInstallation(in: root)

        let directory = root.appending(path: "vm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        createFile(directory.appending(path: "disk.qcow2"))
        let kernel = root.appending(path: "vmlinuz")
        let initrd = root.appending(path: "initrd.img")
        createFile(kernel)
        createFile(initrd)

        let qemu = QEMUConfiguration(
            architecture: .arm64,
            displayMode: .headless,
            disks: [QEMUDisk(fileName: "disk.qcow2", bus: .virtio, sizeBytes: 8 * 1_073_741_824)],
            kernelPath: kernel.path,
            initrdPath: initrd.path,
            kernelCommandLine: "console=ttyAMA0 root=/dev/vda"
        )
        let configuration = makeConfiguration(qemu: qemu)

        let arguments = try QEMUCommandBuilder.makeArguments(
            for: configuration,
            directory: directory,
            installation: installation,
            qmpSocketPath: "/tmp/qmp.sock",
            serialSocketPath: "/tmp/serial.sock"
        )

        #expect(!arguments.contains { $0.contains("if=pflash") })
        #expect(containsSequence(arguments, ["-kernel", kernel.path]))
        #expect(containsSequence(arguments, ["-initrd", initrd.path]))
        #expect(containsSequence(arguments, ["-append", "console=ttyAMA0 root=/dev/vda"]))
    }

    @Test func validationErrors() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = try makeInstallation(in: root)
        let directory = root.appending(path: "vm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let missingDisk = makeConfiguration(qemu: QEMUConfiguration(
            architecture: .arm64,
            disks: [QEMUDisk(fileName: "missing.qcow2", bus: .virtio, sizeBytes: 8 * 1_073_741_824)]
        ))
        #expect(throws: QEMUCommandBuilderError.self) {
            _ = try QEMUCommandBuilder.makeArguments(
                for: missingDisk,
                directory: directory,
                installation: installation,
                qmpSocketPath: "/tmp/qmp.sock",
                serialSocketPath: "/tmp/serial.sock"
            )
        }

        createFile(directory.appending(path: "disk.qcow2"))

        let incompatible = makeConfiguration(qemu: QEMUConfiguration(
            architecture: .x86_64,
            acceleration: .hvf,
            disks: [QEMUDisk(fileName: "disk.qcow2", bus: .virtio, sizeBytes: 8 * 1_073_741_824)]
        ))
        #expect(throws: QEMUCommandBuilderError.self) {
            _ = try QEMUCommandBuilder.makeArguments(
                for: incompatible,
                directory: directory,
                installation: installation,
                qmpSocketPath: "/tmp/qmp.sock",
                serialSocketPath: "/tmp/serial.sock"
            )
        }

        let ideOnARM = makeConfiguration(qemu: QEMUConfiguration(
            architecture: .arm64,
            disks: [QEMUDisk(fileName: "disk.qcow2", bus: .ide, sizeBytes: 8 * 1_073_741_824)]
        ))
        #expect(throws: QEMUCommandBuilderError.self) {
            _ = try QEMUCommandBuilder.makeArguments(
                for: ideOnARM,
                directory: directory,
                installation: installation,
                qmpSocketPath: "/tmp/qmp.sock",
                serialSocketPath: "/tmp/serial.sock"
            )
        }
    }
}
