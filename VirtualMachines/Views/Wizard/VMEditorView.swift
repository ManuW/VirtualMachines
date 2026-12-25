//
//  VMEditorView.swift
//  VirtualMachines
//

import SwiftUI
import Virtualization

struct VMEditorView: View {
    let library: VMLibrary
    let existingConfiguration: VMConfiguration?
    let onSaved: (VMConfiguration) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: VMConfiguration
    @State private var currentStep: EditorStep = .general
    @State private var errorMessage: String?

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
        } else {
            let gigabyte: UInt64 = 1_073_741_824
            let minimumGiB = max(1, Int((VMLibrary.minimumMemoryBytes + gigabyte - 1) / gigabyte))
            let maximumGiB = min(1024, Int(VMLibrary.maximumMemoryBytes / gigabyte))
            let memoryGiB = min(max(4, minimumGiB), maximumGiB)
            let defaultCPU = max(VMLibrary.minimumCPUCount, min(4, VMLibrary.maximumCPUCount))
            _draft = State(initialValue: VMConfiguration(
                name: "",
                cpuCount: defaultCPU,
                memoryBytes: UInt64(memoryGiB) * gigabyte,
                diskSizeBytes: 32 * gigabyte,
                media: []
            ))
        }
    }

    private var memoryRange: ClosedRange<Int> {
        let minimumGiB = max(1, Int((VMLibrary.minimumMemoryBytes + gigabyte - 1) / gigabyte))
        let maximumGiB = min(1024, Int(VMLibrary.maximumMemoryBytes / gigabyte))
        return minimumGiB...maximumGiB
    }

    private var validationError: String? {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            return "Please enter a name for the virtual machine."
        }

        if library.configurations.contains(where: { $0.id != draft.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            return "A virtual machine named “\(name)” already exists."
        }

        if !isEditing && draft.media.isEmpty {
            return "Please select a Linux installer ISO."
        }

        for media in draft.media where !FileManager.default.fileExists(atPath: media.path) {
            return "The media file could not be found at \(media.path)."
        }

        if draft.cpuCount < VMLibrary.minimumCPUCount || draft.cpuCount > VMLibrary.maximumCPUCount {
            return "The CPU count must be between \(VMLibrary.minimumCPUCount) and \(VMLibrary.maximumCPUCount)."
        }

        if draft.memoryBytes < VMLibrary.minimumMemoryBytes || draft.memoryBytes > VMLibrary.maximumMemoryBytes {
            return "The memory size is outside the supported range."
        }

        if !isEditing && (draft.diskSizeBytes < gigabyte || draft.diskSizeBytes % 512 != 0) {
            return "The disk size must be at least 1 GB and a multiple of 512 bytes."
        }

        var macAddresses: Set<String> = []
        for network in draft.networks {
            guard let macAddress = VZMACAddress(string: network.macAddress) else {
                return "The MAC address “\(network.macAddress)” is invalid."
            }
            guard macAddresses.insert(macAddress.string.lowercased()).inserted else {
                return "The MAC address “\(network.macAddress)” is assigned to more than one network interface."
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

        if draft.graphics.isEnabled {
            if draft.graphics.widthInPixels < 640 || draft.graphics.widthInPixels > 7680 ||
                draft.graphics.heightInPixels < 480 || draft.graphics.heightInPixels > 4320 {
                return "The display resolution is outside the supported range."
            }
        }

        var shareNames: Set<String> = []
        for share in draft.shares {
            let shareName = share.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if shareName.isEmpty {
                return "Every shared directory needs a name."
            }
            do {
                try VZMultipleDirectoryShare.validateName(shareName)
            } catch {
                return "The shared directory name “\(shareName)” is invalid."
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

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                List(selection: Binding(
                    get: { currentStep },
                    set: { if let step = $0 { currentStep = step } }
                )) {
                    ForEach(EditorStep.allCases) { step in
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
            .navigationTitle(isEditing ? "Edit Virtual Machine" : "New Virtual Machine")
        }
        .frame(width: 780, height: 620)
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
                .disabled(validationError != nil)
            } else {
                Button("Back") {
                    previousStep()
                }
                .disabled(currentStep == .general)

                if currentStep == .summary {
                    Button("Create") {
                        save()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationError != nil)
                } else {
                    Button("Next") {
                        nextStep()
                    }
                    .keyboardShortcut(.defaultAction)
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
        case .graphicsInput:
            graphicsInputStep
        case .audio:
            audioStep
        case .consoleSerial:
            consoleSerialStep
        case .usbAdvanced:
            usbAdvancedStep
        case .summary:
            summaryStep
        }
    }

    private var generalMediaStep: some View {
        Group {
            Section("General") {
                TextField("Name", text: $draft.name, prompt: Text("Linux VM"))
            }

            Section("Media") {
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
            }

            Section {
                Text(isEditing && draft.media.isEmpty
                     ? "No ISO attached. The virtual machine boots from its disk via EFI."
                     : "The virtual machine boots from the installer ISO via EFI. After installation, remove the ISO so it boots from the disk.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hardwareStep: some View {
        Group {
            Section("Processor & Memory") {
                Stepper(
                    "CPU Cores: \(draft.cpuCount)",
                    value: $draft.cpuCount,
                    in: VMLibrary.minimumCPUCount...VMLibrary.maximumCPUCount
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

            Section("Storage") {
                if isEditing {
                    LabeledContent("Disk Size", value: VMFormat.diskBytes(draft.diskSizeBytes))
                    Text("The disk size cannot be changed after the virtual machine has been created.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Stepper(
                        "Disk Size: \(Int(draft.diskSizeBytes / gigabyte)) GB",
                        value: Binding(
                            get: { Int(draft.diskSizeBytes / gigabyte) },
                            set: { draft.diskSizeBytes = UInt64($0) * gigabyte }
                        ),
                        in: 1...1024
                    )
                    Text("The disk image is created as a sparse file and grows as data is written.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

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
                            Text("Optional override for the vmnetd control socket path.")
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
                    Text("Add one interface per network. NAT shares the Mac's internet connection. Host-Only, Shared, and Bridged attach to a running vmnetd network and require vmnetd to be started first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var graphicsInputStep: some View {
        Group {
            Section("Graphics") {
                Toggle("Enable Graphics", isOn: $draft.graphics.isEnabled)

                if draft.graphics.isEnabled {
                    Toggle("Resize Automatically with Window", isOn: $draft.graphics.automaticallyReconfiguresDisplay)
                    Text("When enabled, the guest display resolution follows the size of the Display view when the guest supports dynamic resolution changes through virtio-gpu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker(
                        draft.graphics.automaticallyReconfiguresDisplay ? "Initial Resolution Preset" : "Resolution Preset",
                        selection: resolutionPresetBinding
                    ) {
                        ForEach(Self.resolutionPresets) { preset in
                            Text(preset.label).tag(preset.id)
                        }
                        Text("Custom").tag("custom")
                    }

                    LabeledContent(draft.graphics.automaticallyReconfiguresDisplay ? "Initial Resolution" : "Resolution") {
                        HStack(spacing: 6) {
                            Text("Width")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            TextField("", value: $draft.graphics.widthInPixels, format: .number)
                                .frame(width: 80)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(1)
                                .accessibilityLabel("Width")
                            Text("px")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            Text("Height")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            TextField("", value: $draft.graphics.heightInPixels, format: .number)
                                .frame(width: 80)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(1)
                                .accessibilityLabel("Height")
                            Text("px")
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(draft.graphics.automaticallyReconfiguresDisplay
                         ? "Starting resolution for the guest. The display view resizes it automatically when the guest supports it."
                         : "Fixed resolution for the guest display.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Input") {
                Toggle("Keyboard", isOn: $draft.input.keyboardEnabled)
                Toggle("Pointing Device", isOn: $draft.input.pointingDeviceEnabled)
                Text("Input devices are used by the graphical display in the Display tab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var audioStep: some View {
        Section("Audio") {
            Toggle("Audio Output", isOn: $draft.audio.outputEnabled)
            Toggle("Audio Input", isOn: $draft.audio.inputEnabled)
            Text("Audio input requires microphone access for the app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var consoleSerialStep: some View {
        Group {
            Section("Console") {
                Toggle("Enable Console Device", isOn: $draft.console.isEnabled)
                Text("Connects the guest's virtio console to the Console tab in the app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Serial") {
                Toggle("Enable Serial Log", isOn: $draft.serial.isEnabled)
                Text("Writes serial output to console.log in the virtual machine folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var usbAdvancedStep: some View {
        Group {
            Section("USB & Sockets") {
                Toggle("USB Controller (XHCI)", isOn: $draft.usb.xhciEnabled)
                Toggle("Virtio Socket Device", isOn: $draft.socketDevice.isEnabled)
            }

            Section("Shared Directories") {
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

                Text("Mount shared directories in the guest with: mount -t virtiofs \(VZConfigurationBuilder.shareTag) /mnt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var summaryStep: some View {
        Group {
            Section("General & Media") {
                LabeledContent("Name", value: draft.name)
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
                LabeledContent("Disk Size", value: VMFormat.diskBytes(draft.diskSizeBytes))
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

            Section("Devices") {
                LabeledContent("Graphics", value: draft.graphics.isEnabled ? "\(draft.graphics.widthInPixels) × \(draft.graphics.heightInPixels)" : "Disabled")
                if draft.graphics.isEnabled {
                    LabeledContent("Auto Resize", value: draft.graphics.automaticallyReconfiguresDisplay ? "Enabled" : "Disabled")
                }
                LabeledContent("Keyboard", value: draft.input.keyboardEnabled ? "Enabled" : "Disabled")
                LabeledContent("Pointing Device", value: draft.input.pointingDeviceEnabled ? "Enabled" : "Disabled")
                LabeledContent("Audio Output", value: draft.audio.outputEnabled ? "Enabled" : "Disabled")
                LabeledContent("Audio Input", value: draft.audio.inputEnabled ? "Enabled" : "Disabled")
                LabeledContent("Console", value: draft.console.isEnabled ? "Enabled" : "Disabled")
                LabeledContent("Serial Log", value: draft.serial.isEnabled ? "Enabled" : "Disabled")
                LabeledContent("USB Controller", value: draft.usb.xhciEnabled ? "Enabled" : "Disabled")
                LabeledContent("Socket Device", value: draft.socketDevice.isEnabled ? "Enabled" : "Disabled")
                LabeledContent("Shared Directories", value: draft.shares.isEmpty ? "None" : "\(draft.shares.count)")
            }
        }
    }

    private struct DisplayPreset: Identifiable, Hashable {
        let id: String
        let width: Int
        let height: Int

        var label: String {
            "\(width) × \(height)"
        }
    }

    private static let resolutionPresets: [DisplayPreset] = [
        DisplayPreset(id: "1280x720", width: 1280, height: 720),
        DisplayPreset(id: "1280x800", width: 1280, height: 800),
        DisplayPreset(id: "1280x1024", width: 1280, height: 1024),
        DisplayPreset(id: "1440x900", width: 1440, height: 900),
        DisplayPreset(id: "1600x900", width: 1600, height: 900),
        DisplayPreset(id: "1920x1080", width: 1920, height: 1080),
        DisplayPreset(id: "1920x1200", width: 1920, height: 1200),
        DisplayPreset(id: "2560x1440", width: 2560, height: 1440),
        DisplayPreset(id: "2560x1600", width: 2560, height: 1600),
        DisplayPreset(id: "3840x2160", width: 3840, height: 2160)
    ]

    private var selectedResolutionPresetID: String? {
        Self.resolutionPresets.first {
            $0.width == draft.graphics.widthInPixels && $0.height == draft.graphics.heightInPixels
        }?.id
    }

    private var resolutionPresetBinding: Binding<String> {
        Binding(
            get: { selectedResolutionPresetID ?? "custom" },
            set: { identifier in
                guard let preset = Self.resolutionPresets.first(where: { $0.id == identifier }) else { return }
                draft.graphics.widthInPixels = preset.width
                draft.graphics.heightInPixels = preset.height
            }
        )
    }

    private func networkNumber(for network: NetworkConfiguration) -> Int {
        (draft.networks.firstIndex(where: { $0.id == network.id }) ?? 0) + 1
    }

    private func networkSummary(_ network: NetworkConfiguration) -> String {
        switch network.mode {
        case .nat:
            return "NAT · \(network.macAddress)"
        case .hostOnly:
            return "Host-Only (vmnetd: \(network.vmnetdNetworkName)) · \(network.macAddress)"
        case .shared:
            return "Shared (vmnetd: \(network.vmnetdNetworkName)) · \(network.macAddress)"
        case .bridged:
            return "Bridged (vmnetd: \(network.vmnetdNetworkName)) · \(network.macAddress)"
        }
    }

    private func networkModeDescription(_ mode: NetworkMode) -> String {
        switch mode {
        case .nat:
            return "Shares the Mac's internet connection. No daemon required."
        case .hostOnly:
            return "Private network between the VMs and the host, with DHCP from vmnetd."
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
        guard let index = EditorStep.allCases.firstIndex(of: currentStep),
              index + 1 < EditorStep.allCases.count else { return }
        currentStep = EditorStep.allCases[index + 1]
    }

    private func previousStep() {
        guard let index = EditorStep.allCases.firstIndex(of: currentStep),
              index > 0 else { return }
        currentStep = EditorStep.allCases[index - 1]
    }

    private func save() {
        do {
            let saved: VMConfiguration
            if isEditing {
                try library.update(draft)
                saved = library.configurations.first(where: { $0.id == draft.id }) ?? draft
            } else {
                saved = try library.create(configuration: draft)
            }
            onSaved(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private enum EditorStep: String, CaseIterable, Identifiable {
    case general
    case hardware
    case network
    case graphicsInput
    case audio
    case consoleSerial
    case usbAdvanced
    case summary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General & Media"
        case .hardware: return "Hardware"
        case .network: return "Network"
        case .graphicsInput: return "Graphics & Input"
        case .audio: return "Audio"
        case .consoleSerial: return "Console & Serial"
        case .usbAdvanced: return "USB & Advanced"
        case .summary: return "Summary"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "doc.text"
        case .hardware: return "cpu"
        case .network: return "network"
        case .graphicsInput: return "display"
        case .audio: return "speaker.wave.2"
        case .consoleSerial: return "terminal"
        case .usbAdvanced: return "externaldrive"
        case .summary: return "checklist"
        }
    }
}
