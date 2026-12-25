//
//  QEMUEditorView.swift
//  VirtualMachines
//

import SwiftUI
import Virtualization

struct QEMUEditorView: View {
    let library: VMLibrary
    let existingConfiguration: VMConfiguration?
    let onSaved: (VMConfiguration) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: VMConfiguration
    @State private var pendingDisks: [QEMUPendingDisk]
    @State private var currentStep: QEMUEditorStep = .general
    @State private var errorMessage: String?
    @State private var extraArgumentsText: String
    @State private var isSaving = false
    @State private var ovfMetadataNote: String?
    @State private var hasAutoAppliedOVF = false

    private let isEditing: Bool
    private let gigabyte: UInt64 = 1_073_741_824

    init(
        library: VMLibrary,
        existingConfiguration: VMConfiguration? = nil,
        onSaved: @escaping (VMConfiguration) -> Void
    ) {
        self.library = library
        self.existingConfiguration = existingConfiguration
        self.onSaved = onSaved
        self.isEditing = existingConfiguration != nil

        if let existingConfiguration {
            _draft = State(initialValue: existingConfiguration)
            _pendingDisks = State(initialValue: [])
            _extraArgumentsText = State(initialValue: existingConfiguration.qemu.extraArguments.joined(separator: "\n"))
        } else {
            let gigabyte: UInt64 = 1_073_741_824
            #if arch(arm64)
            let defaultArchitecture = QEMUArchitecture.arm64
            #else
            let defaultArchitecture = QEMUArchitecture.x86_64
            #endif
            let diskSize = 32 * gigabyte
            let disk = QEMUDisk(
                fileName: "disk.qcow2",
                format: .qcow2,
                bus: defaultArchitecture.defaultDiskBus,
                readOnly: false,
                sizeBytes: diskSize
            )
            let qemu = QEMUConfiguration(
                architecture: defaultArchitecture,
                disks: [disk]
            )
            let configuration = VMConfiguration(
                name: "",
                engine: .qemu,
                qemu: qemu,
                cpuCount: 4,
                memoryBytes: 4 * gigabyte,
                diskSizeBytes: diskSize,
                networks: [NetworkConfiguration()],
                media: []
            )
            _draft = State(initialValue: configuration)
            _pendingDisks = State(initialValue: [
                QEMUPendingDisk(fileName: disk.fileName, sourceURL: nil, sizeBytes: diskSize)
            ])
            _extraArgumentsText = State(initialValue: "")
        }
    }

    private var architecture: QEMUArchitecture {
        draft.qemu.architecture
    }

    private var memoryRange: ClosedRange<Int> {
        let minimumGiB = max(1, Int((VMLibrary.qemuMinimumMemoryBytes + gigabyte - 1) / gigabyte))
        let maximumGiB = min(1024, Int(VMLibrary.qemuMaximumMemoryBytes / gigabyte))
        return minimumGiB...maximumGiB
    }

    private var availableAccelerations: [QEMUAcceleration] {
        QEMUAcceleration.allCases.filter { $0.isCompatible(with: architecture) }
    }

    private var availableDiskBuses: [QEMUDiskBus] {
        QEMUDiskBus.allCases.filter { $0.isAvailable(for: architecture) }
    }

    // MARK: - Validation

    private var validationError: String? {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return "Please enter a name for the virtual machine."
        }

