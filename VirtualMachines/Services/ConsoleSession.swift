//
//  ConsoleSession.swift
//  VirtualMachines
//

import Foundation
import Observation
import Virtualization

/// Connects the guest's virtio console to the host using pipes.
@MainActor
@Observable
final class ConsoleSession {
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private let inputWriteHandle: FileHandle
    private let outputReadHandle: FileHandle
    private var isClosed = false

    private(set) var output: String = ""

    init() {
        inputWriteHandle = inputPipe.fileHandleForWriting
        outputReadHandle = outputPipe.fileHandleForReading

        outputReadHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.append(data)
            }
        }
    }

    /// Attachment for a `VZVirtioConsolePortConfiguration`.
    var attachment: VZFileHandleSerialPortAttachment {
        VZFileHandleSerialPortAttachment(
            fileHandleForReading: inputPipe.fileHandleForReading,
            fileHandleForWriting: outputPipe.fileHandleForWriting
        )
    }

    func send(_ text: String) {
        guard !isClosed else { return }
        do {
            try inputWriteHandle.write(contentsOf: Data(text.utf8))
        } catch {
            // The pipe is closed when the guest stops; ignore write failures.
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true

        outputReadHandle.readabilityHandler = nil
        try? inputWriteHandle.close()
        try? outputReadHandle.close()
        try? inputPipe.fileHandleForReading.close()
        try? outputPipe.fileHandleForWriting.close()
    }

    private func append(_ data: Data) {
        output += String(decoding: data, as: UTF8.self)

        let maximumBytes = 200_000
        if output.utf8.count > maximumBytes {
            output = String(output.suffix(maximumBytes / 2))
        }
    }
}
