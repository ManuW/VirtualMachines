//
//  SettingsView.swift
//  VirtualMachines
//

import SwiftUI

struct QEMUSettingsView: View {
    @AppStorage(QEMUInstallationSettings.pathKey) private var installationPath = ""

    var body: some View {
        Form {
            Section("QEMU Installation") {
                TextField(
                    "Installation Path",
                    text: $installationPath,
                    prompt: Text("Automatic")
                )
                Text("Optional override. Enter the QEMU prefix directory (for example /opt/homebrew/opt/qemu), its bin directory, or the qemu-system binary itself. Leave empty to search Homebrew, /usr/local, MacPorts, and PATH.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(QEMUArchitecture.allCases, id: \.self) { architecture in
                    LabeledContent(architecture.shortName) {
                        Text(availabilityLabel(for: architecture))
                            .foregroundStyle(availabilityColor(for: architecture))
                            .textSelection(.enabled)
                    }
                }
            }

            Section("Firmware") {
                Text("ARM64 and x86_64 UEFI guests use the EDK2 firmware files shipped with QEMU (share/qemu). For ARM64, a writable copy of the UEFI variable store is kept in each virtual machine folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 320)
    }

    private func availabilityLabel(for architecture: QEMUArchitecture) -> String {
        if let installation = try? QEMUInstallation.locate(for: architecture) {
            return "Found at \(installation.binaryURL.path)"
        }
        return "Not found"
    }

    private func availabilityColor(for architecture: QEMUArchitecture) -> Color {
        QEMUInstallation.isAvailable(for: architecture) ? .secondary : .orange
    }
}
