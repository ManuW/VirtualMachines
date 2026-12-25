//
//  QEMUConfigurationTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
struct QEMUConfigurationTests {
    @Test func defaultsByArchitecture() {
        let arm = QEMUConfiguration(architecture: .arm64)
        #expect(arm.resolvedAcceleration == .hvf)
        #expect(arm.resolvedMachine == "virt")
        #expect(arm.resolvedCPUModel == "host")
        #expect(arm.displayMode == .headless)
        #expect(arm.nicModel == .virtio)
        #expect(arm.usesUEFI == true)

        let x86 = QEMUConfiguration(architecture: .x86_64)
        #expect(x86.resolvedAcceleration == .tcg)
        #expect(x86.resolvedMachine == "pc")
        #expect(x86.resolvedCPUModel == "max")
        #expect(x86.displayMode == .graphical)
        #expect(x86.nicModel == .virtio)
        #expect(x86.usesUEFI == false)
    }

    @Test func accelerationCompatibility() {
        #expect(QEMUAcceleration.hvf.isCompatible(with: .arm64))
        #expect(!QEMUAcceleration.hvf.isCompatible(with: .x86_64))
        #expect(QEMUAcceleration.tcg.isCompatible(with: .x86_64))
        #expect(QEMUAcceleration.auto.resolved(for: .arm64) == .hvf)
        #expect(QEMUAcceleration.auto.resolved(for: .x86_64) == .tcg)
    }

    @Test func roundTrip() throws {
        let configuration = VMConfiguration(
            name: "QEMU VM",
            engine: .qemu,
            qemu: QEMUConfiguration(
                architecture: .x86_64,
                machine: "q35",
                acceleration: .tcg,
                cpuModel: "qemu64",
                uefiEnabled: true,
                displayMode: .headless,
                nicModel: .e1000,
                disks: [
                    QEMUDisk(fileName: "disk.qcow2", format: .qcow2, bus: .ide, readOnly: false, sizeBytes: 8_589_934_592)
                ],
                bootOrder: .cdrom,
                audioEnabled: true,
                usbEnabled: false,
                extraArguments: ["-device", "virtio-rng-pci"],
                kernelPath: "/tmp/vmlinuz",
                initrdPath: "/tmp/initrd",
                kernelCommandLine: "console=ttyS0"
            ),
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8_589_934_592,
            networks: [
                NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:11", qemuHostForwardPort: 2222)
            ]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try encoder.encode(configuration)
        let decoded = try decoder.decode(VMConfiguration.self, from: data)

        #expect(decoded.engine == .qemu)
        #expect(decoded.qemu.architecture == .x86_64)
        #expect(decoded.qemu.machine == "q35")
        #expect(decoded.qemu.cpuModel == "qemu64")
        #expect(decoded.qemu.uefiEnabled == true)
        #expect(decoded.qemu.displayMode == .headless)
        #expect(decoded.qemu.nicModel == .e1000)
        #expect(decoded.qemu.disks.count == 1)
        #expect(decoded.qemu.disks.first?.bus == .ide)
        #expect(decoded.qemu.bootOrder == .cdrom)
        #expect(decoded.qemu.audioEnabled == true)
        #expect(decoded.qemu.usbEnabled == false)
        #expect(decoded.qemu.extraArguments == ["-device", "virtio-rng-pci"])
        #expect(decoded.qemu.kernelPath == "/tmp/vmlinuz")
        #expect(decoded.qemu.initrdPath == "/tmp/initrd")
        #expect(decoded.qemu.kernelCommandLine == "console=ttyS0")
        #expect(decoded.networks.first?.qemuHostForwardPort == 2222)
        #expect(decoded.schemaVersion == 4)
    }

    @Test func decodesV3WithoutQEMUKeys() throws {
        let configuration = VMConfiguration(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            name: "Legacy VZ",
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(configuration)

        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = 3
        object.removeValue(forKey: "engine")
        object.removeValue(forKey: "qemu")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VMConfiguration.self, from: legacyData)

        #expect(decoded.engine == .virtualization)
        #expect(decoded.isQEMU == false)
        #expect(decoded.qemu == QEMUConfiguration.defaultConfiguration)
    }
}
