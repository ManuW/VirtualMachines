//
//  VMStore.swift
//  VirtualMachines
//

import Foundation
import Virtualization

enum VMStoreError: LocalizedError {
    case invalidDiskSize
    case diskCreationFailed(String)
    case missingConfiguration(UUID)

    var errorDescription: String? {
        switch self {
        case .invalidDiskSize:
            return "The disk size must be at least 1 GB and a multiple of 512 bytes."
        case .diskCreationFailed(let path):
            return "Could not create the disk image at \(path)."
        case .missingConfiguration(let id):
            return "The configuration for virtual machine \(id.uuidString) could not be found."
        }
    }
}

/// File system storage for virtual machines.
///
/// Layout:
/// `Application Support/VirtualMachines/<UUID>/vm.json`
/// `Application Support/VirtualMachines/<UUID>/disk.img`
/// `Application Support/VirtualMachines/<UUID>/efi-vars.bin`
@MainActor
final class VMStore {
    let rootURL: URL

    init(rootURL: URL? = nil) {
        self.rootURL = rootURL ?? Self.defaultRootURL
    }

    nonisolated static var defaultRootURL: URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return applicationSupport.appending(path: "VirtualMachines", directoryHint: .isDirectory)
    }

    func directoryURL(for id: UUID) -> URL {
        rootURL.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    func configurationURL(for id: UUID) -> URL {
        directoryURL(for: id).appending(path: "vm.json")
    }

    func diskURL(for id: UUID) -> URL {
        directoryURL(for: id).appending(path: "disk.img")
    }

    func efiVariableStoreURL(for id: UUID) -> URL {
        directoryURL(for: id).appending(path: "efi-vars.bin")
    }

    func consoleLogURL(for id: UUID) -> URL {
        directoryURL(for: id).appending(path: "console.log")
    }

    func ensureRootDirectory() throws {
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    func loadAll() throws -> [VMConfiguration] {
        guard FileManager.default.fileExists(atPath: rootURL.path) else {
            return []
        }

        let contents = try FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        var configurations: [VMConfiguration] = []
        for directory in contents {
            let isDirectory = try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
            guard isDirectory else { continue }

            let configurationURL = directory.appending(path: "vm.json")
            guard FileManager.default.fileExists(atPath: configurationURL.path) else { continue }

            let data = try Data(contentsOf: configurationURL)
            let configuration = try Self.decoder.decode(VMConfiguration.self, from: data)
            configurations.append(configuration)
        }

        return configurations.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func create(_ configuration: VMConfiguration) throws {
        guard configuration.diskSizeBytes >= 1_073_741_824,
              configuration.diskSizeBytes % 512 == 0 else {
            throw VMStoreError.invalidDiskSize
        }

        try ensureRootDirectory()

        let directory = directoryURL(for: configuration.id)
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw CocoaError(.fileWriteFileExists)
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        do {
            let diskURL = diskURL(for: configuration.id)
            try createSparseDisk(at: diskURL, size: configuration.diskSizeBytes)

            let variableStoreURL = efiVariableStoreURL(for: configuration.id)
            _ = try VZEFIVariableStore(creatingVariableStoreAt: variableStoreURL, options: [])

            try write(configuration)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Creates an empty directory for a QEMU virtual machine. Its disk images and
    /// firmware variable store are prepared afterwards by `QEMUImageTools`.
    func createQEMUDirectory(for id: UUID) throws {
        try ensureRootDirectory()
        let directory = directoryURL(for: id)
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func save(_ configuration: VMConfiguration) throws {
        let directory = directoryURL(for: configuration.id)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw VMStoreError.missingConfiguration(configuration.id)
        }
        try write(configuration)
    }

    func delete(id: UUID) throws {
        let directory = directoryURL(for: id)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return
        }
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ configuration: VMConfiguration) throws {
        let data = try Self.encoder.encode(configuration)
        let url = configurationURL(for: configuration.id)
        try data.write(to: url, options: .atomic)
    }

    private func createSparseDisk(at url: URL, size: UInt64) throws {
        let path = url.path
        guard FileManager.default.createFile(atPath: path, contents: nil) else {
            throw VMStoreError.diskCreationFailed(path)
        }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: size)
    }

    nonisolated(unsafe) private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(VMStore.dateFormatter.string(from: date))
        }
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = VMStore.dateFormatter.date(from: string) {
                return date
            }
            let fallback = ISO8601DateFormatter()
            if let date = fallback.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(string)")
        }
        return decoder
    }
}
