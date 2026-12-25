//
//  ConsoleSession.swift
//  VirtualMachines
//

import Foundation
import Observation
import Virtualization
import Darwin

/// Connects a guest console to the host.
///
/// Two backends are supported:
/// - Apple Virtualization: pipe-based attachment for a `VZVirtioConsolePortConfiguration`.
/// - QEMU: Unix domain socket connection to the `-serial unix:...` character device.
@MainActor
@Observable
final class ConsoleSession {
    private enum Backend {
        case pipes
        case socket(path: String)
    }

    private let backend: Backend
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private var inputWriteHandle: FileHandle?
    private var outputReadHandle: FileHandle?
    private var socketFD: Int32 = -1
    private var isClosed = false
    private var connectTask: Task<Void, Never>?

    private(set) var output: String = ""

    /// Pipe-based console for Apple Virtualization guests.
    init() {
        backend = .pipes
        inputWriteHandle = inputPipe.fileHandleForWriting
        outputReadHandle = outputPipe.fileHandleForReading
        startReading(outputPipe.fileHandleForReading, closeHandleOnDealloc: true)
    }

    /// Socket-based console for QEMU guests. Connects lazily once QEMU creates the socket.
    init(socketPath: String) {
        backend = .socket(path: socketPath)
        connectTask = Task { @MainActor [weak self] in
            await self?.connectSocket(path: socketPath)
        }
    }

    /// Attachment for a `VZVirtioConsolePortConfiguration`. Only valid for the pipe backend.
    var attachment: VZFileHandleSerialPortAttachment {
        VZFileHandleSerialPortAttachment(
            fileHandleForReading: inputPipe.fileHandleForReading,
            fileHandleForWriting: outputPipe.fileHandleForWriting
        )
    }

    func send(_ text: String) {
        guard !isClosed, let handle = inputWriteHandle else { return }
        do {
            try handle.write(contentsOf: Data(text.utf8))
        } catch {
            // The socket or pipe is closed when the guest stops; ignore write failures.
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true

        connectTask?.cancel()
        connectTask = nil

        outputReadHandle?.readabilityHandler = nil

        switch backend {
        case .pipes:
            try? inputWriteHandle?.close()
            try? outputReadHandle?.close()
            try? inputPipe.fileHandleForReading.close()
            try? outputPipe.fileHandleForWriting.close()
        case .socket:
            // inputWriteHandle owns a duplicate descriptor; the read handle does not
            // close the socket, so the original descriptor is closed exactly once here.
            try? inputWriteHandle?.close()
            if socketFD >= 0 {
                Darwin.close(socketFD)
                socketFD = -1
            }
        }

        inputWriteHandle = nil
        outputReadHandle = nil
    }

    private func startReading(_ handle: FileHandle, closeHandleOnDealloc: Bool) {
        outputReadHandle = handle
        handle.readabilityHandler = { [weak self] readableHandle in
            let data = readableHandle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.append(data)
            }
        }
    }

    private func connectSocket(path: String) async {
        let deadline = Date().addingTimeInterval(15)

        while !isClosed, Date() < deadline, !Task.isCancelled {
            let candidate = socket(AF_UNIX, SOCK_STREAM, 0)
            guard candidate >= 0 else { break }

            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(path.utf8CString)
            guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
                Darwin.close(candidate)
                break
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
                if isClosed {
                    Darwin.close(candidate)
                    return
                }
                socketFD = candidate
                let readHandle = FileHandle(fileDescriptor: candidate, closeOnDealloc: false)
                // Writes go through a duplicate descriptor so closing/reading are independent.
                let duplicated = dup(candidate)
                inputWriteHandle = duplicated >= 0
                    ? FileHandle(fileDescriptor: duplicated, closeOnDealloc: true)
                    : nil
                startReading(readHandle, closeHandleOnDealloc: false)
                return
            }

            Darwin.close(candidate)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func append(_ data: Data) {
        output += String(decoding: data, as: UTF8.self)

        let maximumBytes = 200_000
        if output.utf8.count > maximumBytes {
            output = String(output.suffix(maximumBytes / 2))
        }
    }
}
