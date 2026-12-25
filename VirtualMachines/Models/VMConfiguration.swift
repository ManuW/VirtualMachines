//
//  VMConfiguration.swift
//  VirtualMachines
//

import Foundation
import Virtualization

/// Persisted configuration of a Linux virtual machine.
nonisolated struct VMConfiguration: Codable, Identifiable, Hashable, Sendable {
    static let currentSchemaVersion = 4

    var schemaVersion: Int = VMConfiguration.currentSchemaVersion
    var id: UUID
    var name: String
    /// Execution engine. Existing virtual machines default to Apple Virtualization.
    var engine: VMEngine = .virtualization
    /// QEMU-specific settings (used when `engine == .qemu`).
    var qemu: QEMUConfiguration = .defaultConfiguration
    var cpuCount: Int
    var memoryBytes: UInt64
    var diskSizeBytes: UInt64
    var networks: [NetworkConfiguration]
    var media: [VMMedia]
    var graphics: GraphicsConfiguration
    var audio: AudioConfiguration
    var console: ConsoleConfiguration
    var serial: SerialConfiguration
    var usb: USBConfiguration
    var shares: [SharedDirectoryConfiguration]
    var socketDevice: SocketConfiguration
    var input: InputConfiguration
    var machineIdentifier: Data
    var createdAt: Date
    var modifiedAt: Date

    var isQEMU: Bool { engine == .qemu }

    init(
        id: UUID = UUID(),
        name: String,
        engine: VMEngine = .virtualization,
        qemu: QEMUConfiguration = .defaultConfiguration,
        cpuCount: Int,
        memoryBytes: UInt64,
        diskSizeBytes: UInt64,
        networks: [NetworkConfiguration] = [.defaultConfiguration],
        media: [VMMedia] = [],
        graphics: GraphicsConfiguration = .defaultConfiguration,
        audio: AudioConfiguration = .defaultConfiguration,
        console: ConsoleConfiguration = .defaultConfiguration,
        serial: SerialConfiguration = .defaultConfiguration,
        usb: USBConfiguration = .defaultConfiguration,
        shares: [SharedDirectoryConfiguration] = [],
        socketDevice: SocketConfiguration = .defaultConfiguration,
        input: InputConfiguration = .defaultConfiguration,
        machineIdentifier: Data = VZGenericMachineIdentifier().dataRepresentation,
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.engine = engine
        self.qemu = qemu
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.diskSizeBytes = diskSizeBytes
        self.networks = networks
        self.media = media
        self.graphics = graphics
        self.audio = audio
        self.console = console
        self.serial = serial
        self.usb = usb
        self.shares = shares
        self.socketDevice = socketDevice
        self.input = input
        self.machineIdentifier = machineIdentifier
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case engine
        case qemu
        case cpuCount
        case memoryBytes
        case diskSizeBytes
        case networks
        case network
        case media
        case graphics
        case audio
        case console
        case serial
        case usb
        case shares
        case socketDevice
        case input
        case machineIdentifier
        case createdAt
        case modifiedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        engine = try container.decodeIfPresent(VMEngine.self, forKey: .engine) ?? .virtualization
        qemu = try container.decodeIfPresent(QEMUConfiguration.self, forKey: .qemu) ?? .defaultConfiguration
        cpuCount = try container.decode(Int.self, forKey: .cpuCount)
        memoryBytes = try container.decode(UInt64.self, forKey: .memoryBytes)
        diskSizeBytes = try container.decode(UInt64.self, forKey: .diskSizeBytes)

        if let decodedNetworks = try container.decodeIfPresent([NetworkConfiguration].self, forKey: .networks) {
            networks = decodedNetworks
        } else if let legacyNetwork = try container.decodeIfPresent(LegacyNetworkConfiguration.self, forKey: .network) {
            if legacyNetwork.isEnabled {
                networks = [
                    NetworkConfiguration(
                        mode: legacyNetwork.mode,
                        interfaceIdentifier: legacyNetwork.interfaceIdentifier,
                        macAddress: legacyNetwork.macAddress
                    )
                ]
            } else {
                networks = []
            }
        } else {
            networks = []
        }

        media = try container.decodeIfPresent([VMMedia].self, forKey: .media) ?? []
        graphics = try container.decode(GraphicsConfiguration.self, forKey: .graphics)
        audio = try container.decode(AudioConfiguration.self, forKey: .audio)
        console = try container.decode(ConsoleConfiguration.self, forKey: .console)
        serial = try container.decode(SerialConfiguration.self, forKey: .serial)
        usb = try container.decode(USBConfiguration.self, forKey: .usb)
        shares = try container.decodeIfPresent([SharedDirectoryConfiguration].self, forKey: .shares) ?? []
        socketDevice = try container.decode(SocketConfiguration.self, forKey: .socketDevice)
        input = try container.decode(InputConfiguration.self, forKey: .input)
        machineIdentifier = try container.decode(Data.self, forKey: .machineIdentifier)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        modifiedAt = try container.decode(Date.self, forKey: .modifiedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(engine, forKey: .engine)
        try container.encode(qemu, forKey: .qemu)
        try container.encode(cpuCount, forKey: .cpuCount)
        try container.encode(memoryBytes, forKey: .memoryBytes)
        try container.encode(diskSizeBytes, forKey: .diskSizeBytes)
        try container.encode(networks, forKey: .networks)
        try container.encode(media, forKey: .media)
        try container.encode(graphics, forKey: .graphics)
        try container.encode(audio, forKey: .audio)
        try container.encode(console, forKey: .console)
        try container.encode(serial, forKey: .serial)
        try container.encode(usb, forKey: .usb)
        try container.encode(shares, forKey: .shares)
        try container.encode(socketDevice, forKey: .socketDevice)
        try container.encode(input, forKey: .input)
        try container.encode(machineIdentifier, forKey: .machineIdentifier)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(modifiedAt, forKey: .modifiedAt)
    }

    /// Creates a new configuration for an ISO-based Linux installation.
    static func new(
        name: String,
        installerISO: URL,
        cpuCount: Int,
        memoryBytes: UInt64,
        diskSizeBytes: UInt64
    ) -> VMConfiguration {
        VMConfiguration(
            name: name,
            cpuCount: cpuCount,
            memoryBytes: memoryBytes,
            diskSizeBytes: diskSizeBytes,
            media: [
                VMMedia(
                    path: installerISO.standardizedFileURL.path,
                    kind: .iso,
                    isReadOnly: true
                )
            ]
        )
    }
}

nonisolated enum VMMediaKind: String, Codable, Hashable, Sendable {
    case iso
}

nonisolated struct VMMedia: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var path: String
    var kind: VMMediaKind = .iso
    var isReadOnly: Bool = true

    var url: URL {
        URL(fileURLWithPath: path)
    }

    var displayName: String {
        url.lastPathComponent
    }
}

