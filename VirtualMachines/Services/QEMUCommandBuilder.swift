//
//  QEMUCommandBuilder.swift
//  VirtualMachines
//

import Foundation

nonisolated enum QEMUCommandBuilderError: LocalizedError {
    case incompatibleAcceleration(String)
    case missingDisk(String)
    case missingMedia(String)
    case missingFirmwareVariableStore(String)
    case missingKernel(String)
    case missingInitrd(String)
    case vmnetdSocketNotFound(String)
    case ideUnsupported
    case tooManyIDEDevices
    case tooManySATADevices
    case invalidDiskFileName(String)
    case duplicateDiskFileName(String)
    case missingSharedDirectory(String)

    var errorDescription: String? {
        switch self {
        case .incompatibleAcceleration(let message):
            return message
        case .missingDisk(let path):
            return "The disk image could not be found at \(path)."
        case .missingMedia(let path):
            return "The media file could not be found at \(path)."
        case .missingFirmwareVariableStore(let path):
            return "The UEFI variable store could not be found at \(path)."
        case .missingKernel(let path):
            return "The kernel image could not be found at \(path)."
        case .missingInitrd(let path):
            return "The initrd image could not be found at \(path)."
        case .vmnetdSocketNotFound(let path):
            return "The vmnetd data socket was not found at \(path). Start vmnetd first."
        case .ideUnsupported:
            return "IDE disks are only available for x86_64 guests. Use VirtIO or SATA instead."
        case .tooManyIDEDevices:
            return "The IDE controller supports at most three disks and one CD-ROM."
        case .tooManySATADevices:
            return "The SATA controller supports at most six disks."
        case .invalidDiskFileName(let name):
            return "The disk file name “\(name)” is invalid."
        case .duplicateDiskFileName(let name):
            return "The disk file name “\(name)” is used more than once."
        case .missingSharedDirectory(let path):
            return "The shared directory could not be found at \(path)."
        }
    }
}

nonisolated struct QEMULaunchPlan: Sendable {
    let executableURL: URL
    let arguments: [String]
    let qmpSocketPath: String
    let serialSocketPath: String
    let logURL: URL
}

