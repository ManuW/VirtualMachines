//
//  Formatters.swift
//  VirtualMachines
//

import Foundation
import SwiftUI

enum VMFormat {
    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }

    static func diskBytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

extension VMRuntimeState {
    var statusColor: Color {
        switch self {
        case .stopped:
            return .gray
        case .starting, .pausing, .resuming, .stopping:
            return .orange
        case .running:
            return .green
        case .paused:
            return .yellow
        case .error:
            return .red
        }
    }
}
