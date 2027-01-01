import AVFoundation
import AVKit
import Combine
import DownloadClient
import JellyfinClient
import OSLog
import PlaybackClient
import SeerCore
import SwiftUI

private let logger = Logger(subsystem: "com.cedricziel.seer", category: "VideoPlayer")

/// ViewModel managing video playback state and AVPlayer
@MainActor
@Observable
public final class VideoPlayerViewModel {
    // MARK: - Properties

    private(set) var player: AVPlayer?
    private(set) var isPlaying: Bool = false
    private(set) var isBuffering: Bool = true
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    var showControls: Bool = true
    private(set) var errorMessage: String?
    private(set) var isReady: Bool = false
    private(set) var audioTracks: [MediaStream] = []
    private(set) var subtitleTracks: [MediaStream] = []
    private(set) var selectedAudioIndex: Int?
    private(set) var selectedSubtitleIndex: Int?

    // MARK: - Private Properties

    private let item: MediaItem
    private let appState: AppState
    private var playbackService: PlaybackService?
    private let audioSession: PlaybackAudioSession
    private var streamInfo: StreamInfo?
    private var playbackState: PlaybackState?
    private var requestedStartTicks: Int64 = 0
    /// Overrides the stored download position while a retry reloads.
    private var retryPositionTicks: Int64?
    private var isPlayingOffline: Bool = false
    private let playbackServerID: String?
    private let requiresDownloadedFile: Bool
    private var offlineDownloadID: UUID?
    private var offlineIsWatched = false
    private(set) var localProgressSaveTask: Task<Void, Never>?
    /// Injected by the hosting view from the SwiftUI environment before
    /// loading, so downloaded media plays from disk instead of streaming.
    var downloadManager: (any DownloadPlaybackManaging)?

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var progressReportTask: Task<Void, Never>?
    private var controlsHideTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    /// Whether playback has been started (for reporting)
    private var hasReportedStart: Bool = false

    /// Set once `stop()` has run. A load that was still in flight when the
    /// view went away must not start playback afterwards.
    private var isStopped: Bool = false

    /// Identifies the active load. Bumped by `loadAndPlay()` and `stop()` so
    /// a superseded or cancelled load that resumes after an `await` cannot
    /// install a stale player over the current one.
    private var loadGeneration: Int = 0

    private func isCurrentLoad(_ generation: Int) -> Bool {
        generation == loadGeneration && !isStopped
    }

    // MARK: - Initialization

    public init(
        item: MediaItem,
        appState: AppState,
        startPositionTicks _: Int64 = 0,
        existingPlayer: AVPlayer? = nil,
        downloadManager: (any DownloadPlaybackManaging)? = nil,
        downloadServerID: String? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        audioSession: PlaybackAudioSession = .shared
    ) {
        self.audioSession = audioSession
        self.item = item
        self.appState = appState
        self.downloadManager = downloadManager
        playbackServerID = downloadServerID ?? appState.activeServerKey
        requiresDownloadedFile = downloadServerID != nil

        // If we have an existing player (restoration from PiP), use it
        if let existingPlayer {
            player = existingPlayer
            isReady = true
            isBuffering = false
            hasReportedStart = true
            audioSession.activate(for: self)
            Self.configureForExternalPlayback(existingPlayer)
            observePlayer(existingPlayer)
            updateNowPlayingInfo(player: existingPlayer)
            if let currentItem = existingPlayer.currentItem {
                let dur = currentItem.duration.seconds
                if dur.isFinite {
                    duration = dur
                }
                let time = existingPlayer.currentTime().seconds
                if time.isFinite {
                    currentTime = time
                }
            }
        }

        // Initialize playback service if we have credentials
        if downloadServerID == nil,
           let serverURL = appState.jellyfinServerURL,
           let accessToken = appState.jellyfinAccessToken,
           let userID = appState.jellyfinUserID,
           let deviceID = appState.jellyfinDeviceID {
            playbackService = PlaybackService(
                serverURL: serverURL,
                accessToken: accessToken,
                userID: userID,
                deviceID: deviceID,
                sessionConfiguration: sessionConfiguration
            )
        }
    }

    // Note: Cleanup is handled by the stop() method which should be called
    // from the view's onDisappear. We cannot access MainActor-isolated properties
    // from deinit in Swift 6.

    // MARK: - Public Methods

