//
//  QEMUImageTools.swift
//  VirtualMachines
//

import Foundation

nonisolated struct QEMUPendingDisk: Sendable, Hashable {
    /// Destination file name relative to the virtual machine directory.
    var fileName: String
    /// Source image (OVA, VMDK, VDI, qcow2, raw) to import; nil creates a new blank qcow2.
    var sourceURL: URL?
    /// Size for a newly created blank disk.
    var sizeBytes: UInt64
}

/// Hardware suggestions read from an OVA's OVF descriptor.
nonisolated struct QEMUOVFMetadata: Hashable, Sendable {
    var cpuCount: Int?
    var memoryBytes: UInt64?
    /// NIC model suggested by the virtual hardware description (VirtualBox adapter types).
    var nicModel: QEMUNICModel?

    var isEmpty: Bool {
        cpuCount == nil && memoryBytes == nil && nicModel == nil
    }
}

nonisolated enum QEMUOVFParser {
    /// Parses CPU count (ResourceType 3) and memory (ResourceType 4) from an OVF envelope.
    static func parse(_ xml: String) -> QEMUOVFMetadata {
        var metadata = QEMUOVFMetadata()

        let itemPattern = #"(?is)<(?:[A-Za-z0-9_]+:)?Item\b[^>]*>.*?</(?:[A-Za-z0-9_]+:)?Item>"#
        guard let itemRegex = try? NSRegularExpression(pattern: itemPattern) else {
            return metadata
        }

        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        for match in itemRegex.matches(in: xml, options: [], range: range) {
            guard let itemRange = Range(match.range, in: xml) else { continue }
            let item = String(xml[itemRange])

            guard let resourceType = firstInteger(in: item, tag: "ResourceType"),
                  let quantity = firstInteger(in: item, tag: "VirtualQuantity") else {
                continue
            }

            switch resourceType {
            case 3:
                if metadata.cpuCount == nil {
                    metadata.cpuCount = min(max(quantity, 1), 64)
                }
            case 4:
                if metadata.memoryBytes == nil {
                    let units = firstString(in: item, tag: "AllocationUnits") ?? "byte"
                    let multiplier = memoryMultiplier(units)
                    let (bytes, overflow) = UInt64(max(quantity, 0)).multipliedReportingOverflow(by: multiplier)
                    if !overflow, bytes > 0 {
                        metadata.memoryBytes = bytes
                    }
                }
            default:
                break
            }
        }

        metadata.nicModel = parseNICModel(from: xml)
        return metadata
    }

    /// Reads the first enabled network adapter type from the VirtualBox machine section,
    /// e.g. `82540EM` (Intel e1000, OpenBSD `em0`). Unknown types return nil.
    private static func parseNICModel(from xml: String) -> QEMUNICModel? {
        let adapterPattern = #"(?is)<(?:[A-Za-z0-9_]+:)?Adapter\b[^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: adapterPattern) else {
            return nil
        }
        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        for match in regex.matches(in: xml, options: [], range: range) {
            guard let tagRange = Range(match.range, in: xml) else { continue }
            let tag = String(xml[tagRange])
            guard !tag.contains("enabled=\"false\"") else { continue }
            guard let typeValue = attribute("type", in: tag)?.lowercased() else { continue }
            if typeValue.contains("virtio") {
                return .virtio
            }
            if typeValue.contains("82540") || typeValue.contains("82545") || typeValue.contains("82574") || typeValue.contains("e1000") {
                return .e1000
            }
            if typeValue.contains("rtl8139") {
                return .rtl8139
            }
        }
        return nil
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = #"\b\#(name)="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, options: [], range: NSRange(tag.startIndex..<tag.endIndex, in: tag)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: tag) else {
            return nil
        }
        return String(tag[range])
    }

    private static func firstInteger(in text: String, tag: String) -> Int? {
        guard let value = firstString(in: text, tag: tag) else { return nil }
        return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func firstString(in text: String, tag: String) -> String? {
        let pattern = "(?is)<(?:[A-Za-z0-9_]+:)?\(tag)\\b[^>]*>([^<]*)</"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func memoryMultiplier(_ units: String) -> UInt64 {
        let lowered = units.lowercased()
        if lowered.contains("2^30") { return 1 << 30 }
        if lowered.contains("2^20") { return 1 << 20 }
        if lowered.contains("2^10") { return 1 << 10 }
        return 1
    }
}

nonisolated struct QEMUSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let tag: String
    let vmSize: String
    let date: String
}

