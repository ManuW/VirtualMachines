//
//  VMRuntimeIntegrationTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

/// Integration tests that boot a real ISO when one is available locally.
@Suite
@MainActor
struct VMRuntimeIntegrationTests {
    private func installerISOURL() -> URL? {
        if let path = ProcessInfo.processInfo.environment["VM_TEST_ISO_PATH"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }

        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let defaultISO = repositoryRoot.appending(path: "debian-13.8.0-arm64-netinst.iso")
        if FileManager.default.fileExists(atPath: defaultISO.path) {
            return defaultISO
        }

        return nil
    }

    @Test func startsAndStopsWithInstallerISO() async throws {
        guard let isoURL = installerISOURL() else {
            return
        }

        let root = FileManager.default.temporaryDirectory
            .appending(path: "VirtualMachinesIntegration-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = VMStore(rootURL: root.appending(path: "VMs", directoryHint: .isDirectory))
        let library = VMLibrary(store: store)
        let configuration = try library.create(
            name: "Integration Test",
            installerISO: isoURL,
            cpuCount: 2,
            memoryBytes: 2 * 1_073_741_824,
            diskSizeBytes: 4 * 1_073_741_824
        )

        let runtime = library.runtime(for: configuration)
        runtime.start()

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if runtime.state == .running || runtime.state == .error {
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }

        if runtime.state == .error {
            Issue.record("VM failed to start: \(runtime.errorMessage ?? "unknown error")")
            return
        }
        #expect(runtime.state == .running)

        // Give the firmware and installer boot loader time to start.
        try await Task.sleep(for: .seconds(10))
        #expect(runtime.state == .running)

        runtime.pause()
        let pauseDeadline = Date().addingTimeInterval(10)
        while Date() < pauseDeadline && runtime.state != .paused {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(runtime.state == .paused)

        runtime.resume()
        let resumeDeadline = Date().addingTimeInterval(10)
        while Date() < resumeDeadline && runtime.state != .running {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(runtime.state == .running)

        runtime.forceStop()
        let stopDeadline = Date().addingTimeInterval(15)
        while Date() < stopDeadline && runtime.state.isActive {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(runtime.state == .stopped)
    }
}
