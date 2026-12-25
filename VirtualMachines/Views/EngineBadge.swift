//
//  EngineBadge.swift
//  VirtualMachines
//

import SwiftUI

struct EngineBadge: View {
    let engine: VMEngine

    var body: some View {
        Text(engine == .qemu ? "QEMU" : "VZ")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                (engine == .qemu ? Color.accentColor : Color.secondary).opacity(0.18),
                in: Capsule()
            )
            .foregroundStyle(engine == .qemu ? Color.accentColor : Color.secondary)
            .help(engine.displayName)
    }
}
