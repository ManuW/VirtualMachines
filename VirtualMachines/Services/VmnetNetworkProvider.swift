//
//  VmnetNetworkProvider.swift
//  VirtualMachines
//

import Foundation
import Virtualization
import vmnet

enum HostOnlyNetworkError: LocalizedError {
    case configurationCreationFailed(String)
    case networkCreationFailed(String)

    var errorDescription: String? {
        switch self {
        case .configurationCreationFailed(let detail):
            return "The host-only network configuration could not be created (\(detail))."
        case .networkCreationFailed(let detail):
            return "The host-only network could not be created (\(detail)). Host-only networking requires root privileges or the com.apple.vm.networking entitlement."
        }
    }
}

/// Supplies network attachments for host-only interfaces.
@MainActor
protocol HostOnlyNetworkProviding {
    func makeHostOnlyAttachment() throws -> VZNetworkDeviceAttachment
}

/// Creates and owns a single process-wide host-only vmnet network.
///
/// All host-only network interfaces share the same network object, so virtual
/// machines attached to it can communicate with each other and with the host.
@MainActor
final class VmnetNetworkProvider: HostOnlyNetworkProviding {
    static let shared = VmnetNetworkProvider()

    private var network: vmnet_network_ref?

    private init() {}

    func makeHostOnlyAttachment() throws -> VZNetworkDeviceAttachment {
        let network = try hostOnlyNetwork()
        return VZVmnetNetworkDeviceAttachment(network: network)
    }

    private func hostOnlyNetwork() throws -> vmnet_network_ref {
        if let network {
            return network
        }

        var status = vmnet_return_t.VMNET_FAILURE
        guard let configuration = vmnet_network_configuration_create(.VMNET_HOST_MODE, &status) else {
            throw HostOnlyNetworkError.configurationCreationFailed(Self.describe(status))
        }
        defer {
            Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(configuration)).release()
        }

        // Host-only networks must not provide NAT to outside networks. DHCP,
        // DNS proxy, and router advertisement stay enabled by default so guests
        // receive IPv4 via DHCP and IPv6 via SLAAC.
        vmnet_network_configuration_disable_nat44(configuration)
        vmnet_network_configuration_disable_nat66(configuration)

        guard let network = vmnet_network_create(configuration, &status) else {
            throw HostOnlyNetworkError.networkCreationFailed(Self.describe(status))
        }

        self.network = network
        return network
    }

    private static func describe(_ status: vmnet_return_t) -> String {
        switch status {
        case .VMNET_NOT_AUTHORIZED:
            return "VMNET_NOT_AUTHORIZED"
        case .VMNET_INVALID_ACCESS:
            return "VMNET_INVALID_ACCESS"
        case .VMNET_INVALID_ARGUMENT:
            return "VMNET_INVALID_ARGUMENT"
        case .VMNET_MEM_FAILURE:
            return "VMNET_MEM_FAILURE"
        case .VMNET_FAILURE:
            return "VMNET_FAILURE"
        default:
            return "status \(status.rawValue)"
        }
    }

    deinit {
        if let network {
            Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(network)).release()
        }
    }
}
