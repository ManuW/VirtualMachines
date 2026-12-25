//
//  VMListView.swift
//  VirtualMachines
//

import SwiftUI

struct VMListView: View {
    let library: VMLibrary

    @State private var selectedID: UUID?
    @State private var isShowingEngineChooser = false
    @State private var createEngine: VMEngine?
    @State private var configurationToDelete: VMConfiguration?
    @State private var errorMessage: String?

    private var selectedConfiguration: VMConfiguration? {
        library.configurations.first { $0.id == selectedID }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let selectedConfiguration {
                VMDetailView(configuration: selectedConfiguration, library: library) {
                    configurationToDelete = selectedConfiguration
                }
            } else {
                ContentUnavailableView(
                    "No Virtual Machine Selected",
                    systemImage: "desktopcomputer",
                    description: Text("Select a virtual machine from the sidebar or create a new one.")
                )
            }
        }
        .navigationTitle("Virtual Machines")
        .sheet(item: $createEngine) { engine in
            Group {
                switch engine {
                case .virtualization:
                    VMEditorView(library: library) { configuration in
                        selectedID = configuration.id
                    }
                case .qemu:
                    QEMUEditorView(library: library) { configuration in
                        selectedID = configuration.id
                    }
                }
            }
        }
        .confirmationDialog(
            "Choose Virtualization Engine",
            isPresented: $isShowingEngineChooser,
            titleVisibility: .visible
        ) {
            Button("Apple Virtualization") {
                createEngine = .virtualization
            }
            Button("QEMU") {
                createEngine = .qemu
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Select the engine for the new virtual machine. The engine cannot be changed later.")
        }
        .alert(
            "Delete Virtual Machine?",
            isPresented: Binding(
                get: { configurationToDelete != nil },
                set: { if !$0 { configurationToDelete = nil } }
            ),
            presenting: configurationToDelete
        ) { configuration in
            Button("Delete", role: .destructive) {
                delete(configuration)
            }
            Button("Cancel", role: .cancel) {}
        } message: { configuration in
            Text("“\(configuration.name)” and its disk image will be permanently deleted.")
        }
        .alert(
            "Error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            if let loadError = library.loadError {
                errorMessage = loadError
            }
        }
    }

    private var sidebar: some View {
        List(selection: $selectedID) {
            ForEach(library.configurations) { configuration in
                let runtime = library.runtime(for: configuration)
                VMRowView(configuration: configuration, runtime: runtime)
                    .tag(configuration.id)
                    .contextMenu {
                        Button("Delete…", role: .destructive) {
                            configurationToDelete = configuration
                        }
                        .disabled(runtime.state.isActive)
                    }
            }
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        .overlay {
            if library.configurations.isEmpty {
                ContentUnavailableView {
                    Label("No Virtual Machines", systemImage: "desktopcomputer")
                } description: {
                    Text("Create a virtual machine with Apple Virtualization or QEMU.")
                } actions: {
                    Button("New Virtual Machine…") {
                        isShowingEngineChooser = true
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isShowingEngineChooser = true
                } label: {
                    Label("New Virtual Machine", systemImage: "plus")
                }
                .help("Create a new virtual machine")
            }
        }
    }

    private func delete(_ configuration: VMConfiguration) {
        do {
            try library.delete(configuration)
            if selectedID == configuration.id {
                selectedID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct VMRowView: View {
    let configuration: VMConfiguration
    let runtime: VMRuntime

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: configuration.isQEMU ? "shippingbox" : "desktopcomputer")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(configuration.name)
                        .lineLimit(1)
                    EngineBadge(engine: configuration.engine)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Circle()
                .fill(runtime.state.statusColor)
                .frame(width: 8, height: 8)
                .help(runtime.state.displayName)
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        "\(configuration.cpuCount) CPU · \(VMFormat.bytes(configuration.memoryBytes)) · \(VMFormat.diskBytes(configuration.diskSizeBytes))"
    }
}
