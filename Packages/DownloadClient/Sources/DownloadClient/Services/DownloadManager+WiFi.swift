import Foundation

// MARK: - WiFi-Only Downloads

public extension DownloadManager {
    /// Downloads waiting for WiFi
    var waitingForWiFiDownloads: [Download] {
        downloads.filter { $0.state == .waitingForWiFi }
    }

    /// Set WiFi-only downloads setting
    func setWiFiOnlyEnabled(_ enabled: Bool) async {
        guard wifiOnlyEnabled != enabled else { return }
        let wasPaused = await queue.queuePaused
        await queue.pauseQueue()
        wifiOnlyEnabled = enabled
        await queue.setWiFiOnlyEnabled(enabled)

        // Existing background requests retain their original cellular policy.
        await pauseDownloadsForWiFi()
        await resumeWiFiWaitingDownloads()
        if !wasPaused {
            await queue.resumeQueue()
        }
    }

    /// Whether WiFi-only downloads is enabled
    var isWiFiOnlyEnabled: Bool {
        wifiOnlyEnabled
    }

    /// Whether downloads are blocked waiting for WiFi
    var isBlockedByWiFiOnly: Bool {
        get async { await queue.isBlockedByWiFiOnly }
    }

    /// Pause active downloads and mark them as waiting for WiFi
    internal func pauseDownloadsForWiFi() async {
        startClaims.invalidateAll()
        let downloads = await (try? store.fetchAllDownloads()) ?? []
        for download in downloads where download.state == .downloading || download.state == .pending {
            startClaims.invalidate(download.id)
            let taskIdentifier = download.taskIdentifier
            try? await store.updateState(downloadID: download.id, state: .waitingForWiFi)
            if let taskIdentifier {
                sessionManager.unregisterTask(taskIdentifier)
                let resumeData = await sessionManager.cancelDownload(taskIdentifier: taskIdentifier)
                if let resumeData {
                    try? await store.updateResumeData(downloadID: download.id, resumeData: resumeData)
                }
            }
            await queue.dequeue(download.id)
        }

        await refresh()
    }

    /// Resume downloads that were waiting for WiFi, if the network and settings allow it
    internal func resumeWiFiWaitingDownloads() async {
        // Before `configure` there are no credentials to start a transfer with.
        guard serverURL != nil else { return }
        let isAllowedNetwork = await queue.allowsWiFiOnlyTransfers
        guard !wifiOnlyEnabled || isAllowedNetwork else { return }

        // Read from the store: `downloads` may not be loaded yet at launch.
        let downloadIDs = await (try? store.requeueDownloadsWaitingForWiFi(serverID: serverID)) ?? []
        for downloadID in downloadIDs {
            await queue.enqueue(downloadID)
        }

        await refresh()
    }

    /// Handle network status changes
    internal func handleNetworkStatusChanged(isConnected: Bool, allowsWiFiOnly: Bool) async {
        guard wifiOnlyEnabled else { return }

        if isConnected, allowsWiFiOnly {
            await resumeWiFiWaitingDownloads()
        } else if isConnected {
            // Blocked network such as cellular - pause downloads for WiFi
            await pauseDownloadsForWiFi()
        }
    }
}
