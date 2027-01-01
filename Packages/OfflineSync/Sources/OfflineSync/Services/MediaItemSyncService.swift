import Foundation
import JellyfinClient
import SeerCore
import SwiftData

/// Handles syncing of media items
@MainActor
public final class MediaItemSyncService {
    private let modelContext: ModelContext
    private let conflictResolver = ConflictResolver()

    /// Maximum items to cache per library
    private let maxItemsPerLibrary = 500

    /// Maximum total cached items
    private let maxTotalItems = 2000

    public init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    // MARK: - Library Items Sync

    /// Syncs items for a specific library
    public func syncLibraryItems(
        library: CachedLibrary,
        serverConfig: ServerConfiguration,
        service: JellyfinService
    ) async throws {
        for types in itemTypeQueries(for: library.collectionType) {
            let response = try await service.getItems(
                parentID: library.id,
                includeItemTypes: types,
                limit: maxItemsPerLibrary,
                startIndex: 0
            )
            try await syncItems(
                response.items,
                serverConfig: serverConfig,
                library: library,
                listedTypes: types,
                isCompleteList: response.items.count == response.totalRecordCount
            )
        }
    }

    /// Item types to request for a library; `nil` means every type.
    ///
    /// Episodes sort before series, so an unfiltered request can fill the page
    /// without returning a single series.
    private func itemTypeQueries(for collectionType: String?) -> [[MediaItem.MediaType]?] {
        switch collectionType.flatMap(Library.CollectionType.init(rawValue:)) {
        case .movies: [[.movie]]
        case .tvshows: [[.series]]
        // Mixed libraries report no type.
        case nil, .unknown: [[.movie, .series], nil]
        default: [nil]
        }
    }

    /// Syncs continue watching items
    public func syncContinueWatching(
        serverConfig: ServerConfiguration,
        service: JellyfinService
    ) async throws {
        // Well above the 20 shown, so the list is usually complete.
        let limit = 200
        let items = try await service.getContinueWatching(limit: limit)
        try await syncItems(items, serverConfig: serverConfig, library: nil)
        if items.count < limit {
            try clearResumePositions(missingFrom: items, serverConfigurationID: serverConfig.id)
        }
    }

    /// Syncs latest items
    public func syncLatestItems(
        serverConfig: ServerConfiguration,
        service: JellyfinService
    ) async throws {
        let items = try await service.getLatestItems(limit: 20)
        try await syncLatestItems(items, serverConfig: serverConfig)
    }

    /// Caches latest items the caller has already fetched.
    public func syncLatestItems(_ items: [MediaItem], serverConfig: ServerConfiguration) async throws {
        try await syncItems(items, serverConfig: serverConfig, library: nil)
    }

    /// Syncs series details (seasons and episodes), one season at a time.
    /// Stops without writing once the task is cancelled or `isCurrent` is false.
    public func syncSeriesDetails(
        seriesId: String,
        serverConfig: ServerConfiguration,
        service: JellyfinService,
        isCurrent: () -> Bool = { true }
    ) async throws {
        // Fetch seasons
        let seasons = try await service.getSeasons(seriesId: seriesId)
        try Task.checkCancellation()
        guard isCurrent() else { return }
        try await syncItems(seasons, serverConfig: serverConfig, library: nil)
        linkSeasonsToSeries(seriesId: seriesId, seasons: seasons, serverConfigurationID: serverConfig.id)

        // Fetch episodes for each season
        for season in seasons {
            let episodes = try await service.getEpisodes(seasonId: season.id)
            try Task.checkCancellation()
            guard isCurrent() else { return }
            try await syncItems(episodes, serverConfig: serverConfig, library: nil)

            // Link episodes to season
            linkEpisodesToSeason(seasonId: season.id, episodes: episodes, serverConfigurationID: serverConfig.id)
        }

        // Saves the links made after the last `syncItems`.
        try modelContext.save()
    }

