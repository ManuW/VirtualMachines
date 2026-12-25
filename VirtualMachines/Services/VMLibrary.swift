//
//  VMLibrary.swift
//  VirtualMachines
//

import Foundation
import Observation
import Virtualization

enum VMCreationError: LocalizedError {
    case emptyName
    case duplicateName(String)
    case installerISORequired
    case installerISONotFound(String)
    case missingMedia(String)
    case missingSharedDirectory(String)
    case invalidShareName(String)
    case invalidMACAddress(String)
    case duplicateMACAddress(String)
    case invalidBridgedInterface
    case invalidDiskSize
    case invalidCPUCount(Int, Int)
    case invalidMemorySize

    var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Please enter a name for the virtual machine."
        case .duplicateName(let name):
            return "A virtual machine named “\(name)” already exists."
        case .installerISORequired:
            return "Please select a Linux installer ISO."
        case .installerISONotFound(let path):
            return "The installer ISO could not be found at \(path)."
        case .missingMedia(let path):
            return "The media file could not be found at \(path)."
        case .missingSharedDirectory(let path):
            return "The shared directory could not be found at \(path)."
        case .invalidShareName(let name):
            return "The shared directory name “\(name)” is invalid."
        case .invalidMACAddress(let address):
            return "The MAC address “\(address)” is invalid."
        case .duplicateMACAddress(let address):
            return "The MAC address “\(address)” is assigned to more than one network interface."
        case .invalidBridgedInterface:
            return "Select an available bridged network interface."
        case .invalidDiskSize:
            return "The disk size must be at least 1 GB and a multiple of 512 bytes."
        case .invalidCPUCount(let minimum, let maximum):
            return "The CPU count must be between \(minimum) and \(maximum)."
        case .invalidMemorySize:
            return "The memory size is outside the supported range."
        }
    }
}

enum VMLibraryError: LocalizedError {
    case cannotDeleteRunning
    case cannotEditRunning

    var errorDescription: String? {
        switch self {
        case .cannotDeleteRunning:
            return "Stop the virtual machine before deleting it."
        case .cannotEditRunning:
            return "Stop the virtual machine before changing its settings."
        }
    }
}

@MainActor
@Observable
final class VMLibrary {
    private let store: VMStore

    private(set) var configurations: [VMConfiguration] = []
    var loadError: String?

    @ObservationIgnored private var runtimes: [UUID: VMRuntime] = [:]

    init(store: VMStore? = nil) {
        self.store = store ?? VMStore()
        reload()
    }

    static var minimumCPUCount: Int {
        VZVirtualMachineConfiguration.minimumAllowedCPUCount
    }

    static var maximumCPUCount: Int {
        VZVirtualMachineConfiguration.maximumAllowedCPUCount
    }

    static var minimumMemoryBytes: UInt64 {
        VZVirtualMachineConfiguration.minimumAllowedMemorySize
    }

    static var maximumMemoryBytes: UInt64 {
        VZVirtualMachineConfiguration.maximumAllowedMemorySize
    }

    func reload() {
        do {
            configurations = try store.loadAll()
            loadError = nil

            let validIDs = Set(configurations.map(\.id))
            runtimes = runtimes.filter { validIDs.contains($0.key) }
            for configuration in configurations {
                _ = runtime(for: configuration)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    func runtime(for configuration: VMConfiguration) -> VMRuntime {
        if let runtime = runtimes[configuration.id] {
            runtime.configuration = configuration
            return runtime
        }

        let runtime = VMRuntime(
            configuration: configuration,
            directoryURL: store.directoryURL(for: configuration.id)
        )
        runtimes[configuration.id] = runtime
        return runtime
    }

    func existingRuntime(for id: UUID) -> VMRuntime? {
        runtimes[id]
    }

    @discardableResult
    func create(
        name: String,
        installerISO: URL?,
        cpuCount: Int,
        memoryBytes: UInt64,
        diskSizeBytes: UInt64
    ) throws -> VMConfiguration {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw VMCreationError.emptyName
        }

        guard let installerISO else {
            throw VMCreationError.installerISORequired
        }

        let standardizedISO = installerISO.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardizedISO.path) else {
            throw VMCreationError.installerISONotFound(standardizedISO.path)
        }

        let configuration = VMConfiguration.new(
            name: trimmedName,
            installerISO: standardizedISO,
            cpuCount: cpuCount,
            memoryBytes: memoryBytes,
            diskSizeBytes: diskSizeBytes
        )

        return try create(configuration: configuration)
    }

    @discardableResult
    func create(configuration: VMConfiguration) throws -> VMConfiguration {
        var configuration = configuration
        configuration.name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)

        try validate(configuration, requiresInstallerISO: true, excludingID: nil)

        let now = Self.currentTimestamp()
        configuration.schemaVersion = VMConfiguration.currentSchemaVersion
        configuration.createdAt = now
        configuration.modifiedAt = now

        try store.create(configuration)
        configurations.append(configuration)
        sortConfigurations()
        _ = runtime(for: configuration)
        return configuration
    }