nonisolated enum NetworkMode: String, Codable, Hashable, Sendable {
    case nat
    case hostOnly
    case shared
    case bridged

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = NetworkMode(rawValue: rawValue) ?? .nat
    }

    /// Whether this mode attaches to a vmnetd daemon network instead of VZNATNetworkDeviceAttachment.
    var usesVMNetd: Bool {
        switch self {
        case .nat:
            return false
        case .hostOnly, .shared, .bridged:
            return true
        }
    }
}

nonisolated struct NetworkConfiguration: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var mode: NetworkMode
    /// Bridged: host interface identifier. Daemon modes: optional vmnetd network name (default: "hostonly").
    var interfaceIdentifier: String?
    var macAddress: String
    /// Optional override for the vmnetd control socket path. When nil, derived from network name.
    var vmnetdSocketPath: String?
    /// QEMU NAT only: forward this host TCP port to guest port 22 (SSH).
    var qemuHostForwardPort: Int?

    init(
        id: UUID = UUID(),
        mode: NetworkMode = .nat,
        interfaceIdentifier: String? = nil,
        macAddress: String = VZMACAddress.randomLocallyAdministered().string,
        vmnetdSocketPath: String? = nil,
        qemuHostForwardPort: Int? = nil
    ) {
        self.id = id
        self.mode = mode
        self.interfaceIdentifier = interfaceIdentifier
        self.macAddress = macAddress
        self.vmnetdSocketPath = vmnetdSocketPath
        self.qemuHostForwardPort = qemuHostForwardPort
    }

    private enum CodingKeys: String, CodingKey {
        case id, mode, interfaceIdentifier, macAddress, vmnetdSocketPath, qemuHostForwardPort
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        mode = try container.decodeIfPresent(NetworkMode.self, forKey: .mode) ?? .nat
        interfaceIdentifier = try container.decodeIfPresent(String.self, forKey: .interfaceIdentifier)
        macAddress = try container.decode(String.self, forKey: .macAddress)
        vmnetdSocketPath = try container.decodeIfPresent(String.self, forKey: .vmnetdSocketPath)
        qemuHostForwardPort = try container.decodeIfPresent(Int.self, forKey: .qemuHostForwardPort)
    }

    static var defaultConfiguration: NetworkConfiguration {
        NetworkConfiguration(
            mode: .nat,
            interfaceIdentifier: nil,
            macAddress: VZMACAddress.randomLocallyAdministered().string
        )
    }

    var vmnetdNetworkName: String {
        let name = interfaceIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty { return name }
        return "hostonly"
    }

    var resolvedVMNetdControlSocketPath: String {
        if let p = vmnetdSocketPath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            return p
        }
        return "/var/run/vmnetd/\(vmnetdNetworkName).ctl.sock"
    }

    /// Data socket used by QEMU (the control socket override is mapped to the sibling data socket).
    var resolvedVMNetdDataSocketPath: String {
        if let p = vmnetdSocketPath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            if p.hasSuffix(".ctl.sock") {
                return String(p.dropLast(".ctl.sock".count)) + ".sock"
            }
            return p
        }
        return "/var/run/vmnetd/\(vmnetdNetworkName).sock"
    }
}

