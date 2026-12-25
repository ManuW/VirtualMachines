//
//  VZConfigurationBuilder.swift
//  VirtualMachines
//

import Foundation
import Virtualization
import Darwin

enum VMConfigurationBuilderError: LocalizedError {
    case invalidMachineIdentifier
    case missingDisk(String)
    case missingEFIVariableStore(String)
    case missingMedia(String)
    case missingSharedDirectory(String)
    case invalidMACAddress(String)
    case duplicateMACAddress(String)
    case invalidShareName(String)
    case vmnetdSocketNotFound(String)
    case vmnetdConnectionFailed(String, String)
    case vmnetdAttachFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidMachineIdentifier:
            return "The stored machine identifier is invalid."
        case .missingDisk(let path):
            return "The disk image could not be found at \(path)."
        case .missingEFIVariableStore(let path):
            return "The EFI variable store could not be found at \(path)."
        case .missingMedia(let path):
            return "The media file could not be found at \(path)."
        case .missingSharedDirectory(let path):
            return "The shared directory could not be found at \(path)."
        case .invalidMACAddress(let address):
            return "The MAC address \(address) is invalid."
        case .duplicateMACAddress(let address):
            return "The MAC address \(address) is assigned to more than one network interface."
        case .invalidShareName(let name):
            return "The shared directory name \(name) is invalid."
        case .vmnetdSocketNotFound(let path):
            return "The vmnetd control socket was not found at \(path). Start vmnetd first."
        case .vmnetdConnectionFailed(let path, let reason):
            return "Could not connect to vmnetd at \(path): \(reason)"
        case .vmnetdAttachFailed(let reason):
            return "vmnetd attach failed: \(reason)"
        }
    }
}

/// Builds a `VZVirtualMachineConfiguration` from a persisted `VMConfiguration`.
@MainActor
enum VZConfigurationBuilder {
    static let shareTag = "share"

    static func makeConfiguration(
        for configuration: VMConfiguration,
        directory: URL,
        consoleAttachment: VZSerialPortAttachment? = nil
    ) throws -> VZVirtualMachineConfiguration {
        let directory = directory.standardizedFileURL
        let result = VZVirtualMachineConfiguration()

        result.cpuCount = configuration.cpuCount
        result.memorySize = configuration.memoryBytes

        let platform = VZGenericPlatformConfiguration()
        guard let machineIdentifier = VZGenericMachineIdentifier(dataRepresentation: configuration.machineIdentifier) else {
            throw VMConfigurationBuilderError.invalidMachineIdentifier
        }
        platform.machineIdentifier = machineIdentifier
        result.platform = platform

        result.bootLoader = try makeBootLoader(for: configuration, directory: directory)
        result.storageDevices = try makeStorageDevices(for: configuration, directory: directory)
        result.networkDevices = try makeNetworkDevices(for: configuration)
        result.graphicsDevices = try makeGraphicsDevices(for: configuration)
        result.audioDevices = makeAudioDevices(for: configuration)
        result.consoleDevices = makeConsoleDevices(for: configuration, attachment: consoleAttachment)
        result.serialPorts = try makeSerialPorts(for: configuration, directory: directory)
        result.usbControllers = makeUSBControllers(for: configuration)
        result.directorySharingDevices = try makeDirectorySharingDevices(for: configuration)
        result.socketDevices = makeSocketDevices(for: configuration)
        result.keyboards = makeKeyboards(for: configuration)
        result.pointingDevices = makePointingDevices(for: configuration)
        result.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        result.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        try result.validate()
        return result
    }

    private static func makeBootLoader(for configuration: VMConfiguration, directory: URL) throws -> VZEFIBootLoader {
        let storeURL = directory.appending(path: "efi-vars.bin")
        guard FileManager.default.fileExists(atPath: storeURL.path) else {
            throw VMConfigurationBuilderError.missingEFIVariableStore(storeURL.path)
        }

        let bootLoader = VZEFIBootLoader()
        bootLoader.variableStore = VZEFIVariableStore(url: storeURL)
        return bootLoader
    }

