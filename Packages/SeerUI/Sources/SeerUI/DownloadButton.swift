import SwiftUI

/// The current state of a download for UI display
public enum DownloadButtonState: Sendable, Equatable {
    case notDownloaded
    case pending
    /// `progress` is `nil` when the total size is unknown.
    case downloading(progress: Double?, bytesDownloaded: Int64 = 0)
    case paused
    case waitingForWiFi
    case completed
    case failed
}

extension DownloadButtonState {
    /// A transfer of unknown size cannot resume, so pausing discards what it fetched.
    var pauseRestartsDownload: Bool {
        if case .downloading(progress: nil, _) = self {
            true
        } else {
            false
        }
    }

    var progressText: String {
        guard case let .downloading(progress, bytes) = self else { return "" }
        if let progress {
            return "\(Int(progress * 100))%"
        }
        return bytes > 0 ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : "Downloading"
    }

    var progressAccessibilityValue: String {
        guard case let .downloading(progress, bytes) = self else { return "" }
        if let progress {
            return "\(Int(progress * 100)) percent complete"
        }
        guard bytes > 0 else { return "Size unknown" }
        return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) downloaded"
    }
}

public extension View {
    /// Asks before pausing a download that would start over on resume.
    func pauseRestartWarning(isPresented: Binding<Bool>, onPause: @escaping () -> Void) -> some View {
        confirmationDialog("Pause Download?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Pause", role: .destructive, action: onPause)
            Button("Keep Downloading", role: .cancel) {}
        } message: {
            Text("This download cannot resume. It will start again from the beginning.")
        }
    }
}

/// A styled button for downloading media with progress indication
public struct DownloadButton: View {
    public let state: DownloadButtonState
    public let onDownload: () -> Void
    public let onPause: () -> Void
    public let onResume: () -> Void
    public let onCancel: () -> Void
    public let onDelete: () -> Void

    @State private var isConfirmingPause = false

    public init(
        state: DownloadButtonState,
        onDownload: @escaping () -> Void,
        onPause: @escaping () -> Void = {},
        onResume: @escaping () -> Void = {},
        onCancel: @escaping () -> Void = {},
        onDelete: @escaping () -> Void = {}
    ) {
        self.state = state
        self.onDownload = onDownload
        self.onPause = onPause
        self.onResume = onResume
        self.onCancel = onCancel
        self.onDelete = onDelete
    }

