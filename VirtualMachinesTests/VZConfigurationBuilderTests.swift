//
//  VZConfigurationBuilderTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
import Virtualization
@testable import VirtualMachines

@MainActor
private struct StubHostOnlyProvider: HostOnlyNetworkProviding {
    let makeAttachment: () throws -> VZNetworkDeviceAttachment

    func makeHostOnlyAttachment() throws -> VZNetworkDeviceAttachment {
        try makeAttachment()
    }
}

@Suite
@MainActor
struct VZConfigurationBuilderTests {
    private func makeStoreAndISO() throws -> (root: URL, isoURL: URL, store: VMStore) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "VirtualMachinesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let isoURL = root.appending(path: "installer.iso")
        FileManager.default.createFile(atPath: isoURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: isoURL)
        try handle.truncate(atOffset: 1_048_576)
        try handle.close()

        return (root, isoURL, VMStore(rootURL: root.appending(path: "VMs", directoryHint: .isDirectory)))
    }

    private func makeConfiguration(isoURL: URL, modify: (inout VMConfiguration) -> Void = { _ in }) throws -> VMConfiguration {
        var configuration = VMConfiguration.new(
            name: "Test VM",
            installerISO: isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 1_073_741_824
        )
        modify(&configuration)
        return configuration
    }

    @Test func buildsValidDefaultConfiguration() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL)
        try context.store.create(configuration)

        let vzConfiguration = try VZConfigurationBuilder.makeConfiguration(
            for: configuration,
            directory: context.store.directoryURL(for: configuration.id)
        )

        #expect(vzConfiguration.cpuCount == 2)
        #expect(vzConfiguration.memorySize == 2 * 1_073_741_824)
        #expect(vzConfiguration.storageDevices.count == 2)
        #expect(vzConfiguration.networkDevices.count == 1)
        #expect(vzConfiguration.graphicsDevices.count == 1)
        #expect(vzConfiguration.audioDevices.count == 1)
        #expect(vzConfiguration.consoleDevices.count == 1)
        #expect(vzConfiguration.serialPorts.count == 1)
        #expect(vzConfiguration.usbControllers.count == 1)
        #expect(vzConfiguration.keyboards.count == 1)
        #expect(vzConfiguration.pointingDevices.count == 1)
        #expect(vzConfiguration.entropyDevices.count == 1)
        #expect(vzConfiguration.memoryBalloonDevices.count == 1)
        #expect(vzConfiguration.directorySharingDevices.isEmpty)
        #expect(vzConfiguration.socketDevices.isEmpty)
    }

    @Test func buildsValidHeadlessConfiguration() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.graphics.isEnabled = false
            configuration.input.keyboardEnabled = false
            configuration.input.pointingDeviceEnabled = false
            configuration.console.isEnabled = false
            configuration.audio.outputEnabled = false
            configuration.usb.xhciEnabled = false
            configuration.networks = []
        }
        try context.store.create(configuration)

        let vzConfiguration = try VZConfigurationBuilder.makeConfiguration(
            for: configuration,
            directory: context.store.directoryURL(for: configuration.id)
        )

        #expect(vzConfiguration.graphicsDevices.isEmpty)
        #expect(vzConfiguration.networkDevices.isEmpty)
        #expect(vzConfiguration.keyboards.isEmpty)
        #expect(vzConfiguration.pointingDevices.isEmpty)
        #expect(vzConfiguration.consoleDevices.isEmpty)
        #expect(vzConfiguration.audioDevices.isEmpty)
        #expect(vzConfiguration.usbControllers.isEmpty)
        #expect(vzConfiguration.serialPorts.count == 1)
    }

    @Test func buildsConfigurationWithSharedDirectoryAndSocketDevice() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let sharedDirectory = context.root.appending(path: "Shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sharedDirectory, withIntermediateDirectories: true)

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.shares = [
                SharedDirectoryConfiguration(name: "Shared", path: sharedDirectory.path, isReadOnly: false)
            ]
            configuration.socketDevice.isEnabled = true
            configuration.audio.inputEnabled = true
        }
        try context.store.create(configuration)

        let vzConfiguration = try VZConfigurationBuilder.makeConfiguration(
            for: configuration,
            directory: context.store.directoryURL(for: configuration.id)
        )

        #expect(vzConfiguration.directorySharingDevices.count == 1)
        #expect(vzConfiguration.socketDevices.count == 1)
        #expect(vzConfiguration.audioDevices.count == 1)
    }

    @Test func buildsMultipleNetworkDevices() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.networks = [
                NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01"),
                NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:02")
            ]
        }
        try context.store.create(configuration)

        let vzConfiguration = try VZConfigurationBuilder.makeConfiguration(
            for: configuration,
            directory: context.store.directoryURL(for: configuration.id)
        )

        #expect(vzConfiguration.networkDevices.count == 2)
        #expect(vzConfiguration.networkDevices[0].macAddress.string.lowercased() == "02:00:00:00:00:01")
        #expect(vzConfiguration.networkDevices[1].macAddress.string.lowercased() == "02:00:00:00:00:02")
    }

    @Test func buildsHostOnlyNetworkDeviceUsingProvider() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.networks = [
                NetworkConfiguration(mode: .hostOnly, macAddress: "02:00:00:00:00:01")
            ]
        }
        try context.store.create(configuration)

        var calls = 0
        let provider = StubHostOnlyProvider {
            calls += 1
            return VZNATNetworkDeviceAttachment()
        }

        let vzConfiguration = try VZConfigurationBuilder.makeConfiguration(
            for: configuration,
            directory: context.store.directoryURL(for: configuration.id),
            hostOnlyProvider: provider
        )

        #expect(calls == 1)
        #expect(vzConfiguration.networkDevices.count == 1)
        #expect(vzConfiguration.networkDevices[0].macAddress.string.lowercased() == "02:00:00:00:00:01")
    }

    @Test func propagatesHostOnlyNetworkError() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.networks = [
                NetworkConfiguration(mode: .hostOnly, macAddress: "02:00:00:00:00:01")
            ]
        }
        try context.store.create(configuration)

        let provider = StubHostOnlyProvider {
            throw HostOnlyNetworkError.networkCreationFailed("VMNET_NOT_AUTHORIZED")
        }

        do {
            _ = try VZConfigurationBuilder.makeConfiguration(
                for: configuration,
                directory: context.store.directoryURL(for: configuration.id),
                hostOnlyProvider: provider
            )
            Issue.record("Expected host-only network creation to fail.")
        } catch let error as HostOnlyNetworkError {
            #expect(error.errorDescription?.contains("com.apple.vm.networking") == true)
        }
    }

    @Test func throwsWhenMediaIsMissing() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL)
        try context.store.create(configuration)
        try FileManager.default.removeItem(at: context.isoURL)

        #expect(throws: VMConfigurationBuilderError.self) {
            _ = try VZConfigurationBuilder.makeConfiguration(
                for: configuration,
                directory: context.store.directoryURL(for: configuration.id)
            )
        }
    }

    @Test func throwsWhenBridgedInterfaceIsUnavailable() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.networks[0].mode = .bridged
            configuration.networks[0].interfaceIdentifier = "missing-interface"
        }
        try context.store.create(configuration)

        #expect(throws: VMConfigurationBuilderError.self) {
            _ = try VZConfigurationBuilder.makeConfiguration(
                for: configuration,
                directory: context.store.directoryURL(for: configuration.id)
            )
        }
    }

    @Test func throwsWhenSharedDirectoryIsMissing() throws {
        let context = try makeStoreAndISO()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let configuration = try makeConfiguration(isoURL: context.isoURL) { configuration in
            configuration.shares = [
                SharedDirectoryConfiguration(name: "Missing", path: context.root.appending(path: "does-not-exist").path, isReadOnly: true)
            ]
        }
        try context.store.create(configuration)

        #expect(throws: VMConfigurationBuilderError.self) {
            _ = try VZConfigurationBuilder.makeConfiguration(
                for: configuration,
                directory: context.store.directoryURL(for: configuration.id)
            )
        }
    }
}
