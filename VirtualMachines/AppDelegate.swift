//
//  AppDelegate.swift
//  VirtualMachines
//

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var library: VMLibrary?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library else { return .terminateNow }

        let activeRuntimes = library.configurations
            .compactMap { library.existingRuntime(for: $0.id) }
            .filter { $0.state.isActive }

        guard !activeRuntimes.isEmpty else {
            return .terminateNow
        }

        let alert = NSAlert()
        alert.messageText = "Virtual machines are still running"
        alert.informativeText = "Quitting will force stop all running virtual machines."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return .terminateCancel
        }

        Task { @MainActor in
            for runtime in activeRuntimes {
                runtime.forceStop()
            }

            // QEMU force stop may wait up to ~4 seconds before sending SIGKILL.
            for _ in 0..<70 {
                if activeRuntimes.allSatisfy({ !$0.state.isActive }) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }

            NSApp.reply(toApplicationShouldTerminate: true)
        }

        return .terminateLater
    }
}
