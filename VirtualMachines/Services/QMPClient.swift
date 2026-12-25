//
//  QMPClient.swift
//  VirtualMachines
//

import Foundation
import Darwin

nonisolated enum QMPClientError: LocalizedError {
    case connectionFailed(String)
    case notConnected
    case timeout(String)
    case commandFailed(String)
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let path):
            return "Could not connect to the QEMU control socket at \(path)."
        case .notConnected:
            return "The QEMU control socket is not connected."
        case .timeout(let command):
            return "QEMU did not answer the “\(command)” command in time."
        case .commandFailed(let message):
            return "QEMU rejected a command: \(message)"
        case .protocolError(let message):
            return "Unexpected QEMU protocol message: \(message)"
        }
    }
}

/// Minimal QMP (QEMU Machine Protocol) client over a Unix domain socket.
@MainActor
final class QMPClient {
    private var fd: Int32 = -1
    private var readHandle: FileHandle?
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Result<[String: Any], Error>, Never>] = [:]
    private var greetingContinuation: CheckedContinuation<Void, Error>?
    private var greetingReceived = false
    private var isClosed = false

    var isConnected: Bool {
        fd >= 0 && !isClosed
    }

    /// Connects to the QMP socket, retrying until the socket appears (QEMU creates it during startup).
    func connect(to path: String, timeout: TimeInterval = 15) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var lastError: Error = QMPClientError.connectionFailed(path)

        while Date() < deadline {
            if isClosed { throw QMPClientError.notConnected }

            let candidate = socket(AF_UNIX, SOCK_STREAM, 0)
            guard candidate >= 0 else {
                throw QMPClientError.connectionFailed(path)
            }

            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(path.utf8CString)
            let maxLength = MemoryLayout.size(ofValue: address.sun_path)
            guard pathBytes.count <= maxLength else {
                Darwin.close(candidate)
                throw QMPClientError.connectionFailed(path)
            }
            withUnsafeMutableBytes(of: &address.sun_path) { raw in
                for (index, byte) in pathBytes.enumerated() {
                    raw[index] = UInt8(bitPattern: byte)
                }
            }

            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    Darwin.connect(candidate, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }

            if result == 0 {
                fd = candidate
                let handle = FileHandle(fileDescriptor: candidate, closeOnDealloc: false)
                readHandle = handle
                handle.readabilityHandler = { [weak self] readableHandle in
                    let data = readableHandle.availableData
                    Task { @MainActor [weak self] in
                        self?.consume(data)
                    }
                }
                break
            }

            lastError = QMPClientError.connectionFailed(path)
            Darwin.close(candidate)
            try? await Task.sleep(for: .milliseconds(100))
        }

        guard fd >= 0 else {
            throw lastError
        }

        // Wait for the QMP greeting, then negotiate capabilities.
        try await waitForGreeting(timeout: max(1, deadline.timeIntervalSinceNow))
        _ = try await execute("qmp_capabilities")
    }

    private func waitForGreeting(timeout: TimeInterval) async throws {
        if greetingReceived { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            greetingContinuation = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard let self, let continuation = self.greetingContinuation else { return }
                self.greetingContinuation = nil
                continuation.resume(throwing: QMPClientError.timeout("qmp_capabilities"))
            }
        }
    }

    func execute(_ command: String, arguments: [String: Any] = [:]) async throws -> [String: Any] {
        guard isConnected else {
            throw QMPClientError.notConnected
        }

        let id = nextID
        nextID += 1

        var payload: [String: Any] = ["execute": command, "id": id]
        if !arguments.isEmpty {
            payload["arguments"] = arguments
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw QMPClientError.protocolError(error.localizedDescription)
        }

        var line = data
        line.append(0x0A)

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<[String: Any], Error>, Never>) in
            pending[id] = continuation
            write(line)
        }

        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        }
    }

    private func write(_ data: Data) {
        guard fd >= 0 else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base + offset, raw.count - offset)
                if written <= 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += written
            }
        }
    }

    private func consume(_ data: Data) {
        guard !data.isEmpty else {
            // EOF: QEMU closed the connection or exited.
            close()
            return
        }
        buffer.append(data)

        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newlineIndex)
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            guard !lineData.isEmpty else { continue }
            handle(line: lineData)
        }
    }

    private func handle(line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return
        }

        if object["QMP"] != nil {
            greetingReceived = true
            if let continuation = greetingContinuation {
                greetingContinuation = nil
                continuation.resume()
            }
            return
        }

        if let idValue = object["id"] as? NSNumber {
            let id = idValue.intValue
            guard let continuation = pending.removeValue(forKey: id) else { return }
            if let error = object["error"] as? [String: Any] {
                let description = error["desc"] as? String ?? "Unknown error"
                continuation.resume(returning: .failure(QMPClientError.commandFailed(description)))
            } else if let returnValue = object["return"] as? [String: Any] {
                continuation.resume(returning: .success(returnValue))
            } else if object["return"] != nil {
                continuation.resume(returning: .success([:]))
            } else {
                continuation.resume(returning: .failure(QMPClientError.protocolError("Missing return value")))
            }
            return
        }

        // Events (SHUTDOWN, STOP, RESUME, ...) are ignored; process termination and
        // command responses drive the runtime state.
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true

        if let handle = readHandle {
            handle.readabilityHandler = nil
            readHandle = nil
        }
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }

        let error = QMPClientError.notConnected
        if let continuation = greetingContinuation {
            greetingContinuation = nil
            continuation.resume(throwing: error)
        }
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(returning: .failure(error))
        }
    }
}