    func update(_ configuration: VMConfiguration) throws {
        if let runtime = runtimes[configuration.id], runtime.state.isActive {
            throw VMLibraryError.cannotEditRunning
        }

        guard let index = configurations.firstIndex(where: { $0.id == configuration.id }) else {
            throw VMStoreError.missingConfiguration(configuration.id)
        }

        var updated = configuration
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.diskSizeBytes = configurations[index].diskSizeBytes
        updated.createdAt = configurations[index].createdAt

        try validate(updated, requiresInstallerISO: false, excludingID: updated.id)

        updated.schemaVersion = VMConfiguration.currentSchemaVersion
        updated.modifiedAt = Self.currentTimestamp()

        try store.save(updated)

        configurations[index] = updated
        sortConfigurations()
        runtimes[updated.id]?.configuration = updated
    }

    func delete(_ configuration: VMConfiguration) throws {
        if let runtime = runtimes[configuration.id], runtime.state.isActive {
            throw VMLibraryError.cannotDeleteRunning
        }

        try store.delete(id: configuration.id)
        runtimes.removeValue(forKey: configuration.id)
        configurations.removeAll { $0.id == configuration.id }
    }

    func directoryURL(for configuration: VMConfiguration) -> URL {
        store.directoryURL(for: configuration.id)
    }

    private func validate(_ configuration: VMConfiguration, requiresInstallerISO: Bool, excludingID: UUID?) throws {
        guard !configuration.name.isEmpty else {
            throw VMCreationError.emptyName
        }

        let duplicate = configurations.contains { existing in
            existing.id != excludingID &&
                existing.name.localizedCaseInsensitiveCompare(configuration.name) == .orderedSame
        }
        if duplicate {
            throw VMCreationError.duplicateName(configuration.name)
        }

        if requiresInstallerISO && configuration.media.isEmpty {
            throw VMCreationError.installerISORequired
        }

        for media in configuration.media {
            guard FileManager.default.fileExists(atPath: media.path) else {
                throw VMCreationError.missingMedia(media.path)
            }
        }

        guard configuration.cpuCount >= Self.minimumCPUCount, configuration.cpuCount <= Self.maximumCPUCount else {
            throw VMCreationError.invalidCPUCount(Self.minimumCPUCount, Self.maximumCPUCount)
        }

        guard configuration.memoryBytes >= Self.minimumMemoryBytes, configuration.memoryBytes <= Self.maximumMemoryBytes else {
            throw VMCreationError.invalidMemorySize
        }

        guard configuration.diskSizeBytes >= 1_073_741_824, configuration.diskSizeBytes % 512 == 0 else {
            throw VMCreationError.invalidDiskSize
        }

        var macAddresses: Set<String> = []
        for network in configuration.networks {
            guard let macAddress = VZMACAddress(string: network.macAddress) else {
                throw VMCreationError.invalidMACAddress(network.macAddress)
            }
            guard macAddresses.insert(macAddress.string.lowercased()).inserted else {
                throw VMCreationError.duplicateMACAddress(network.macAddress)
            }
            if network.mode == .bridged {
                guard let identifier = network.interfaceIdentifier,
                      VZBridgedNetworkInterface.networkInterfaces.contains(where: { $0.identifier == identifier }) else {
                    throw VMCreationError.invalidBridgedInterface
                }
            }
        }

        var shareNames: Set<String> = []
        for share in configuration.shares {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: share.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw VMCreationError.missingSharedDirectory(share.path)
            }
            do {
                try VZMultipleDirectoryShare.validateName(share.name)
            } catch {
                throw VMCreationError.invalidShareName(share.name)
            }
            let normalizedName = share.name.lowercased()
            guard shareNames.insert(normalizedName).inserted else {
                throw VMCreationError.invalidShareName(share.name)
            }
        }
    }

    private func sortConfigurations() {
        configurations.sort {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func currentTimestamp() -> Date {
        Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    }
}
