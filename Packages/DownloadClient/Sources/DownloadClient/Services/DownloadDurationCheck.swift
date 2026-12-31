import AVFoundation

/// Detects a file that ends well before its item does. The server can end a
/// transcoded stream early, e.g. when the transcoder dies, and still report success.
enum DownloadDurationCheck {
    /// Finalizing has to fit into the background completion window.
    private static let readTimeout = Duration.seconds(5)

    /// `false` when either duration is unknown, so such files are accepted.
    static func isCutShort(fileURL: URL, runTimeTicks: Int64?) async -> Bool {
        guard let runTimeTicks, runTimeTicks > 0, let duration = await duration(of: fileURL) else { return false }
        let expected = Double(runTimeTicks) / 10_000_000
        return expected - duration > max(10, expected * 0.05)
    }

    private static func duration(of url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let timeout = Task {
            try await Task.sleep(for: readTimeout)
            asset.cancelLoading()
        }
        defer { timeout.cancel() }
        guard let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
        return duration.seconds
    }
}
