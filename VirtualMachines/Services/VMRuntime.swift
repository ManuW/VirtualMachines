//
//  VMRuntime.swift
//  VirtualMachines
//

import Foundation
import Observation
import Virtualization
import Darwin

enum VMRuntimeState: Equatable {
    case stopped
    case starting
    case running
    case paused
    case pausing
    case resuming
    case stopping
    case error

    var displayName: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running: return "Running"
        case .paused: return "Paused"
        case .pausing: return "Pausing"
        case .resuming: return "Resuming"
        case .stopping: return "Stopping"
        case .error: return "Error"
        }
    }

    var isActive: Bool {
        switch self {
        case .stopped, .error:
            return false
        case .starting, .running, .paused, .pausing, .resuming, .stopping:
            return true
        }
    }
}

nonisolated enum QEMURuntimeError: LocalizedError {
    case exited(status: Int32, message: String)

    var errorDescription: String? {
        switch self {
        case .exited(let status, let message):
            if message.isEmpty {
                return "QEMU exited with status \(status)."
            }
            return "QEMU exited with status \(status): \(message)"
        }
    }
}

/// Owns the running virtual machine for one configuration.
///
/// Apple Virtualization guests run in-process via `VZVirtualMachine`; QEMU guests
/// run as a child process controlled through its QMP Unix socket.
@MainActor
@Observable
final class VMRuntime: NSObject, VZVirtualMachineDelegate {
    var configuration: VMConfiguration
    let directoryURL: URL

    private(set) var state: VMRuntimeState = .stopped
    private(set) var errorMessage: String?
    private(set) var consoleSession: ConsoleSession?
    private(set) var virtualMachine: VZVirtualMachine?

    @ObservationIgnored private var stopTimeoutTask: Task<Void, Never>?

    // QEMU child process state.
    @ObservationIgnored private var qemuProcess: Process?
    @ObservationIgnored private var qemuQMP: QMPClient?
    @ObservationIgnored private var qemuLogHandle: FileHandle?
    @ObservationIgnored private var qemuForceStopTask: Task<Void, Never>?
    @ObservationIgnored private var qemuSerialSocketPath: String?

    init(configuration: VMConfiguration, directoryURL: URL) {
        self.configuration = configuration
        self.directoryURL = directoryURL
        super.init()
    }

    var canStart: Bool {
        state == .stopped || state == .error
    }

    var canPause: Bool {
        state == .running
    }

    var canResume: Bool {
        state == .paused
    }

    var canRequestStop: Bool {
        state == .running || state == .paused
    }

    var canForceStop: Bool {
        state.isActive
    }

    func clearError() {
        if state == .error {
            state = .stopped
        }
        errorMessage = nil
    }

    func start() {
        guard canStart else { return }

        errorMessage = nil
        state = .starting

        if configuration.isQEMU {
            startQEMU()
        } else {
            startVirtualization()
        }
    }

    func pause() {
        guard state == .running else { return }
        if configuration.isQEMU {
            pauseQEMU()
        } else {
            pauseVirtualization()
        }
    }

    func resume() {
        guard state == .paused else { return }
        if configuration.isQEMU {
            resumeQEMU()
        } else {
            resumeVirtualization()
        }
    }

    /// Asks the guest operating system to shut down gracefully, falling back to a forced stop.
    func requestShutdown() {
        guard canRequestStop else { return }
        if configuration.isQEMU {
            requestShutdownQEMU()
        } else {
            requestShutdownVirtualization()
        }
    }

    func forceStop() {
        stopTimeoutTask?.cancel()
        stopTimeoutTask = nil

        if configuration.isQEMU || qemuProcess != nil {
            forceStopQEMU()
        } else {
            forceStopVirtualization()
        }
    }

    private func finishStop(error: Error?) {
        stopTimeoutTask?.cancel()
        stopTimeoutTask = nil
        qemuForceStopTask?.cancel()
        qemuForceStopTask = nil

        consoleSession?.close()
        consoleSession = nil

        if let qmp = qemuQMP {
            qmp.close()
            qemuQMP = nil
        }
        if let logHandle = qemuLogHandle {
            try? logHandle.close()
            qemuLogHandle = nil
        }
        if let serialSocketPath = qemuSerialSocketPath {
            try? FileManager.default.removeItem(atPath: serialSocketPath)
            qemuSerialSocketPath = nil
        }
        qemuProcess = nil

        if let machine = virtualMachine {
            machine.delegate = nil
            virtualMachine = nil
        }

        if let error {
            errorMessage = error.localizedDescription
            state = .error
        } else if state != .error {
            state = .stopped
        }
    }

