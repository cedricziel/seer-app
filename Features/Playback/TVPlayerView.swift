import AVKit
import DownloadClient
import JellyfinClient
import PlaybackClient
import SeerCore
import SwiftUI

#if os(tvOS)
    /// Native tvOS video player using AVPlayerViewController for Siri Remote support
    public struct TVPlayerView: View {
        @Environment(DownloadManager.self) private var downloadManager: DownloadManager?

        private let startPositionTicks: Int64
        private let onDismiss: () -> Void

        @State private var viewModel: VideoPlayerViewModel

        public init(
            item: MediaItem,
            appState: AppState,
            startPositionTicks: Int64 = 0,
            downloadServerID: String? = nil,
            onDismiss: @escaping () -> Void
        ) {
            self.startPositionTicks = startPositionTicks
            self.onDismiss = onDismiss
            _viewModel = State(wrappedValue: VideoPlayerViewModel(
                item: item,
                appState: appState,
                startPositionTicks: startPositionTicks,
                downloadServerID: downloadServerID
            ))
        }

        public var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()

                if let error = viewModel.errorMessage {
                    TVPlaybackErrorView(message: error, retry: { viewModel.retry() }, close: close)
                } else {
                    TVPlayerControllerView(viewModel: viewModel, onDismiss: onDismiss)
                        .ignoresSafeArea()
                    if viewModel.isBuffering, viewModel.player == nil {
                        ProgressView("Loading video")
                    }
                }
            }
            .onAppear {
                viewModel.downloadManager = downloadManager
                viewModel.loadAndPlay(startPositionTicks: startPositionTicks)
            }
            .onDisappear { viewModel.stop() }
        }

        private func close() {
            viewModel.stop()
            onDismiss()
        }
    }

    struct TVPlaybackErrorView: View {
        let message: String
        let retry: () -> Void
        let close: () -> Void

        var body: some View {
            VStack(spacing: 32) {
                Text("Playback Error").font(.title2)
                Text(message).multilineTextAlignment(.center)
                HStack(spacing: 32) {
                    Button("Retry", action: retry)
                    Button("Close", action: close)
                }
            }
            .padding(80)
            .onExitCommand(perform: close)
        }
    }

    private struct TVPlayerControllerView: UIViewControllerRepresentable {
        let viewModel: VideoPlayerViewModel
        let onDismiss: () -> Void

        func makeUIViewController(context: Context) -> AVPlayerViewController {
            let controller = AVPlayerViewController()
            controller.delegate = context.coordinator
            return controller
        }

        func updateUIViewController(_ uiViewController: AVPlayerViewController, context _: Context) {
            if uiViewController.player !== viewModel.player {
                uiViewController.player = viewModel.player
            }
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onDismiss: onDismiss, viewModel: viewModel)
        }

        @MainActor
        final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
            let onDismiss: () -> Void
            let viewModel: VideoPlayerViewModel

            init(onDismiss: @escaping () -> Void, viewModel: VideoPlayerViewModel) {
                self.onDismiss = onDismiss
                self.viewModel = viewModel
            }

            func playerViewControllerWillBeginDismissalTransition(_: AVPlayerViewController) {
                viewModel.stop()
            }

            func playerViewControllerDidEndDismissalTransition(_: AVPlayerViewController) {
                onDismiss()
            }
        }
    }
#else
    /// Placeholder for non-tvOS platforms - use VideoPlayerView instead
    public struct TVPlayerView: View {
        let item: MediaItem
        let appState: AppState
        let startPositionTicks: Int64
        let downloadServerID: String?
        let onDismiss: () -> Void

        public init(
            item: MediaItem,
            appState: AppState,
            startPositionTicks: Int64 = 0,
            downloadServerID: String? = nil,
            onDismiss: @escaping () -> Void
        ) {
            self.item = item
            self.appState = appState
            self.startPositionTicks = startPositionTicks
            self.downloadServerID = downloadServerID
            self.onDismiss = onDismiss
        }

        public var body: some View {
            VideoPlayerView(
                item: item,
                appState: appState,
                startPositionTicks: startPositionTicks,
                downloadServerID: downloadServerID
            )
        }
    }
#endif
