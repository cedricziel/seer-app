import Foundation

// MARK: - BackgroundSessionDelegate

extension DownloadManager: BackgroundSessionDelegate {
    public nonisolated func downloadDidProgress(
        taskIdentifier: Int,
        progress: Double,
        bytesWritten: Int64,
        totalBytes: Int64
    ) {
        Task { @MainActor [weak self] in
            guard let self, let downloadID = await resolveDownloadID(forTask: taskIdentifier) else { return }
            await recordProgress(
                downloadID: downloadID,
                progress: progress,
                bytesWritten: bytesWritten,
                totalBytes: totalBytes
            )
        }
    }

    /// Coalesces progress callbacks into at most two store writes per second.
    @MainActor
    func recordProgress(
        downloadID: UUID,
        progress: Double,
        bytesWritten: Int64,
        totalBytes: Int64
    ) async {
        // A delegate callback can arrive after finalization. Writing then would
        // reset a completed row's progress and byte count.
        guard let download = try? await store.fetchDownload(id: downloadID),
              download.state != .completed
        else { return }

        if var existing = progressCoalescers[downloadID] {
            existing.progress = progress
            existing.bytesWritten = bytesWritten
            existing.totalBytes = totalBytes
            progressCoalescers[downloadID] = existing
            return
        }

        progressCoalescers[downloadID] = ProgressCoalescer(
            progress: progress,
            bytesWritten: bytesWritten,
            totalBytes: totalBytes,
            flushTask: nil
        )

        let flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, let sample = progressCoalescers[downloadID] else { return }
            progressCoalescers[downloadID] = nil
            try? await store.updateProgress(
                downloadID: downloadID,
                progress: sample.progress,
                bytesDownloaded: sample.bytesWritten,
                totalBytes: sample.totalBytes
            )
            await refresh()
        }
        progressCoalescers[downloadID]?.flushTask = flushTask
    }

    /// Drops any pending progress sample when a download ends or is removed.
    @MainActor
    func clearProgressCoalescer(for downloadID: UUID) {
        progressCoalescers[downloadID]?.flushTask?.cancel()
        progressCoalescers[downloadID] = nil
    }

    public nonisolated func downloadDidComplete(taskIdentifier: Int, tempFileURL: URL) {
        let finished = sessionManager.beginEventWork()
        Task { @MainActor [weak self] in
            defer { finished() }
            guard let self else { return }
            let storedID = await resolveDownloadID(forTask: taskIdentifier)
            let restartedID = tasksAwaitingCompletion.removeValue(forKey: taskIdentifier)
            guard let downloadID = storedID ?? restartedID else {
                // Nothing in the store refers to this task; the file is orphaned.
                try? FileManager.default.removeItem(at: tempFileURL)
                return
            }
            await finalizeDownload(downloadID: downloadID, tempFileURL: tempFileURL)
        }
    }

    /// Resolve a URLSession task to a download. Prefers the session manager's
    /// in-memory map; falls back to the persisted `Download.taskIdentifier`,
    /// which is the only source of truth after a background relaunch.
    func resolveDownloadID(forTask taskIdentifier: Int) async -> UUID? {
        if let downloadID = sessionManager.downloadID(forTask: taskIdentifier) {
            return downloadID
        }
        guard let download = try? await store.fetchDownload(taskIdentifier: taskIdentifier) else {
            return nil
        }
        sessionManager.registerTask(taskIdentifier, forDownload: download.id)
        return download.id
    }

    /// Move a fully downloaded file from its pending location into permanent
    /// storage and mark the download completed. Shared by the live delegate
    /// path and the launch-time reconciliation in `requeuePendingDownloads`.
    func finalizeDownload(downloadID: UUID, tempFileURL: URL) async {
        // Claim before the first suspension so a concurrent caller sees it
        guard !finalizingDownloadIDs.contains(downloadID) else { return }
        // The size may only be in a sample that has not been written yet
        let sampledSize = progressCoalescers[downloadID]?.totalBytes ?? 0
        clearProgressCoalescer(for: downloadID)
        finalizingDownloadIDs.insert(downloadID)
        defer { finalizingDownloadIDs.remove(downloadID) }
        // A transfer being restarted for this row must not be installed anymore
        startClaims.invalidate(downloadID)
        // Reconciliation gets here without a session event of its own.
        let finished = sessionManager.beginEventWork()
        defer { finished() }

        guard let download = try? await store.fetchDownload(id: downloadID) else {
            // Clean up intermediate file if we can't process the download
            try? FileManager.default.removeItem(at: tempFileURL)
            return
        }
        guard download.state != .completed else {
            // Already finalized by another path; the parked file is a leftover
            try? FileManager.default.removeItem(at: tempFileURL)
            return
        }

        do {
            // Move file from intermediate location to permanent location
            let relativePath = try await storage.moveDownloadedFile(
                from: tempFileURL,
                serverID: download.serverID,
                mediaType: download.mediaType,
                itemID: download.itemID,
                fileName: "\(download.itemID).mp4"
            )

            let fileSize = try await storage.fileSize(relativePath: relativePath)
            try await rejectIncompleteFile(download, at: relativePath, size: fileSize, sampledSize: sampledSize)
            try await store.updateProgress(
                downloadID: downloadID, progress: 1, bytesDownloaded: fileSize, totalBytes: fileSize
            )

            // Update download record
            try await store.updateFilePath(downloadID: downloadID, relativePath: relativePath)
            let supersededTask = try await store.fetchDownload(id: downloadID)?.taskIdentifier
            try await store.updateState(downloadID: downloadID, state: .completed)
            await cancelSupersededTransfer(supersededTask)

            // Release the slot first: announcing can wait on a permission prompt
            await queue.dequeue(downloadID)
            await refresh()

            await notificationDelegate?.downloadDidComplete(
                downloadID: downloadID,
                title: download.displayTitle,
                serverID: download.serverID,
                isAutoDownload: false // Auto-download tracking to be added
            )
        } catch {
            // Clean up intermediate file on failure
            try? FileManager.default.removeItem(at: tempFileURL)

            let supersededTask = try? await store.fetchDownload(id: downloadID)?.taskIdentifier
            try? await store.updateState(
                downloadID: downloadID,
                state: .failed,
                errorMessage: error.localizedDescription
            )
            await cancelSupersededTransfer(supersededTask)

            await queue.dequeue(downloadID)
            await refresh()

            await notificationDelegate?.downloadDidFail(
                downloadID: downloadID,
                title: download.displayTitle,
                errorMessage: error.localizedDescription,
                serverID: download.serverID
            )
        }
    }

    /// With an announced size the transfer is already complete, so wrong runtime
    /// metadata must not fail it; only an empty file is rejected then.
    private func rejectIncompleteFile(
        _ download: Download, at relativePath: String, size: Int64, sampledSize: Int64
    ) async throws {
        var isCutShort = false
        if max(download.totalBytes, sampledSize) <= 0 {
            let fileURL = await storage.fullURL(forRelativePath: relativePath)
            isCutShort = await DownloadDurationCheck.isCutShort(
                fileURL: fileURL, runTimeTicks: download.runTimeTicks
            )
        }
        guard size == 0 || isCutShort else { return }
        try await storage.deleteFile(relativePath: relativePath)
        throw DownloadError.incompleteFile
    }

    /// Cancels the transfer a finished row still pointed at, so it cannot
    /// overwrite the result. A no-op when that is the task that just finished.
    private func cancelSupersededTransfer(_ taskIdentifier: Int?) async {
        guard let taskIdentifier else { return }
        sessionManager.unregisterTask(taskIdentifier)
        _ = await sessionManager.cancelDownload(taskIdentifier: taskIdentifier, saveResumeData: false)
    }

    public nonisolated func downloadDidFail(taskIdentifier: Int, error: Error, resumeData: Data?) {
        let finished = sessionManager.beginEventWork()
        Task { @MainActor [weak self] in
            defer { finished() }
            guard let self, let downloadID = await resolveDownloadID(forTask: taskIdentifier) else { return }

            var failed: Download?
            // Save resume data if available
            if let resumeData {
                try? await store.updateResumeData(downloadID: downloadID, resumeData: resumeData)
                try? await store.updateState(downloadID: downloadID, state: .paused)
            } else {
                // Get download info for notification
                failed = try? await store.fetchDownload(id: downloadID)

                try? await store.updateState(
                    downloadID: downloadID,
                    state: .failed,
                    errorMessage: error.localizedDescription
                )
            }

            await queue.markCompleted(downloadID)
            await refresh()

            // Only a failure without resume data is announced
            if let failed {
                await notificationDelegate?.downloadDidFail(
                    downloadID: downloadID,
                    title: failed.displayTitle,
                    errorMessage: error.localizedDescription,
                    serverID: failed.serverID
                )
            }
        }
    }

    public nonisolated func allTasksCompleted() {
        Task { @MainActor [weak self] in
            await self?.refresh()
        }
    }
}
