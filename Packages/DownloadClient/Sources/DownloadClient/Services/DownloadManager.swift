import Combine
import Foundation
import JellyfinClient
import PlaybackClient
import SeerCore
import SwiftData

/// Main orchestrator for download operations
@MainActor
@Observable
public final class DownloadManager {
    // MARK: - Published State

    /// All downloads
    public private(set) var downloads: [Download] = []

    /// Currently active downloads (downloading state)
    public var activeDownloads: [Download] {
        downloads.filter { $0.state == .downloading }
    }

    /// Completed downloads
    public var completedDownloads: [Download] {
        downloads.filter { $0.state == .completed }
    }

    /// Total downloaded size in bytes
    public private(set) var totalDownloadedSize: Int64 = 0

    /// Dictionary for O(1) download lookups by itemID+serverID key
    public var downloadsByKey: [String: Download] {
        Dictionary(downloads.map { ("\($0.serverID)/\($0.itemID)", $0) }) { first, _ in first }
    }

    /// Get download for item synchronously (O(1) lookup)
    public func downloadSync(forItemID itemID: String, serverID: String) -> Download? {
        downloadsByKey["\(serverID)/\(itemID)"]
    }

    /// Whether a refresh is in progress
    public private(set) var isRefreshing: Bool = false

    /// Last error message
    public private(set) var lastError: String?

    // MARK: - Internal State (accessible to extensions)

    let store: DownloadStore
    let storage: DownloadStorage
    let queue: DownloadQueue
    let sessionManager: BackgroundSessionManager
    var startClaims = DownloadStartClaims()
    private let modelContainer: ModelContainer

    /// Latest progress sample per download, plus the trailing flush task.
    ///
    /// `URLSessionDownloadDelegate.didWriteData` fires many times per second;
    /// writing every sample to SwiftData and re-reading the whole store turned
    /// progress reporting into the app's hottest I/O path.
    var progressCoalescers: [UUID: ProgressCoalescer] = [:]

    struct ProgressCoalescer {
        var progress: Double
        var bytesWritten: Int64
        var totalBytes: Int64
        var flushTask: Task<Void, Never>?
    }

    // Server credentials (set when authenticated)
    private(set) var serverURL: URL?
    private var accessToken: String?
    private var userID: String?
    private var deviceID: String?

    /// Key of the server the credentials belong to. Downloads recorded for
    /// other servers are left alone until that server becomes active again.
    private(set) var serverID: String?

    /// Downloads whose completed file is currently being moved into place.
    /// The launch-time reconcile and the session delegate can both try to
    /// finalize the same download; the second caller must bail out.
    var finalizingDownloadIDs: Set<UUID> = []

    /// Tasks that left the session before their completion event arrived. Their
    /// rows were restarted, so the event can no longer find them in the store.
    var tasksAwaitingCompletion: [Int: UUID] = [:]

    /// `UserDefaults` key the download settings screen writes the WiFi-only toggle to
    public static let wifiOnlyUserDefaultsKey = "wifiOnlyDownloads"

    /// WiFi-only downloads setting
    var wifiOnlyEnabled: Bool

    // MARK: - Notification Delegate

    /// Delegate for download event notifications
    public weak var notificationDelegate: DownloadNotificationDelegate?

    // MARK: - Initialization

    public init(modelContainer: ModelContainer) throws {
        self.modelContainer = modelContainer
        store = DownloadStore(modelContainer: modelContainer)
        storage = try DownloadStorage()
        queue = DownloadQueue(maxConcurrent: 2)
        sessionManager = BackgroundSessionManager.shared

        // Seed the WiFi-only setting from what the settings screen persisted so
        // the queue does not start cellular downloads before that screen is opened.
        let wifiOnly = UserDefaults.standard.object(forKey: Self.wifiOnlyUserDefaultsKey) as? Bool ?? true
        wifiOnlyEnabled = wifiOnly

        sessionManager.delegate = self
        Task { [queue] in
            await queue.setWiFiOnlyEnabled(wifiOnly)
        }

        // Set up queue callback SYNCHRONOUSLY (not in a Task)
        queue.setOnShouldStartDownloadSync { [weak self] downloadID in
            Task { @MainActor [weak self] in
                await self?.startDownloadTask(downloadID: downloadID)
            }
        }

        // Set up network status change callback
        Task { [weak self] in
            await self?.queue.setOnNetworkStatusChanged { [weak self] isConnected, allowsWiFiOnly in
                Task { @MainActor [weak self] in
                    await self?.handleNetworkStatusChanged(
                        isConnected: isConnected, allowsWiFiOnly: allowsWiFiOnly
                    )
                }
            }
        }

        // Load initial state
        Task { [weak self] in
            await self?.refresh()
        }
    }

