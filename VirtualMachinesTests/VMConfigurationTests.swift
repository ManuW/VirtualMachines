//
//  VMConfigurationTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
struct VMConfigurationTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func codableRoundTrip() throws {
        let configuration = VMConfiguration(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            name: "Ubuntu",
            cpuCount: 4,
            memoryBytes: 4 * 1_073_741_824,
            diskSizeBytes: 32 * 1_073_741_824,
            networks: [
                NetworkConfiguration(
                    mode: .bridged,
                    interfaceIdentifier: "en0",
                    macAddress: "02:00:00:00:00:01"
                )
            ],
            media: [
                VMMedia(path: "/tmp/ubuntu.iso", kind: .iso, isReadOnly: true)
            ],
            graphics: GraphicsConfiguration(isEnabled: true, widthInPixels: 1920, heightInPixels: 1080),
            audio: AudioConfiguration(outputEnabled: true, inputEnabled: false),
            console: ConsoleConfiguration(isEnabled: true),
            serial: SerialConfiguration(isEnabled: true),
            usb: USBConfiguration(xhciEnabled: true),
            shares: [
                SharedDirectoryConfiguration(name: "Shared", path: "/tmp/shared", isReadOnly: false)
            ],
            socketDevice: SocketConfiguration(isEnabled: true),
            input: InputConfiguration(keyboardEnabled: true, pointingDeviceEnabled: true),
            machineIdentifier: Data([1, 2, 3, 4]),
            createdAt: Self.fixedDate,
            modifiedAt: Self.fixedDate
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(configuration)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VMConfiguration.self, from: data)

        #expect(decoded == configuration)
        #expect(decoded.schemaVersion == VMConfiguration.currentSchemaVersion)
    }

    @Test func newConfigurationContainsInstallerISO() {
        let isoURL = URL(fileURLWithPath: "/tmp/linux.iso")
        let configuration = VMConfiguration.new(
            name: "Test",
            installerISO: isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824
        )

        #expect(configuration.media.count == 1)
        #expect(configuration.media.first?.path == isoURL.standardizedFileURL.path)
        #expect(configuration.media.first?.kind == .iso)
        #expect(configuration.media.first?.isReadOnly == true)
        #expect(configuration.networks.count == 1)
        #expect(configuration.networks.first?.mode == .nat)
        #expect(configuration.networks.first?.macAddress.isEmpty == false)
    }

    @Test func codableRoundTripWithMultipleNetworks() throws {
        let configuration = VMConfiguration(
            name: "Multi Network",
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824,
            networks: [
                NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01"),
                NetworkConfiguration(mode: .bridged, interfaceIdentifier: "en0", macAddress: "02:00:00:00:00:02")
            ],
            createdAt: Self.fixedDate,
            modifiedAt: Self.fixedDate
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(configuration)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VMConfiguration.self, from: data)

        #expect(decoded == configuration)
        #expect(decoded.networks.count == 2)
    }

    @Test func codableRoundTripWithHostOnlyNetwork() throws {
        let configuration = VMConfiguration(
            name: "Host Only",
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824,
            networks: [
                NetworkConfiguration(mode: .hostOnly, macAddress: "02:00:00:00:00:01")
            ],
            createdAt: Self.fixedDate,
            modifiedAt: Self.fixedDate
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(configuration)

        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let networks = try #require(object["networks"] as? [[String: Any]])
        #expect(networks.first?["mode"] as? String == "hostOnly")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VMConfiguration.self, from: data)

        #expect(decoded == configuration)
        #expect(decoded.networks.first?.mode == .hostOnly)
    }

    @Test func decodesLegacySingleNetworkConfiguration() throws {
        let configuration = VMConfiguration(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            name: "Legacy",
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 8 * 1_073_741_824,
            createdAt: Self.fixedDate,
            modifiedAt: Self.fixedDate
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(configuration)

        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = 1
        object.removeValue(forKey: "networks")
        object["network"] = [
            "isEnabled": true,
            "mode": "bridged",
            "interfaceIdentifier": "en0",
            "macAddress": "02:00:00:00:00:01"
        ]
        var graphics = try #require(object["graphics"] as? [String: Any])
        graphics.removeValue(forKey: "automaticallyReconfiguresDisplay")
        object["graphics"] = graphics

        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(VMConfiguration.self, from: legacyData)

        #expect(decoded.schemaVersion == 1)
        #expect(decoded.networks.count == 1)
        #expect(decoded.networks.first?.mode == .bridged)
        #expect(decoded.networks.first?.interfaceIdentifier == "en0")
        #expect(decoded.networks.first?.macAddress == "02:00:00:00:00:01")
        #expect(decoded.graphics.automaticallyReconfiguresDisplay == true)
    }

    @Test func defaultValues() {
        let configuration = VMConfiguration(
            name: "Defaults",
            cpuCount: 1,
            memoryBytes: 1_073_741_824,
            diskSizeBytes: 1_073_741_824
        )

        #expect(configuration.graphics.isEnabled)
        #expect(configuration.audio.outputEnabled)
        #expect(!configuration.audio.inputEnabled)
        #expect(configuration.console.isEnabled)
        #expect(configuration.serial.isEnabled)
        #expect(configuration.usb.xhciEnabled)
        #expect(configuration.input.keyboardEnabled)
        #expect(configuration.input.pointingDeviceEnabled)
        #expect(!configuration.socketDevice.isEnabled)
        #expect(configuration.shares.isEmpty)
        #expect(configuration.media.isEmpty)
    }
}
