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

    static func chooseDiskImageOrOVA() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["ova", "ovf", "qcow2", "raw", "img", "vmdk", "vdi"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose an OVA archive or a disk image (qcow2, raw, vmdk, vdi)"
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseFile(title: String, extensions: [String]) -> URL? {
        let panel = NSOpenPanel()
        if !extensions.isEmpty {
            panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = title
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
