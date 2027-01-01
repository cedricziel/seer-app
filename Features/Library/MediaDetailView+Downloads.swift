import DownloadClient
import JellyfinClient
import NotificationClient
import SeerCore
import SeerUI
import SwiftUI

// MARK: - Download Methods Extension

extension MediaDetailView {
    // MARK: - Item Download Methods

    func startDownload() async {
        guard let manager = downloadManager
        else { return }

        await downloadFeedback.perform {
            try await manager.downloadItem(item, serverID: appState.activeServerKey ?? "default")
            notificationManager?.promptForPermission()
        }
    }

    func pauseDownload() async {
        guard let manager = downloadManager,
              let download = await manager.download(
                  forItemID: item.id,
                  serverID: appState.activeServerKey ?? "default"
              )
        else { return }

        await downloadFeedback.perform {
            try await manager.pauseDownload(download.id)
        }
    }

    func resumeDownload() async {
        guard let manager = downloadManager,
              let download = await manager.download(
                  forItemID: item.id,
                  serverID: appState.activeServerKey ?? "default"
              )
        else { return }

        await downloadFeedback.perform {
            try await manager.resumeDownload(download.id)
        }
    }

    func cancelDownload() async {
        guard let manager = downloadManager,
              let download = await manager.download(
                  forItemID: item.id,
                  serverID: appState.activeServerKey ?? "default"
              )
        else { return }

        await downloadFeedback.perform {
            try await manager.cancelDownload(download.id)
        }
    }

    func deleteDownload() async {
        guard let manager = downloadManager,
              let download = await manager.download(
                  forItemID: item.id,
                  serverID: appState.activeServerKey ?? "default"
              )
        else { return }

        await downloadFeedback.perform {
            try await manager.deleteDownload(download.id)
        }
    }

    // MARK: - Episode Download Methods

    func downloadEpisode(_ episode: MediaItem) async {
        guard let manager = downloadManager
        else { return }

        let serverID = appState.activeServerKey ?? "default"
        await downloadFeedback.perform {
            try await manager.downloadItem(episode, serverID: serverID)
            notificationManager?.promptForPermission()
        }
    }

    func stopEpisodeDownload(_ episode: MediaItem) async {
        guard let manager = downloadManager,
              let download = await manager.download(
                  forItemID: episode.id, serverID: appState.activeServerKey ?? "default"
              ) else { return }
        await downloadFeedback.perform {
            try await manager.stopDownload(download.id)
        }
    }

    func downloadSeason(episodes: [MediaItem]) async {
        for episode in episodes {
            await downloadEpisode(episode)
        }
    }

    /// Reads the live download, so views follow its progress and size.
    func downloadStateFor(itemID: String) -> DownloadButtonState {
        guard let manager = downloadManager
        else { return .notDownloaded }

        let serverID = appState.activeServerKey ?? "default"

        // Use O(1) dictionary lookup instead of linear search
        guard let download = manager.downloadSync(forItemID: itemID, serverID: serverID) else {
            return .notDownloaded
        }

        switch download.state {
        case .pending: return .pending
        case .downloading:
            return .downloading(progress: download.knownProgress, bytesDownloaded: download.bytesDownloaded)
        case .paused: return .paused
        case .waitingForWiFi: return .waitingForWiFi
        case .completed: return .completed
        case .failed: return .failed
        }
    }
}