    init(
        modelContainer: ModelContainer,
        storage: DownloadStorage,
        sessionManager: BackgroundSessionManager,
        queue: DownloadQueue
    ) {
        self.modelContainer = modelContainer
        store = DownloadStore(modelContainer: modelContainer)
        self.storage = storage
        self.sessionManager = sessionManager
        self.queue = queue
        wifiOnlyEnabled = false
        sessionManager.delegate = self
    }

    // MARK: - Configuration

    /// Configure with server credentials
    /// - Parameters:
    ///   - serverID: Key of the server these credentials belong to
    ///     (`AppState.activeServerKey`). Only that server's downloads are
    ///     (re)started.
    ///   - legacyServerIDs: Host-based keys older versions stored downloads
    ///     under; matching rows are migrated to `serverID`.
    public func configure(
        serverURL: URL,
        accessToken: String,
        userID: String,
        deviceID: String,
        serverID: String? = nil,
        legacyServerIDs: [String] = []
    ) {
        self.serverURL = serverURL
        self.accessToken = accessToken
        self.userID = userID
        self.deviceID = deviceID
        self.serverID = serverID

        // Process any pending downloads now that we have credentials
        Task { [weak self] in
            guard let self else { return }
            if let serverID {
                try? await store.reassignServerID(from: legacyServerIDs, to: serverID)
            }
            await requeuePendingDownloads()
        }
    }

    /// Configure from AppState
    public func configure(from appState: AppState) {
        guard let serverURL = appState.jellyfinServerURL,
              let accessToken = appState.jellyfinAccessToken,
              let userID = appState.jellyfinUserID,
              let deviceID = appState.jellyfinDeviceID
        else { return }
        configure(
            serverURL: serverURL,
            accessToken: accessToken,
            userID: userID,
            deviceID: deviceID,
            serverID: appState.activeServerKey,
            legacyServerIDs: appState.legacyServerKeys
        )
    }

    /// Re-enqueue pending and interrupted downloads to trigger processing
    func requeuePendingDownloads() async {
        guard let downloads = try? await store.fetchAllDownloads() else { return }

        // Get currently active background tasks to avoid duplicates
        let activeTasks = await sessionManager.activeTaskIdentifiers()

        // Only the active server's downloads can be started with these credentials
        for download in downloads where serverID == nil || download.serverID == serverID {
            if download.state == .pending {
                await queue.enqueue(download.id)
            } else if download.state == .downloading {
                // Check if this download's task is still running in the background
                if let taskID = download.taskIdentifier, activeTasks.contains(taskID) {
                    if await sessionManager.matchesNetworkPolicy(taskIdentifier: taskID, wifiOnly: wifiOnlyEnabled) {
                        sessionManager.registerTask(taskID, forDownload: download.id)
                        await queue.markActive(download.id)
                    } else {
                        // Older app versions started tasks without a daemon-enforced WiFi policy.
                        try? await store.updateState(downloadID: download.id, state: .pending)
                        sessionManager.unregisterTask(taskID)
                        let resumeData = await sessionManager.cancelDownload(taskIdentifier: taskID)
                        try? await store.updateResumeData(downloadID: download.id, resumeData: resumeData)
                        await queue.enqueue(download.id)
                    }
                } else if let pendingFile = pendingFileURL(for: download) {
                    // The session finished this task while we were not around
                    // (background relaunch, crash). Finish it instead of
                    // throwing the bytes away and starting over.
                    await finalizeDownload(downloadID: download.id, tempFileURL: pendingFile)
                } else if !finalizingDownloadIDs.contains(download.id) {
                    // Task not running, but its completion event may still be on the way
                    if let taskID = download.taskIdentifier {
                        tasksAwaitingCompletion[taskID] = download.id
                    }
                    let wasReset = try? await store.resetInterruptedDownload(
                        downloadID: download.id, taskIdentifier: download.taskIdentifier
                    )
                    if wasReset == true {
                        await queue.enqueue(download.id)
                    }
                }
            }
        }

        // The network callback may have fired before there was anything to resume.
        await resumeWiFiWaitingDownloads()
    }

