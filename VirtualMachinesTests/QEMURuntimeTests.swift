//
//  QEMURuntimeTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
@MainActor
struct QEMURuntimeTests {
    private func waitUntil(
        timeout: TimeInterval = 15,
        _ condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    @Test func startPauseResumeAndForceStopARM64Headless() async throws {
        guard let installation = try? QEMUInstallation.locate(for: .arm64) else { return }
        guard let vars = installation.firmwareURL(named: "edk2-aarch64-vars.fd") else { return }

        let root = FileManager.default.temporaryDirectory
            .appending(path: "QEMURuntimeTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let disk = root.appending(path: "disk.qcow2")
        let create = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["create", "-f", "qcow2", disk.path, "64M"]
        )
        #expect(create.status == 0)
        try FileManager.default.copyItem(at: vars, to: root.appending(path: "efi-vars.fd"))

        let configuration = VMConfiguration(
            name: "Runtime Test",
            engine: .qemu,
            qemu: QEMUConfiguration(
                architecture: .arm64,
                acceleration: .auto,
                displayMode: .headless,
                disks: [QEMUDisk(fileName: "disk.qcow2", bus: .virtio, sizeBytes: 64 * 1024 * 1024)]
            ),
            cpuCount: 1,
            memoryBytes: 256 * 1024 * 1024,
            diskSizeBytes: 64 * 1024 * 1024,
            networks: [],
            media: []
        )

        let runtime = VMRuntime(configuration: configuration, directoryURL: root)

        runtime.start()
        let didStart = await waitUntil { runtime.state == .running }
        #expect(didStart, "QEMU did not reach the running state: \(runtime.errorMessage ?? "no error")")
        guard didStart else {
            runtime.forceStop()
            return
        }

        runtime.pause()
        let didPause = await waitUntil(timeout: 5) { runtime.state == .paused }
        #expect(didPause, "QEMU did not pause")

        runtime.resume()
        let didResume = await waitUntil(timeout: 5) { runtime.state == .running }
        #expect(didResume, "QEMU did not resume")

        runtime.forceStop()
        let didStop = await waitUntil { runtime.state == .stopped || runtime.state == .error }
        #expect(didStop, "QEMU did not stop")
        #expect(runtime.state == .stopped, "QEMU force stop should not end in an error state: \(runtime.errorMessage ?? "")")
    }
}
