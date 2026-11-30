import DownloadClient
import SeerCore
import SeerUI
import SwiftUI

/// Main view for displaying and managing downloaded media
struct DownloadsView: View {
    @Environment(DownloadManager.self) private var downloadManager: DownloadManager?

    @EnvironmentObject private var appState: AppState

    var onBrowseLibrary: (() -> Void)?

    @State private var downloadFeedback = DownloadActionFeedback()
    @State private var selectedDownload: DownloadPlaybackDestination?

    var body: some View {
        NavigationStack {
            Group {
                if let manager = downloadManager {
                    downloadsList(manager: manager)
                } else {
                    LoadingView(message: "Loading downloads...")
                }
            }
            .navigationTitle("Downloads")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    SettingsButton()
                }
            }
        }
        .downloadErrorAlert(downloadFeedback)
        .playerCover(item: $selectedDownload) { destination in
            #if os(tvOS)
                TVPlayerView(
                    item: destination.item,
                    appState: appState,
                    startPositionTicks: destination.startPositionTicks,
                    downloadServerID: destination.serverID,
                    onDismiss: { selectedDownload = nil }
                )
            #else
                VideoPlayerView(
                    item: destination.item,
                    appState: appState,
                    startPositionTicks: destination.startPositionTicks,
                    downloadServerID: destination.serverID,
                    onPiPStart: { selectedDownload = nil }
                )
            #endif
        }
    }

    @ViewBuilder
    private func downloadsList(manager: DownloadManager) -> some View {
        if manager.downloads.isEmpty {
            emptyState
        } else {
            List {
                activeDownloadsSection(manager: manager)
                waitingForWiFiSection(manager: manager)
                pendingDownloadsSection(manager: manager)
                pausedDownloadsSection(manager: manager)
                completedDownloadsSection(manager: manager)
                failedDownloadsSection(manager: manager)
                storageInfoSection(manager: manager)
            }
            .refreshable {
                await manager.refresh()
            }
        }
    }

    @ViewBuilder
    private func activeDownloadsSection(manager: DownloadManager) -> some View {
        if !manager.activeDownloads.isEmpty {
            Section("Downloading") {
                ForEach(manager.activeDownloads, id: \.id) { download in
                    DownloadRow(download: download, manager: manager)
                }
            }
        }
    }

    @ViewBuilder
    private func pendingDownloadsSection(manager: DownloadManager) -> some View {
        let pendingDownloads = manager.downloads.filter { $0.state == .pending }
        if !pendingDownloads.isEmpty {
            Section("Waiting") {
                ForEach(pendingDownloads, id: \.id) { download in
                    DownloadRow(download: download, manager: manager)
                }
            }
        }
    }

    @ViewBuilder
    private func waitingForWiFiSection(manager: DownloadManager) -> some View {
        if !manager.waitingForWiFiDownloads.isEmpty {
            Section {
                ForEach(manager.waitingForWiFiDownloads, id: \.id) { download in
                    DownloadRow(download: download, manager: manager)
                }
            } header: {
                Label("Waiting for WiFi", systemImage: "wifi.exclamationmark")
            } footer: {
                Text("These downloads will resume when connected to WiFi.")
            }
        }
    }

    @ViewBuilder
    private func pausedDownloadsSection(manager: DownloadManager) -> some View {
        let pausedDownloads = manager.downloads.filter { $0.state == .paused }
        if !pausedDownloads.isEmpty {
            Section("Paused") {
                ForEach(pausedDownloads, id: \.id) { download in
                    DownloadRow(download: download, manager: manager)
                }
            }
        }
    }

    @ViewBuilder
    private func completedDownloadsSection(manager: DownloadManager) -> some View {
        if !manager.completedDownloads.isEmpty {
            let movies = manager.completedDownloads.filter { $0.mediaType == "Movie" }
            let episodes = manager.completedDownloads.filter { $0.mediaType == "Episode" }

            if !movies.isEmpty {
                Section("Movies") {
                    ForEach(movies, id: \.id) { download in
                        playableDownloadRow(download, manager: manager)
                    }
                    .onDelete { indexSet in
                        deleteDownloads(at: indexSet, from: movies, manager: manager)
                    }
                }
            }

            if !episodes.isEmpty {
                let grouped = Dictionary(grouping: episodes) { $0.seriesName ?? "Unknown" }
                ForEach(grouped.keys.sorted(), id: \.self) { seriesName in
                    if let seriesEpisodes = grouped[seriesName] {
                        Section(seriesName) {
                            ForEach(seriesEpisodes, id: \.id) { download in
                                playableDownloadRow(download, manager: manager)
                            }
                            .onDelete { indexSet in
                                deleteDownloads(at: indexSet, from: seriesEpisodes, manager: manager)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func playableDownloadRow(_ download: Download, manager: DownloadManager) -> some View {
        if let destination = DownloadPlaybackDestination(download: download) {
            DownloadRow(download: download, manager: manager, onPlay: {
                selectedDownload = destination
            })
        } else {
            DownloadRow(download: download, manager: manager)
        }
    }

    @ViewBuilder
    private func failedDownloadsSection(manager: DownloadManager) -> some View {
        let failedDownloads = manager.downloads.filter { $0.state == .failed }
        if !failedDownloads.isEmpty {
            Section("Failed") {
                ForEach(failedDownloads, id: \.id) { download in
                    DownloadRow(download: download, manager: manager)
                }
                .onDelete { indexSet in
                    deleteDownloads(at: indexSet, from: failedDownloads, manager: manager)
                }
            }
        }
    }

    private func storageInfoSection(manager: DownloadManager) -> some View {
        Section {
            HStack {
                Text("Total Downloaded")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: manager.totalDownloadedSize, countStyle: .file))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Downloads", systemImage: "arrow.down.circle")
        } description: {
            Text("Open a movie or episode in Library and choose Download to watch it offline.")
        } actions: {
            if let onBrowseLibrary {
                Button("Browse Library", action: onBrowseLibrary)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func deleteDownloads(at indexSet: IndexSet, from downloads: [Download], manager: DownloadManager) {
        Task {
            for index in indexSet {
                await downloadFeedback.perform {
                    try await manager.deleteDownload(downloads[index].id)
                }
            }
        }
    }
}

/// Row view for a single download
struct DownloadRow: View {
    let download: Download
    let manager: DownloadManager
    var onPlay: (() -> Void)?
    var onShowInLibrary: (() -> Void)?

    @State private var downloadFeedback = DownloadActionFeedback()

    var body: some View {
        HStack(spacing: 12) {
            // Thumbnail
            if let imageURLString = download.primaryImageURL,
               let imageURL = URL(string: imageURLString) {
                PosterImage(url: imageURL, cornerRadius: 8)
                    .frame(width: 60, height: 90)
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 60, height: 90)
                    .overlay {
                        Image(systemName: download.mediaType == "Movie" ? "film" : "tv")
                            .foregroundStyle(.secondary)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(download.name)
                    .font(.headline)
                    .lineLimit(2)

                if let seriesName = download.seriesName,
                   let season = download.seasonNumber,
                   let episode = download.episodeNumber {
                    Text("\(seriesName) • S\(season)E\(episode)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text(download.state.displayName)
                        .font(.caption)
                        .foregroundStyle(stateColor)

                    if download.state == .completed {
                        Text("•")
                            .foregroundStyle(.secondary)
                        Text(download.formattedSize)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if download.state == .downloading {
                        Text("•")
                            .foregroundStyle(.secondary)
                        Text(download.formattedProgress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if download.state == .failed {
                    Text(failureReason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if download.state == .downloading {
                    ProgressView(value: download.progress)
                        .tint(.accentColor)
                }
            }

            Spacer()

            if download.state == .completed, let onPlay {
                Button(action: onPlay) {
                    Label("Play", systemImage: "play.fill")
                        .labelStyle(.iconOnly)
                    #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                    #endif
                }
                #if os(iOS)
                .buttonStyle(.borderless)
                #else
                .buttonStyle(.bordered)
                #endif
                .accessibilityLabel("Play \(download.displayTitle)")
                .accessibilityIdentifier("downloads.play.\(download.id.uuidString)")
            } else if download.state == .failed {
                Button("Retry", systemImage: "arrow.clockwise", action: handleDownloadAction)
                    .accessibilityLabel("Retry download for \(download.displayTitle)")
            } else {
                CompactDownloadButton(
                    state: buttonState,
                    onDownload: handleDownloadAction,
                    onCancel: handleCancelAction
                )
            }
        }
        .padding(.vertical, 4)
        .downloadErrorAlert(downloadFeedback)
        #if !os(tvOS)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    Task {
                        await downloadFeedback.perform {
                            try await manager.deleteDownload(download.id)
                        }
                    }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        #endif
            .contextMenu {
                downloadContextMenu
            }
    }

    @ViewBuilder
    private var downloadContextMenu: some View {
        // Play (completed only)
        if download.state == .completed, let onPlay {
            Button {
                onPlay()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
        }

        // Pause (downloading only)
        if download.state == .downloading {
            Button {
                Task {
                    await downloadFeedback.perform {
                        try await manager.pauseDownload(download.id)
                    }
                }
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
        }

        // Resume (paused only)
        if download.state == .paused {
            Button {
                Task {
                    await downloadFeedback.perform {
                        try await manager.resumeDownload(download.id)
                    }
                }
            } label: {
                Label("Resume", systemImage: "play.fill")
            }
        }

        // Retry (failed only)
        if download.state == .failed {
            Button {
                Task {
                    await downloadFeedback.perform {
                        try await manager.resumeDownload(download.id)
                    }
                }
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
        }

        // Cancel (pending, downloading, paused, or waiting for WiFi)
        if download.state == .pending || download.state == .downloading || download.state == .paused || download
            .state == .waitingForWiFi {
            Button(role: .destructive) {
                Task {
                    await downloadFeedback.perform {
                        try await manager.deleteDownload(download.id)
                    }
                }
            } label: {
                Label("Cancel", systemImage: "xmark.circle")
            }
        }

        // Show in Library
        if let onShowInLibrary {
            Divider()

            Button {
                onShowInLibrary()
            } label: {
                Label("Show in Library", systemImage: "folder")
            }
        }

        // Delete (all states)
        Divider()

        Button(role: .destructive) {
            Task {
                await downloadFeedback.perform {
                    try await manager.deleteDownload(download.id)
                }
            }
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private var failureReason: String {
        guard let reason = download.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty else { return "The download could not finish. Try again." }
        return reason
    }

    private var buttonState: DownloadButtonState {
        switch download.state {
        case .pending:
            .pending
        case .downloading:
            .downloading(progress: download.progress)
        case .paused:
            .paused
        case .waitingForWiFi:
            .waitingForWiFi
        case .completed:
            .completed
        case .failed:
            .failed
        }
    }

    private var stateColor: Color {
        switch download.state {
        case .pending, .downloading, .paused:
            .secondary
        case .waitingForWiFi:
            .orange
        case .completed:
            .green
        case .failed:
            .red
        }
    }

    private func handleDownloadAction() {
        Task {
            switch download.state {
            case .paused, .failed:
                await downloadFeedback.perform {
                    try await manager.resumeDownload(download.id)
                }
            default:
                break
            }
        }
    }

    private func handleCancelAction() {
        Task {
            switch download.state {
            case .downloading:
                await downloadFeedback.perform {
                    try await manager.pauseDownload(download.id)
                }
            case .pending, .waitingForWiFi:
                // Nothing is transferring yet: remove the queued item rather
                // than leaving a row that can never progress.
                await downloadFeedback.perform {
                    try await manager.cancelDownload(download.id)
                }
            default:
                break
            }
        }
    }
}

#Preview {
    DownloadsView()
}
