import Foundation

public extension DownloadManager {
    /// Resumes a download and returns once its transfer has reached the background session or
    /// failed, so a notification response can keep the app running until then.
    func retryDownload(_ downloadID: UUID, timeout: Duration = .seconds(20)) async throws {
        try await resumeDownload(downloadID)
        let deadline = ContinuousClock.now + timeout
        // The queue starts transfers on its own task, so watch the stored row.
        while ContinuousClock.now < deadline,
              let download = try await store.fetchDownload(id: downloadID),
              download.state == .pending || (download.state == .downloading && download.taskIdentifier == nil) {
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