nonisolated enum QEMUImageToolsError: LocalizedError {
    case toolFailed(String, String)
    case sourceNotFound(String)
    case noDiskImageInOVA(String)
    case invalidDiskFileName(String)
    case diskAlreadyExists(String)
    case invalidDiskSize
    case snapshotNotSupported(String)
    case invalidSnapshotName(String)
    case snapshotFailed(String)

    var errorDescription: String? {
        switch self {
        case .toolFailed(let tool, let message):
            return "\(tool) failed: \(message)"
        case .sourceNotFound(let path):
            return "The source image could not be found at \(path)."
        case .noDiskImageInOVA(let path):
            return "No disk image (VMDK, VDI, qcow2, or raw) was found inside the OVA archive at \(path)."
        case .invalidDiskFileName(let name):
            return "The disk file name “\(name)” is invalid."
        case .diskAlreadyExists(let name):
            return "A disk image named “\(name)” already exists in the virtual machine folder."
        case .invalidDiskSize:
            return "The disk size must be at least 1 GB and a multiple of 512 bytes."
        case .snapshotNotSupported(let name):
            return "Snapshots are only supported for qcow2 disk images (not \(name))."
        case .invalidSnapshotName(let name):
            return "The snapshot name “\(name)” is invalid. Use letters, digits, dots, hyphens, and underscores."
        case .snapshotFailed(let message):
            return "Snapshot operation failed: \(message)"
        }
    }
}