nonisolated enum QEMUCommandBuilder {
    static func makeLaunchPlan(
        for configuration: VMConfiguration,
        directory: URL,
        installation: QEMUInstallation,
        runtimeDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> QEMULaunchPlan {
        let directory = directory.standardizedFileURL
        let idPrefix = configuration.id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        var qmpURL = runtimeDirectory.appending(path: "vmq-\(idPrefix).sock")
        var serialURL = runtimeDirectory.appending(path: "vms-\(idPrefix).sock")
        if qmpURL.path.utf8.count >= 100 || serialURL.path.utf8.count >= 100 {
            qmpURL = URL(fileURLWithPath: "/tmp/vmq-\(idPrefix).sock")
            serialURL = URL(fileURLWithPath: "/tmp/vms-\(idPrefix).sock")
        }

        let arguments = try makeArguments(
            for: configuration,
            directory: directory,
            installation: installation,
            qmpSocketPath: qmpURL.path,
            serialSocketPath: serialURL.path
        )

        return QEMULaunchPlan(
            executableURL: installation.binaryURL,
            arguments: arguments,
            qmpSocketPath: qmpURL.path,
            serialSocketPath: serialURL.path,
            logURL: directory.appending(path: "qemu.log")
        )
    }

    static func makeArguments(
        for configuration: VMConfiguration,
        directory: URL,
        installation: QEMUInstallation,
        qmpSocketPath: String,
        serialSocketPath: String
    ) throws -> [String] {
        let qemu = configuration.qemu
        let architecture = qemu.architecture
        var arguments: [String] = []

        guard qemu.acceleration.isCompatible(with: architecture) else {
            throw QEMUCommandBuilderError.incompatibleAcceleration(
                "HVF acceleration is only available for ARM64 guests on Apple Silicon. Use Automatic or TCG for \(architecture.shortName)."
            )
        }

        let accelerator = qemu.resolvedAcceleration
        arguments += ["-name", configuration.name]
        arguments += ["-machine", qemu.resolvedMachine]
        switch accelerator {
        case .hvf:
            arguments += ["-accel", "hvf"]
        case .tcg:
            arguments += ["-accel", "tcg,thread=multi"]
        case .auto:
            break
        }
        arguments += ["-cpu", qemu.resolvedCPUModel]
        arguments += ["-smp", "\(max(1, configuration.cpuCount))"]
        let memoryMiB = max(1, configuration.memoryBytes / (1024 * 1024))
        arguments += ["-m", "\(memoryMiB)M"]

        // Firmware or direct kernel boot.
        if qemu.hasDirectKernelBoot {
            let kernel = qemu.trimmedKernelPath ?? ""
            guard !kernel.isEmpty else {
                throw QEMUCommandBuilderError.missingKernel(kernel)
            }
            guard FileManager.default.fileExists(atPath: kernel) else {
                throw QEMUCommandBuilderError.missingKernel(kernel)
            }
            arguments += ["-kernel", kernel]
            if let initrd = qemu.trimmedInitrdPath {
                guard FileManager.default.fileExists(atPath: initrd) else {
                    throw QEMUCommandBuilderError.missingInitrd(initrd)
                }
                arguments += ["-initrd", initrd]
            }
            if let commandLine = qemu.trimmedKernelCommandLine {
                arguments += ["-append", commandLine]
            }
        } else if qemu.usesUEFI {
            let code = try installation.requireFirmware(named: architecture.firmwareCodeFileName)
            arguments += ["-drive", "if=pflash,format=raw,readonly=on,file=\(escape(code.path))"]
            if let varsName = architecture.firmwareVarsFileName {
                let varsURL = directory.appending(path: "efi-vars.fd")
                guard FileManager.default.fileExists(atPath: varsURL.path) else {
                    throw QEMUCommandBuilderError.missingFirmwareVariableStore(varsURL.path)
                }
                arguments += ["-drive", "if=pflash,format=raw,file=\(escape(varsURL.path))"]
            }
        }

        // Display and input devices.
        switch qemu.displayMode {
        case .headless:
            arguments += ["-display", "none"]
        case .graphical:
            arguments += ["-display", "cocoa"]
            if architecture == .arm64 {
                arguments += ["-device", "virtio-gpu-pci"]
            }
        }

        if qemu.usbEnabled {
            arguments += ["-device", "qemu-xhci,id=usb0"]
            if qemu.displayMode == .graphical {
                arguments += ["-device", "usb-kbd,bus=usb0.0", "-device", "usb-tablet,bus=usb0.0"]
            }
        } else if qemu.displayMode == .graphical && architecture == .arm64 {
            arguments += ["-device", "virtio-keyboard-pci", "-device", "virtio-mouse-pci"]
        }

        // Disks.
        var usedDiskFileNames: Set<String> = []
        var ideUsedIndices: Set<Int> = []
        var ideDiskIndices = [0, 1, 3]
        var sataControllerAdded = false
        var sataPort = 0

        for (index, disk) in qemu.disks.enumerated() {
            guard isSafeFileName(disk.fileName) else {
                throw QEMUCommandBuilderError.invalidDiskFileName(disk.fileName)
            }
            guard usedDiskFileNames.insert(disk.fileName).inserted else {
                throw QEMUCommandBuilderError.duplicateDiskFileName(disk.fileName)
            }
            let diskURL = directory.appending(path: disk.fileName)
            guard FileManager.default.fileExists(atPath: diskURL.path) else {
                throw QEMUCommandBuilderError.missingDisk(diskURL.path)
            }

            let base = "file=\(escape(diskURL.path)),format=\(disk.format.rawValue)"
            let readOnlySuffix = disk.readOnly ? ",readonly=on" : ""

            switch disk.bus {
            case .virtio:
                arguments += ["-drive", "\(base),if=virtio\(readOnlySuffix)"]
            case .ide:
                guard architecture.supportsIDE else {
                    throw QEMUCommandBuilderError.ideUnsupported
                }
                guard !ideDiskIndices.isEmpty else {
                    throw QEMUCommandBuilderError.tooManyIDEDevices
                }
                let ideIndex = ideDiskIndices.removeFirst()
                ideUsedIndices.insert(ideIndex)
                arguments += ["-drive", "\(base),if=ide,index=\(ideIndex)\(readOnlySuffix)"]
            case .sata:
                guard sataPort < 6 else {
                    throw QEMUCommandBuilderError.tooManySATADevices
                }
                if !sataControllerAdded {
                    arguments += ["-device", "ich9-ahci,id=sata"]
                    sataControllerAdded = true
                }
                let driveID = "hd\(index)"
                arguments += ["-drive", "\(base),if=none,id=\(driveID)\(readOnlySuffix)"]
                arguments += ["-device", "ide-hd,drive=\(driveID),bus=sata.\(sataPort)"]
                sataPort += 1
            }
        }

        // ISO media.
        if !configuration.media.isEmpty {
            if architecture == .x86_64 {
                var cdIndices = [2, 1, 3, 0]
                for media in configuration.media {
                    guard FileManager.default.fileExists(atPath: media.path) else {
                        throw QEMUCommandBuilderError.missingMedia(media.path)
                    }
                    while let first = cdIndices.first, ideUsedIndices.contains(first) {
                        cdIndices.removeFirst()
                    }
                    guard let cdIndex = cdIndices.first else {
                        throw QEMUCommandBuilderError.tooManyIDEDevices
                    }
                    cdIndices.removeFirst()
                    ideUsedIndices.insert(cdIndex)
                    arguments += ["-drive", "file=\(escape(media.path)),format=raw,if=ide,index=\(cdIndex),media=cdrom,readonly=on"]
                }
            } else {
                var scsiControllerAdded = false
                for (index, media) in configuration.media.enumerated() {
                    guard FileManager.default.fileExists(atPath: media.path) else {
                        throw QEMUCommandBuilderError.missingMedia(media.path)
                    }
                    if index == 0 {
                        if !scsiControllerAdded {
                            arguments += ["-device", "virtio-scsi-pci,id=scsi0"]
                            scsiControllerAdded = true
                        }
                        arguments += ["-drive", "file=\(escape(media.path)),format=raw,if=none,id=cd0,readonly=on"]
                        arguments += ["-device", "scsi-cd,drive=cd0,bus=scsi0.0"]
                    } else {
                        arguments += ["-drive", "file=\(escape(media.path)),format=raw,if=virtio,readonly=on"]
                    }
                }
            }
        }

        if let bootOrder = qemu.bootOrder.bootOrderArgument {
            arguments += ["-boot", "order=\(bootOrder)"]
        }

        // Network devices.
        for (index, network) in configuration.networks.enumerated() {
            let netdevID = "net\(index)"
            if network.mode == .nat {
                var netdev = "user,id=\(netdevID)"
                if let port = network.qemuHostForwardPort {
                    netdev += ",hostfwd=tcp:127.0.0.1:\(port)-:22"
                }
                arguments += ["-netdev", netdev]
            } else {
                let socketPath = network.resolvedVMNetdDataSocketPath
                guard FileManager.default.fileExists(atPath: socketPath) else {
                    throw QEMUCommandBuilderError.vmnetdSocketNotFound(socketPath)
                }
                arguments += ["-netdev", "stream,id=\(netdevID),server=off,addr.type=unix,addr.path=\(escape(socketPath))"]
            }
            arguments += ["-device", "\(qemu.nicModel.deviceName),netdev=\(netdevID),mac=\(network.macAddress.lowercased())"]
        }

        if qemu.rngEnabled {
            arguments += ["-device", "virtio-rng-pci"]
        }
        if qemu.balloonEnabled {
            arguments += ["-device", "virtio-balloon-pci"]
        }

        if qemu.audioEnabled {
            arguments += ["-audio", "coreaudio,model=hda"]
        }

        for share in configuration.shares {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: share.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw QEMUCommandBuilderError.missingSharedDirectory(share.path)
            }
            var virtfs = "local,path=\(escape(share.path)),mount_tag=\(escape(share.name)),security_model=none"
            if share.isReadOnly {
                virtfs += ",readonly=on"
            }
            arguments += ["-virtfs", virtfs]
        }

        arguments += ["-qmp", "unix:\(escape(qmpSocketPath)),server=on,wait=off"]
        arguments += ["-serial", "unix:\(escape(serialSocketPath)),server=on,wait=off"]
        arguments += ["-monitor", "none"]

        for extra in qemu.extraArguments {
            let trimmed = extra.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                arguments.append(extra)
            }
        }

        return arguments
    }

    static func isSafeFileName(_ fileName: String) -> Bool {
        if fileName.isEmpty || fileName == "." || fileName == ".." {
            return false
        }
        if fileName.contains("/") || fileName.contains("\\") || fileName.contains("\0") {
            return false
        }
        return true
    }

    /// Escapes commas for QEMU option strings (a literal comma is written as `,,`).
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: ",", with: ",,")
    }
}
