//
//  VMLibraryTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
@MainActor
struct VMLibraryTests {
    private func makeContext() throws -> (root: URL, isoURL: URL, library: VMLibrary) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "VirtualMachinesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let isoURL = root.appending(path: "installer.iso")
        FileManager.default.createFile(atPath: isoURL.path, contents: nil)

        let store = VMStore(rootURL: root.appending(path: "VMs", directoryHint: .isDirectory))
        return (root, isoURL, VMLibrary(store: store))
    }

    @Test func createAddsConfigurationToLibrary() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try context.library.create(
            name: "  Ubuntu  ",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )

        #expect(configuration.name == "Ubuntu")
        #expect(context.library.configurations == [configuration])
        #expect(context.library.loadError == nil)
        #expect(context.library.directoryURL(for: configuration).path.contains(configuration.id.uuidString))
    }

    @Test func deleteRemovesConfigurationFromLibrary() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try context.library.create(
            name: "Ubuntu",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )

        try context.library.delete(configuration)

        #expect(context.library.configurations.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: context.library.directoryURL(for: configuration).path))
    }

    @Test func createRejectsEmptyName() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "   ",
                installerISO: context.isoURL,
                cpuCount: 2,
                memoryBytes: 2 * 1_073_741_824,
                diskSizeBytes: 8 * 1_073_741_824
            )
        }
    }

    @Test func createRejectsMissingISO() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "Ubuntu",
                installerISO: nil,
                cpuCount: 2,
                memoryBytes: 2 * 1_073_741_824,
                diskSizeBytes: 8 * 1_073_741_824
            )
        }

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "Ubuntu",
                installerISO: context.root.appending(path: "missing.iso"),
                cpuCount: 2,
                memoryBytes: 2 * 1_073_741_824,
                diskSizeBytes: 8 * 1_073_741_824
            )
        }
    }

    @Test func createRejectsDuplicateName() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        _ = try context.library.create(
            name: "Ubuntu",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "ubuntu",
                installerISO: context.isoURL,
                cpuCount: 2,
                memoryBytes: 2 * 1_073_741_824,
                diskSizeBytes: 8 * 1_073_741_824
            )
        }
    }

    @Test func updateEjectsISOAndPreservesDiskSize() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let original = try context.library.create(
            name: "Ubuntu",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )

        var edited = original
        edited.name = "Debian"
        edited.media = []
        edited.diskSizeBytes = 16 * 1_073_741_824
        edited.graphics.isEnabled = false
        edited.audio.outputEnabled = false
        edited.networks = []

        try context.library.update(edited)

        let stored = try #require(context.library.configurations.first(where: { $0.id == original.id }))
        #expect(stored.name == "Debian")
        #expect(stored.media.isEmpty)
        #expect(stored.graphics.isEnabled == false)
        #expect(stored.audio.outputEnabled == false)
        #expect(stored.networks.isEmpty)
        #expect(stored.diskSizeBytes == original.diskSizeBytes)
        #expect(stored.createdAt == original.createdAt)
        #expect(context.library.existingRuntime(for: original.id)?.configuration == stored)

        let reloadedLibrary = VMLibrary(store: VMStore(rootURL: context.root.appending(path: "VMs", directoryHint: .isDirectory)))
        #expect(reloadedLibrary.configurations == [stored])
    }

    @Test func updateRejectsDuplicateName() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        _ = try context.library.create(
            name: "First",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )
        var second = try context.library.create(
            name: "Second",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )

        second.name = "First"

        #expect(throws: VMCreationError.self) {
            try context.library.update(second)
        }
    }

    @Test func updateRejectsMissingMedia() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try context.library.create(
            name: "Ubuntu",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )
        try FileManager.default.removeItem(at: context.isoURL)

        #expect(throws: VMCreationError.self) {
            try context.library.update(configuration)
        }
    }

    @Test func updatePreservesMultipleNetworkInterfaces() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        var configuration = try context.library.create(
            name: "Multi",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )
        configuration.networks.append(NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:02"))

        try context.library.update(configuration)

        let stored = try #require(context.library.configurations.first(where: { $0.id == configuration.id }))
        #expect(stored.networks.count == 2)

        let reloadedLibrary = VMLibrary(store: VMStore(rootURL: context.root.appending(path: "VMs", directoryHint: .isDirectory)))
        #expect(reloadedLibrary.configurations.first?.networks.count == 2)
    }

    @Test func createAcceptsHostOnlyNetworkWithoutInterfaceIdentifier() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        var configuration = VMConfiguration.new(
            name: "Host Only",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )
        configuration.networks = [
            NetworkConfiguration(mode: .hostOnly, interfaceIdentifier: nil, macAddress: "02:00:00:00:00:01")
        ]

        let created = try context.library.create(configuration: configuration)
        let stored = try #require(context.library.configurations.first(where: { $0.id == created.id }))

        #expect(stored.networks.count == 1)
        #expect(stored.networks.first?.mode == .hostOnly)
        #expect(stored.networks.first?.interfaceIdentifier == nil)
    }

    @Test func createRejectsDuplicateMACAddress() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        var configuration = VMConfiguration.new(
            name: "Duplicate MAC",
            installerISO: context.isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )
        configuration.networks = [
            NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01"),
            NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01")
        ]

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(configuration: configuration)
        }
    }

    @Test func createRejectsInvalidHardwareValues() throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "Ubuntu",
                installerISO: context.isoURL,
                cpuCount: 0,
                memoryBytes: 2 * 1_073_741_824,
                diskSizeBytes: 8 * 1_073_741_824
            )
        }

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "Ubuntu",
                installerISO: context.isoURL,
                cpuCount: 2,
                memoryBytes: 1,
                diskSizeBytes: 8 * 1_073_741_824
            )
        }

        #expect(throws: VMCreationError.self) {
            _ = try context.library.create(
                name: "Ubuntu",
                installerISO: context.isoURL,
                cpuCount: 2,
                memoryBytes: 2 * 1_073_741_824,
                diskSizeBytes: 123
            )
        }
    }
}
