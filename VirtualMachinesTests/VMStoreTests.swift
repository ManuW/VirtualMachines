//
//  VMStoreTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
@MainActor
struct VMStoreTests {
    private func makeTemporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "VirtualMachinesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func makeConfiguration(name: String = "Test VM", diskSizeBytes: UInt64 = 1_073_741_824) -> VMConfiguration {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        return VMConfiguration(
            name: name,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: diskSizeBytes,
            createdAt: fixedDate,
            modifiedAt: fixedDate
        )
    }

    @Test func createWritesFilesAndLoads() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VMStore(rootURL: root)
        let configuration = makeConfiguration()

        try store.create(configuration)

        let directory = store.directoryURL(for: configuration.id)
        #expect(FileManager.default.fileExists(atPath: store.configurationURL(for: configuration.id).path))
        #expect(FileManager.default.fileExists(atPath: store.efiVariableStoreURL(for: configuration.id).path))

        let diskURL = store.diskURL(for: configuration.id)
        let attributes = try FileManager.default.attributesOfItem(atPath: diskURL.path)
        let diskSize = (attributes[.size] as? NSNumber)?.uint64Value
        #expect(diskSize == configuration.diskSizeBytes)
        #expect(FileManager.default.fileExists(atPath: directory.path))

        let loaded = try store.loadAll()
        #expect(loaded == [configuration])
    }

    @Test func saveUpdatesConfiguration() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VMStore(rootURL: root)
        var configuration = makeConfiguration()
        try store.create(configuration)

        configuration.name = "Renamed VM"
        configuration.cpuCount = 8
        configuration.modifiedAt = Date(timeIntervalSince1970: 1_700_000_100)
        try store.save(configuration)

        let loaded = try store.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded.first?.name == "Renamed VM")
        #expect(loaded.first?.cpuCount == 8)
    }

    @Test func deleteRemovesDirectory() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VMStore(rootURL: root)
        let configuration = makeConfiguration()
        try store.create(configuration)

        try store.delete(id: configuration.id)

        #expect(!FileManager.default.fileExists(atPath: store.directoryURL(for: configuration.id).path))
        #expect(try store.loadAll().isEmpty)
        // Deleting a non-existent VM does not throw.
        try store.delete(id: configuration.id)
    }

    @Test func loadAllSkipsNonVMDirectories() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VMStore(rootURL: root)
        try store.ensureRootDirectory()
        try FileManager.default.createDirectory(at: root.appending(path: "not-a-vm"), withIntermediateDirectories: true)
        let configuration = makeConfiguration()
        try store.create(configuration)

        let loaded = try store.loadAll()
        #expect(loaded == [configuration])
    }

    @Test func createRejectsInvalidDiskSize() {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VMStore(rootURL: root)
        let configuration = makeConfiguration(diskSizeBytes: 1000)

        #expect(throws: VMStoreError.self) {
            try store.create(configuration)
        }
        #expect(!FileManager.default.fileExists(atPath: store.directoryURL(for: configuration.id).path))
    }
}