    /// Load the media and auto-play once ready. The load runs in a task owned
    /// by the view model so `stop()` can cancel it if the view is dismissed
    /// before the stream is ready; otherwise playback would start invisibly
    /// in the background.
    func loadAndPlay(startPositionTicks: Int64 = 0) {
        retryPositionTicks = nil
        startLoad(startPositionTicks: startPositionTicks)
    }

    /// Reload after a failure, from where playback broke off.
    func retry() {
        let resumeTicks = playbackState?.positionTicks ?? requestedStartTicks
        let stopReport = reportPlaybackStopped()
        playbackState = nil
        teardownPlayer()
        errorMessage = nil
        isBuffering = true
        retryPositionTicks = resumeTicks
        startLoad(startPositionTicks: resumeTicks, after: stopReport)
    }

    private func startLoad(startPositionTicks: Int64, after stopReport: Task<Void, Never>? = nil) {
        loadTask?.cancel()
        isStopped = false
        loadGeneration += 1
        loadTask = Task { [weak self] in
            // The server should see the old session end before the new one starts.
            await stopReport?.waitBriefly()
            guard let self, !Task.isCancelled, !isStopped else { return }
            await loadMedia(startPositionTicks: startPositionTicks)
            guard !Task.isCancelled, !isStopped, isReady, errorMessage == nil else { return }
            play()
        }
    }

    /// Load the media and prepare for playback
    func loadMedia(startPositionTicks: Int64 = 0) async {
        let generation = loadGeneration
        // Releases this player first, so that ending the session below cannot stop this load.
        teardownPlayer()
        // Joins the audio session first, so that ending another player never leaves it empty.
        audioSession.activate(for: self)
        // Only one video plays: report one still in Picture in Picture as stopped first.
        await PiPPlaybackManager.shared.endSession()?.waitBriefly()
        guard isCurrentLoad(generation) else { return }
        isBuffering = true
        errorMessage = nil
        isReady = false
        hasReportedStart = false
        isPlayingOffline = false
        offlineDownloadID = nil
        playbackState = nil
        requestedStartTicks = startPositionTicks

        // Check for local downloaded file first
        let download = await getLocalDownload()
        guard isCurrentLoad(generation) else { return }
        if let download {
            offlineDownloadID = download.record.id
            offlineIsWatched = download.record.isWatched
            let storedTicks = download.record.lastPlayedDate == nil
                ? startPositionTicks
                : (download.record.isWatched ? 0 : download.record.playbackPositionTicks)
            let resumeTicks = retryPositionTicks ?? storedTicks
            await loadFromLocalFile(url: download.url, startPositionTicks: resumeTicks, generation: generation)
            return
        }
        if requiresDownloadedFile {
            errorMessage = "The downloaded file is unavailable. Download this item again."
            isBuffering = false
            return
        }

        // Fall back to streaming
        await loadFromStream(startPositionTicks: startPositionTicks, generation: generation)
    }