        if library.configurations.contains(where: { $0.id != draft.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            return "A virtual machine named “\(name)” already exists."
        }

        guard let installation = try? QEMUInstallation.locate(for: architecture) else {
            return "QEMU for \(architecture.shortName) was not found. Install QEMU (for example with Homebrew: brew install qemu) or set the QEMU installation path in Settings."
        }

        if architecture == .arm64 || draft.qemu.usesUEFI {
            if installation.firmwareURL(named: architecture.firmwareCodeFileName) == nil {
                return "QEMU firmware “\(architecture.firmwareCodeFileName)” was not found in \(installation.firmwareDirectoryURL.path)."
            }
            if let varsName = architecture.firmwareVarsFileName, installation.firmwareURL(named: varsName) == nil {
                return "QEMU firmware “\(varsName)” was not found in \(installation.firmwareDirectoryURL.path)."
            }
        }

        if draft.cpuCount < VMLibrary.qemuMinimumCPUCount || draft.cpuCount > VMLibrary.qemuMaximumCPUCount {
            return "The CPU count must be between \(VMLibrary.qemuMinimumCPUCount) and \(VMLibrary.qemuMaximumCPUCount)."
        }

        if draft.memoryBytes < VMLibrary.qemuMinimumMemoryBytes || draft.memoryBytes > VMLibrary.qemuMaximumMemoryBytes {
            return "The memory size is outside the supported range."
        }

        guard draft.qemu.acceleration.isCompatible(with: architecture) else {
            return "HVF acceleration is only available for ARM64 guests. Choose Automatic or TCG for x86_64."
        }

        for media in draft.media where !FileManager.default.fileExists(atPath: media.path) {
            return "The media file could not be found at \(media.path)."
        }

        if let kernel = draft.qemu.trimmedKernelPath, !FileManager.default.fileExists(atPath: kernel) {
            return "The kernel image could not be found at \(kernel)."
        }
        if let initrd = draft.qemu.trimmedInitrdPath, !FileManager.default.fileExists(atPath: initrd) {
            return "The initrd image could not be found at \(initrd)."
        }

        if draft.qemu.disks.isEmpty && !draft.qemu.hasDirectKernelBoot {
            return "Please add a disk image or configure a direct kernel boot."
        }

        var diskFileNames: Set<String> = []
        let directory = library.directoryURL(for: draft)
        for disk in draft.qemu.disks {
            guard QEMUCommandBuilder.isSafeFileName(disk.fileName) else {
                return "The disk file name “\(disk.fileName)” is invalid."
            }
            guard diskFileNames.insert(disk.fileName.lowercased()).inserted else {
                return "The disk file name “\(disk.fileName)” is used more than once."
            }
            guard disk.bus.isAvailable(for: architecture) else {
                return "The IDE bus is only available for x86_64 guests. Use VirtIO or SATA instead."
            }

            if let pending = pendingDisk(for: disk.fileName) {
                if let source = pending.sourceURL {
                    if !FileManager.default.fileExists(atPath: source.path) {
                        return "The source image could not be found at \(source.path)."
                    }
                } else if disk.sizeBytes < gigabyte || disk.sizeBytes % 512 != 0 {
                    return "The disk size must be at least 1 GB and a multiple of 512 bytes."
                }
            } else if isEditing {
                let url = directory.appending(path: disk.fileName)
                if !FileManager.default.fileExists(atPath: url.path) {
                    return "The disk image “\(disk.fileName)” could not be found in the virtual machine folder."
                }
            } else {
                return "The disk image “\(disk.fileName)” has no source."
            }
        }

        var macAddresses: Set<String> = []
        for network in draft.networks {
            guard let macAddress = VZMACAddress(string: network.macAddress) else {
                return "The MAC address “\(network.macAddress)” is invalid."
            }
            guard macAddresses.insert(macAddress.string.lowercased()).inserted else {
                return "The MAC address “\(network.macAddress)” is assigned to more than one network interface."
            }
            if let port = network.qemuHostForwardPort, !(1...65535).contains(port) {
                return "The host SSH port must be between 1 and 65535."
            }
            if network.mode.usesVMNetd {
                if let rawName = network.interfaceIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
                    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
                    if rawName == "." || rawName == ".." || rawName.unicodeScalars.contains(where: { !allowed.contains($0) }) {
                        return "The vmnetd network name “\(rawName)” is invalid. Use letters, digits, hyphens, underscores, and dots."
                    }
                }
                if let rawPath = network.vmnetdSocketPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty {
                    if !rawPath.hasPrefix("/") {
                        return "The vmnetd control socket path “\(rawPath)” must be an absolute path."
                    }
                    if rawPath.utf8.count >= 104 {
                        return "The vmnetd control socket path is too long."
                    }
                }
            }
        }

        var shareNames: Set<String> = []
        for share in draft.shares {
            let shareName = share.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if shareName.isEmpty {
                return "Every shared directory needs a name."
            }
            if shareName.contains(",") || shareName.contains("=") || shareName.contains(" ") {
                return "The shared directory name “\(shareName)” is invalid. Do not use commas, equals signs, or spaces."
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: share.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return "The shared directory could not be found at \(share.path)."
            }
            guard shareNames.insert(shareName.lowercased()).inserted else {
                return "Shared directory names must be unique."
            }
        }

