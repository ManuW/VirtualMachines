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
            VMEditorView(library: library, existingConfiguration: configuration) { _ in }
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
            Image(systemName: "desktopcomputer")
                .font(.system(size: 32))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(configuration.name)
                    .font(.title2)
                    .fontWeight(.semibold)
                HStack(spacing: 6) {
                    Circle()
                        .fill(runtime.state.statusColor)
                        .frame(width: 8, height: 8)
                    Text(runtime.state.displayName)
                        .foregroundStyle(.secondary)
                    Text("· \(configuration.cpuCount) CPU · \(VMFormat.bytes(configuration.memoryBytes)) · \(VMFormat.diskBytes(configuration.diskSizeBytes))")
                        .foregroundStyle(.secondary)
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
            return "Host Only"
        case .bridged:
            return "Bridged"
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
            if configuration.graphics.isEnabled && selectedTab != .display {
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
                if configuration.graphics.isEnabled {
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
            Section("General") {
                LabeledContent("Name", value: configuration.name)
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

            Section("Media") {
                if configuration.media.isEmpty {
                    Text("No media attached (booting from disk)")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(configuration.media) { media in
                        LabeledContent(media.kind == .iso ? "Installer ISO" : "Media") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(media.displayName)
                                Text(media.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    Text("After installation, edit the settings to remove the installer ISO so the virtual machine boots from its disk.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if configuration.networks.isEmpty {
                Section("Network") {
                    Text("No network interfaces")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(Array(configuration.networks.enumerated()), id: \.element.id) { index, network in
                    Section("Network Interface \(index + 1)") {
                        LabeledContent("Mode", value: networkModeLabel(network.mode))
                        if let interfaceIdentifier = network.interfaceIdentifier, network.mode == .bridged {
                            LabeledContent("Host Interface", value: interfaceIdentifier)
                        }
                        LabeledContent("MAC Address", value: network.macAddress)
                    }
                }
            }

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

            Section {
                Button("Delete Virtual Machine…", role: .destructive) {
                    onDelete()
                }
                .disabled(runtime.state.isActive)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var displayTab: some View {
        if !configuration.graphics.isEnabled {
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
        if !configuration.console.isEnabled {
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

private struct ConsoleView: View {
    let session: ConsoleSession
    let isRunning: Bool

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
        }
    }

    private func send() {
        guard !input.isEmpty else { return }
        session.send(input + "\n")
        input = ""
    }
}