/// Schema version 1 stored a single network interface under the `network` key.
private nonisolated struct LegacyNetworkConfiguration: Codable {
    var isEnabled: Bool
    var mode: NetworkMode
    var interfaceIdentifier: String?
    var macAddress: String
}

nonisolated struct GraphicsConfiguration: Codable, Hashable, Sendable {
    var isEnabled: Bool
    var widthInPixels: Int
    var heightInPixels: Int
    var automaticallyReconfiguresDisplay: Bool

    init(
        isEnabled: Bool,
        widthInPixels: Int,
        heightInPixels: Int,
        automaticallyReconfiguresDisplay: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.widthInPixels = widthInPixels
        self.heightInPixels = heightInPixels
        self.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
    }

    static var defaultConfiguration: GraphicsConfiguration {
        GraphicsConfiguration(
            isEnabled: true,
            widthInPixels: 1920,
            heightInPixels: 1080,
            automaticallyReconfiguresDisplay: true
        )
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case widthInPixels
        case heightInPixels
        case automaticallyReconfiguresDisplay
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        widthInPixels = try container.decodeIfPresent(Int.self, forKey: .widthInPixels) ?? 1920
        heightInPixels = try container.decodeIfPresent(Int.self, forKey: .heightInPixels) ?? 1080
        automaticallyReconfiguresDisplay = try container.decodeIfPresent(Bool.self, forKey: .automaticallyReconfiguresDisplay) ?? true
    }
}

nonisolated struct AudioConfiguration: Codable, Hashable, Sendable {
    var outputEnabled: Bool
    var inputEnabled: Bool

    static var defaultConfiguration: AudioConfiguration {
        AudioConfiguration(outputEnabled: true, inputEnabled: false)
    }
}

nonisolated struct ConsoleConfiguration: Codable, Hashable, Sendable {
    var isEnabled: Bool

    static var defaultConfiguration: ConsoleConfiguration {
        ConsoleConfiguration(isEnabled: true)
    }
}

nonisolated struct SerialConfiguration: Codable, Hashable, Sendable {
    var isEnabled: Bool

    static var defaultConfiguration: SerialConfiguration {
        SerialConfiguration(isEnabled: true)
    }
}

nonisolated struct USBConfiguration: Codable, Hashable, Sendable {
    var xhciEnabled: Bool

    static var defaultConfiguration: USBConfiguration {
        USBConfiguration(xhciEnabled: true)
    }
}

nonisolated struct SharedDirectoryConfiguration: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var path: String
    var isReadOnly: Bool

    var url: URL {
        URL(fileURLWithPath: path)
    }
}

nonisolated struct SocketConfiguration: Codable, Hashable, Sendable {
    var isEnabled: Bool

    static var defaultConfiguration: SocketConfiguration {
        SocketConfiguration(isEnabled: false)
    }
}

nonisolated struct InputConfiguration: Codable, Hashable, Sendable {
    var keyboardEnabled: Bool
    var pointingDeviceEnabled: Bool

    static var defaultConfiguration: InputConfiguration {
        InputConfiguration(keyboardEnabled: true, pointingDeviceEnabled: true)
    }
}
