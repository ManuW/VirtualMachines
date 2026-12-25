//
//  QEMUConfiguration.swift
//  VirtualMachines
//

import Foundation

nonisolated enum VMEngine: String, Codable, Hashable, Sendable, Identifiable {
    case virtualization
    case qemu

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .virtualization:
            return "Apple Virtualization"
        case .qemu:
            return "QEMU"
        }
    }
}

nonisolated enum QEMUArchitecture: String, Codable, CaseIterable, Hashable, Sendable {
    case arm64
    case x86_64

    var displayName: String {
        switch self {
        case .arm64:
            return "ARM64 (hardware accelerated)"
        case .x86_64:
            return "x86_64 (emulated)"
        }
    }

    var shortName: String {
        switch self {
        case .arm64:
            return "arm64"
        case .x86_64:
            return "x86_64"
        }
    }

    var qemuBinaryName: String {
        switch self {
        case .arm64:
            return "qemu-system-aarch64"
        case .x86_64:
            return "qemu-system-x86_64"
        }
    }

    var defaultMachine: String {
        switch self {
        case .arm64:
            return "virt"
        case .x86_64:
            return "pc"
        }
    }

    var defaultCPUModel: String {
        switch self {
        case .arm64:
            return "host"
        case .x86_64:
            return "max"
        }
    }

    var defaultAcceleration: QEMUAcceleration {
        switch self {
        case .arm64:
            return .hvf
        case .x86_64:
            return .tcg
        }
    }

    var defaultDiskBus: QEMUDiskBus {
        .virtio
    }

    var defaultNICModel: QEMUNICModel {
        .virtio
    }

    var defaultDisplayMode: QEMUDisplayMode {
        switch self {
        case .arm64:
            return .headless
        case .x86_64:
            return .graphical
        }
    }

    var supportsIDE: Bool {
        self == .x86_64
    }

    var firmwareCodeFileName: String {
        switch self {
        case .arm64:
            return "edk2-aarch64-code.fd"
        case .x86_64:
            return "edk2-x86_64-code.fd"
        }
    }

    var firmwareVarsFileName: String? {
        switch self {
        case .arm64:
            return "edk2-aarch64-vars.fd"
        case .x86_64:
            return nil
        }
    }
}

nonisolated enum QEMUAcceleration: String, Codable, CaseIterable, Hashable, Sendable {
    case auto
    case hvf
    case tcg

    var displayName: String {
        switch self {
        case .auto:
            return "Automatic"
        case .hvf:
            return "HVF (hardware)"
        case .tcg:
            return "TCG (software)"
        }
    }

    func resolved(for architecture: QEMUArchitecture) -> QEMUAcceleration {
        self == .auto ? architecture.defaultAcceleration : self
    }

    func isCompatible(with architecture: QEMUArchitecture) -> Bool {
        switch self {
        case .auto, .tcg:
            return true
        case .hvf:
            return architecture == .arm64
        }
    }
}

nonisolated enum QEMUDiskBus: String, Codable, CaseIterable, Hashable, Sendable {
    case virtio
    case ide
    case sata

    var displayName: String {
        switch self {
        case .virtio:
            return "VirtIO"
        case .ide:
            return "IDE"
        case .sata:
            return "SATA (AHCI)"
        }
    }

    func isAvailable(for architecture: QEMUArchitecture) -> Bool {
        switch self {
        case .virtio, .sata:
            return true
        case .ide:
            return architecture.supportsIDE
        }
    }
}

nonisolated enum QEMUDiskFormat: String, Codable, Hashable, Sendable {
    case qcow2
    case raw
}