    private static func makeStorageDevices(for configuration: VMConfiguration, directory: URL) throws -> [VZStorageDeviceConfiguration] {
        let diskURL = directory.appending(path: "disk.img")
        guard FileManager.default.fileExists(atPath: diskURL.path) else {
            throw VMConfigurationBuilderError.missingDisk(diskURL.path)
        }

        var devices: [VZStorageDeviceConfiguration] = []
        let diskAttachment = try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: false)
        let disk = VZVirtioBlockDeviceConfiguration(attachment: diskAttachment)
        disk.blockDeviceIdentifier = "disk0"
        devices.append(disk)

        for media in configuration.media {
            guard FileManager.default.fileExists(atPath: media.path) else {
                throw VMConfigurationBuilderError.missingMedia(media.path)
            }
            let attachment = try VZDiskImageStorageDeviceAttachment(url: media.url, readOnly: media.isReadOnly)
            devices.append(VZVirtioBlockDeviceConfiguration(attachment: attachment))
        }

        return devices
    }

    private static func makeNetworkDevices(for configuration: VMConfiguration) throws -> [VZNetworkDeviceConfiguration] {
        var devices: [VZNetworkDeviceConfiguration] = []
        var usedMACAddresses: Set<String> = []

        for settings in configuration.networks {
            guard let macAddress = VZMACAddress(string: settings.macAddress) else {
                throw VMConfigurationBuilderError.invalidMACAddress(settings.macAddress)
            }

            let normalizedMAC = macAddress.string.lowercased()
            guard usedMACAddresses.insert(normalizedMAC).inserted else {
                throw VMConfigurationBuilderError.duplicateMACAddress(settings.macAddress)
            }

            let device = VZVirtioNetworkDeviceConfiguration()
            device.macAddress = macAddress

            switch settings.mode {
            case .nat:
                device.attachment = VZNATNetworkDeviceAttachment()
            case .hostOnly, .shared, .bridged:
                let fd = try attachToVMNetd(settings: settings, vmName: configuration.name)
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                device.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: handle)
            }

            devices.append(device)
        }

        return devices
    }

    private static func attachToVMNetd(settings: NetworkConfiguration, vmName: String) throws -> Int32 {
        let controlPath = settings.resolvedVMNetdControlSocketPath
        guard FileManager.default.fileExists(atPath: controlPath) else {
            throw VMConfigurationBuilderError.vmnetdSocketNotFound(controlPath)
        }

        // Create socketpair (datagram) for VZ <-> vmnetd
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else {
            throw VMConfigurationBuilderError.vmnetdAttachFailed("socketpair failed: \(String(cString: strerror(errno)))")
        }
        let appFD = fds[0]
        let daemonFD = fds[1]

        // Increase buffers
        var bufSize: Int32 = 4 * 1024 * 1024
        setsockopt(appFD, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(appFD, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(daemonFD, SOL_SOCKET, SO_SNDBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(daemonFD, SOL_SOCKET, SO_RCVBUF, &bufSize, socklen_t(MemoryLayout<Int32>.size))

        // Connect to vmnetd control socket
        let cfd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard cfd >= 0 else {
            close(appFD); close(daemonFD)
            throw VMConfigurationBuilderError.vmnetdAttachFailed("socket() failed: \(String(cString: strerror(errno)))")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = controlPath.utf8CString
        guard pathBytes.count <= maxLen else {
            close(cfd); close(appFD); close(daemonFD)
            throw VMConfigurationBuilderError.vmnetdAttachFailed("control socket path too long")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self)
            pathBytes.withUnsafeBytes { src in
                raw.initialize(from: src.bindMemory(to: CChar.self).baseAddress!, count: pathBytes.count)
            }
        }
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saptr in
                Darwin.connect(cfd, saptr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            let reason = String(cString: strerror(errno))
            close(cfd); close(appFD); close(daemonFD)
            throw VMConfigurationBuilderError.vmnetdConnectionFailed(controlPath, reason)
        }

        // Send attach request with SCM_RIGHTS carrying daemonFD
        let req: [String: Any] = ["cmd": "attach", "name": vmName, "role": "vz"]
        guard let reqData = try? JSONSerialization.data(withJSONObject: req),
              let reqLine = String(data: reqData, encoding: .utf8)?.appending("\n") else {
            close(cfd); close(appFD); close(daemonFD)
            throw VMConfigurationBuilderError.vmnetdAttachFailed("failed to encode attach request")
        }

        let sendResult = reqLine.utf8CString.dropLast().withUnsafeBytes { rawBuf -> ssize_t in
            var iov = iovec(iov_base: UnsafeMutableRawPointer(mutating: rawBuf.baseAddress!), iov_len: rawBuf.count)
            var msg = msghdr()
            msg.msg_iov = withUnsafeMutablePointer(to: &iov) { $0 }
            msg.msg_iovlen = 1

            var cmsgBuf = [UInt8](repeating: 0, count: Int(CMSG_SPACE(MemoryLayout<Int32>.size)))
            return cmsgBuf.withUnsafeMutableBytes { cRaw in
                msg.msg_control = cRaw.baseAddress
                msg.msg_controllen = socklen_t(cRaw.count)
                let cmsg = CMSG_FIRSTHDR(&msg)!
                cmsg.pointee.cmsg_level = SOL_SOCKET
                cmsg.pointee.cmsg_type = SCM_RIGHTS
                cmsg.pointee.cmsg_len = socklen_t(CMSG_LEN(MemoryLayout<Int32>.size))
                let dataPtr = CMSG_DATA_MUT(cmsg)
                dataPtr.withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee = daemonFD }
                msg.msg_controllen = socklen_t(cmsg.pointee.cmsg_len)
                return sendmsg(cfd, &msg, 0)
            }
        }

        // We can close our copy of daemonFD after sending
        close(daemonFD)

        guard sendResult > 0 else {
            let reason = String(cString: strerror(errno))
            close(cfd); close(appFD)
            throw VMConfigurationBuilderError.vmnetdAttachFailed("sendmsg failed: \(reason)")
        }

        // Read response line
        var buffer = Data()
        var tmp = [UInt8](repeating: 0, count: 4096)
        var response: [String: Any]? = nil
        while response == nil {
            let n = read(cfd, &tmp, tmp.count)
            if n > 0 {
                buffer.append(tmp, count: n)
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.prefix(upTo: nl)
                    response = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        close(cfd)

        guard let response, let ok = response["ok"] as? Bool, ok else {
            let err = (response?["error"] as? String) ?? "no valid response from vmnetd"
            close(appFD)
            throw VMConfigurationBuilderError.vmnetdAttachFailed(err)
        }

        return appFD
    }

    private static func CMSG_SPACE(_ len: Int) -> Int {
        let align = MemoryLayout<Int32>.size
        let header = MemoryLayout<cmsghdr>.size
        return ((header + len + align - 1) / align) * align
    }

    private static func CMSG_LEN(_ len: Int) -> Int {
        let header = MemoryLayout<cmsghdr>.size
        return header + len
    }

    private static func CMSG_FIRSTHDR(_ msg: inout msghdr) -> UnsafeMutablePointer<cmsghdr>? {
        guard msg.msg_controllen >= socklen_t(MemoryLayout<cmsghdr>.size) else { return nil }
        guard let ctrl = msg.msg_control else { return nil }
        return ctrl.assumingMemoryBound(to: cmsghdr.self)
    }

    private static func CMSG_DATA_MUT(_ cmsg: UnsafeMutablePointer<cmsghdr>) -> UnsafeMutableRawPointer {
        return UnsafeMutableRawPointer(cmsg).advanced(by: MemoryLayout<cmsghdr>.size)
    }

    private static func makeGraphicsDevices(for configuration: VMConfiguration) throws -> [VZGraphicsDeviceConfiguration] {
        let settings = configuration.graphics
        guard settings.isEnabled else { return [] }

        let scanout = VZVirtioGraphicsScanoutConfiguration(
            widthInPixels: settings.widthInPixels,
            heightInPixels: settings.heightInPixels
        )
        let graphics = VZVirtioGraphicsDeviceConfiguration()
        graphics.scanouts = [scanout]
        return [graphics]
    }

    private static func makeAudioDevices(for configuration: VMConfiguration) -> [VZAudioDeviceConfiguration] {
        let settings = configuration.audio
        var streams: [VZVirtioSoundDeviceStreamConfiguration] = []

        if settings.outputEnabled {
            let output = VZVirtioSoundDeviceOutputStreamConfiguration()
            output.sink = VZHostAudioOutputStreamSink()
            streams.append(output)
        }

        if settings.inputEnabled {
            let input = VZVirtioSoundDeviceInputStreamConfiguration()
            input.source = VZHostAudioInputStreamSource()
            streams.append(input)
        }

        guard !streams.isEmpty else { return [] }

        let audio = VZVirtioSoundDeviceConfiguration()
        audio.streams = streams
        return [audio]
    }

    private static func makeConsoleDevices(
        for configuration: VMConfiguration,
        attachment: VZSerialPortAttachment?
    ) -> [VZConsoleDeviceConfiguration] {
        guard configuration.console.isEnabled else { return [] }

        let console = VZVirtioConsoleDeviceConfiguration()
        let port = VZVirtioConsolePortConfiguration()
        port.isConsole = true
        port.attachment = attachment
        console.ports[0] = port
        return [console]
    }

    private static func makeSerialPorts(for configuration: VMConfiguration, directory: URL) throws -> [VZSerialPortConfiguration] {
        guard configuration.serial.isEnabled else { return [] }

        let logURL = directory.appending(path: "console.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = try VZFileSerialPortAttachment(url: logURL, append: true)
        return [serial]
    }

    private static func makeUSBControllers(for configuration: VMConfiguration) -> [VZUSBControllerConfiguration] {
        guard configuration.usb.xhciEnabled else { return [] }
        return [VZXHCIControllerConfiguration()]
    }

    private static func makeDirectorySharingDevices(for configuration: VMConfiguration) throws -> [VZDirectorySharingDeviceConfiguration] {
        guard !configuration.shares.isEmpty else { return [] }

        var directories: [String: VZSharedDirectory] = [:]
        for share in configuration.shares {
            guard FileManager.default.fileExists(atPath: share.path) else {
                throw VMConfigurationBuilderError.missingSharedDirectory(share.path)
            }
            do {
                try VZMultipleDirectoryShare.validateName(share.name)
            } catch {
                throw VMConfigurationBuilderError.invalidShareName(share.name)
            }
            directories[share.name] = VZSharedDirectory(url: share.url, readOnly: share.isReadOnly)
        }

        let device = VZVirtioFileSystemDeviceConfiguration(tag: shareTag)
        device.share = VZMultipleDirectoryShare(directories: directories)
        return [device]
    }

    private static func makeSocketDevices(for configuration: VMConfiguration) -> [VZSocketDeviceConfiguration] {
        guard configuration.socketDevice.isEnabled else { return [] }
        return [VZVirtioSocketDeviceConfiguration()]
    }

    private static func makeKeyboards(for configuration: VMConfiguration) -> [VZKeyboardConfiguration] {
        guard configuration.input.keyboardEnabled else { return [] }
        return [VZUSBKeyboardConfiguration()]
    }

    private static func makePointingDevices(for configuration: VMConfiguration) -> [VZPointingDeviceConfiguration] {
        guard configuration.input.pointingDeviceEnabled else { return [] }
        return [VZUSBScreenCoordinatePointingDeviceConfiguration()]
    }
}