    /// Load media from streaming server
    private func loadFromStream(startPositionTicks: Int64, generation: Int) async {
        logger.debug("🎬 [VideoPlayer] loadFromStream called for item: \(self.item.id)")
        guard let service = playbackService else {
            logger.debug("🎬 [VideoPlayer] ERROR: No playback service")
            errorMessage = "Not authenticated. Please check your server connection."
            isBuffering = false
            return
        }

        do {
            logger.debug("🎬 [VideoPlayer] Getting stream info...")
            let info = try await service.getStreamInfo(
                itemId: item.id,
                startPositionTicks: startPositionTicks
            )
            logger.debug("🎬 [VideoPlayer] Got stream info successfully")
            guard isCurrentLoad(generation) else { return }
            streamInfo = info
            audioTracks = info.audioStreams
            subtitleTracks = info.subtitleStreams
            selectedAudioIndex = info.selectedAudioIndex
            selectedSubtitleIndex = info.selectedSubtitleIndex

            if let dur = info.durationSeconds {
                duration = dur
            }

            let playerItem = createPlayerItem(from: info)
            let newPlayer = AVPlayer(playerItem: playerItem)
            player = newPlayer
            Self.configureForExternalPlayback(newPlayer)
            observePlayer(newPlayer)
            updateNowPlayingInfo(player: newPlayer)

            if startPositionTicks > 0 {
                let startSeconds = Double(startPositionTicks) / 10_000_000.0
                await newPlayer.seek(
                    to: CMTime(seconds: startSeconds, preferredTimescale: 1000),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
            }

            playbackState = PlaybackState(
                itemId: item.id,
                mediaSourceId: info.mediaSourceId,
                playSessionId: info.playSessionId,
                positionTicks: startPositionTicks,
                playMethod: info.type == .hls ? .transcode : .directPlay
            )

            isReady = true
        } catch is CancellationError {
            // Task was cancelled (e.g., view lifecycle during presentation) - don't show error
            isBuffering = false
            return
        } catch let error as URLError where error.code == .cancelled {
            // URL request was cancelled - treat same as CancellationError
            isBuffering = false
            return
        } catch {
            logPlaybackError(error, stage: "playback-info")
            errorMessage = PlaybackFailureMessage.message(for: error)
            isBuffering = false
        }
    }

    /// Check for local downloaded file
    private func getLocalDownload() async -> (record: Download, url: URL)? {
        guard let manager = downloadManager, let playbackServerID,
              let download = await manager.download(forItemID: item.id, serverID: playbackServerID),
              download.state == .completed,
              let url = await manager.localFileURL(forItemID: item.id, serverID: playbackServerID),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return (download, url)
    }

    /// Load media from local file
    private func loadFromLocalFile(url: URL, startPositionTicks: Int64, generation: Int) async {
        isPlayingOffline = true

        // Create player from local file
        let playerItem = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: playerItem)
        player = newPlayer
        Self.configureForExternalPlayback(newPlayer)

        // Observe player status
        observePlayer(newPlayer)
        updateNowPlayingInfo(player: newPlayer)

        // Get duration from file
        let asset = AVURLAsset(url: url)
        do {
            let durationValue = try await asset.load(.duration)
            if durationValue.seconds.isFinite {
                duration = durationValue.seconds
            }
        } catch {
            // Duration loading failed, will use default
        }
        guard isCurrentLoad(generation) else { return }

        // Seek to start position if provided
        if startPositionTicks > 0 {
            let startSeconds = Double(startPositionTicks) / 10_000_000.0
            await newPlayer.seek(
                to: CMTime(seconds: startSeconds, preferredTimescale: 1000),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }

        currentTime = Double(startPositionTicks) / 10_000_000
        // Initialize playback state for offline
        playbackState = PlaybackState(
            itemId: item.id,
            mediaSourceId: item.id,
            playSessionId: nil,
            positionTicks: startPositionTicks,
            playMethod: .directPlay
        )

        isReady = true
    }

    /// Start playback
    func play() {
        guard !isStopped else { return }
        player?.play()
        isPlaying = true

        if !hasReportedStart {
            reportPlaybackStart()
            hasReportedStart = true
        }

        startProgressReporting()
        scheduleControlsHide()
    }

    /// Pause playback
    func pause() {
        player?.pause()
        isPlaying = false
        reportProgress()
        stopProgressReporting()
    }

    /// Toggle play/pause
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    /// Seek to a specific time in seconds
    func seek(to seconds: Double) async {
        guard let player else { return }

        let time = CMTime(seconds: seconds, preferredTimescale: 1000)
        await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds

        // Update playback state and report immediately
        if var state = playbackState {
            state = state.withPosition(ticks: PlaybackState.positionTicks(from: seconds))
            playbackState = state
            reportProgress()
        }
    }

    /// Skip forward by seconds
    func skipForward(seconds: Double = 10) async {
        let newTime = min(currentTime + seconds, duration)
        await seek(to: newTime)
    }

    /// Skip backward by seconds
    func skipBackward(seconds: Double = 10) async {
        let newTime = max(currentTime - seconds, 0)
        await seek(to: newTime)
    }

    /// Select an audio track
    func selectAudioTrack(index: Int) {
        selectedAudioIndex = index
        // Audio track switching would require reloading the stream with different parameters
        // For MVP, we note the selection but don't reload
    }

    /// Select a subtitle track (-1 for none)
    func selectSubtitleTrack(index: Int) {
        selectedSubtitleIndex = index
        // Similar to audio - for MVP we note selection
    }

    /// Toggle controls visibility
    func toggleControls() {
        showControls.toggle()
        if showControls {
            scheduleControlsHide()
        }
    }

    /// Called when user taps on the video area
    func handleTap() {
        showControls = true
        scheduleControlsHide()
    }

    /// Stop playback and clean up. Safe to call more than once.
    @discardableResult
    func stop() -> Task<Void, Never>? {
        guard !isStopped else { return nil }
        isStopped = true
        loadGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        let stopReport = reportPlaybackStopped()
        stopProgressReporting()
        controlsHideTask?.cancel()
        teardownPlayer()
        PiPPlaybackManager.shared.clearNowPlayingInfo(for: self)
        audioSession.deactivate(for: self)
        return stopReport
    }

    /// Detach observers from the current player and release it. Called before
    /// a new player is created (retry) and from `stop()`, so an old player is
    /// never left running with a live periodic time observer.
    private func teardownPlayer() {
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        cancellables.removeAll()
        player?.pause()
        if let player {
            PiPPlaybackManager.shared.releaseSession(of: player)
        }
        player = nil
        isPlaying = false
    }

    // MARK: - Private Methods

    /// Enables AirPlay / external-screen playback on the given player. iOS only;
    /// `AVRoutePickerView` and external-display playback are not available on tvOS.
    private static func configureForExternalPlayback(_ player: AVPlayer) {
        #if os(iOS)
            player.allowsExternalPlayback = true
            player.usesExternalPlaybackWhileExternalScreenIsActive = true
        #endif
    }

    /// Creates an AVPlayerItem with appropriate authentication for the stream type
    private func createPlayerItem(from info: StreamInfo) -> AVPlayerItem {
        // Log stream info for debugging
        let streamTypeStr = switch info.type {
        case .hls: "HLS"
        case .directPlay: "DirectPlay"
        case .directStream: "DirectStream"
        }
        logger.debug("🎬 [VideoPlayer] Stream type: \(streamTypeStr)")

        // All stream types now have auth in URL query params
        return AVPlayerItem(url: info.url)
    }

    /// Updates Now Playing info for lock screen / control center
    private func updateNowPlayingInfo(player: AVPlayer) {
        let imageURL: URL? = if playbackServerID == appState.activeServerKey {
            appState.jellyfinServerURL?.appendingPathComponent("Items/\(item.id)/Images/Primary")
        } else {
            nil
        }
        let playerDuration = player.currentItem?.duration
        let durationSeconds: Double? = if let playerDuration, playerDuration.isNumeric {
            CMTimeGetSeconds(playerDuration)
        } else if duration > 0 {
            duration
        } else {
            nil
        }
        let elapsed = player.currentTime().isNumeric ? CMTimeGetSeconds(player.currentTime()) : 0
        PiPPlaybackManager.shared.updateNowPlayingInfo(
            for: item,
            duration: durationSeconds,
            elapsed: elapsed,
            rate: player.rate,
            imageURL: imageURL,
            owner: self
        )
    }

    private func observePlayer(_ player: AVPlayer) {
        // Observe time changes
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                self?.handleTimeUpdate(time)
            }
        }