    /// Find a completed-but-unprocessed file for a download, if the session
    /// parked one under either the download ID or the task identifier.
    private func pendingFileURL(for download: Download) -> URL? {
        var candidates = [BackgroundSessionManager.pendingFileURL(forDownload: download.id)]
        if let taskID = download.taskIdentifier {
            candidates.append(BackgroundSessionManager.pendingFileURL(forTask: taskID))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Public API

    /// Refresh downloads from store
    public func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            downloads = try await store.fetchAllDownloads()
            totalDownloadedSize = try await store.totalDownloadedSize()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Download a media item
    /// - Parameter quality: Explicit quality override. When `nil` the quality
    ///   chosen in download settings (`DownloadQuality.userPreferred()`) is used.
    public func downloadItem(
        _ item: MediaItem,
        serverID: String,
        quality: DownloadQuality? = nil
    ) async throws {
        guard serverURL != nil, accessToken != nil else {
            throw DownloadError.notConfigured
        }
        let quality = quality ?? DownloadQuality.userPreferred()

        // Check if already downloaded or downloading
        if let existing = try await store.fetchDownload(itemID: item.id, serverID: serverID) {
            switch existing.state {
            case .paused, .failed:
                try await resumeDownload(existing.id)
                return
            case .completed:
                throw DownloadError.alreadyDownloaded
            case .pending, .downloading, .waitingForWiFi:
                throw DownloadError.alreadyInQueue
            }
        }

        // Build image URL for thumbnail
        let imageURL = serverURL?.appendingPathComponent("Items/\(item.id)/Images/Primary")
            .appending(queryItems: [URLQueryItem(name: "maxWidth", value: "200")])

        // Create download record
        let download = Download(
            serverID: serverID,
            itemID: item.id,
            mediaSourceID: item.id, // Will be updated when we get stream info
            name: item.name,
            mediaType: item.type.rawValue,
            quality: quality,
            seriesName: item.seriesName,
            seasonNumber: item.parentIndexNumber,
            episodeNumber: item.indexNumber,
            runTimeTicks: item.runTimeTicks,
            year: item.year,
            primaryImageURL: imageURL?.absoluteString
        )

        // Save to store
        try await store.insert(download)

        // Add to queue
        await queue.enqueue(download.id)

        // Refresh state
        await refresh()
    }

    /// Pause a download
    public func pauseDownload(_ downloadID: UUID) async throws {
        startClaims.invalidate(downloadID)
        guard let download = try await store.fetchDownload(id: downloadID),
              download.state == .downloading || download.state == .pending else { return }
        startClaims.invalidate(downloadID)
        let taskIdentifier = download.taskIdentifier
        try await store.updateState(downloadID: downloadID, state: .paused)
        if let taskIdentifier {
            sessionManager.unregisterTask(taskIdentifier)
            let resumeData = await sessionManager.cancelDownload(taskIdentifier: taskIdentifier)
            if let resumeData {
                try await store.updateResumeData(downloadID: downloadID, resumeData: resumeData)
            }
        }
        await queue.dequeue(downloadID)
        await refresh()
    }

    /// What the row button does while a download is in flight: pause a running
    /// transfer, or remove one that has not started and so has nothing to keep.
    public func stopDownload(_ downloadID: UUID) async throws {
        guard let download = try await store.fetchDownload(id: downloadID) else { return }
        switch download.state {
        case .downloading:
            try await pauseDownload(downloadID)
        case .pending, .waitingForWiFi:
            try await cancelDownload(downloadID)
        case .paused, .completed, .failed:
            // The row moved on since the button was drawn
            await refresh()
        }
    }

    /// Resume a paused or retry a failed download
    public func resumeDownload(_ downloadID: UUID) async throws {
        guard let download = try await store.fetchDownload(id: downloadID),
              download.state == .paused || download.state == .failed
        else {
            return
        }

        // Update state and re-queue (updateState clears errorMessage by default)
        try await store.updateState(downloadID: downloadID, state: .pending)
        await queue.enqueue(downloadID)
        await refresh()
    }

    /// Cancel and remove a download
    public func cancelDownload(_ downloadID: UUID) async throws {
        startClaims.invalidate(downloadID)
        clearProgressCoalescer(for: downloadID)
        guard let download = try await store.fetchDownload(id: downloadID) else { return }
        startClaims.invalidate(downloadID)
        let taskIdentifier = download.taskIdentifier
        if download.state == .pending || download.state == .downloading {
            try await store.updateState(downloadID: downloadID, state: .paused)
        }

        // Cancel active task if any
        if let taskIdentifier {
            sessionManager.unregisterTask(taskIdentifier)
            _ = await sessionManager.cancelDownload(taskIdentifier: taskIdentifier, saveResumeData: false)
        }

        // Remove from queue
        await queue.dequeue(downloadID)

        // Delete file if exists
        if let relativePath = download.relativePath {
            try await storage.deleteFile(relativePath: relativePath)
        }

        // Delete from store
        try await store.delete(downloadID: downloadID)

        await refresh()
    }

    /// Delete a completed download
    public func deleteDownload(_ downloadID: UUID) async throws {
        try await cancelDownload(downloadID)
    }

    /// Remove every download belonging to a server, including stored files.
    ///
    /// Called when a server configuration is deleted so the device does not
    /// keep orphaned media and rows that no other surface can reach.
    public func deleteAllDownloads(forServer serverID: String) async {
        guard let downloads = try? await store.fetchDownloads(forServer: serverID) else { return }
        for download in downloads {
            try? await cancelDownload(download.id)
        }
        await refresh()
    }

    /// Get download for an item
    public func download(forItemID itemID: String, serverID: String) async -> Download? {
        try? await store.fetchDownload(itemID: itemID, serverID: serverID)
    }

    /// Check if an item is downloaded
    public func isDownloaded(itemID: String, serverID: String) async -> Bool {
        guard let download = try? await store.fetchDownload(itemID: itemID, serverID: serverID) else {
            return false
        }
        return download.state == .completed
    }

    /// Get local file URL for a downloaded item
    public func localFileURL(forItemID itemID: String, serverID: String) async -> URL? {
        guard let download = try? await store.fetchDownload(itemID: itemID, serverID: serverID),
              download.state == .completed,
              let relativePath = download.relativePath
        else {
            return nil
        }

        return await storage.fullURL(forRelativePath: relativePath)
    }

    // MARK: - Playback Integration

    /// Update playback position for a download
    public func updatePlaybackPosition(
        downloadID: UUID,
        positionTicks: Int64,
        isWatched: Bool
    ) async throws {
        try await store.updatePlaybackPosition(
            downloadID: downloadID,
            positionTicks: positionTicks,
            isWatched: isWatched
        )
        await refresh()
    }

    // MARK: - Queue Control

    /// Pause all downloads
    public func pauseQueue() async {
        await queue.pauseQueue()
    }

    /// Resume queue processing
    public func resumeQueue() async {
        await queue.resumeQueue()
    }

    /// Whether queue is paused
    public var isQueuePaused: Bool {
        get async { await queue.queuePaused }
    }

    // MARK: - Private Download Logic

    private func startDownloadTask(downloadID: UUID) async {
        let token = startClaims.begin(downloadID)
        defer { startClaims.finish(token, for: downloadID) }
        guard let serverURL, let accessToken, let deviceID else {
            try? await store.updateState(downloadID: downloadID, state: .failed, errorMessage: "Not configured")
            return
        }
        guard let download = try? await store.fetchDownload(id: downloadID),
              startClaims.isCurrent(token, for: downloadID),
              download.state == .pending || download.state == .downloading else { return }
        if let serverID, download.serverID != serverID {
            // Belongs to another server; leave it pending until that server is active
            await queue.markCompleted(downloadID)
            return
        }
        try? await store.updateState(downloadID: downloadID, state: .downloading)
        guard startClaims.isCurrent(token, for: downloadID) else { return }

        if let resumeData = download.resumeData,
           await resumeDownloadTaskIfPossible(resumeData: resumeData, downloadID: downloadID, token: token) {
            return
        }

        do {
            let playbackService = PlaybackService(
                serverURL: serverURL, accessToken: accessToken, userID: userID ?? "", deviceID: deviceID
            )

            // Get full playback info to check format compatibility
            let playbackInfo = try await playbackService.getPlaybackInfo(itemId: download.itemID)
            guard startClaims.isCurrent(token, for: downloadID) else { return }

            guard let mediaSource = playbackInfo.mediaSources.first else {
                throw DownloadError.downloadFailed("No media source available")
            }

            // The first source can be another version of the item, with its own runtime
            try await store.updateRunTime(downloadID: downloadID, runTimeTicks: mediaSource.runTimeTicks)

            // Convert quality setting to StreamURLBuilder format
            let qualitySettings = convertQuality(download.quality)

            // Build download URL using the same logic as playback
            guard let (downloadURL, isTranscoded) = StreamURLBuilder.buildDownloadURL(
                mediaSource: mediaSource,
                serverURL: serverURL,
                accessToken: accessToken,
                deviceID: deviceID,
                quality: qualitySettings
            ) else {
                throw DownloadError.downloadFailed("No suitable download method available")
            }

            print("[Download] Starting download: \(download.name)")
            print("[Download] URL: \(StreamURLBuilder.redactedDescription(of: downloadURL))")
            print("[Download] Transcoded: \(isTranscoded)")

            let headers = StreamURLBuilder.buildAuthHeaders(accessToken: accessToken, deviceID: deviceID)
            let task = sessionManager.startDownload(
                url: downloadURL, downloadID: downloadID, headers: headers,
                wifiOnly: wifiOnlyEnabled, startImmediately: false
            )
            await installDownloadTask(task, downloadID: downloadID, token: token)
        } catch {
            guard startClaims.isCurrent(token, for: downloadID) else { return }
            let msg = error.localizedDescription
            print("[Download] Failed to start: \(msg)")
            try? await store.updateState(downloadID: downloadID, state: .failed, errorMessage: msg)
            await queue.markCompleted(downloadID)
            await refresh()
        }
    }

    private func resumeDownloadTaskIfPossible(resumeData: Data, downloadID: UUID, token: UUID) async -> Bool {
        try? await store.updateResumeData(downloadID: downloadID, resumeData: nil)
        guard startClaims.isCurrent(token, for: downloadID) else { return true }
        guard let task = sessionManager.resumeDownload(
            resumeData: resumeData, downloadID: downloadID, wifiOnly: wifiOnlyEnabled, startImmediately: false
        ) else { return false }
        await installDownloadTask(task, downloadID: downloadID, token: token)
        return true
    }

    private func installDownloadTask(_ task: URLSessionDownloadTask, downloadID: UUID, token: UUID) async {
        guard startClaims.isCurrent(token, for: downloadID) else {
            sessionManager.unregisterTask(task.taskIdentifier)
            task.cancel()
            return
        }
        do {
            try await store.updateTaskIdentifier(downloadID: downloadID, taskIdentifier: task.taskIdentifier)
            guard startClaims.isCurrent(token, for: downloadID) else {
                sessionManager.unregisterTask(task.taskIdentifier)
                task.cancel()
                try? await store.clearTaskIdentifier(downloadID: downloadID, matching: task.taskIdentifier)
                return
            }
            task.resume()
            await refresh()
        } catch {
            sessionManager.unregisterTask(task.taskIdentifier)
            task.cancel()
            guard startClaims.isCurrent(token, for: downloadID) else { return }
            try? await store.updateState(
                downloadID: downloadID,
                state: .failed,
                errorMessage: error.localizedDescription
            )
            await queue.markCompleted(downloadID)
            await refresh()
        }
    }

    /// Convert DownloadQuality to StreamURLBuilder.DownloadQualitySettings
    private func convertQuality(_ quality: DownloadQuality) -> StreamURLBuilder.DownloadQualitySettings {
        switch quality {
        case .original:
            .original
        case .high:
            .high
        case .medium:
            .medium
        case .low:
            .low
        }
    }

    // MARK: - Error Types

    public enum DownloadError: LocalizedError, Sendable {
        case notConfigured
        case alreadyDownloaded
        case alreadyInQueue
        case downloadFailed(String)
        case incompleteFile
        case insufficientStorage

        public var errorDescription: String? {
            switch self {
            case .notConfigured:
                "Download manager not configured with server credentials"
            case .alreadyDownloaded:
                "This item is already downloaded"
            case .alreadyInQueue:
                "This item is already in the download queue"
            case let .downloadFailed(message):
                "Download failed: \(message)"
            case .incompleteFile:
                "The download ended early and is incomplete. Try again."
            case .insufficientStorage:
                "Insufficient storage space"
            }
        }
    }
}
