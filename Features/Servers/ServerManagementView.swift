import SeerCore
import SeerUI
import SwiftUI

/// Full-screen view for managing all server configurations
struct ServerManagementView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var serverToEdit: ServerConfiguration?
    @State private var showingAddServer = false
    @State private var serverToDelete: ServerConfiguration?
    @State private var additionalServersToDelete: [ServerConfiguration] = []
    @StateObject private var cloudKitStatus = CloudKitStatus()

    var body: some View {
        NavigationStack {
            List {
                // CloudKit Sync Status Section
                Section {
                    HStack {
                        Image(systemName: cloudKitStatus.statusIcon)
                            .foregroundStyle(cloudKitStatus.isSyncAvailable ? .green : .orange)
                            .font(.title2)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("iCloud Sync")
                                .font(.subheadline)
                                .fontWeight(.medium)

                            if cloudKitStatus.isChecking {
                                Text("Checking...")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(cloudKitStatus.statusDescription)
                                    .font(.caption)
                                    .foregroundStyle(cloudKitStatus.isSyncAvailable ? .green : .orange)
                            }

                            if let error = cloudKitStatus.errorMessage {
                                Text(error)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                        }

                        Spacer()

                        if !cloudKitStatus.isSyncAvailable, !cloudKitStatus.isChecking {
                            Button {
                                Task { await cloudKitStatus.checkStatus() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } header: {
                    Text("Sync Status")
                } footer: {
                    if !cloudKitStatus.isSyncAvailable, !cloudKitStatus.isChecking {
                        Text("Servers won't sync. Check Settings → Apple Account → iCloud → Apps Using iCloud.")
                    } else if cloudKitStatus.isSyncAvailable {
                        Text("\(appState.sortedConfigurations.count) server(s) synced via iCloud")
                    }
                }

                ForEach(appState.sortedConfigurations) { config in
                    ServerManagementRow(
                        config: config,
                        isActive: config.id == appState.activeServerID,
                        onEdit: {
                            serverToEdit = config
                        }
                    )
                }
                .onDelete(perform: deleteServers)

                Section {
                    Text("Swipe left on a server to delete")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Manage Servers")
            #if !os(tvOS)
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
            #endif
                .toolbar {
                    // `.cancellationAction` / `.primaryAction` (rather than
                    // `.topBarLeading` / `.topBarTrailing`, neither of which
                    // exists on tvOS) keep this screen reachable from
                    // `ServerSwitcherView`'s tvOS branch while still rendering
                    // in the same leading/trailing bar positions on iOS.
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingAddServer = true
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                }
                .sheet(item: $serverToEdit) { config in
                    ServerEditView(config: config)
                }
                .sheet(isPresented: $showingAddServer) {
                    AddServerView()
                }
                .alert(
                    "Delete Server?",
                    isPresented: .init(
                        get: { serverToDelete != nil },
                        set: {
                            if !$0 {
                                serverToDelete = nil
                                additionalServersToDelete = []
                            }
                        }
                    )
                ) {
                    Button("Cancel", role: .cancel) {
                        serverToDelete = nil
                        additionalServersToDelete = []
                    }
                    Button("Delete", role: .destructive) {
                        let targets = ([serverToDelete].compactMap(\.self)) + additionalServersToDelete
                        for server in targets {
                            appState.deleteServer(server)
                        }
                        serverToDelete = nil
                        additionalServersToDelete = []
                    }
                } message: {
                    if let server = serverToDelete {
                        if additionalServersToDelete.isEmpty {
                            Text(
                                "Are you sure you want to delete \"\(server.name)\"? "
                                    + "This removes its stored credentials, offline cache and downloads."
                            )
                        } else {
                            Text(
                                "Are you sure you want to delete \(additionalServersToDelete.count + 1) servers? "
                                    + "This will remove their stored credentials and downloads."
                            )
                        }
                    }
                }
                .task {
                    await cloudKitStatus.checkStatus()
                }
        }
    }

    private func deleteServers(at offsets: IndexSet) {
        let sorted = appState.sortedConfigurations
        let targets = offsets.compactMap { index in
            sorted.indices.contains(index) ? sorted[index] : nil
        }
        guard let first = targets.first else { return }
        serverToDelete = first
        additionalServersToDelete = Array(targets.dropFirst())
    }
}

/// Row view for server management list
private struct ServerManagementRow: View {
    let config: ServerConfiguration
    let isActive: Bool
    let onEdit: () -> Void

    private var lastUsedText: String {
        guard let lastUsed = config.lastUsed else {
            return "Never used"
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "Used \(formatter.localizedString(for: lastUsed, relativeTo: Date()))"
    }

    var body: some View {
        HStack(spacing: 12) {
            ServerAvatar(emoji: config.emoji, size: 44)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(config.name)
                        .font(.body)
                        .fontWeight(.medium)

                    if isActive {
                        Text("Active")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.tint.opacity(0.2))
                            .foregroundStyle(.tint)
                            .clipShape(Capsule())
                    }
                }

                Text(config.jellyfinHost)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    if config.hasJellyseerr {
                        Label("Jellyseerr", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    } else {
                        Label("No Jellyseerr", systemImage: "xmark.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Text("•")
                        .foregroundStyle(.secondary)

                    Text(lastUsedText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                onEdit()
            } label: {
                Text("Edit")
                    .font(.subheadline)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    ServerManagementView()
        .environmentObject(AppState())
}