        // Observe playback status via KVO using Combine
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.handleTimeControlStatus(status)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: player.currentItem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handlePlaybackEnded() }
            .store(in: &cancellables)

        // Observe current item status
        player.currentItem?.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.handleItemStatus(status)
            }
            .store(in: &cancellables)
    }

    private func handleTimeUpdate(_ time: CMTime) {
        // A loading or failed item reports 0, which must not replace the last known position.
        guard player?.currentItem?.status == .readyToPlay else { return }
        let seconds = time.seconds
        if seconds.isFinite {
            currentTime = seconds
            playbackState = playbackState?.withPosition(
                ticks: PlaybackState.positionTicks(from: seconds)
            )
            PiPPlaybackManager.shared.updateNowPlayingPlaybackTime(
                elapsed: seconds,
                rate: player?.rate ?? 0
            )
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing: isPlaying = true; isBuffering = false
        case .paused:
            let wasPlaying = isPlaying
            isPlaying = false
            if wasPlaying, isPlayingOffline {
                if let time = player?.currentTime(), time.seconds.isFinite {
                    handleTimeUpdate(time)
                }
                saveLocalProgress()
            }
        case .waitingToPlayAtSpecifiedRate: isBuffering = true
        @unknown default: break
        }
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay:
            logger.debug("🎬 [VideoPlayer] AVPlayerItem ready to play")
            isBuffering = false
            if let dur = player?.currentItem?.duration.seconds, dur.isFinite {
                duration = dur
            }
        case .failed:
            handlePlaybackFailure()
        case .unknown:
            logger.debug("🎬 [VideoPlayer] AVPlayerItem status unknown")
        @unknown default: break
        }
    }

    private func handlePlaybackFailure() {
        let playerError = player?.currentItem?.error
        logPlaybackError(playerError, stage: "player-item")
        if let event = player?.currentItem?.errorLog()?.events.last {
            logger.error("Playback item resource failure: status=\(event.errorStatusCode)")
        }
        errorMessage = PlaybackFailureMessage.message(for: playerError)
        isBuffering = false
    }

    private func scheduleControlsHide() {
        controlsHideTask?.cancel()
        controlsHideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, isPlaying {
                showControls = false
            }
        }
    }

    // MARK: - Progress Reporting

    private func startProgressReporting() {
        stopProgressReporting()
        progressReportTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                reportProgress()
            }
        }
    }

    private func stopProgressReporting() {
        progressReportTask?.cancel()
        progressReportTask = nil
    }

    private func handlePlaybackEnded() {
        isPlaying = false

        // Report the final position before tearing down: without it Jellyfin
        // leaves the session open and never marks the item watched.
        if duration > 0 {
            playbackState = playbackState?.withPosition(ticks: PlaybackState.positionTicks(from: duration))
        }

        if isPlayingOffline {
            offlineIsWatched = true
            saveLocalProgress()
        } else {
            reportPlaybackStopped()
        }
        stopProgressReporting()
    }

    private func saveLocalProgress() {
        if !offlineIsWatched, let time = player?.currentTime(), time.seconds.isFinite {
            handleTimeUpdate(time)
        }
        guard let manager = downloadManager, let offlineDownloadID, let state = playbackState else { return }
        let previousSave = localProgressSaveTask
        let isWatched = offlineIsWatched
        localProgressSaveTask = Task {
            // Preserve update order when a seek or stop races a periodic save.
            await previousSave?.value
            do {
                try await manager.updatePlaybackPosition(
                    downloadID: offlineDownloadID,
                    positionTicks: state.positionTicks,
                    isWatched: isWatched
                )
            } catch {
                logger.error("Failed to save offline progress: \(error.localizedDescription)")
            }
        }
    }

    private func reportPlaybackStart() {
        guard !isPlayingOffline, let state = playbackState, let service = playbackService else { return }
        Task {
            try? await service.reportPlaybackStart(state: state)
        }
    }

    private func reportProgress() {
        if isPlayingOffline {
            saveLocalProgress()
            return
        }
        guard let state = playbackState, let service = playbackService else { return }
        let updatedState = state.withPaused(!isPlaying)
        Task {
            try? await service.reportPlaybackProgress(state: updatedState)
        }
    }

    /// Returns the pending report so a retry can wait for it.
    @discardableResult
    private func reportPlaybackStopped() -> Task<Void, Never>? {
        if isPlayingOffline {
            saveLocalProgress()
            return localProgressSaveTask
        }
        guard let state = playbackState, let service = playbackService else { return nil }
        return Task {
            try? await service.reportPlaybackStopped(state: state)
        }
    }
}

