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
    case invalidDiskSize
    case invalidCPUCount(Int, Int)
    case invalidMemorySize
    case diskRequired
    case invalidDiskFileName(String)
    case duplicateDiskFileName(String)
    case diskFileNotFound(String)
    case diskAlreadyExists(String)
    case ideUnsupported
    case incompatibleAcceleration(String)
    case invalidHostForwardPort(Int)
    case qemuNotInstalled(QEMUArchitecture)
    case missingKernel(String)
    case missingInitrd(String)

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
        case .invalidDiskSize:
            return "The disk size must be at least 1 GB and a multiple of 512 bytes."
        case .invalidCPUCount(let minimum, let maximum):
            return "The CPU count must be between \(minimum) and \(maximum)."
        case .invalidMemorySize:
            return "The memory size is outside the supported range."
        case .diskRequired:
            return "Please add a disk image or configure a direct kernel boot."
        case .invalidDiskFileName(let name):
            return "The disk file name “\(name)” is invalid."
        case .duplicateDiskFileName(let name):
            return "The disk file name “\(name)” is used more than once."
        case .diskFileNotFound(let name):
            return "The disk image “\(name)” could not be found in the virtual machine folder."
        case .diskAlreadyExists(let name):
            return "A disk image named “\(name)” already exists in the virtual machine folder."
        case .ideUnsupported:
            return "IDE disks are only available for x86_64 guests. Use VirtIO or SATA instead."
        case .incompatibleAcceleration(let message):
            return message
        case .invalidHostForwardPort(let port):
            return "The host forward port \(port) is invalid. Use a port between 1 and 65535."
        case .qemuNotInstalled(let architecture):
            return "QEMU for \(architecture.shortName) was not found. Install QEMU (for example with Homebrew: brew install qemu) or set the QEMU installation path in Settings."
        case .missingKernel(let path):
            return "The kernel image could not be found at \(path)."
        case .missingInitrd(let path):
            return "The initrd image could not be found at \(path)."
        }
    }
}

enum VMLibraryError: LocalizedError {
    case cannotDeleteRunning
    case cannotEditRunning
    case qemuCreationMustBeAsync