    public var body: some View {
        Button(action: primaryAction) {
            HStack {
                stateIcon
                Text(stateText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(backgroundColor)
            .foregroundStyle(foregroundColor)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .plainButtonStyleOnMac()
        .disabled(state == .pending || state == .waitingForWiFi)
        .contextMenu {
            contextMenuItems
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
        .pauseRestartWarning(isPresented: $isConfirmingPause) {
            // The transfer may have ended while the dialog was open
            if case .downloading = state {
                onPause()
            }
        }
    }

    private func requestPause() {
        if state.pauseRestartsDownload {
            isConfirmingPause = true
        } else {
            onPause()
        }
    }

    private var primaryAction: () -> Void {
        switch state {
        case .notDownloaded:
            onDownload
        case .pending, .waitingForWiFi:
            {} // Disabled
        case .downloading:
            requestPause
        case .paused:
            onResume
        case .completed:
            onDelete
        case .failed:
            onDownload // Retry
        }
    }

    @ViewBuilder
    private var stateIcon: some View {
        switch state {
        case .notDownloaded:
            Image(systemName: "arrow.down.circle")
        case .pending:
            ProgressView()
                .tint(foregroundColor)
        case let .downloading(progress?, _):
            ZStack {
                Circle()
                    .stroke(lineWidth: 2)
                    .opacity(0.3)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 20, height: 20)
        case .downloading:
            ProgressView()
                .tint(foregroundColor)
        case .paused:
            Image(systemName: "pause.circle")
        case .waitingForWiFi:
            Image(systemName: "wifi.exclamationmark")
        case .completed:
            Image(systemName: "checkmark.circle.fill")
        case .failed:
            Image(systemName: "exclamationmark.circle")
        }
    }

    private var stateText: String {
        switch state {
        case .notDownloaded:
            "Download"
        case .pending:
            "Waiting..."
        case .downloading:
            state.progressText
        case .paused:
            "Paused"
        case .waitingForWiFi:
            "Waiting for WiFi"
        case .completed:
            "Downloaded"
        case .failed:
            "Retry"
        }
    }

    private var backgroundColor: Color {
        switch state {
        case .notDownloaded:
            .accentColor
        case .pending, .downloading, .paused:
            .secondary.opacity(0.2)
        case .waitingForWiFi:
            .orange.opacity(0.2)
        case .completed:
            .green.opacity(0.2)
        case .failed:
            .red.opacity(0.2)
        }
    }

    private var foregroundColor: Color {
        switch state {
        case .notDownloaded:
            .white
        case .pending, .downloading, .paused:
            .primary
        case .waitingForWiFi:
            .orange
        case .completed:
            .green
        case .failed:
            .red
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        switch state {
        case .notDownloaded:
            EmptyView()
        case .pending, .waitingForWiFi:
            Button("Cancel", role: .destructive, action: onCancel)
        case .downloading:
            Button("Pause", action: requestPause)
            Button("Cancel", role: .destructive, action: onCancel)
        case .paused:
            Button("Resume", action: onResume)
            Button("Cancel", role: .destructive, action: onCancel)
        case .completed:
            Button("Delete Download", role: .destructive, action: onDelete)
        case .failed:
            Button("Retry", action: onDownload)
            Button("Dismiss", role: .destructive, action: onCancel)
        }
    }

    private var accessibilityLabel: String {
        switch state {
        case .notDownloaded:
            "Download"
        case .pending:
            "Download pending"
        case .downloading:
            "Downloading"
        case .paused:
            "Download paused"
        case .waitingForWiFi:
            "Waiting for WiFi"
        case .completed:
            "Downloaded"
        case .failed:
            "Download failed"
        }
    }

    private var accessibilityValue: String {
        switch state {
        case .notDownloaded:
            "Not downloaded"
        case .pending:
            "Waiting to start"
        case .downloading:
            state.progressAccessibilityValue
        case .paused:
            "Tap to resume"
        case .waitingForWiFi:
            "Will resume on WiFi"
        case .completed:
            "Ready to watch offline"
        case .failed:
            "Tap to retry"
        }
    }

    private var accessibilityHint: String {
        switch state {
        case .notDownloaded:
            "Double tap to start download"
        case .pending, .waitingForWiFi:
            "Long press for options"
        case .downloading:
            "Double tap to pause, long press for more options"
        case .paused:
            "Double tap to resume, long press for more options"
        case .completed:
            "Double tap to delete, long press for options"
        case .failed:
            "Double tap to retry, long press to dismiss"
        }
    }
}

/// A compact download button for use in list rows
public struct CompactDownloadButton: View {
    public let state: DownloadButtonState
    public let onDownload: () -> Void
    public let onCancel: () -> Void

    @State private var isConfirmingPause = false

    public init(
        state: DownloadButtonState,
        onTap: @escaping () -> Void
    ) {
        self.state = state
        onDownload = onTap
        onCancel = {}
    }

    public init(
        state: DownloadButtonState,
        onDownload: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.state = state
        self.onDownload = onDownload
        self.onCancel = onCancel
    }

    public var body: some View {
        Button(action: performAction) {
            stateIcon
                .font(.title2)
                .foregroundStyle(iconColor)
        }
        .buttonStyle(.plain)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
        .pauseRestartWarning(isPresented: $isConfirmingPause) {
            // Only a running transfer pauses; on a queued one `onCancel` removes it
            if case .downloading = state {
                onCancel()
            }
        }
    }

    /// In-flight states call `onCancel`, which pauses a running download and
    /// removes a queued one; the remaining states start or resume. A completed
    /// download does nothing here: deleting is the full-size button's job,
    /// where it is confirmed first.
    public func performAction() {
        switch state {
        case .downloading where state.pauseRestartsDownload:
            isConfirmingPause = true
        case .downloading, .pending, .waitingForWiFi:
            onCancel()
        case .notDownloaded, .failed, .paused:
            onDownload()
        case .completed:
            break
        }
    }

    @ViewBuilder
    private var stateIcon: some View {
        switch state {
        case .notDownloaded:
            Image(systemName: "arrow.down.circle")
        case .pending:
            ProgressView()
        case let .downloading(progress?, _):
            ZStack {
                Circle()
                    .stroke(lineWidth: 2.5)
                    .opacity(0.3)
                    .frame(width: 24, height: 24)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 24, height: 24)
                Image(systemName: "pause.fill")
                    .font(.caption2)
            }
        case .downloading:
            ZStack {
                ProgressView()
                Image(systemName: "pause.fill")
                    .font(.system(size: 8))
            }
        case .paused:
            Image(systemName: "pause.circle.fill")
        case .waitingForWiFi:
            Image(systemName: "wifi.exclamationmark.circle.fill")
        case .completed:
            Image(systemName: "checkmark.circle.fill")
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
        }
    }

    private var iconColor: Color {
        switch state {
        case .notDownloaded:
            .accentColor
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

    private var accessibilityLabel: String {
        switch state {
        case .notDownloaded:
            "Download"
        case .pending:
            "Download pending"
        case .downloading:
            "Downloading"
        case .paused:
            "Download paused"
        case .waitingForWiFi:
            "Waiting for WiFi"
        case .completed:
            "Downloaded"
        case .failed:
            "Download failed"
        }
    }

    private var accessibilityValue: String {
        switch state {
        case .notDownloaded:
            "Not downloaded"
        case .pending:
            "Waiting to start"
        case .downloading:
            state.progressAccessibilityValue
        case .paused:
            "Paused"
        case .waitingForWiFi:
            "Will resume on WiFi"
        case .completed:
            "Ready offline"
        case .failed:
            "Failed"
        }
    }

    private var accessibilityHint: String {
        switch state {
        case .notDownloaded:
            "Double tap to download"
        case .pending, .waitingForWiFi:
            "Double tap to cancel"
        case .downloading:
            "Double tap to pause"
        case .paused:
            "Double tap to resume"
        case .completed:
            ""
        case .failed:
            "Double tap to retry"
        }
    }
}

#Preview {
    VStack(spacing: 20) {
        DownloadButton(state: .notDownloaded, onDownload: {})
        DownloadButton(state: .pending, onDownload: {})
        DownloadButton(state: .downloading(progress: 0.45), onDownload: {})
        DownloadButton(state: .paused, onDownload: {})
        DownloadButton(state: .completed, onDownload: {})
        DownloadButton(state: .failed, onDownload: {})

        Divider()

        HStack(spacing: 30) {
            CompactDownloadButton(state: .notDownloaded, onDownload: {}, onCancel: {})
            CompactDownloadButton(state: .downloading(progress: 0.6), onDownload: {}, onCancel: {})
            CompactDownloadButton(state: .waitingForWiFi, onDownload: {}, onCancel: {})
            CompactDownloadButton(state: .completed, onDownload: {}, onCancel: {})
            CompactDownloadButton(state: .failed, onDownload: {}, onCancel: {})
        }
    }
    .padding()
}