// MARK: - Stop Reports

private extension Task where Success == Void, Failure == Never {
    /// Waits a few seconds at most, so an unreachable server cannot hold up playback.
    /// The task keeps running.
    func waitBriefly() async {
        let (finished, continuation) = AsyncStream.makeStream(of: Void.self)
        Task<Void, Never> {
            await value
            continuation.finish()
        }
        let limit = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: .seconds(3))
            continuation.finish()
        }
        for await _ in finished {}
        limit.cancel()
    }
}

// MARK: - Diagnostics

private extension VideoPlayerViewModel {
    func logPlaybackError(_ error: Error?, stage: String) {
        var current = error as NSError?
        for depth in 0 ..< 8 {
            guard let failure = current else { break }
            logger
                .error(
                    """
                    Playback failure: stage=\(stage, privacy: .public), depth=\(depth), \
                    domain=\(failure.domain, privacy: .public), code=\(failure.code)
                    """
                )
            current = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        }
    }
}

// MARK: - Time Formatting

extension VideoPlayerViewModel {
    /// Format seconds as HH:MM:SS or MM:SS
    func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }

        let totalSeconds = Int(seconds)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }

    /// Progress as a value between 0 and 1
    var progress: Double {
        guard duration > 0 else { return 0 }
        return currentTime / duration
    }
}
