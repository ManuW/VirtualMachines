//
//  VMDetailView.swift
//  VirtualMachines
//

import SwiftUI

struct VMDetailView: View {
    let configuration: VMConfiguration
    let library: VMLibrary
    let onDelete: () -> Void

    @State private var selectedTab: DetailTab = .overview
    @State private var isShowingEditor = false

    private enum DetailTab: Hashable {
        case overview
        case display
        case console
    }

    private var runtime: VMRuntime {
        library.runtime(for: configuration)
    }

    private var isGraphical: Bool {
        configuration.isQEMU
            ? configuration.qemu.displayMode == .graphical
            : configuration.graphics.isEnabled
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if runtime.state == .stopping {
                Divider()
                stoppingBanner
            }
            Divider()
            TabView(selection: $selectedTab) {
                overviewTab
                    .tabItem {
                        Label("Overview", systemImage: "info.circle")
                    }
                    .tag(DetailTab.overview)
                displayTab
                    .tabItem {
                        Label("Display", systemImage: "display")
                    }
                    .tag(DetailTab.display)
                consoleTab
                    .tabItem {
                        Label("Console", systemImage: "terminal")
                    }
                    .tag(DetailTab.console)
            }
        }
        .toolbar {
            toolbarContent
        }
        .sheet(isPresented: $isShowingEditor) {
            if configuration.isQEMU {
                QEMUEditorView(library: library, existingConfiguration: configuration) { _ in }
            } else {
                VMEditorView(library: library, existingConfiguration: configuration) { _ in }
            }
        }
        .alert(
            "Virtual Machine Error",
            isPresented: Binding(
                get: { runtime.state == .error && runtime.errorMessage != nil },
                set: { if !$0 { runtime.clearError() } }
            )
        ) {
            Button("OK", role: .cancel) {
                runtime.clearError()
            }
        } message: {
            Text(runtime.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: configuration.isQEMU ? "shippingbox" : "desktopcomputer")
                .font(.system(size: 32))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(configuration.name)
                        .font(.title2)
                        .fontWeight(.semibold)
                    EngineBadge(engine: configuration.engine)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(runtime.state.statusColor)
                        .frame(width: 8, height: 8)
                    Text(runtime.state.displayName)
                        .foregroundStyle(.secondary)
                    Text("· \(configuration.cpuCount) CPU · \(VMFormat.bytes(configuration.memoryBytes)) · \(VMFormat.diskBytes(configuration.diskSizeBytes))")
                        .foregroundStyle(.secondary)
                    if configuration.isQEMU {
                        Text("· \(configuration.qemu.architecture.shortName)")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func networkModeLabel(_ mode: NetworkMode) -> String {
        switch mode {
        case .nat:
            return "NAT"
        case .hostOnly:
            return "Host-Only (vmnetd)"
        case .shared:
            return "Shared (vmnetd)"
        case .bridged:
            return "Bridged (vmnetd)"
        }
    }

    private var stoppingBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "hourglass")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Waiting for the guest to shut down")
                    .font(.callout)
                    .fontWeight(.semibold)
                Text("Confirm the shutdown in the guest or force stop the virtual machine.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isGraphical && selectedTab != .display {
                Button("Show Display") {
                    selectedTab = .display
                }
            }
            Button("Force Stop") {
                runtime.forceStop()
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                isShowingEditor = true
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .disabled(runtime.state.isActive)
            .help("Edit the virtual machine settings")

            Button {
                runtime.start()
            } label: {
                Label("Start", systemImage: "play.fill")
            }
            .disabled(!runtime.canStart)
            .help("Start the virtual machine")

            Button {
                runtime.pause()
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .disabled(!runtime.canPause)
            .help("Pause the virtual machine")

            Button {
                runtime.resume()
            } label: {
                Label("Resume", systemImage: "play.fill")
            }
            .disabled(!runtime.canResume)
            .help("Resume the virtual machine")

            Button {
                if isGraphical {
                    selectedTab = .display
                }
                runtime.requestShutdown()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .disabled(!runtime.canRequestStop)
            .help("Request the guest to shut down")

            if runtime.canForceStop {
                Button {
                    runtime.forceStop()
                } label: {
                    Label("Force Stop", systemImage: "xmark.octagon.fill")
                }
                .help("Force stop the virtual machine")
            }
        }
    }

    private var overviewTab: some View {
        Form {
            if configuration.isQEMU {
                qemuOverviewSections
            } else {
                vzOverviewSections
            }
            deleteSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Overview (QEMU)

    private var qemuFirmwareLabel: String {
        if configuration.qemu.hasDirectKernelBoot {
            return "Direct kernel boot"
        }
        switch configuration.qemu.architecture {
        case .arm64:
            return "EDK2 UEFI"
        case .x86_64:
            return configuration.qemu.uefiEnabled ? "EDK2 UEFI" : "SeaBIOS"
        }
    }

    @ViewBuilder
    private var qemuOverviewSections: some View {
        Section("General") {
            LabeledContent("Name", value: configuration.name)
            LabeledContent("Engine", value: "QEMU")
            LabeledContent("Status", value: runtime.state.displayName)
            LabeledContent("Created", value: VMFormat.date(configuration.createdAt))
            LabeledContent("Storage Location", value: library.directoryURL(for: configuration).path)
            LabeledContent("QEMU Log", value: "qemu.log")
        }

        Section("Hardware") {
            LabeledContent("Architecture", value: configuration.qemu.architecture.displayName)
            LabeledContent("CPU Cores", value: "\(configuration.cpuCount)")
            LabeledContent("Memory", value: VMFormat.bytes(configuration.memoryBytes))
            LabeledContent("CPU Model", value: configuration.qemu.resolvedCPUModel)
            LabeledContent("Machine", value: configuration.qemu.resolvedMachine)
            LabeledContent("Acceleration", value: configuration.qemu.resolvedAcceleration.displayName)
            LabeledContent("Firmware", value: qemuFirmwareLabel)
            LabeledContent("Display", value: configuration.qemu.displayMode.displayName)
            LabeledContent("Network Adapter", value: configuration.qemu.nicModel.displayName)
            LabeledContent("Audio", value: configuration.qemu.audioEnabled ? "Enabled (CoreAudio)" : "Disabled")
            LabeledContent("USB Controller", value: configuration.qemu.usbEnabled ? "Enabled" : "Disabled")
            LabeledContent("RNG Device", value: configuration.qemu.rngEnabled ? "Enabled" : "Disabled")
            LabeledContent("Memory Balloon", value: configuration.qemu.balloonEnabled ? "Enabled" : "Disabled")
            LabeledContent("Boot Order", value: configuration.qemu.bootOrder.displayName)
        }

        Section("Disks") {
            if configuration.qemu.disks.isEmpty {
                Text("No disks attached")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(configuration.qemu.disks) { disk in
                    LabeledContent(disk.fileName) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(disk.bus.displayName) · \(disk.format.rawValue) · \(VMFormat.diskBytes(disk.sizeBytes))\(disk.readOnly ? " · read-only" : "")")
                            Text(library.directoryURL(for: configuration).appending(path: disk.fileName).path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }

        QEMUSnapshotsSection(
            configuration: configuration,
            directoryURL: library.directoryURL(for: configuration),
            isActive: runtime.state.isActive
        )

        mediaSection

        qemuNetworkSections

        if configuration.qemu.hasDirectKernelBoot {
            Section("Direct Kernel Boot") {
                LabeledContent("Kernel", value: configuration.qemu.trimmedKernelPath ?? "")
                if let initrd = configuration.qemu.trimmedInitrdPath {
                    LabeledContent("Initrd", value: initrd)
                }
                if let commandLine = configuration.qemu.trimmedKernelCommandLine {
                    LabeledContent("Command Line", value: commandLine)
                }
            }
        }

        if !configuration.shares.isEmpty {
            Section("Shared Directories") {
                ForEach(configuration.shares) { share in
                    LabeledContent(share.name) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(share.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Text(share.isReadOnly ? "Read-only" : "Read-write")
                                .font(.caption)
                        }
                    }
                }
            }
        }

        if !configuration.qemu.extraArguments.isEmpty {
            Section("Extra QEMU Arguments") {
                ForEach(Array(configuration.qemu.extraArguments.enumerated()), id: \.offset) { _, argument in
                    Text(argument)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - Overview (Apple Virtualization)

    @ViewBuilder
    private var vzOverviewSections: some View {
        Section("General") {
            LabeledContent("Name", value: configuration.name)
            LabeledContent("Engine", value: "Apple Virtualization")
            LabeledContent("Status", value: runtime.state.displayName)
            LabeledContent("Created", value: VMFormat.date(configuration.createdAt))
            LabeledContent("Boot", value: "EFI")
            LabeledContent("Storage Location", value: library.directoryURL(for: configuration).path)
        }

        Section("Hardware") {
            LabeledContent("CPU Cores", value: "\(configuration.cpuCount)")
            LabeledContent("Memory", value: VMFormat.bytes(configuration.memoryBytes))
            LabeledContent("Disk Size", value: VMFormat.diskBytes(configuration.diskSizeBytes))
        }

        mediaSection

        vzNetworkSections

        Section("Graphics & Input") {
            LabeledContent("Graphics", value: configuration.graphics.isEnabled ? "Enabled" : "Disabled")
            LabeledContent(
                configuration.graphics.automaticallyReconfiguresDisplay ? "Initial Resolution" : "Resolution",
                value: "\(configuration.graphics.widthInPixels) × \(configuration.graphics.heightInPixels)"
            )
            LabeledContent(
                "Auto Resize",
                value: configuration.graphics.automaticallyReconfiguresDisplay ? "Enabled" : "Disabled"
            )
            LabeledContent("Keyboard", value: configuration.input.keyboardEnabled ? "Enabled" : "Disabled")
            LabeledContent("Pointing Device", value: configuration.input.pointingDeviceEnabled ? "Enabled" : "Disabled")
        }

        Section("Devices") {
            LabeledContent("Audio Output", value: configuration.audio.outputEnabled ? "Enabled" : "Disabled")
            LabeledContent("Audio Input", value: configuration.audio.inputEnabled ? "Enabled" : "Disabled")
            LabeledContent("Console", value: configuration.console.isEnabled ? "Enabled" : "Disabled")
            LabeledContent("Serial Log", value: configuration.serial.isEnabled ? "Enabled" : "Disabled")
            LabeledContent("USB Controller", value: configuration.usb.xhciEnabled ? "Enabled" : "Disabled")
            LabeledContent("Socket Device", value: configuration.socketDevice.isEnabled ? "Enabled" : "Disabled")
            LabeledContent("Shared Directories", value: configuration.shares.isEmpty ? "None" : "\(configuration.shares.count)")
        }
    }

    @ViewBuilder
    private var mediaSection: some View {
        Section("Media") {
            if configuration.media.isEmpty {
                Text("No media attached (booting from disk)")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(configuration.media) { media in
                    LabeledContent(media.kind == .iso ? "CD-ROM / ISO" : "Media") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(media.displayName)
                            Text(media.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                Text(configuration.isQEMU
                     ? "The ISO is attached read-only. Remove it in the settings after installation so the guest boots from its disks."
                     : "After installation, edit the settings to remove the installer ISO so the virtual machine boots from its disk.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var vzNetworkSections: some View {
        if configuration.networks.isEmpty {
            Section("Network") {
                Text("No network interfaces")
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(Array(configuration.networks.enumerated()), id: \.element.id) { index, network in
                Section("Network Interface \(index + 1)") {
                    LabeledContent("Mode", value: networkModeLabel(network.mode))
                    if network.mode.usesVMNetd {
                        LabeledContent("vmnetd Network", value: network.vmnetdNetworkName)
                        LabeledContent("Control Socket", value: network.resolvedVMNetdControlSocketPath)
                    }
                    LabeledContent("MAC Address", value: network.macAddress)
                }
            }
        }
    }

    @ViewBuilder
    private var qemuNetworkSections: some View {
        if configuration.networks.isEmpty {
            Section("Network") {
                Text("No network interfaces")
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(Array(configuration.networks.enumerated()), id: \.element.id) { index, network in
                Section("Network Interface \(index + 1)") {
                    LabeledContent("Mode", value: networkModeLabel(network.mode))
                    if network.mode == .nat, let port = network.qemuHostForwardPort {
                        LabeledContent("SSH Forward", value: "127.0.0.1:\(port) → guest:22")
                    }
                    if network.mode.usesVMNetd {
                        LabeledContent("vmnetd Network", value: network.vmnetdNetworkName)
                        LabeledContent("Data Socket", value: network.resolvedVMNetdDataSocketPath)
                    }
                    LabeledContent("MAC Address", value: network.macAddress)
                }
            }
        }
    }

    @ViewBuilder
    private var deleteSection: some View {
        Section {
            Button("Delete Virtual Machine…", role: .destructive) {
                onDelete()
            }
            .disabled(runtime.state.isActive)
        }
    }

    // MARK: - Display & Console

    @ViewBuilder
    private var displayTab: some View {
        if configuration.isQEMU {
            if configuration.qemu.displayMode == .headless {
                ContentUnavailableView(
                    "Headless Virtual Machine",
                    systemImage: "display",
                    description: Text("This QEMU virtual machine runs without a graphical window. Use the Console tab for serial output — guests only appear there when configured for a serial console (e.g. Linux console=ttyS0 on x86_64, console=ttyAMA0 on ARM64, most BSDs comconsole, or cloud images). For other guests use SSH.")
                )
            } else if runtime.state.isActive {
                ContentUnavailableView(
                    "QEMU Display Window",
                    systemImage: "macwindow",
                    description: Text("QEMU opens its graphical display in its own window. If the window is hidden behind other apps, bring it to the front from the Dock or Window menu.")
                )
            } else {
                ContentUnavailableView {
                    Label("Virtual Machine Not Running", systemImage: "display")
                } description: {
                    Text("Start the virtual machine to open the QEMU display window.")
                } actions: {
                    Button("Start") {
                        runtime.start()
                    }
                    .disabled(!runtime.canStart)
                }
            }
        } else if !configuration.graphics.isEnabled {
            ContentUnavailableView(
                "Headless Virtual Machine",
                systemImage: "display",
                description: Text("Graphics are disabled for this virtual machine. Use the Console tab for text output.")
            )
        } else if let virtualMachine = runtime.virtualMachine {
            VMDisplayView(
                virtualMachine: virtualMachine,
                automaticallyReconfiguresDisplay: configuration.graphics.automaticallyReconfiguresDisplay
            )
        } else {
            ContentUnavailableView {
                Label("Virtual Machine Not Running", systemImage: "display")
            } description: {
                Text("Start the virtual machine to see its display.")
            } actions: {
                Button("Start") {
                    runtime.start()
                }
                .disabled(!runtime.canStart)
            }
        }
    }

    @ViewBuilder
    private var consoleTab: some View {
        if configuration.isQEMU {
            if let session = runtime.consoleSession {
                ConsoleView(
                    session: session,
                    isRunning: runtime.state == .running || runtime.state == .paused,
                    hint: "The serial console only receives output when the guest writes to its serial port (Linux: console=ttyS0 on x86_64 or console=ttyAMA0 on ARM64, most BSDs: comconsole, cloud images come preconfigured). Otherwise use SSH or the graphical display."
                )
            } else {
                ContentUnavailableView {
                    Label("Virtual Machine Not Running", systemImage: "terminal")
                } description: {
                    Text("Start the virtual machine to attach to its serial console. Serial output is available in every display mode.")
                } actions: {
                    Button("Start") {
                        runtime.start()
                    }
                    .disabled(!runtime.canStart)
                }
            }
        } else if !configuration.console.isEnabled {
            ContentUnavailableView(
                "Console Disabled",
                systemImage: "terminal",
                description: Text("Enable the console device in the virtual machine settings.")
            )
        } else if let session = runtime.consoleSession {
            ConsoleView(session: session, isRunning: runtime.state == .running || runtime.state == .paused)
        } else {
            ContentUnavailableView {
                Label("Virtual Machine Not Running", systemImage: "terminal")
            } description: {
                Text("Start the virtual machine to attach to its console. Serial output is written to console.log.")
            } actions: {
                Button("Start") {
                    runtime.start()
                }
                .disabled(!runtime.canStart)
            }
        }
    }
}

private struct QEMUSnapshotsSection: View {
    let configuration: VMConfiguration
    let directoryURL: URL
    let isActive: Bool

    @State private var snapshots: [QEMUSnapshot] = []
    @State private var newName = ""
    @State private var message: String?
    @State private var busy = false

    private var disk: QEMUDisk? {
        configuration.qemu.disks.first { $0.format == .qcow2 }
    }

    private var installation: QEMUInstallation? {
        try? QEMUInstallation.locate(for: configuration.qemu.architecture)
    }

    var body: some View {
        Section("Snapshots") {
            if let disk {
                if isActive {
                    Text("Stop the virtual machine to view or manage snapshots.")
                        .foregroundStyle(.secondary)
                } else if installation == nil {
                    Text("QEMU is not installed; snapshots are unavailable.")
                        .foregroundStyle(.secondary)
                } else {
                    if snapshots.isEmpty {
                        Text("No snapshots")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(snapshots) { snapshot in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(snapshot.tag)
                                        .font(.body.monospaced())
                                    Text("\(snapshot.date) · \(snapshot.vmSize)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") {
                                    Task { await restore(snapshot) }
                                }
                                .disabled(busy)
                                Button("Delete", role: .destructive) {
                                    Task { await delete(snapshot) }
                                }
                                .disabled(busy)
                            }
                        }
                    }

                    HStack {
                        TextField("Snapshot name", text: $newName)
                        Button("Create") {
                            Task { await create() }
                        }
                        .disabled(busy || !QEMUImageTools.isValidSnapshotName(newName.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }

                    if let message {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text("Snapshots are stored inside “\(disk.fileName)” using qemu-img. Restoring a snapshot reverts that disk to the saved state.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Snapshots require a qcow2 disk image.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            Task { await reload() }
        }
        .onChange(of: isActive) { _, _ in
            Task { await reload() }
        }
    }

    private func diskURL(_ disk: QEMUDisk) -> URL {
        directoryURL.appending(path: disk.fileName)
    }

    private func reload() async {
        guard !isActive, let disk, let installation else {
            snapshots = []
            message = nil
            return
        }
        do {
            snapshots = try await QEMUImageTools.listSnapshots(diskURL: diskURL(disk), installation: installation)
            message = nil
        } catch {
            snapshots = []
            message = error.localizedDescription
        }
    }

    private func create() async {
        guard let disk, let installation else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        defer { busy = false }
        do {
            try await QEMUImageTools.createSnapshot(named: name, diskURL: diskURL(disk), installation: installation)
            newName = ""
            await reload()
        } catch {
            message = error.localizedDescription
        }
    }

    private func restore(_ snapshot: QEMUSnapshot) async {
        guard let disk, let installation else { return }
        busy = true
        defer { busy = false }
        do {
            try await QEMUImageTools.applySnapshot(named: snapshot.tag, diskURL: diskURL(disk), installation: installation)
            await reload()
        } catch {
            message = error.localizedDescription
        }
    }

    private func delete(_ snapshot: QEMUSnapshot) async {
        guard let disk, let installation else { return }
        busy = true
        defer { busy = false }
        do {
            try await QEMUImageTools.deleteSnapshot(named: snapshot.tag, diskURL: diskURL(disk), installation: installation)
            await reload()
        } catch {
            message = error.localizedDescription
        }
    }
}

private struct ConsoleView: View {
    let session: ConsoleSession
    let isRunning: Bool
    var hint: String? = nil

    @State private var input = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(session.output.isEmpty ? "No console output yet." : session.output)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .id("console-bottom")
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: session.output) {
                    proxy.scrollTo("console-bottom", anchor: .bottom)
                }
            }

            Divider()

            HStack {
                TextField("Console input", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        send()
                    }
                Button("Send") {
                    send()
                }
                .disabled(!isRunning || input.isEmpty)
            }
            .padding(8)

            if let hint {
                Divider()
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
    }

    private func send() {
        guard !input.isEmpty else { return }
        session.send(input + "\n")
        input = ""
    }
}
