//
//  VirtualMachinesApp.swift
//  VirtualMachines
//

import SwiftUI

@main
struct VirtualMachinesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = VMLibrary()

    var body: some Scene {
        WindowGroup {
            VMListView(library: library)
                .onAppear {
                    appDelegate.library = library
                }
        }
        .defaultSize(width: 1000, height: 640)

        Settings {
            QEMUSettingsView()
        }
    }
}