    public func updateCachedItemProgress(
        mediaItemId: String,
        serverConfigurationID: UUID,
        playbackPositionTicks: Int64,
        isFavorite: Bool,
        isPlayed: Bool
    ) {
        let desc = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.id == mediaItemId && $0.serverConfigurationID == serverConfigurationID
            }
        )
        guard let item = try? modelContext.fetch(desc).first else { return }
        item.playbackPositionTicks = playbackPositionTicks
        item.isFavorite = isFavorite
        item.isPlayed = isPlayed
        item.lastPlayedDate = Date()
        try? modelContext.save()
    }

    public func getCachedItems(for libraryId: String?, serverConfigurationID: UUID) throws -> [CachedMediaItem] {
        let descriptor = if let libraryId {
            FetchDescriptor<CachedMediaItem>(
                predicate: #Predicate {
                    $0.serverConfigurationID == serverConfigurationID && $0.libraryId == libraryId
                },
                sortBy: [SortDescriptor(\.name)]
            )
        } else {
            FetchDescriptor<CachedMediaItem>(
                predicate: #Predicate { $0.serverConfigurationID == serverConfigurationID },
                sortBy: [SortDescriptor(\.name)]
            )
        }
        return try modelContext.fetch(descriptor)
    }

    /// Gets one cached item, scoped to the server that cached it.
    ///
    /// Media IDs repeat across servers, so an unscoped lookup can return the
    /// wrong server's row.
    public func getCachedItem(id: String, serverConfigurationID: UUID) throws -> CachedMediaItem? {
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.id == id && $0.serverConfigurationID == serverConfigurationID
            }
        )
        return try modelContext.fetch(descriptor).first
    }

    /// Gets cached continue watching items
    public func getCachedContinueWatching(
        serverConfigurationID: UUID
    ) throws -> [CachedMediaItem] {
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.serverConfigurationID == serverConfigurationID &&
                    ($0.playbackPositionTicks ?? 0) > 0 &&
                    $0.isPlayed == false
            },
            sortBy: [SortDescriptor(\.lastPlayedDate, order: .reverse)]
        )
        var fetchDescriptor = descriptor
        fetchDescriptor.fetchLimit = 20
        return try modelContext.fetch(fetchDescriptor)
    }

    /// Gets cached seasons for a series
    public func getCachedSeasons(seriesId: String, serverConfigurationID: UUID) throws -> [CachedMediaItem] {
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.serverConfigurationID == serverConfigurationID &&
                    $0.seriesId == seriesId && $0.mediaType == "Season"
            },
            sortBy: [SortDescriptor(\.indexNumber)]
        )
        return try modelContext.fetch(descriptor)
    }

    /// Gets cached episodes for a season
    public func getCachedEpisodes(seasonId: String, serverConfigurationID: UUID) throws -> [CachedMediaItem] {
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.serverConfigurationID == serverConfigurationID &&
                    $0.parentSeasonStoredId == seasonId && $0.mediaType == "Episode"
            },
            sortBy: [SortDescriptor(\.indexNumber)]
        )
        return try modelContext.fetch(descriptor)
    }

    // MARK: - Cleanup

    /// Removes items older than the specified date for one server.
    ///
    /// Scoped by server: a global cutoff would delete recently synced rows
    /// that merely belong to a server the user has not opened lately.
    public func removeOldItems(olderThan date: Date, serverConfigurationID: UUID) throws {
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.serverConfigurationID == serverConfigurationID && $0.lastSyncedAt < date
            }
        )
        let oldItems = try modelContext.fetch(descriptor)
        for item in oldItems {
            modelContext.delete(item)
        }
        try modelContext.save()
    }

    /// Removes all items for a server
    public func removeItems(for serverConfigurationID: UUID) throws {
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate { $0.serverConfigurationID == serverConfigurationID }
        )
        let items = try modelContext.fetch(descriptor)
        for item in items {
            modelContext.delete(item)
        }
        try modelContext.save()
    }

    /// Enforces storage limits by removing oldest items
    public func enforceStorageLimits() throws {
        let countDescriptor = FetchDescriptor<CachedMediaItem>()
        let totalCount = try modelContext.fetchCount(countDescriptor)

        guard totalCount > maxTotalItems else { return }

        // Remove oldest items to get under the limit
        let itemsToRemove = totalCount - maxTotalItems
        let descriptor = FetchDescriptor<CachedMediaItem>(
            sortBy: [SortDescriptor(\.lastSyncedAt)]
        )
        var fetchDescriptor = descriptor
        fetchDescriptor.fetchLimit = itemsToRemove

        let oldestItems = try modelContext.fetch(fetchDescriptor)
        for item in oldestItems {
            modelContext.delete(item)
        }
        try modelContext.save()
    }

    // MARK: - Private Methods

    func syncItems(
        _ serverItems: [MediaItem],
        serverConfig: ServerConfiguration,
        library: CachedLibrary?,
        listedTypes: [MediaItem.MediaType]? = nil,
        isCompleteList: Bool = true
    ) async throws {
        let configID = serverConfig.id

        // The caller awaited the network before reaching this point. If the
        // server was deleted meanwhile, its cache was already cleared; writing
        // now would leave rows keyed to a server nothing can clean up.
        guard serverExists(configID) else { return }

        let serverIds = Set(serverItems.map(\.id))

        // Look up existing rows by (server, item id) regardless of which
        // library they were first cached under. Latest / continue-watching
        // syncs cache items with `libraryId == nil`; a later library sync must
        // update those rows rather than insert a second row with the same id.
        let ids = Array(serverIds)
        let byIdDescriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate { $0.serverConfigurationID == configID && ids.contains($0.id) }
        )
        let matchingItems = try modelContext.fetch(byIdDescriptor)

        // The CloudKit-backed store cannot enforce uniqueness, so duplicates
        // can still arrive from other devices. Keep the first row per id and
        // drop the rest instead of trapping in `Dictionary(uniqueKeysWithValues:)`.
        var existingById: [String: CachedMediaItem] = [:]
        for item in matchingItems {
            if let kept = existingById[item.id] {
                // Deleting a row cascades to its seasons and episodes.
                for season in item.seasons ?? [] {
                    season.parentSeries = kept
                }
                for episode in item.episodes ?? [] {
                    episode.parentSeason = kept
                }
                modelContext.delete(item)
            } else {
                existingById[item.id] = item
            }
        }

        // Update or create items
        let unsynced = try unsyncedItemIDs(serverConfigurationID: configID)
        for serverItem in serverItems {
            if let existing = existingById[serverItem.id] {
                updateCachedItem(
                    existing, from: serverItem, library: library,
                    keepingLocalProgress: unsynced.contains(serverItem.id)
                )
            } else {
                let cached = createCachedItem(from: serverItem, serverConfig: serverConfig, library: library)
                modelContext.insert(cached)
            }
        }

        // Remove items from this library that no longer exist on server. Only a
        // complete list proves that, and only for the types it was asked for.
        if let library, isCompleteList {
            let libId = library.id
            let libraryDescriptor = FetchDescriptor<CachedMediaItem>(
                predicate: #Predicate { $0.serverConfigurationID == configID && $0.libraryId == libId }
            )
            let listed = listedTypes.map { Set($0.map(\.rawValue)) }
            let libraryItems = try modelContext.fetch(libraryDescriptor)
            for existing in libraryItems
                where !serverIds.contains(existing.id) && listed?.contains(existing.mediaType) != false {
                modelContext.delete(existing)
            }
        }

        try modelContext.save()
        try enforceStorageLimits()
    }

    private func createCachedItem(
        from serverItem: MediaItem,
        serverConfig: ServerConfiguration,
        library: CachedLibrary?
    ) -> CachedMediaItem {
        CachedMediaItem(
            id: serverItem.id,
            serverConfigurationID: serverConfig.id,
            name: serverItem.name,
            overview: serverItem.overview,
            year: serverItem.year,
            communityRating: serverItem.communityRating,
            officialRating: serverItem.officialRating,
            runTimeTicks: serverItem.runTimeTicks,
            mediaType: serverItem.type.rawValue,
            seriesId: serverItem.seriesId,
            seriesName: serverItem.seriesName,
            seasonName: serverItem.seasonName,
            indexNumber: serverItem.indexNumber,
            parentIndexNumber: serverItem.parentIndexNumber,
            playbackPositionTicks: serverItem.userData?.playbackPositionTicks,
            playCount: serverItem.userData?.playCount,
            isFavorite: serverItem.userData?.isFavorite ?? false,
            isPlayed: serverItem.userData?.played ?? false,
            lastPlayedDate: serverItem.userData?.lastPlayedDate,
            imageBlurHashPrimary: serverItem.imageBlurHashes?.primary?.values.first,
            imageBlurHashBackdrop: serverItem.imageBlurHashes?.backdrop?.values.first,
            lastSyncedAt: Date(),
            premiereDate: serverItem.premiereDate,
            container: serverItem.container,
            videoCodec: serverItem.videoCodec,
            audioCodec: serverItem.audioCodec,
            videoResolution: serverItem.videoResolution,
            audioChannels: serverItem.audioChannels,
            libraryId: library?.id,
            library: library
        )
    }

    /// Items whose local progress has not reached the server yet.
    private func unsyncedItemIDs(serverConfigurationID: UUID) throws -> Set<String> {
        let descriptor = FetchDescriptor<CachedUserProgress>(
            predicate: #Predicate { $0.serverConfigurationID == serverConfigurationID }
        )
        return try Set(modelContext.fetch(descriptor).map(\.mediaItemId))
    }

    /// Items the server no longer lists as resumable were finished or reset
    /// elsewhere. Only videos, the media type the resume list is asked for.
    private func clearResumePositions(missingFrom items: [MediaItem], serverConfigurationID: UUID) throws {
        guard serverExists(serverConfigurationID) else { return }
        let listed = Set(items.map(\.id))
        let unsynced = try unsyncedItemIDs(serverConfigurationID: serverConfigurationID)
        let descriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate {
                $0.serverConfigurationID == serverConfigurationID && ($0.playbackPositionTicks ?? 0) > 0
            }
        )
        let videoTypes: Set = ["Movie", "Episode"]
        for item in try modelContext.fetch(descriptor) where videoTypes.contains(item.mediaType) {
            guard !listed.contains(item.id), !unsynced.contains(item.id) else { continue }
            item.playbackPositionTicks = 0
        }
        try modelContext.save()
    }

    private func updateCachedItem(
        _ cached: CachedMediaItem,
        from serverItem: MediaItem,
        library: CachedLibrary?,
        keepingLocalProgress: Bool
    ) {
        // Server wins for metadata
        cached.name = serverItem.name
        cached.overview = serverItem.overview
        cached.year = serverItem.year
        cached.communityRating = serverItem.communityRating
        cached.officialRating = serverItem.officialRating
        cached.runTimeTicks = serverItem.runTimeTicks
        cached.seriesId = serverItem.seriesId
        cached.seriesName = serverItem.seriesName
        cached.seasonName = serverItem.seasonName
        cached.indexNumber = serverItem.indexNumber
        cached.parentIndexNumber = serverItem.parentIndexNumber
        cached.imageBlurHashPrimary = serverItem.imageBlurHashes?.primary?.values.first
        cached.imageBlurHashBackdrop = serverItem.imageBlurHashes?.backdrop?.values.first
        cached.premiereDate = serverItem.premiereDate
        cached.lastSyncedAt = Date()

        // Update format information
        cached.container = serverItem.container
        cached.videoCodec = serverItem.videoCodec
        cached.audioCodec = serverItem.audioCodec
        cached.videoResolution = serverItem.videoResolution
        cached.audioChannels = serverItem.audioChannels

        if let library {
            cached.library = library
            cached.libraryId = library.id
        }

        cached.playCount = serverItem.userData?.playCount

        // Progress still waiting to upload is newer than what the server reports.
        guard !keepingLocalProgress else { return }
        if let serverPosition = serverItem.userData?.playbackPositionTicks {
            cached.playbackPositionTicks = serverPosition
        }
        cached.isFavorite = serverItem.userData?.isFavorite ?? false
        cached.isPlayed = serverItem.userData?.played ?? false
        cached.lastPlayedDate = serverItem.userData?.lastPlayedDate
    }

    private func linkEpisodesToSeason(seasonId: String, episodes: [MediaItem], serverConfigurationID: UUID) {
        let seasonDescriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate { $0.id == seasonId && $0.serverConfigurationID == serverConfigurationID }
        )
        guard let season = try? modelContext.fetch(seasonDescriptor).first else { return }

        let episodeIds = episodes.map(\.id)
        let episodeDescriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate { episodeIds.contains($0.id) && $0.serverConfigurationID == serverConfigurationID }
        )
        guard let cachedEpisodes = try? modelContext.fetch(episodeDescriptor) else { return }

        for episode in cachedEpisodes {
            episode.parentSeason = season
            episode.parentSeasonStoredId = seasonId
        }
        season.episodes = cachedEpisodes
    }

    private func linkSeasonsToSeries(seriesId: String, seasons: [MediaItem], serverConfigurationID: UUID) {
        let seriesDescriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate { $0.id == seriesId && $0.serverConfigurationID == serverConfigurationID }
        )
        guard let series = try? modelContext.fetch(seriesDescriptor).first else { return }

        let seasonIds = seasons.map(\.id)
        let seasonDescriptor = FetchDescriptor<CachedMediaItem>(
            predicate: #Predicate { seasonIds.contains($0.id) && $0.serverConfigurationID == serverConfigurationID }
        )
        guard let cachedSeasons = try? modelContext.fetch(seasonDescriptor) else { return }

        for season in cachedSeasons {
            season.parentSeries = series
            season.parentSeriesStoredId = seriesId
        }
        series.seasons = cachedSeasons
    }

    /// Whether the configuration that started this sync still exists.
    private func serverExists(_ serverConfigurationID: UUID) -> Bool {
        let descriptor = FetchDescriptor<ServerConfiguration>(
            predicate: #Predicate { $0.id == serverConfigurationID }
        )
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }
}
