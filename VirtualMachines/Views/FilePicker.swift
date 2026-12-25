//
//  FilePicker.swift
//  VirtualMachines
//

import AppKit
import UniformTypeIdentifiers

@MainActor
enum FilePicker {
    static func chooseISO() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose a Linux installer ISO"
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseDirectories() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.message = "Choose directories to share with the virtual machine"
        return panel.runModal() == .OK ? panel.urls : []
    }
}
