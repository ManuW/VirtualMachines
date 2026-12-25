//
//  VMDisplayView.swift
//  VirtualMachines
//

import AppKit
import SwiftUI
import Virtualization

/// Hosts the Virtualization framework's display view for a running VM.
struct VMDisplayView: NSViewRepresentable {
    let virtualMachine: VZVirtualMachine
    let automaticallyReconfiguresDisplay: Bool

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView()
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
        view.virtualMachine = virtualMachine
        return view
    }

    func updateNSView(_ nsView: VZVirtualMachineView, context: Context) {
        if nsView.virtualMachine !== virtualMachine {
            nsView.virtualMachine = virtualMachine
        }
        nsView.capturesSystemKeys = true
        nsView.automaticallyReconfiguresDisplay = automaticallyReconfiguresDisplay
    }
}
