//
//  QEMUInstallation.swift
//  VirtualMachines
//

import Foundation

nonisolated enum QEMUInstallationSettings {
    static let pathKey = "qemuInstallationPath"
}

nonisolated enum QEMUInstallationError: LocalizedError {
    case binaryNotFound(String)
    case toolNotFound(String)
    case missingFirmware(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let name):
            return "QEMU executable “\(name)” was not found. Install QEMU (for example with Homebrew: brew install qemu) or set the QEMU installation path in Settings."
        case .toolNotFound(let name):
            return "QEMU tool “\(name)” was not found next to the QEMU executable. Install QEMU (for example with Homebrew: brew install qemu)."
        case .missingFirmware(let name):
            return "QEMU firmware “\(name)” was not found. Your QEMU installation may be incomplete."
        }
    }
}

/// A located QEMU installation (system-wide or user configured).
nonisolated struct QEMUInstallation: Hashable, Sendable {
    let prefixURL: URL
    let binaryURL: URL
    let qemuImgURL: URL
    let firmwareDirectoryURL: URL

    static func locate(for architecture: QEMUArchitecture) throws -> QEMUInstallation {
        let binaryName = architecture.qemuBinaryName
        let candidates = candidatePrefixes()

        for prefix in candidates {
            let binary = prefix.appending(path: "bin/\(binaryName)")
            guard FileManager.default.isExecutableFile(atPath: binary.path) else { continue }

            let qemuImg = prefix.appending(path: "bin/qemu-img")
            let qemuImgURL: URL
            if FileManager.default.isExecutableFile(atPath: qemuImg.path) {
                qemuImgURL = qemuImg
            } else if let fallback = candidates.map({ $0.appending(path: "bin/qemu-img") }).first(where: {
                FileManager.default.isExecutableFile(atPath: $0.path)
            }) {
                qemuImgURL = fallback
            } else {
                throw QEMUInstallationError.toolNotFound("qemu-img")
            }

            let firmwareDirectories = [prefix.appending(path: "share/qemu")] + candidates.map { $0.appending(path: "share/qemu") }
            let firmwareDirectory = firmwareDirectories.first { directory in
                FileManager.default.fileExists(atPath: directory.appending(path: architecture.firmwareCodeFileName).path)
            } ?? prefix.appending(path: "share/qemu")

            return QEMUInstallation(
                prefixURL: prefix,
                binaryURL: binary,
                qemuImgURL: qemuImgURL,
                firmwareDirectoryURL: firmwareDirectory
            )
        }

        throw QEMUInstallationError.binaryNotFound(binaryName)
    }

    static func isAvailable(for architecture: QEMUArchitecture) -> Bool {
        (try? locate(for: architecture)) != nil
    }

    static func candidatePrefixes() -> [URL] {
        var prefixes: [URL] = []

        if let rawOverride = UserDefaults.standard.string(forKey: QEMUInstallationSettings.pathKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawOverride.isEmpty {
            prefixes.append(normalizeOverride(rawOverride))
        }

        prefixes.append(contentsOf: [
            URL(fileURLWithPath: "/opt/homebrew/opt/qemu", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/opt/qemu", isDirectory: true),
            URL(fileURLWithPath: "/usr/local", isDirectory: true),
            URL(fileURLWithPath: "/opt/local", isDirectory: true),
            URL(fileURLWithPath: "/usr", isDirectory: true)
        ])

        if let resources = Bundle.main.resourceURL {
            prefixes.append(resources.appending(path: "QEMU", directoryHint: .isDirectory))
        }
        prefixes.append(Bundle.main.bundleURL.appending(path: "Contents/QEMU", directoryHint: .isDirectory))

        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for component in path.split(separator: ":") where !component.isEmpty {
                let url = URL(fileURLWithPath: String(component), isDirectory: true)
                if url.lastPathComponent == "bin" {
                    prefixes.append(url.deletingLastPathComponent())
                } else {
                    prefixes.append(url)
                }
            }
        }

        var seen: Set<String> = []
        var unique: [URL] = []
        for prefix in prefixes {
            let standardized = prefix.standardizedFileURL
            if seen.insert(standardized.path).inserted {
                unique.append(standardized)
            }
        }
        return unique
    }

    private static func normalizeOverride(_ rawPath: String) -> URL {
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue {
                if url.lastPathComponent == "bin" {
                    return url.deletingLastPathComponent()
                }
                return url
            }
            // Path points directly at an executable.
            let parent = url.deletingLastPathComponent()
            if parent.lastPathComponent == "bin" {
                return parent.deletingLastPathComponent()
            }
            return parent
        }
        // Non-existent path: treat as prefix directory.
        if url.lastPathComponent == "bin" {
            return url.deletingLastPathComponent()
        }
        return url
    }

    func firmwareURL(named name: String) -> URL? {
        let url = firmwareDirectoryURL.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func requireFirmware(named name: String) throws -> URL {
        guard let url = firmwareURL(named: name) else {
            throw QEMUInstallationError.missingFirmware(name)
        }
        return url
    }
}
