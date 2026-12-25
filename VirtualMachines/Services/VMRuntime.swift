//
//  VMRuntime.swift
//  VirtualMachines
//

import Foundation
import Observation
import Virtualization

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

/// Owns the running `VZVirtualMachine` for one virtual machine configuration.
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

    func pause() {
        guard state == .running, let machine = virtualMachine else { return }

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

    func resume() {
        guard state == .paused, let machine = virtualMachine else { return }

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

    /// Asks the guest operating system to shut down gracefully, falling back to a forced stop.
    func requestShutdown() {
        guard canRequestStop, let machine = virtualMachine else { return }

        guard machine.canRequestStop else {
            forceStop()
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
            forceStop()
        }
    }

    func forceStop() {
        stopTimeoutTask?.cancel()
        stopTimeoutTask = nil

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

    private func finishStop(error: Error?) {
        stopTimeoutTask?.cancel()
        stopTimeoutTask = nil

        consoleSession?.close()
        consoleSession = nil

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
