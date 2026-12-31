import Foundation
import JellyseerrClient
import SwiftData

/// Actor that polls for request status changes and triggers notifications
public actor RequestStatusPoller {
    typealias Delivery = @Sendable (
        RequestStatusChange, String, @escaping @Sendable () async -> String?
    ) async -> NotificationDeliveryOutcome
    typealias TitleFetch = @Sendable (MediaRequest.RequestType, Int) async throws -> String

    private let store: NotificationStore
    private let notify: Delivery
    private let fetchRequests: (@Sendable () async throws -> RequestsResponse)?
    private let fetchTitle: TitleFetch?
    /// Background runs get about 30 s, which a slow details endpoint must not use up.
    private let titleTimeout: Duration
    /// Configuration ID of the server this poller watches. `nonisolated` so
    /// the app can compare it synchronously when deciding whether to
    /// recreate the poller after a server switch.
    public nonisolated let serverID: String

    private var jellyseerrService: JellyseerrService?
    private let fetchAPIUserID: (@Sendable () async throws -> Int)?
    private var apiUserID: Int?
    private var jellyfinUserID: String?
    private var pollingTask: Task<Void, Never>?
    private var currentPoll: Task<Bool, Never>?
    /// Tests use this to tell when a second call has joined a running poll.
    private(set) var pollCallCount = 0
    /// Titles looked up during the running poll, by request ID.
    private var lookedUpTitles: [Int: String] = [:]

    /// Set by `stopPolling()`. Checked after awaited work so a poll that was
    /// already in flight (including one started by a background task) does
    /// not write to the cache or notify after the poller was retired.
    private var isStopped = false
    private var isRetired = false

    private var isInterrupted: Bool {
        isStopped || Task.isCancelled
    }

    /// Polling configuration
    private let pollingInterval: TimeInterval = 15 * 60 // 15 minutes

    public init(
        modelContainer: ModelContainer,
        notificationService: RequestNotificationService,
        serverID: String
    ) {
        store = NotificationStore(modelContainer: modelContainer)
        notify = Self.delivery(through: notificationService)
        fetchRequests = nil
        fetchTitle = nil
        titleTimeout = .seconds(5)
        fetchAPIUserID = nil
        self.serverID = serverID
    }

    init(
        modelContainer: ModelContainer,
        serverID: String,
        jellyfinUserID: String? = nil,
        fetchAPIUserID: @escaping @Sendable () async throws -> Int = { 1 },
        fetchRequests: @escaping @Sendable () async throws -> RequestsResponse,
        fetchTitle: TitleFetch? = nil,
        titleTimeout: Duration = .seconds(5),
        notify: @escaping Delivery
    ) {
        store = NotificationStore(modelContainer: modelContainer)
        self.serverID = serverID
        self.jellyfinUserID = jellyfinUserID
        self.fetchAPIUserID = fetchAPIUserID
        self.fetchRequests = fetchRequests
        self.fetchTitle = fetchTitle
        self.titleTimeout = titleTimeout
        self.notify = notify
    }

    static func delivery(through service: RequestNotificationService) -> Delivery {
        { await service.notifyRequestStatusChanged($0, serverID: $1, resolveTitle: $2) }
    }

    // MARK: - Configuration

    /// Configure with Jellyseerr credentials
    /// - Parameter jellyfinUserID: The server's signed-in Jellyfin user, whose requests count as own.
    public func configure(serverURL: URL, apiKey: String, jellyfinUserID: String? = nil) {
        configure(serverURL: serverURL, apiKey: apiKey, jellyfinUserID: jellyfinUserID, session: nil)
    }

    func configure(serverURL: URL, apiKey: String, jellyfinUserID: String? = nil, session: URLSession?) {
        guard !isRetired else { return }
        self.jellyfinUserID = jellyfinUserID
        apiUserID = nil
        jellyseerrService = JellyseerrService(serverURL: serverURL, apiKey: apiKey, session: session)
    }

    // MARK: - Polling

    /// Start background polling
    public func startPolling() {
        guard !isRetired, pollingTask == nil else { return }
        isStopped = false

        let interval = pollingInterval
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await poll()
                if await isRetired {
                    return
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// Stop background polling
    public func stopPolling() {
        isStopped = true
        pollingTask?.cancel()
        pollingTask = nil
    }

    /// Permanently discards credentials and rejects subsequent background work.
    public func retire() {
        isRetired = true
        stopPolling()
        jellyseerrService = nil
    }

    /// Perform a single poll (can be called from background task). A call made
    /// while a poll is running joins it, so that no change is notified twice,
    /// and cancelling any caller ends that shared poll.
    /// - Returns: Whether the poll ran to completion.
    @discardableResult
    public func poll() async -> Bool {
        pollCallCount += 1
        let task = currentPoll ?? Task {
            defer { currentPoll = nil }
            return await performPoll()
        }
        currentPoll = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performPoll() async -> Bool {
        do {
            guard let response = try await fetchCurrentRequests(), !isInterrupted else { return false }
            let ownership = await currentOwnership()
            let includingOthers = try await store.fetchPreferences().everyonesRequestsEnabled

            // Get cached statuses for this server only; request IDs collide across servers
            let cachedStatuses = try await store.fetchAllCachedStatuses(forServerID: serverID)
            let cachedByID = Dictionary(cachedStatuses.map { ($0.requestID, $0) }) { first, _ in first }

            let newestID = response.results.map(\.id).max() ?? 0
            let marker = try await store.fetchHighestSeenRequestID(serverID: serverID)
            // Rows cached before the marker existed also prove an earlier poll.
            let highestSeen = marker ?? cachedByID.keys.max()
            if marker == nil {
                // Saved before any request is cached, so that an interrupted first poll stays silent.
                try await store.saveHighestSeenRequestID(highestSeen ?? newestID, serverID: serverID)
            }

            lookedUpTitles = [:]
            for request in response.results {
                // Delivery and upserts suspend; a stop in the meantime must end the poll
                guard !isInterrupted else { return false }
                let cached = cachedByID[request.id]
                let isNew = cached == nil && request.id > highestSeen ?? .max
                try await process(
                    request, cached: cached, isNew: isNew, ownership: ownership, includingOthers: includingOthers
                )
            }
            guard !isInterrupted else { return false }
            try await store.saveHighestSeenRequestID(max(highestSeen ?? 0, newestID), serverID: serverID)
            return true
        } catch {
            print("[RequestStatusPoller] Poll failed: \(error)")
            return false
        }
    }

    /// Asks which account the API key acts as until the server has answered once.
    private func currentOwnership() async -> RequestOwnership {
        if apiUserID == nil {
            if let fetchAPIUserID {
                apiUserID = try? await fetchAPIUserID()
            } else {
                apiUserID = try? await jellyseerrService?.verifyAuth().id
            }
        }
        return RequestOwnership(apiUserID: apiUserID, jellyfinUserID: jellyfinUserID)
    }

    private func fetchCurrentRequests() async throws -> RequestsResponse? {
        guard !isStopped else { return nil }
        if let fetchRequests {
            return try await fetchRequests()
        }
        guard let service = jellyseerrService else { return nil }
        return try await service.getRequests(take: 50, skip: 0, filter: .all, sort: .modified)
    }

    /// A cached status only moves once its change is delivered or suppressed, so
    /// that anything else is detected again by the next poll. That includes
    /// changes to a request whose owner cannot be told yet.
    private func process(
        _ request: MediaRequest,
        cached: CachedRequestStatusSnapshot?,
        isNew: Bool,
        ownership: RequestOwnership,
        includingOthers: Bool
    ) async throws {
        let knownTitle = Self.genuineTitle(request.media.displayTitle) ?? Self.genuineTitle(cached?.mediaTitle)
        let baseline = cached.map { Baseline(status: $0.status, mediaStatus: $0.mediaStatus) }
            ?? (isNew ? Baseline.unseen : nil)
        let changes = baseline.map { Self.detectChanges(since: $0, in: request, title: knownTitle) } ?? []
        // Decided before delivery, so that nothing is looked up for a filtered request.
        let deferred = if let announced = ownership.changesToAnnounce(
            changes, from: request.requestedBy, includingOthers: includingOthers
        ) {
            await deliver(announced, for: request)
        } else {
            changes
        }

        var next = Baseline(request)
        // A status this app does not know must not replace the last one it did.
        if let baseline, request.status == .unknown || !deferred.isEmpty {
            next.status = baseline.status
        }
        if let baseline, case .available = deferred.last {
            next.mediaStatus = baseline.mediaStatus
        }
        try await store.upsertCachedStatus(
            requestID: request.id,
            status: next.status,
            mediaTitle: lookedUpTitles[request.id] ?? knownTitle ?? "",
            mediaType: request.type.rawValue,
            serverID: serverID,
            mediaStatus: next.mediaStatus
        )
    }

    // MARK: - Delivery

    /// Changes to one request share a notification identifier, so an earlier one
    /// is only sent if the later one is suppressed.
    /// - Returns: The changes to offer again.
    private func deliver(
        _ changes: [RequestStatusChange],
        for request: MediaRequest
    ) async -> [RequestStatusChange] {
        var remaining = changes
        while let change = remaining.last, !isInterrupted {
            let outcome = await notify(change, serverID) { [weak self] in
                await self?.lookUpTitle(of: request)
            }
            switch outcome {
            case .delivered: return []
            case .suppressed: remaining.removeLast()
            case .deferred: return remaining
            }
        }
        return remaining
    }

    private func lookUpTitle(of request: MediaRequest) async -> String? {
        guard let tmdbId = request.media.tmdbId,
              let fetch = fetchTitle ?? jellyseerrService.map(Self.titleFetch(from:))
        else { return nil }
        let type = request.type
        let timeout = titleTimeout

        let title = try? await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await fetch(type, tmdbId) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw CancellationError()
            }
            defer { group.cancelAll() }
            return try await group.next()
        }
        lookedUpTitles[request.id] = Self.genuineTitle(title)
        return lookedUpTitles[request.id]
    }

    private static func titleFetch(from service: JellyseerrService) -> TitleFetch {
        { type, tmdbId in
            switch type {
            case .movie: try await service.getMovieDetails(tmdbId: tmdbId).title
            case .tvShow: try await service.getTVDetails(tmdbId: tmdbId).name
            }
        }
    }

    /// Earlier releases cached "Unknown" for every request.
    private static func genuineTitle(_ title: String?) -> String? {
        title == "" || title == "Unknown" ? nil : title
    }

    // MARK: - Change Detection

    private struct Baseline {
        /// What a request created since the last poll is compared with.
        static let unseen = Baseline(
            status: MediaRequest.RequestStatus.pending.rawValue,
            mediaStatus: MediaRequest.MediaAvailabilityStatus.unknown.rawValue
        )

        var status: Int
        var mediaStatus: Int?

        init(status: Int, mediaStatus: Int?) {
            self.status = status
            self.mediaStatus = mediaStatus
        }

        init(_ request: MediaRequest) {
            status = request.status.rawValue
            mediaStatus = request.is4k ? request.media.status4k : request.media.status
        }
    }

    private static func detectChanges(
        since baseline: Baseline,
        in request: MediaRequest,
        title: String?
    ) -> [RequestStatusChange] {
        var changes: [RequestStatusChange] = []
        if baseline.status == MediaRequest.RequestStatus.pending.rawValue {
            // Auto-approval records the requester as the approver.
            if request.status == .approved, request.modifiedBy?.id != request.requestedBy.id {
                changes.append(.approved(requestID: request.id, title: title))
            } else if request.status == .declined {
                changes.append(.declined(requestID: request.id, title: title))
            }
        }

        if request.status != .pending,
           request.status != .declined,
           let previous = baseline.mediaStatus,
           previous != MediaRequest.MediaAvailabilityStatus.available.rawValue,
           Baseline(request).mediaStatus == MediaRequest.MediaAvailabilityStatus.available.rawValue {
            changes.append(.available(requestID: request.id, title: title))
        }
        return changes
    }

    // MARK: - Cleanup

    /// Forgets this server, so that the next poll is a silent first poll
    public func clearCache() async {
        try? await store.deleteAllCachedStatuses(forServerID: serverID)
    }
}