nonisolated struct QEMUDisk: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    /// File name relative to the virtual machine directory, e.g. "disk.qcow2".
    var fileName: String
    var format: QEMUDiskFormat = .qcow2
    var bus: QEMUDiskBus = .virtio
    var readOnly: Bool = false
    /// Nominal (virtual) size of the disk image in bytes.
    var sizeBytes: UInt64 = 0

    init(
        id: UUID = UUID(),
        fileName: String,
        format: QEMUDiskFormat = .qcow2,
        bus: QEMUDiskBus = .virtio,
        readOnly: Bool = false,
        sizeBytes: UInt64 = 0
    ) {
        self.id = id
        self.fileName = fileName
        self.format = format
        self.bus = bus
        self.readOnly = readOnly
        self.sizeBytes = sizeBytes
    }
}

nonisolated enum QEMUNICModel: String, Codable, CaseIterable, Hashable, Sendable {
    case virtio
    case e1000
    case rtl8139

    var displayName: String {
        switch self {
        case .virtio:
            return "VirtIO"
        case .e1000:
            return "Intel e1000"
        case .rtl8139:
            return "Realtek RTL8139"
        }
    }

    var deviceName: String {
        switch self {
        case .virtio:
            return "virtio-net-pci"
        case .e1000:
            return "e1000"
        case .rtl8139:
            return "rtl8139"
        }
    }
}

nonisolated enum QEMUDisplayMode: String, Codable, CaseIterable, Hashable, Sendable {
    case graphical
    case headless

    var displayName: String {
        switch self {
        case .graphical:
            return "Graphical (QEMU window)"
        case .headless:
            return "Headless (serial console)"
        }
    }
}

nonisolated enum QEMUBootOrder: String, Codable, CaseIterable, Hashable, Sendable {
    case auto
    case disk
    case cdrom

    var displayName: String {
        switch self {
        case .auto:
            return "Automatic"
        case .disk:
            return "Disk first"
        case .cdrom:
            return "CD-ROM first"
        }
    }

    var bootOrderArgument: String? {
        switch self {
        case .auto:
            return nil
        case .disk:
            return "c"
        case .cdrom:
            return "d"
        }
    }
}