nonisolated enum QEMUImageTools {
    // MARK: - Process execution

    private final class ContinuationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var finished = false

        func set(_ continuation: CheckedContinuation<Void, Never>) {
            lock.lock()
            if finished {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func finish() {
            lock.lock()
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume()
        }
    }

    static func runProcess(executable: URL, arguments: [String]) async throws -> (status: Int32, stdout: String, stderr: String) {
        let base = FileManager.default.temporaryDirectory.appending(path: "qemu-tool-\(UUID().uuidString)")
        let outURL = base.appendingPathExtension("out")
        let errURL = base.appendingPathExtension("err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle

        let box = ContinuationBox()
        process.terminationHandler = { _ in box.finish() }

        do {
            try process.run()
        } catch {
            throw QEMUImageToolsError.toolFailed(executable.lastPathComponent, error.localizedDescription)
        }

        await withCheckedContinuation { continuation in
            box.set(continuation)
        }

        try? outHandle.close()
        try? errHandle.close()

        let stdout = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let stderr = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }

    // MARK: - VM preparation

    static func prepareVM(
        configuration: VMConfiguration,
        directory: URL,
        installation: QEMUInstallation,
        pendingDisks: [QEMUPendingDisk]
    ) async throws -> [String: UInt64] {
        let qemu = configuration.qemu
        var sizes: [String: UInt64] = [:]

        for pending in pendingDisks {
            guard QEMUCommandBuilder.isSafeFileName(pending.fileName) else {
                throw QEMUImageToolsError.invalidDiskFileName(pending.fileName)
            }
            let destination = directory.appending(path: pending.fileName)
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                throw QEMUImageToolsError.diskAlreadyExists(pending.fileName)
            }

            if let sourceURL = pending.sourceURL {
                try await importImage(
                    source: sourceURL,
                    destination: destination,
                    installation: installation
                )
            } else {
                try await createBlankDisk(
                    destination: destination,
                    sizeBytes: pending.sizeBytes,
                    installation: installation
                )
            }

            sizes[pending.fileName] = try await virtualSize(of: destination, installation: installation)
        }

        try ensureFirmwareVariableStore(for: configuration, directory: directory, installation: installation)

        return sizes
    }

    /// ARM64 guests always use UEFI with a per-VM writable copy of the variable store.
    static func ensureFirmwareVariableStore(
        for configuration: VMConfiguration,
        directory: URL,
        installation: QEMUInstallation
    ) throws {
        guard configuration.qemu.architecture == .arm64 else { return }
        let varsSource = try installation.requireFirmware(named: "edk2-aarch64-vars.fd")
        let varsDestination = directory.appending(path: "efi-vars.fd")
        if !FileManager.default.fileExists(atPath: varsDestination.path) {
            try FileManager.default.copyItem(at: varsSource, to: varsDestination)
        }
    }

    private static func createBlankDisk(destination: URL, sizeBytes: UInt64, installation: QEMUInstallation) async throws {
        guard sizeBytes >= 1_073_741_824, sizeBytes % 512 == 0 else {
            throw QEMUImageToolsError.invalidDiskSize
        }
        let result = try await runProcess(
            executable: installation.qemuImgURL,
            arguments: ["create", "-f", "qcow2", destination.path, "\(sizeBytes)"]
        )
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw QEMUImageToolsError.toolFailed("qemu-img create", result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func importImage(source: URL, destination: URL, installation: QEMUInstallation) async throws {
        let source = source.standardizedFileURL
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw QEMUImageToolsError.sourceNotFound(source.path)
        }

        var imageURL = source
        var temporaryDirectory: URL?
        defer {
            if let temporaryDirectory {
                try? FileManager.default.removeItem(at: temporaryDirectory)
            }
        }

        if source.pathExtension.lowercased() == "ova" {
            let extractionDirectory = FileManager.default.temporaryDirectory
                .appending(path: "vm-qemu-ova-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: extractionDirectory, withIntermediateDirectories: true)
            temporaryDirectory = extractionDirectory

            let tarURL = FileManager.default.isExecutableFile(atPath: "/usr/bin/tar")
                ? URL(fileURLWithPath: "/usr/bin/tar")
                : URL(fileURLWithPath: "/bin/tar")
            let extract = try await runProcess(
                executable: tarURL,
                arguments: ["-xf", source.path, "-C", extractionDirectory.path]
            )
            guard extract.status == 0 else {
                throw QEMUImageToolsError.toolFailed("tar", extract.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            guard let extracted = findDiskImage(in: extractionDirectory) else {
                throw QEMUImageToolsError.noDiskImageInOVA(source.path)
            }
            imageURL = extracted
        }

        let result = try await runProcess(
            executable: installation.qemuImgURL,
            arguments: ["convert", "-O", "qcow2", "-o", "compat=1.1", imageURL.path, destination.path]
        )
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: destination)
            throw QEMUImageToolsError.toolFailed("qemu-img convert", result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func findDiskImage(in directory: URL) -> URL? {
        let diskExtensions: Set<String> = ["vmdk", "vdi", "qcow2", "raw", "img", "hdd"]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var best: (url: URL, size: Int)?
        for case let url as URL in enumerator {
            guard diskExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let size = values?.fileSize ?? 0
            if best == nil || size > (best?.size ?? 0) {
                best = (url, size)
            }
        }
        return best?.url
    }

    /// Reads CPU and memory suggestions from the OVF descriptor inside an OVA archive.
    /// Returns nil when the archive has no OVF descriptor or no usable values.
    static func readOVFMetadata(fromOVA url: URL) async -> QEMUOVFMetadata? {
        let source = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }

        let tarURL = FileManager.default.isExecutableFile(atPath: "/usr/bin/tar")
            ? URL(fileURLWithPath: "/usr/bin/tar")
            : URL(fileURLWithPath: "/bin/tar")

        guard let listing = try? await runProcess(executable: tarURL, arguments: ["-tf", source.path]),
              listing.status == 0 else {
            return nil
        }

        let ovfEntry = listing.stdout
            .split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { String($0) }
            .first { $0.lowercased().hasSuffix(".ovf") }
        guard let ovfEntry else { return nil }

        guard let extracted = try? await runProcess(executable: tarURL, arguments: ["-xOf", source.path, ovfEntry]),
              extracted.status == 0 else {
            return nil
        }

        let metadata = QEMUOVFParser.parse(extracted.stdout)
        return metadata.isEmpty ? nil : metadata
    }

    static func virtualSize(of url: URL, installation: QEMUInstallation) async throws -> UInt64 {
        let result = try await runProcess(
            executable: installation.qemuImgURL,
            arguments: ["info", "--output=json", url.path]
        )
        guard result.status == 0 else {
            throw QEMUImageToolsError.toolFailed("qemu-img info", result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let data = result.stdout.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let size = object["virtual-size"] as? NSNumber else {
            throw QEMUImageToolsError.toolFailed("qemu-img info", "Could not read the image size.")
        }
        return size.uint64Value
    }

    static func removeFile(named fileName: String, in directory: URL) throws {
        guard QEMUCommandBuilder.isSafeFileName(fileName) else {
            throw QEMUImageToolsError.invalidDiskFileName(fileName)
        }
        let directory = directory.standardizedFileURL
        let url = directory.appending(path: fileName).standardizedFileURL
        guard url.deletingLastPathComponent().path == directory.path else {
            throw QEMUImageToolsError.invalidDiskFileName(fileName)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Snapshots

    static func isValidSnapshotName(_ name: String) -> Bool {
        if name.isEmpty || name.count > 64 {
            return false
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func listSnapshots(diskURL: URL, installation: QEMUInstallation) async throws -> [QEMUSnapshot] {
        let result = try await runProcess(
            executable: installation.qemuImgURL,
            arguments: ["snapshot", "-l", diskURL.path]
        )
        guard result.status == 0 else {
            throw QEMUImageToolsError.snapshotFailed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return parseSnapshotList(result.stdout)
    }

    static func createSnapshot(named name: String, diskURL: URL, installation: QEMUInstallation) async throws {
        try await runSnapshotOperation(option: "-c", name: name, diskURL: diskURL, installation: installation)
    }

    static func applySnapshot(named name: String, diskURL: URL, installation: QEMUInstallation) async throws {
        try await runSnapshotOperation(option: "-a", name: name, diskURL: diskURL, installation: installation)
    }

    static func deleteSnapshot(named name: String, diskURL: URL, installation: QEMUInstallation) async throws {
        try await runSnapshotOperation(option: "-d", name: name, diskURL: diskURL, installation: installation)
    }

    private static func runSnapshotOperation(option: String, name: String, diskURL: URL, installation: QEMUInstallation) async throws {
        guard isValidSnapshotName(name) else {
            throw QEMUImageToolsError.invalidSnapshotName(name)
        }
        let result = try await runProcess(
            executable: installation.qemuImgURL,
            arguments: ["snapshot", option, name, diskURL.path]
        )
        guard result.status == 0 else {
            throw QEMUImageToolsError.snapshotFailed(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func parseSnapshotList(_ output: String) -> [QEMUSnapshot] {
        let pattern = #"^\s*(\d+)\s+(\S+)\s+(.*?)\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}:\d{2})\s+(\S+)\s+(\d+)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        var snapshots: [QEMUSnapshot] = []
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let text = String(line)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, options: [], range: range), match.numberOfRanges >= 6 else {
                continue
            }
            func group(_ index: Int) -> String {
                guard let swiftRange = Range(match.range(at: index), in: text) else { return "" }
                return String(text[swiftRange])
            }
            snapshots.append(QEMUSnapshot(
                id: group(1),
                tag: group(2),
                vmSize: group(3).trimmingCharacters(in: .whitespaces),
                date: "\(group(4)) \(group(5))"
            ))
        }
        return snapshots
    }
}