    // MARK: - Apple Virtualization

    private func startVirtualization() {
        var session: ConsoleSession?
        do {
            if configuration.console.isEnabled {
                session = ConsoleSession()
            }

            let vzConfiguration = try VZConfigurationBuilder.makeConfiguration(
                for: configuration,
                directory: directoryURL,
                consoleAttachment: session?.attachment
            )

            let machine = VZVirtualMachine(configuration: vzConfiguration)
            machine.delegate = self
            virtualMachine = machine
            consoleSession = session

            Task { @MainActor [weak self, weak machine] in
                guard let self, let machine else { return }
                do {
                    try await machine.start()
                    guard self.virtualMachine === machine else { return }
                    if self.state == .starting {
                        self.state = .running
                    }
                } catch {
                    guard self.virtualMachine === machine else { return }
                    self.finishStop(error: error)
                }
            }
        } catch {
            session?.close()
            finishStop(error: error)
        }
    }

    private func pauseVirtualization() {
        guard let machine = virtualMachine else { return }

        state = .pausing
        Task { @MainActor [weak self, weak machine] in
            guard let self, let machine else { return }
            do {
                try await machine.pause()
                guard self.virtualMachine === machine else { return }
                if self.state == .pausing {
                    self.state = .paused
                }
            } catch {
                guard self.virtualMachine === machine else { return }
                self.errorMessage = error.localizedDescription
                if self.state == .pausing {
                    self.state = .running
                }
            }
        }
    }

    private func resumeVirtualization() {
        guard let machine = virtualMachine else { return }

        state = .resuming
        Task { @MainActor [weak self, weak machine] in
            guard let self, let machine else { return }
            do {
                try await machine.resume()
                guard self.virtualMachine === machine else { return }
                if self.state == .resuming {
                    self.state = .running
                }
            } catch {
                guard self.virtualMachine === machine else { return }
                self.errorMessage = error.localizedDescription
                if self.state == .resuming {
                    self.state = .paused
                }
            }
        }
    }