    var errorDescription: String? {
        switch self {
        case .cannotDeleteRunning:
            return "Stop the virtual machine before deleting it."
        case .cannotEditRunning:
            return "Stop the virtual machine before changing its settings."
        case .qemuCreationMustBeAsync:
            return "QEMU virtual machines must be created with createQEMU(_:pendingDisks:)."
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

    // QEMU does not enforce the Apple Virtualization limits.
    static let qemuMinimumCPUCount = 1
    static let qemuMaximumCPUCount = 64
    static let qemuMinimumMemoryBytes: UInt64 = 128 * 1024 * 1024
    static let qemuMaximumMemoryBytes: UInt64 = 1024 * 1024 * 1024 * 1024

    static func minimumCPUCount(for engine: VMEngine) -> Int {
        engine == .qemu ? qemuMinimumCPUCount : minimumCPUCount
    }

    static func maximumCPUCount(for engine: VMEngine) -> Int {
        engine == .qemu ? qemuMaximumCPUCount : maximumCPUCount
    }

    static func minimumMemoryBytes(for engine: VMEngine) -> UInt64 {
        engine == .qemu ? qemuMinimumMemoryBytes : minimumMemoryBytes
    }

    static func maximumMemoryBytes(for engine: VMEngine) -> UInt64 {
        engine == .qemu ? qemuMaximumMemoryBytes : maximumMemoryBytes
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

        if configuration.engine == .qemu {
            throw VMLibraryError.qemuCreationMustBeAsync
        }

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

    /// Creates a QEMU virtual machine. Pending disks are created or imported (OVA) into
    /// the virtual machine folder as qcow2 images; external source files are never modified.
    @discardableResult
    func createQEMU(
        configuration: VMConfiguration,
        pendingDisks: [QEMUPendingDisk]
    ) async throws -> VMConfiguration {
        var configuration = configuration
        configuration.engine = .qemu
        configuration.name = configuration.name.trimmingCharacters(in: .whitespacesAndNewlines)

        try validateQEMU(
            configuration,
            pendingDisks: pendingDisks,
            isCreating: true,
            excludingID: nil
        )

        let installation: QEMUInstallation
        do {
            installation = try QEMUInstallation.locate(for: configuration.qemu.architecture)
        } catch {
            throw VMCreationError.qemuNotInstalled(configuration.qemu.architecture)
        }

        let now = Self.currentTimestamp()
        configuration.schemaVersion = VMConfiguration.currentSchemaVersion
        configuration.createdAt = now
        configuration.modifiedAt = now

        let directory = store.directoryURL(for: configuration.id)
        try store.createQEMUDirectory(for: configuration.id)

        do {
            let sizes = try await QEMUImageTools.prepareVM(
                configuration: configuration,
                directory: directory,
                installation: installation,
                pendingDisks: pendingDisks
            )
            applyDiskSizes(sizes, to: &configuration)
            try store.save(configuration)
        } catch {
            try? store.delete(id: configuration.id)
            throw error
        }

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
        if !updated.isQEMU {
            updated.diskSizeBytes = configurations[index].diskSizeBytes
        }
        updated.createdAt = configurations[index].createdAt

        try validate(updated, requiresInstallerISO: false, excludingID: updated.id)

        updated.schemaVersion = VMConfiguration.currentSchemaVersion
        updated.modifiedAt = Self.currentTimestamp()

        try store.save(updated)

        configurations[index] = updated
        sortConfigurations()
        runtimes[updated.id]?.configuration = updated
    }

    /// Updates a QEMU virtual machine, adding or importing any newly listed disks.
    func updateQEMU(
        _ configuration: VMConfiguration,
        pendingDisks: [QEMUPendingDisk]
    ) async throws {
        if let runtime = runtimes[configuration.id], runtime.state.isActive {
            throw VMLibraryError.cannotEditRunning
        }

        guard let index = configurations.firstIndex(where: { $0.id == configuration.id }) else {
            throw VMStoreError.missingConfiguration(configuration.id)
        }

        var updated = configuration
        updated.engine = .qemu
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.createdAt = configurations[index].createdAt

        try validateQEMU(
            updated,
            pendingDisks: pendingDisks,
            isCreating: false,
            excludingID: updated.id
        )

        let installation: QEMUInstallation
        do {
            installation = try QEMUInstallation.locate(for: updated.qemu.architecture)
        } catch {
            throw VMCreationError.qemuNotInstalled(updated.qemu.architecture)
        }

        let directory = store.directoryURL(for: updated.id)
        do {
            if !pendingDisks.isEmpty {
                let sizes = try await QEMUImageTools.prepareVM(
                    configuration: updated,
                    directory: directory,
                    installation: installation,
                    pendingDisks: pendingDisks
                )
                applyDiskSizes(sizes, to: &updated)
            } else {
                applyKnownDiskSizes(to: &updated)
            }
            try QEMUImageTools.ensureFirmwareVariableStore(
                for: updated,
                directory: directory,
                installation: installation
            )
        } catch {
            for pending in pendingDisks {
                try? QEMUImageTools.removeFile(named: pending.fileName, in: directory)
            }
            throw error
        }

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

    /// The file URL of the primary QEMU disk image, if any.
    func primaryQEMUDiskURL(for configuration: VMConfiguration) -> URL? {
        guard configuration.isQEMU, let disk = configuration.qemu.disks.first else { return nil }
        return store.directoryURL(for: configuration.id).appending(path: disk.fileName)
    }

    // MARK: - Validation

    private func validate(_ configuration: VMConfiguration, requiresInstallerISO: Bool, excludingID: UUID?) throws {
        if configuration.engine == .qemu {
            try validateQEMU(
                configuration,
                pendingDisks: [],
                isCreating: false,
                excludingID: excludingID
            )
            return
        }

        try validateCommon(configuration, excludingID: excludingID)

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

        try validateNetworks(configuration)
        try validateShares(configuration)
    }

    private func validateCommon(_ configuration: VMConfiguration, excludingID: UUID?) throws {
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
    }

    private func validateQEMU(
        _ configuration: VMConfiguration,
        pendingDisks: [QEMUPendingDisk],
        isCreating: Bool,
        excludingID: UUID?
    ) throws {
        try validateCommon(configuration, excludingID: excludingID)

        let qemu = configuration.qemu

        for media in configuration.media {
            guard FileManager.default.fileExists(atPath: media.path) else {
                throw VMCreationError.missingMedia(media.path)
            }
        }

        guard configuration.cpuCount >= Self.qemuMinimumCPUCount,
              configuration.cpuCount <= Self.qemuMaximumCPUCount else {
            throw VMCreationError.invalidCPUCount(Self.qemuMinimumCPUCount, Self.qemuMaximumCPUCount)
        }

        guard configuration.memoryBytes >= Self.qemuMinimumMemoryBytes,
              configuration.memoryBytes <= Self.qemuMaximumMemoryBytes else {
            throw VMCreationError.invalidMemorySize
        }

        guard qemu.acceleration.isCompatible(with: qemu.architecture) else {
            throw VMCreationError.incompatibleAcceleration(
                "HVF acceleration is only available for ARM64 guests on Apple Silicon. Use Automatic or TCG for \(qemu.architecture.shortName)."
            )
        }

        if let kernel = qemu.trimmedKernelPath {
            guard FileManager.default.fileExists(atPath: kernel) else {
                throw VMCreationError.missingKernel(kernel)
            }
        }
        if let initrd = qemu.trimmedInitrdPath {
            guard FileManager.default.fileExists(atPath: initrd) else {
                throw VMCreationError.missingInitrd(initrd)
            }
        }

        guard !qemu.disks.isEmpty || qemu.hasDirectKernelBoot else {
            throw VMCreationError.diskRequired
        }

        let directory = store.directoryURL(for: configuration.id)
        let pendingByName = Dictionary(pendingDisks.map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        var pendingFileNames: Set<String> = []
        var existingFileNames: Set<String> = []

        for disk in qemu.disks {
            guard QEMUCommandBuilder.isSafeFileName(disk.fileName) else {
                throw VMCreationError.invalidDiskFileName(disk.fileName)
            }
            guard existingFileNames.insert(disk.fileName.lowercased()).inserted else {
                throw VMCreationError.duplicateDiskFileName(disk.fileName)
            }
            guard disk.bus.isAvailable(for: qemu.architecture) else {
                throw VMCreationError.ideUnsupported
            }

            if let pending = pendingByName[disk.fileName] {
                pendingFileNames.insert(pending.fileName)
                if let source = pending.sourceURL {
                    guard FileManager.default.fileExists(atPath: source.path) else {
                        throw VMCreationError.missingMedia(source.path)
                    }
                } else {
                    guard pending.sizeBytes >= 1_073_741_824, pending.sizeBytes % 512 == 0 else {
                        throw VMCreationError.invalidDiskSize
                    }
                }
                if !isCreating {
                    let destination = directory.appending(path: disk.fileName)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        throw VMCreationError.diskAlreadyExists(disk.fileName)
                    }
                }
            } else {
                let url = directory.appending(path: disk.fileName)
                guard !isCreating, FileManager.default.fileExists(atPath: url.path) else {
                    throw VMCreationError.diskFileNotFound(disk.fileName)
                }
            }
        }

        let pendingNames = Set(pendingDisks.map(\.fileName))
        for name in pendingNames where !pendingFileNames.contains(name) {
            throw VMCreationError.invalidDiskFileName(name)
        }

        try validateNetworks(configuration)
        for network in configuration.networks {
            if let port = network.qemuHostForwardPort, !(1...65535).contains(port) {
                throw VMCreationError.invalidHostForwardPort(port)
            }
        }
        try validateShares(configuration)
    }

    private func validateNetworks(_ configuration: VMConfiguration) throws {
        var macAddresses: Set<String> = []
        for network in configuration.networks {
            guard let macAddress = VZMACAddress(string: network.macAddress) else {
                throw VMCreationError.invalidMACAddress(network.macAddress)
            }
            guard macAddresses.insert(macAddress.string.lowercased()).inserted else {
                throw VMCreationError.duplicateMACAddress(network.macAddress)
            }
        }
    }

    private func validateShares(_ configuration: VMConfiguration) throws {
        var shareNames: Set<String> = []
        for share in configuration.shares {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: share.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw VMCreationError.missingSharedDirectory(share.path)
            }
            if configuration.isQEMU {
                let trimmed = share.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.contains(","), !trimmed.contains("=") else {
                    throw VMCreationError.invalidShareName(share.name)
                }
            } else {
                do {
                    try VZMultipleDirectoryShare.validateName(share.name)
                } catch {
                    throw VMCreationError.invalidShareName(share.name)
                }
            }
            let normalizedName = share.name.lowercased()
            guard shareNames.insert(normalizedName).inserted else {
                throw VMCreationError.invalidShareName(share.name)
            }
        }
    }

    // MARK: - Helpers

    private func applyDiskSizes(_ sizes: [String: UInt64], to configuration: inout VMConfiguration) {
        for index in configuration.qemu.disks.indices {
            let name = configuration.qemu.disks[index].fileName
            if let size = sizes[name] {
                configuration.qemu.disks[index].sizeBytes = size
            }
        }
        applyKnownDiskSizes(to: &configuration)
    }

    private func applyKnownDiskSizes(to configuration: inout VMConfiguration) {
        let total = configuration.qemu.disks.reduce(UInt64(0)) { $0 + $1.sizeBytes }
        configuration.diskSizeBytes = total > 0 ? total : configuration.diskSizeBytes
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