/// QEMU-specific settings. Only used when `VMConfiguration.engine == .qemu`.
nonisolated struct QEMUConfiguration: Codable, Hashable, Sendable {
    var architecture: QEMUArchitecture
    /// Machine type; empty means the architecture default ("virt" or "pc").
    var machine: String
    var acceleration: QEMUAcceleration
    /// CPU model; empty means the architecture/accelerator default.
    var cpuModel: String
    /// x86_64 only: use UEFI (EDK2) instead of SeaBIOS. ARM64 always uses UEFI.
    var uefiEnabled: Bool
    var displayMode: QEMUDisplayMode
    var nicModel: QEMUNICModel
    var disks: [QEMUDisk]
    var bootOrder: QEMUBootOrder
    var audioEnabled: Bool
    var usbEnabled: Bool
    /// Attach a virtio-rng entropy device.
    var rngEnabled: Bool
    /// Attach a virtio-balloon memory balloon device.
    var balloonEnabled: Bool
    var extraArguments: [String]
    var kernelPath: String?
    var initrdPath: String?
    var kernelCommandLine: String?

    init(
        architecture: QEMUArchitecture = .arm64,
        machine: String = "",
        acceleration: QEMUAcceleration = .auto,
        cpuModel: String = "",
        uefiEnabled: Bool? = nil,
        displayMode: QEMUDisplayMode? = nil,
        nicModel: QEMUNICModel? = nil,
        disks: [QEMUDisk] = [],
        bootOrder: QEMUBootOrder = .auto,
        audioEnabled: Bool = false,
        usbEnabled: Bool = true,
        rngEnabled: Bool = true,
        balloonEnabled: Bool = true,
        extraArguments: [String] = [],
        kernelPath: String? = nil,
        initrdPath: String? = nil,
        kernelCommandLine: String? = nil
    ) {
        self.architecture = architecture
        self.machine = machine
        self.acceleration = acceleration
        self.cpuModel = cpuModel
        self.uefiEnabled = uefiEnabled ?? (architecture == .arm64)
        self.displayMode = displayMode ?? architecture.defaultDisplayMode
        self.nicModel = nicModel ?? architecture.defaultNICModel
        self.disks = disks
        self.bootOrder = bootOrder
        self.audioEnabled = audioEnabled
        self.usbEnabled = usbEnabled
        self.rngEnabled = rngEnabled
        self.balloonEnabled = balloonEnabled
        self.extraArguments = extraArguments
        self.kernelPath = kernelPath
        self.initrdPath = initrdPath
        self.kernelCommandLine = kernelCommandLine
    }

    private enum CodingKeys: String, CodingKey {
        case architecture
        case machine
        case acceleration
        case cpuModel
        case uefiEnabled
        case displayMode
        case nicModel
        case disks
        case bootOrder
        case audioEnabled
        case usbEnabled
        case rngEnabled
        case balloonEnabled
        case extraArguments
        case kernelPath
        case initrdPath
        case kernelCommandLine
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let architecture = try container.decodeIfPresent(QEMUArchitecture.self, forKey: .architecture) ?? .arm64
        self.architecture = architecture
        machine = try container.decodeIfPresent(String.self, forKey: .machine) ?? ""
        acceleration = try container.decodeIfPresent(QEMUAcceleration.self, forKey: .acceleration) ?? .auto
        cpuModel = try container.decodeIfPresent(String.self, forKey: .cpuModel) ?? ""
        uefiEnabled = try container.decodeIfPresent(Bool.self, forKey: .uefiEnabled) ?? (architecture == .arm64)
        displayMode = try container.decodeIfPresent(QEMUDisplayMode.self, forKey: .displayMode) ?? architecture.defaultDisplayMode
        nicModel = try container.decodeIfPresent(QEMUNICModel.self, forKey: .nicModel) ?? architecture.defaultNICModel
        disks = try container.decodeIfPresent([QEMUDisk].self, forKey: .disks) ?? []
        bootOrder = try container.decodeIfPresent(QEMUBootOrder.self, forKey: .bootOrder) ?? .auto
        audioEnabled = try container.decodeIfPresent(Bool.self, forKey: .audioEnabled) ?? false
        usbEnabled = try container.decodeIfPresent(Bool.self, forKey: .usbEnabled) ?? true
        rngEnabled = try container.decodeIfPresent(Bool.self, forKey: .rngEnabled) ?? true
        balloonEnabled = try container.decodeIfPresent(Bool.self, forKey: .balloonEnabled) ?? true
        extraArguments = try container.decodeIfPresent([String].self, forKey: .extraArguments) ?? []
        kernelPath = try container.decodeIfPresent(String.self, forKey: .kernelPath)
        initrdPath = try container.decodeIfPresent(String.self, forKey: .initrdPath)
        kernelCommandLine = try container.decodeIfPresent(String.self, forKey: .kernelCommandLine)
    }

    static var defaultConfiguration: QEMUConfiguration {
        QEMUConfiguration()
    }

    var resolvedAcceleration: QEMUAcceleration {
        acceleration.resolved(for: architecture)
    }

    var resolvedMachine: String {
        let trimmed = machine.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? architecture.defaultMachine : trimmed
    }

    var resolvedCPUModel: String {
        let trimmed = cpuModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if architecture == .arm64 {
            return resolvedAcceleration == .hvf ? "host" : "max"
        }
        return architecture.defaultCPUModel
    }

    var hasDirectKernelBoot: Bool {
        if let kernelPath = kernelPath?.trimmingCharacters(in: .whitespacesAndNewlines), !kernelPath.isEmpty {
            return true
        }
        return false
    }

    var trimmedKernelPath: String? {
        guard let value = kernelPath?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    var trimmedInitrdPath: String? {
        guard let value = initrdPath?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    var trimmedKernelCommandLine: String? {
        guard let value = kernelCommandLine?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    var usesUEFI: Bool {
        if hasDirectKernelBoot {
            return false
        }
        switch architecture {
        case .arm64:
            return true
        case .x86_64:
            return uefiEnabled
        }
    }
}