        return nil
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                List(selection: Binding(
                    get: { currentStep },
                    set: { if let step = $0 { currentStep = step } }
                )) {
                    ForEach(QEMUEditorStep.allCases) { step in
                        Label(step.title, systemImage: step.systemImage)
                            .tag(step)
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 190)

                Divider()

                VStack(spacing: 0) {
                    Form {
                        stepContent
                    }
                    .formStyle(.grouped)

                    Divider()

                    footer
                }
            }
            .navigationTitle(isEditing ? "Edit QEMU Virtual Machine" : "New QEMU Virtual Machine")
            .onChange(of: draft.qemu.architecture) { _, newArchitecture in
                if !draft.qemu.acceleration.isCompatible(with: newArchitecture) {
                    draft.qemu.acceleration = .auto
                }
                for index in draft.qemu.disks.indices where !draft.qemu.disks[index].bus.isAvailable(for: newArchitecture) {
                    draft.qemu.disks[index].bus = newArchitecture.defaultDiskBus
                }
                if newArchitecture == .arm64 {
                    draft.qemu.uefiEnabled = true
                }
            }
        }
        .frame(width: 800, height: 640)
        .alert(
            "Could Not Save Virtual Machine",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let validationError {
                Label(validationError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            Spacer()
            Button("Cancel") {
                dismiss()
            }

            if isEditing {
                Button("Save") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(validationError != nil || isSaving)
            } else {
                Button("Back") {
                    previousStep()
                }
                .disabled(currentStep == .general || isSaving)

                if currentStep == .summary {
                    Button("Create") {
                        save()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationError != nil || isSaving)
                } else {
                    Button("Next") {
                        nextStep()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case .general:
            generalMediaStep
        case .hardware:
            hardwareStep
        case .network:
            networkStep
        case .displayConsole:
            displayConsoleStep
        case .summary:
            summaryStep
        }
    }

    // MARK: - General & Media

    private var generalMediaStep: some View {
        Group {
            Section("General") {
                TextField("Name", text: $draft.name, prompt: Text("QEMU VM"))
            }

            Section("Installation Media") {
                if draft.media.isEmpty {
                    Text("No media attached")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($draft.media) { $media in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(media.displayName)
                                Text(media.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) {
                                draft.media.removeAll { $0.id == media.id }
                            }
                        }
                    }
                }

                Button("Add ISO…") {
                    if let url = FilePicker.chooseISO() {
                        draft.media.append(VMMedia(
                            path: url.standardizedFileURL.path,
                            kind: .iso,
                            isReadOnly: true
                        ))
                    }
                }

                Text("Optional: attach an installer ISO. It is attached read-only as a CD-ROM and never modified. Remove it after installation so the guest boots from its disks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Disks") {
                if draft.qemu.disks.isEmpty {
                    Text("No disks")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($draft.qemu.disks) { $disk in
                        diskRow(disk: $disk)
                    }
                }

                HStack {
                    Button("New Disk") {
                        addNewDisk()
                    }
                    Button("Import Disk or OVA…") {
                        if let url = FilePicker.chooseDiskImageOrOVA() {
                            addImportedDisk(from: url)
                        }
                    }
                }

                Text("New disks are created as qcow2 images. Imported VMDK, VDI, raw, qcow2, or OVA files are converted into a self-contained qcow2 image inside the virtual machine folder; the original file is left untouched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let ovfMetadataNote {
                    Text(ovfMetadataNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func diskRow(disk: Binding<QEMUDisk>) -> some View {
        let value = disk.wrappedValue
        let pending = pendingDisk(for: value.fileName)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(value.fileName)
                    .font(.system(.body, design: .monospaced))
                if let pending {
                    if let source = pending.sourceURL {
                        Text("from \(source.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("new")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if pending != nil {
                    Button("Remove", role: .destructive) {
                        removeDisk(named: value.fileName)
                    }
                    .controlSize(.small)
                }
            }

            HStack {
                Picker("Bus", selection: disk.bus) {
                    ForEach(availableDiskBuses, id: \.self) { bus in
                        Text(bus.displayName).tag(bus)
                    }
                }
                .fixedSize()
                Toggle("Read-only", isOn: disk.readOnly)
                    .toggleStyle(.checkbox)
                    .disabled(pending?.sourceURL != nil)
            }

            if let pending {
                if pending.sourceURL != nil {
                    Text("Will be converted to qcow2 on \(isEditing ? "save" : "creation").")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Stepper(
                        "Size: \(Int(value.sizeBytes / gigabyte)) GB",
                        value: Binding(
                            get: { Int(value.sizeBytes / gigabyte) },
                            set: { newValue in
                                let bytes = UInt64(newValue) * gigabyte
                                disk.sizeBytes.wrappedValue = bytes
                                updatePendingSize(fileName: value.fileName, size: bytes)
                            }
                        ),
                        in: 1...1024
                    )
                }
            } else {
                Text("\(value.format.rawValue.uppercased()) · \(VMFormat.diskBytes(value.sizeBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Hardware

    private var hardwareStep: some View {
        Group {
            Section("Processor & Memory") {
                Stepper(
                    "CPU Cores: \(draft.cpuCount)",
                    value: $draft.cpuCount,
                    in: VMLibrary.qemuMinimumCPUCount...VMLibrary.qemuMaximumCPUCount
                )
                Stepper(
                    "Memory: \(Int(draft.memoryBytes / gigabyte)) GB",
                    value: Binding(
                        get: { Int(draft.memoryBytes / gigabyte) },
                        set: { draft.memoryBytes = UInt64($0) * gigabyte }
                    ),
                    in: memoryRange
                )
            }

            Section("Architecture & Machine") {
                Picker("Architecture", selection: $draft.qemu.architecture) {
                    ForEach(QEMUArchitecture.allCases, id: \.self) { architecture in
                        Text(architecture.displayName).tag(architecture)
                    }
                }

                Picker("Acceleration", selection: $draft.qemu.acceleration) {
                    ForEach(availableAccelerations, id: \.self) { acceleration in
                        Text(acceleration.displayName).tag(acceleration)
                    }
                }

                Text(accelerationDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField(
                    "Machine",
                    text: $draft.qemu.machine,
                    prompt: Text(architecture.defaultMachine)
                )
                Text("Optional. Leave empty for the default machine type (“\(architecture.defaultMachine)”).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField(
                    "CPU Model",
                    text: $draft.qemu.cpuModel,
                    prompt: Text(draft.qemu.resolvedCPUModel)
                )
                Text("Optional. Leave empty for the default CPU model (“\(draft.qemu.resolvedCPUModel)”).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Devices") {
                Picker("Network Adapter", selection: $draft.qemu.nicModel) {
                    ForEach(QEMUNICModel.allCases, id: \.self) { model in
                        Text(model.displayName).tag(model)
                    }
                }
                Text("Compatibility: use Intel e1000 or Realtek RTL8139 for older guests that lack VirtIO drivers (for example imported appliances).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Audio (CoreAudio HDA)", isOn: $draft.qemu.audioEnabled)
                Toggle("USB Controller (XHCI)", isOn: $draft.qemu.usbEnabled)
                Toggle("RNG Device (virtio-rng)", isOn: $draft.qemu.rngEnabled)
                Toggle("Memory Balloon (virtio-balloon)", isOn: $draft.qemu.balloonEnabled)
            }
        }
    }

    private var accelerationDescription: String {
        switch draft.qemu.resolvedAcceleration {
        case .hvf:
            return "Uses Apple Hypervisor.framework (hardware accelerated). Available for ARM64 guests on Apple Silicon."
        case .tcg:
            return "Uses software emulation (TCG). Required for x86_64 guests and works on every host."
        case .auto:
            return ""
        }
    }

    // MARK: - Network

    private var networkStep: some View {
        Group {
            if draft.networks.isEmpty {
                Section("Network Interfaces") {
                    Text("No network interfaces")
                        .foregroundStyle(.secondary)
                    Button("Add Network Interface") {
                        draft.networks.append(NetworkConfiguration())
                    }
                }
            } else {
                ForEach($draft.networks) { $network in
                    Section {
                        Picker("Mode", selection: $network.mode) {
                            Text("NAT").tag(NetworkMode.nat)
                            Text("Host-Only (vmnetd)").tag(NetworkMode.hostOnly)
                            Text("Shared (vmnetd)").tag(NetworkMode.shared)
                            Text("Bridged (vmnetd)").tag(NetworkMode.bridged)
                        }
                        Text(networkModeDescription(network.mode))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if network.mode == .nat {
                            Toggle(
                                "Forward SSH to Host",
                                isOn: Binding(
                                    get: { network.qemuHostForwardPort != nil },
                                    set: { enabled in
                                        $network.qemuHostForwardPort.wrappedValue = enabled ? 2222 : nil
                                    }
                                )
                            )
                            if network.qemuHostForwardPort != nil {
                                Stepper(
                                    "Host SSH Port: \(network.qemuHostForwardPort ?? 2222)",
                                    value: Binding(
                                        get: { network.qemuHostForwardPort ?? 2222 },
                                        set: { $network.qemuHostForwardPort.wrappedValue = $0 }
                                    ),
                                    in: 1024...65535
                                )
                                Text("Connects to the guest's port 22: ssh -p \(network.qemuHostForwardPort ?? 2222) user@127.0.0.1")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }

                        if network.mode.usesVMNetd {
                            TextField(
                                "Network Name",
                                text: optionalStringBinding($network.interfaceIdentifier),
                                prompt: Text("hostonly")
                            )
                            Text("Name of the running vmnetd network (its --name). Leave empty to use hostonly.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            TextField(
                                "Control Socket",
                                text: optionalStringBinding($network.vmnetdSocketPath),
                                prompt: Text("/var/run/vmnetd/\(network.vmnetdNetworkName).ctl.sock")
                            )
                            Text("Optional override for the vmnetd control socket path. QEMU connects to the matching data socket at \(network.resolvedVMNetdDataSocketPath).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        TextField("MAC Address", text: $network.macAddress)
                    } header: {
                        HStack {
                            Text("Network Interface \(networkNumber(for: network))")
                            Spacer()
                            Button("Remove", role: .destructive) {
                                draft.networks.removeAll { $0.id == network.id }
                            }
                        }
                    }
                }

                Section {
                    Button("Add Network Interface") {
                        draft.networks.append(NetworkConfiguration())
                    }
                    Text("NAT uses QEMU's user-mode network and works without a daemon. Host-Only, Shared, and Bridged attach to a running vmnetd network and require vmnetd to be started first. Host-Only is recommended for penetration-testing labs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Display & Console

    private var displayConsoleStep: some View {
        Group {
            Section("Display") {
                Picker("Display", selection: $draft.qemu.displayMode) {
                    ForEach(QEMUDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Text(draft.qemu.displayMode == .graphical
                     ? "QEMU opens its own graphical window. On ARM64 guests a virtio-gpu adapter is added and keyboard/mouse devices are attached through USB. The serial console in the Console tab is still attached, but only shows output if the guest writes to its serial port."
                     : "No graphical window is opened. Use the Console tab to interact with the guest's serial port. Important: the serial console only shows output when the guest OS writes to the serial port — for example Linux with console=ttyS0 (x86_64) or console=ttyAMA0 (ARM64), most BSDs with comconsole, or cloud images. Unconfigured desktop systems and Windows stay silent; use SSH or the graphical display for those.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Firmware & Boot") {
                if architecture == .arm64 {
                    LabeledContent("Firmware", value: "EDK2 UEFI (ARM64)")
                    Text("ARM64 guests always boot via EDK2 UEFI. A writable copy of the UEFI variable store is kept in the virtual machine folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Toggle("Use UEFI (EDK2) instead of SeaBIOS", isOn: $draft.qemu.uefiEnabled)
                        .disabled(draft.qemu.hasDirectKernelBoot)
                    Text("When enabled, the x86_64 guest boots via EDK2 UEFI instead of SeaBIOS. Required for some modern operating systems.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Boot Order", selection: $draft.qemu.bootOrder) {
                    ForEach(QEMUBootOrder.allCases, id: \.self) { order in
                        Text(order.displayName).tag(order)
                    }
                }
            }

            Section("Direct Kernel Boot") {
                pathRow(
                    title: "Kernel",
                    path: $draft.qemu.kernelPath,
                    placeholder: "Path to vmlinuz / Image"
                ) {
                    FilePicker.chooseFile(title: "Choose a kernel image", extensions: [])
                }
                pathRow(
                    title: "Initrd",
                    path: $draft.qemu.initrdPath,
                    placeholder: "Path to initramfs (optional)"
                ) {
                    FilePicker.chooseFile(title: "Choose an initrd image", extensions: ["gz", "img", "cpio"])
                }
                TextField("Kernel Command Line", text: optionalStringBinding($draft.qemu.kernelCommandLine), prompt: Text("root=/dev/vda1 console=ttyS0"))
                Text("Optional. When a kernel is set, QEMU boots it directly and skips the firmware (UEFI/BIOS). Only usable when matching kernel and initrd files exist on the host (typically Linux); kernels inside installed disk images or OVAs cannot be used.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Shared Directories (VirtIO 9p)") {
                if draft.shares.isEmpty {
                    Text("No shared directories")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($draft.shares) { $share in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Name", text: $share.name)
                                Toggle("Read-only", isOn: $share.isReadOnly)
                                    .toggleStyle(.checkbox)
                                Button("Remove", role: .destructive) {
                                    draft.shares.removeAll { $0.id == share.id }
                                }
                            }
                            Text(share.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Button("Add Directory…") {
                    for url in FilePicker.chooseDirectories() {
                        let name = uniqueShareName(base: url.lastPathComponent)
                        draft.shares.append(SharedDirectoryConfiguration(
                            name: name,
                            path: url.standardizedFileURL.path,
                            isReadOnly: false
                        ))
                    }
                }

                Text("Requires a 9p-capable guest kernel. Mount in the guest with: mount -t 9p -o trans=virtio <name> /mnt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Section("Extra QEMU Arguments") {
                TextEditor(text: $extraArgumentsText)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 80)
                Text("Advanced escape hatch. Enter one argument per line; lines are passed verbatim to QEMU.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func pathRow(title: String, path: Binding<String?>, placeholder: String, choose: @escaping () -> URL?) -> some View {
        HStack {
            TextField(title, text: optionalStringBinding(path), prompt: Text(placeholder))
            Button("Choose…") {
                if let url = choose() {
                    path.wrappedValue = url.standardizedFileURL.path
                }
            }
            if let value = path.wrappedValue, !value.isEmpty {
                Button("Clear") {
                    path.wrappedValue = nil
                }
            }
        }
    }

    // MARK: - Summary

    private var summaryStep: some View {
        Group {
            Section("General & Media") {
                LabeledContent("Name", value: draft.name)
                LabeledContent("Engine", value: "QEMU")
                if draft.media.isEmpty {
                    LabeledContent("Media", value: "None")
                } else {
                    ForEach(draft.media) { media in
                        LabeledContent("ISO", value: media.displayName)
                    }
                }
            }

            Section("Hardware") {
                LabeledContent("CPU Cores", value: "\(draft.cpuCount)")
                LabeledContent("Memory", value: VMFormat.bytes(draft.memoryBytes))
                LabeledContent("Architecture", value: architecture.displayName)
                LabeledContent("Acceleration", value: draft.qemu.resolvedAcceleration.displayName)
                LabeledContent("Machine", value: draft.qemu.resolvedMachine)
                LabeledContent("CPU Model", value: draft.qemu.resolvedCPUModel)
                LabeledContent("Network Adapter", value: draft.qemu.nicModel.displayName)
                LabeledContent("Audio", value: draft.qemu.audioEnabled ? "Enabled" : "Disabled")
                LabeledContent("USB Controller", value: draft.qemu.usbEnabled ? "Enabled" : "Disabled")
                LabeledContent("RNG Device", value: draft.qemu.rngEnabled ? "Enabled" : "Disabled")
                LabeledContent("Memory Balloon", value: draft.qemu.balloonEnabled ? "Enabled" : "Disabled")
            }

            Section("Disks") {
                if draft.qemu.disks.isEmpty {
                    LabeledContent("Disks", value: "No disks")
                } else {
                    ForEach(draft.qemu.disks) { disk in
                        LabeledContent(disk.fileName) {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(diskSummary(disk))
                                if let source = pendingDisk(for: disk.fileName)?.sourceURL {
                                    Text("from \(source.lastPathComponent)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Section("Network") {
                if draft.networks.isEmpty {
                    LabeledContent("Network", value: "No interfaces")
                } else {
                    ForEach(Array(draft.networks.enumerated()), id: \.element.id) { index, network in
                        LabeledContent("Interface \(index + 1)", value: networkSummary(network))
                    }
                }
            }

            Section("Display & Boot") {
                LabeledContent("Display", value: draft.qemu.displayMode.displayName)
                LabeledContent("Firmware", value: firmwareSummary)
                LabeledContent("Boot Order", value: draft.qemu.bootOrder.displayName)
                if let kernel = draft.qemu.trimmedKernelPath {
                    LabeledContent("Direct Kernel", value: URL(fileURLWithPath: kernel).lastPathComponent)
                }
                LabeledContent("Shared Directories", value: draft.shares.isEmpty ? "None" : "\(draft.shares.count)")
                LabeledContent("Extra Arguments", value: parsedExtraArguments.isEmpty ? "None" : "\(parsedExtraArguments.count)")
            }
        }
    }

    private var firmwareSummary: String {
        if draft.qemu.hasDirectKernelBoot {
            return "Direct kernel boot"
        }
        if architecture == .arm64 {
            return "EDK2 UEFI"
        }
        return draft.qemu.uefiEnabled ? "EDK2 UEFI" : "SeaBIOS"
    }

    private func diskSummary(_ disk: QEMUDisk) -> String {
        let pending = pendingDisk(for: disk.fileName)
        let sizeText = pending?.sourceURL != nil ? "size determined after import" : VMFormat.diskBytes(disk.sizeBytes)
        return "\(disk.bus.displayName) · qcow2 · \(sizeText)\(disk.readOnly ? " · read-only" : "")"
    }

    // MARK: - Helpers

    private var parsedExtraArguments: [String] {
        extraArgumentsText
            .split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func pendingDisk(for fileName: String) -> QEMUPendingDisk? {
        pendingDisks.first { $0.fileName == fileName }
    }

    private func updatePendingSize(fileName: String, size: UInt64) {
        guard let index = pendingDisks.firstIndex(where: { $0.fileName == fileName }) else { return }
        pendingDisks[index].sizeBytes = size
    }

    private func uniqueDiskFileName(base: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        var sanitized = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        while sanitized.hasPrefix(".") {
            sanitized.removeFirst()
        }
        if sanitized.isEmpty {
            sanitized = "disk"
        }

        var candidate = "\(sanitized).qcow2"
        var suffix = 2
        while draft.qemu.disks.contains(where: { $0.fileName.caseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(sanitized)-\(suffix).qcow2"
            suffix += 1
        }
        return candidate
    }

    private func addNewDisk() {
        let fileName = uniqueDiskFileName(base: "disk")
        let size = 32 * gigabyte
        draft.qemu.disks.append(QEMUDisk(
            fileName: fileName,
            format: .qcow2,
            bus: architecture.defaultDiskBus,
            readOnly: false,
            sizeBytes: size
        ))
        pendingDisks.append(QEMUPendingDisk(fileName: fileName, sourceURL: nil, sizeBytes: size))
    }

    private func addImportedDisk(from url: URL) {
        let baseName = url.deletingPathExtension().lastPathComponent
        let fileName = uniqueDiskFileName(base: baseName.isEmpty ? "disk" : baseName)
        draft.qemu.disks.append(QEMUDisk(
            fileName: fileName,
            format: .qcow2,
            bus: architecture.defaultDiskBus,
            readOnly: false,
            sizeBytes: 0
        ))
        pendingDisks.append(QEMUPendingDisk(
            fileName: fileName,
            sourceURL: url.standardizedFileURL,
            sizeBytes: 0
        ))

        if url.pathExtension.lowercased() == "ova" {
            Task { @MainActor in
                if let metadata = await QEMUImageTools.readOVFMetadata(fromOVA: url) {
                    applyOVFMetadata(metadata)
                }
            }
        }
    }

    private func applyOVFMetadata(_ metadata: QEMUOVFMetadata) {
        guard !hasAutoAppliedOVF else { return }
        var parts: [String] = []

        if let cpu = metadata.cpuCount {
            draft.cpuCount = min(max(cpu, VMLibrary.qemuMinimumCPUCount), VMLibrary.qemuMaximumCPUCount)
            parts.append("\(draft.cpuCount) CPU")
        }
        if let memory = metadata.memoryBytes {
            let gib = max(1, Int((memory + gigabyte - 1) / gigabyte))
            let clamped = min(max(gib, memoryRange.lowerBound), memoryRange.upperBound)
            draft.memoryBytes = UInt64(clamped) * gigabyte
            parts.append("\(clamped) GB RAM")
        }
        if let nicModel = metadata.nicModel {
            draft.qemu.nicModel = nicModel
            parts.append("\(nicModel.displayName) NIC")
        }

        if !parts.isEmpty {
            hasAutoAppliedOVF = true
            ovfMetadataNote = "Applied OVF suggestions: \(parts.joined(separator: ", ")). You can adjust them under Hardware."
        }
    }

    private func removeDisk(named fileName: String) {
        draft.qemu.disks.removeAll { $0.fileName == fileName }
        pendingDisks.removeAll { $0.fileName == fileName }
    }

    private func networkNumber(for network: NetworkConfiguration) -> Int {
        (draft.networks.firstIndex(where: { $0.id == network.id }) ?? 0) + 1
    }

    private func networkSummary(_ network: NetworkConfiguration) -> String {
        let modeText: String
        switch network.mode {
        case .nat:
            if let port = network.qemuHostForwardPort {
                modeText = "NAT (SSH → 127.0.0.1:\(port))"
            } else {
                modeText = "NAT"
            }
        case .hostOnly:
            modeText = "Host-Only (vmnetd: \(network.vmnetdNetworkName))"
        case .shared:
            modeText = "Shared (vmnetd: \(network.vmnetdNetworkName))"
        case .bridged:
            modeText = "Bridged (vmnetd: \(network.vmnetdNetworkName))"
        }
        return "\(modeText) · \(network.macAddress)"
    }

    private func networkModeDescription(_ mode: NetworkMode) -> String {
        switch mode {
        case .nat:
            return "QEMU user-mode networking. Shares the Mac's internet connection and needs no daemon."
        case .hostOnly:
            return "Private network between the VMs and the host, with DHCP from vmnetd. Recommended for penetration-testing labs."
        case .shared:
            return "NAT-style shared network provided by vmnetd."
        case .bridged:
            return "Bridges to a host interface configured on the vmnetd side."
        }
    }

    private func optionalStringBinding(_ binding: Binding<String?>) -> Binding<String> {
        Binding(
            get: { binding.wrappedValue ?? "" },
            set: { binding.wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }

    private func uniqueShareName(base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmed.isEmpty ? "Shared" : trimmed
        var candidate = baseName
        var suffix = 2
        while draft.shares.contains(where: { $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame }) {
            candidate = "\(baseName)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    private func nextStep() {
        guard let index = QEMUEditorStep.allCases.firstIndex(of: currentStep),
              index + 1 < QEMUEditorStep.allCases.count else { return }
        currentStep = QEMUEditorStep.allCases[index + 1]
    }

    private func previousStep() {
        guard let index = QEMUEditorStep.allCases.firstIndex(of: currentStep),
              index > 0 else { return }
        currentStep = QEMUEditorStep.allCases[index - 1]
    }

    private func save() {
        guard validationError == nil, !isSaving else { return }

        var configuration = draft
        configuration.engine = .qemu
        configuration.qemu.extraArguments = parsedExtraArguments

        let pending = pendingDisks
        let editing = isEditing
        isSaving = true

        Task { @MainActor in
            do {
                let saved: VMConfiguration
                if editing {
                    try await library.updateQEMU(configuration, pendingDisks: pending)
                    saved = library.configurations.first(where: { $0.id == configuration.id }) ?? configuration
                } else {
                    saved = try await library.createQEMU(configuration: configuration, pendingDisks: pending)
                }
                isSaving = false
                onSaved(saved)
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

private enum QEMUEditorStep: String, CaseIterable, Identifiable {
    case general
    case hardware
    case network
    case displayConsole
    case summary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General & Media"
        case .hardware: return "Hardware"
        case .network: return "Network"
        case .displayConsole: return "Display & Console"
        case .summary: return "Summary"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "doc.text"
        case .hardware: return "cpu"
        case .network: return "network"
        case .displayConsole: return "display"
        case .summary: return "checklist"
        }
    }
}