    private func requestShutdownVirtualization() {
        guard let machine = virtualMachine else { return }

        guard machine.canRequestStop else {
            forceStopVirtualization()
            return
        }

        do {
            try machine.requestStop()
            state = .stopping

            stopTimeoutTask?.cancel()
            stopTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled, self.state == .stopping else { return }
                self.forceStop()
            }
        } catch {
            errorMessage = error.localizedDescription
            forceStopVirtualization()
        }
    }

    private func forceStopVirtualization() {
        guard let machine = virtualMachine, state != .stopped, machine.canStop else {
            finishStop(error: nil)
            return
        }

        state = .stopping
        machine.stop { [weak self] error in
            Task { @MainActor [weak self] in
                self?.finishStop(error: error)
            }
        }
    }

    // MARK: - QEMU

    private func startQEMU() {
        var session: ConsoleSession?
        do {
            let installation = try QEMUInstallation.locate(for: configuration.qemu.architecture)
            let plan = try QEMUCommandBuilder.makeLaunchPlan(
                for: configuration,
                directory: directoryURL,
                installation: installation
            )

            try? FileManager.default.removeItem(atPath: plan.qmpSocketPath)
            try? FileManager.default.removeItem(atPath: plan.serialSocketPath)

            let logURL = plan.logURL
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            let logHandle = try FileHandle(forWritingTo: logURL)
            try? logHandle.seekToEndOfFile()

            let serialSession = ConsoleSession(socketPath: plan.serialSocketPath)
            session = serialSession
            qemuSerialSocketPath = plan.serialSocketPath

            let process = Process()
            process.executableURL = plan.executableURL
            process.arguments = plan.arguments
            process.currentDirectoryURL = directoryURL
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = logHandle
            process.standardError = logHandle

            let qmp = QMPClient()

            process.terminationHandler = { [weak self] finishedProcess in
                Task { @MainActor [weak self] in
                    self?.handleQEMUExit(process: finishedProcess)
                }
            }

            qemuProcess = process
            qemuQMP = qmp
            qemuLogHandle = logHandle
            consoleSession = serialSession

            try process.run()

            Task { @MainActor [weak self] in
                do {
                    try await qmp.connect(to: plan.qmpSocketPath)
                    guard let self, self.qemuProcess === process else { return }
                    if self.state == .starting {
                        self.state = .running
                    }
                } catch {
                    guard let self, self.qemuProcess === process else { return }
                    if process.isRunning {
                        process.terminate()
                    }
                    self.finishStop(error: error)
                }
            }
        } catch {
            session?.close()
            finishStop(error: error)
        }
    }

    private func pauseQEMU() {
        guard let qmp = qemuQMP else { return }
        guard let process = qemuProcess else { return }

        state = .pausing
        Task { @MainActor [weak self] in
            do {
                _ = try await qmp.execute("stop")
                guard let self, self.qemuProcess === process else { return }
                if self.state == .pausing {
                    self.state = .paused
                }
            } catch {
                guard let self, self.qemuProcess === process else { return }
                self.errorMessage = error.localizedDescription
                if self.state == .pausing {
                    self.state = .running
                }
            }
        }
    }

    private func resumeQEMU() {
        guard let qmp = qemuQMP else { return }
        guard let process = qemuProcess else { return }

        state = .resuming
        Task { @MainActor [weak self] in
            do {
                _ = try await qmp.execute("cont")
                guard let self, self.qemuProcess === process else { return }
                if self.state == .resuming {
                    self.state = .running
                }
            } catch {
                guard let self, self.qemuProcess === process else { return }
                self.errorMessage = error.localizedDescription
                if self.state == .resuming {
                    self.state = .paused
                }
            }
        }
    }

    private func requestShutdownQEMU() {
        guard let qmp = qemuQMP, let process = qemuProcess else { return }

        state = .stopping

        stopTimeoutTask?.cancel()
        stopTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, !Task.isCancelled, self.state == .stopping else { return }
            self.forceStop()
        }

        Task { @MainActor [weak self] in
            do {
                _ = try await qmp.execute("system_powerdown")
            } catch {
                guard let self, self.qemuProcess === process, self.state == .stopping else { return }
                self.forceStop()
            }
        }
    }

    private func forceStopQEMU() {
        guard let process = qemuProcess else {
            finishStop(error: nil)
            return
        }

        state = .stopping
        let qmp = qemuQMP
        qemuForceStopTask?.cancel()
        qemuForceStopTask = Task { @MainActor [weak self] in
            if let qmp, qmp.isConnected {
                _ = try? await qmp.execute("quit")
            } else if process.isRunning {
                process.terminate()
            }

            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.qemuProcess === process else { return }
            if process.isRunning {
                process.terminate()
            }

            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self.qemuProcess === process else { return }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    private func handleQEMUExit(process: Process) {
        guard let current = qemuProcess, current === process else { return }

        let wasStopping = state == .stopping
        let status = process.terminationStatus
        let reason = process.terminationReason

        let shouldReportError = !wasStopping && reason == .exit && status != 0
        let exitError: Error? = shouldReportError
            ? QEMURuntimeError.exited(status: status, message: qemuLogTail())
            : nil

        finishStop(error: exitError)
    }

    private func qemuLogTail(maxBytes: Int = 800) -> String {
        let logURL = directoryURL.appending(path: "qemu.log")
        guard let data = try? Data(contentsOf: logURL), !data.isEmpty else {
            return ""
        }
        let tail = data.suffix(maxBytes)
        let text = String(decoding: tail, as: UTF8.self)
        let lines = text
            .split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: " ")
    }

    // MARK: - VZVirtualMachineDelegate

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        Task { @MainActor [weak self] in
            self?.finishStop(error: nil)
        }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.finishStop(error: error)
        }
    }

    nonisolated func virtualMachine(
        _ virtualMachine: VZVirtualMachine,
        networkDevice: VZNetworkDevice,
        attachmentWasDisconnectedWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            self?.errorMessage = error.localizedDescription
        }
    }
}
