import JellyfinClient
@testable import OfflineSync
import SeerCore
import SwiftData
import XCTest

/// Regression coverage for `MediaItemSyncService.syncItems`.
///
/// The service used to look up existing rows by `libraryId` during a library
/// sync, so items first cached by a latest-items sync (`libraryId == nil`)
/// were inserted a second time. The next latest-items sync then trapped in
/// `Dictionary(uniqueKeysWithValues:)` on the duplicate id.
@MainActor
final class MediaItemSyncServiceTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var service: MediaItemSyncService!
    private var serverConfig: ServerConfiguration!

    override func setUp() async throws {
        try await super.setUp()
        let schema = Schema([
            ServerConfiguration.self,
            CachedLibrary.self,
            CachedMediaItem.self,
            CachedUserProgress.self,
            CachedRequest.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = container.mainContext
        service = MediaItemSyncService(modelContext: context)

        serverConfig = ServerConfiguration(
            name: "Test",
            jellyfinURL: URL(string: "https://jellyfin.example.com")!
        )
        context.insert(serverConfig)
        try context.save()
    }

    override func tearDown() async throws {
        service = nil
        context = nil
        container = nil
        serverConfig = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func movie(_ id: String, name: String? = nil) -> MediaItem {
        MediaItem(id: id, name: name ?? "Movie \(id)", type: .movie)
    }

    private func makeLibrary(_ id: String = "lib-1") throws -> CachedLibrary {
        let library = CachedLibrary(id: id, serverConfigurationID: serverConfig.id, name: "Movies")
        context.insert(library)
        try context.save()
        return library
    }

    private func cachedItems(id: String? = nil) throws -> [CachedMediaItem] {
        let descriptor: FetchDescriptor<CachedMediaItem> = if let id {
            FetchDescriptor(predicate: #Predicate { $0.id == id })
        } else {
            FetchDescriptor()
        }
        return try context.fetch(descriptor)
    }

    // MARK: - Tests

    func testLibrarySyncAfterLatestSync_updatesRowInsteadOfDuplicating() async throws {
        // Latest-items sync caches the movie without a library
        try await service.syncItems([movie("a")], serverConfig: serverConfig, library: nil)
        XCTAssertEqual(try cachedItems(id: "a").count, 1)
        XCTAssertNil(try cachedItems(id: "a").first?.libraryId)

        // Library sync of the same movie must reuse that row
        let library = try makeLibrary()
        try await service.syncItems(
            [movie("a", name: "Renamed"), movie("b")],
            serverConfig: serverConfig,
            library: library
        )

        let rowsForA = try cachedItems(id: "a")
        XCTAssertEqual(rowsForA.count, 1, "Library sync must not insert a second row for the same id")
        XCTAssertEqual(rowsForA.first?.libraryId, library.id)
        XCTAssertEqual(rowsForA.first?.name, "Renamed")
        XCTAssertEqual(try cachedItems().count, 2)

        // A subsequent latest-items sync must not trap on duplicate keys
        try await service.syncItems([movie("a")], serverConfig: serverConfig, library: nil)
        XCTAssertEqual(try cachedItems().count, 2)
    }

    func testSync_collapsesPreexistingDuplicateRows() async throws {
        // Simulate what CloudKit merges can produce: two rows with one id
        for _ in 0 ..< 2 {
            context.insert(
                CachedMediaItem(
                    id: "dup",
                    serverConfigurationID: serverConfig.id,
                    name: "Dup",
                    mediaType: "Movie"
                )
            )
        }
        try context.save()
        XCTAssertEqual(try cachedItems(id: "dup").count, 2)

        try await service.syncItems([movie("dup")], serverConfig: serverConfig, library: nil)

        XCTAssertEqual(try cachedItems(id: "dup").count, 1)
    }

    func testSync_keepsSeasonsAndEpisodesOfACollapsedDuplicate() async throws {
        // Each row has its own child, so whichever row is dropped has one.
        for suffix in ["a", "b"] {
            let series = CachedMediaItem(
                id: "series", serverConfigurationID: serverConfig.id, name: "Show", mediaType: "Series"
            )
            let season = CachedMediaItem(
                id: "season", serverConfigurationID: serverConfig.id, name: "Season", mediaType: "Season"
            )
            let special = CachedMediaItem(
                id: "special-\(suffix)", serverConfigurationID: serverConfig.id, name: "S", mediaType: "Season"
            )
            let episode = CachedMediaItem(
                id: "episode-\(suffix)", serverConfigurationID: serverConfig.id, name: "E", mediaType: "Episode"
            )
            context.insert(series)
            context.insert(season)
            context.insert(special)
            context.insert(episode)
            special.parentSeries = series
            episode.parentSeason = season
        }
        try context.save()

        try await service.syncItems(
            [
                MediaItem(id: "series", name: "Show", type: .series),
                MediaItem(id: "season", name: "Season", type: .season)
            ],
            serverConfig: serverConfig,
            library: nil
        )

        let series = try XCTUnwrap(cachedItems(id: "series").first)
        let season = try XCTUnwrap(cachedItems(id: "season").first)
        XCTAssertEqual(try cachedItems(id: "series").count, 1)
        XCTAssertEqual(try cachedItems(id: "season").count, 1)
        XCTAssertEqual(Set((series.seasons ?? []).map(\.id)), ["special-a", "special-b"])
        XCTAssertEqual(Set((season.episodes ?? []).map(\.id)), ["episode-a", "episode-b"])
        XCTAssertEqual(try cachedItems().count, 6)
    }

    func testLibrarySync_removesItemsNoLongerOnServer() async throws {
        let library = try makeLibrary()
        try await service.syncItems([movie("a"), movie("b")], serverConfig: serverConfig, library: library)
        XCTAssertEqual(try cachedItems().count, 2)

        try await service.syncItems([movie("a")], serverConfig: serverConfig, library: library)

        XCTAssertEqual(try cachedItems(id: "b").count, 0, "Item gone from the library must be deleted")
        XCTAssertEqual(try cachedItems(id: "a").count, 1)
    }

    func testLatestSync_doesNotDeleteUnrelatedItems() async throws {
        let library = try makeLibrary()
        try await service.syncItems([movie("a"), movie("b")], serverConfig: serverConfig, library: library)

        // Latest sync returns only "a"; "b" must survive because no library scope applies
        try await service.syncItems([movie("a")], serverConfig: serverConfig, library: nil)

        XCTAssertEqual(try cachedItems().count, 2)
    }

    func testLibrarySync_cleanupDoesNotCrossServers() async throws {
        // The same server added twice (e.g. internal and external URL) yields
        // two configurations whose libraries share Jellyfin's library ID.
        let otherServer = try ServerConfiguration(
            name: "Other",
            jellyfinURL: XCTUnwrap(URL(string: "https://other.example.com"))
        )
        context.insert(otherServer)
        let libraryA = CachedLibrary(id: "shared-lib", serverConfigurationID: serverConfig.id, name: "Movies")
        let libraryB = CachedLibrary(id: "shared-lib", serverConfigurationID: otherServer.id, name: "Movies")
        context.insert(libraryA)
        context.insert(libraryB)
        try context.save()

        try await service.syncItems([movie("a"), movie("b")], serverConfig: serverConfig, library: libraryA)
        try await service.syncItems([movie("a"), movie("b")], serverConfig: otherServer, library: libraryB)
        XCTAssertEqual(try cachedItems(id: "b").count, 2)

        // Server A's library no longer has "b"; server B's row must survive
        try await service.syncItems([movie("a")], serverConfig: serverConfig, library: libraryA)

        let remaining = try cachedItems(id: "b")
        XCTAssertEqual(remaining.count, 1, "Cleanup must be scoped to the syncing server")
        XCTAssertEqual(remaining.first?.serverConfigurationID, otherServer.id)
    }

    func testSeriesSyncLinksOnlyTheSyncingAccountsItems() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SeriesSyncFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let otherServer = try ServerConfiguration(
            name: "Other", jellyfinURL: XCTUnwrap(URL(string: "https://series-sync.invalid"))
        )
        context.insert(otherServer)
        let series = MediaItem(id: "series", name: "Show", type: .series)
        let season = MediaItem(id: "season", name: "Season", type: .season, seriesId: "series")
        let episode = MediaItem(id: "episode", name: "Episode", type: .episode, seriesId: "series")
        try await service.syncItems([series, season, episode], serverConfig: otherServer, library: nil)
        try await service.syncItems([series], serverConfig: serverConfig, library: nil)
        let client = try JellyfinService(
            serverURL: XCTUnwrap(URL(string: "https://series-sync.invalid")),
            accessToken: "test-token", userID: "test-user", deviceID: "test-device", session: session
        )

        try await service.syncSeriesDetails(seriesId: "series", serverConfig: serverConfig, service: client)

        let seasons = try cachedItems(id: "season")
        let episodes = try cachedItems(id: "episode")
        let activeSeason = try XCTUnwrap(seasons.first { $0.serverConfigurationID == serverConfig.id })
        let activeEpisode = try XCTUnwrap(episodes.first { $0.serverConfigurationID == serverConfig.id })
        let otherSeason = try XCTUnwrap(seasons.first { $0.serverConfigurationID == otherServer.id })
        let otherEpisode = try XCTUnwrap(episodes.first { $0.serverConfigurationID == otherServer.id })
        XCTAssertEqual(activeSeason.parentSeries?.serverConfigurationID, serverConfig.id)
        XCTAssertEqual(activeEpisode.parentSeason?.serverConfigurationID, serverConfig.id)
        XCTAssertNil(otherSeason.parentSeries)
        XCTAssertNil(otherEpisode.parentSeason)
    }

    func testSync_isScopedToServerConfiguration() async throws {
        let otherServer = try ServerConfiguration(
            name: "Other",
            jellyfinURL: XCTUnwrap(URL(string: "https://other.example.com"))
        )
        context.insert(otherServer)
        try context.save()

        try await service.syncItems([movie("shared")], serverConfig: serverConfig, library: nil)
        try await service.syncItems([movie("shared")], serverConfig: otherServer, library: nil)

        let rows = try cachedItems(id: "shared")
        XCTAssertEqual(rows.count, 2, "Same item id on two servers must be two rows")
        XCTAssertEqual(Set(rows.map(\.serverConfigurationID)), [serverConfig.id, otherServer.id])
    }
}

private class SeriesSyncFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "series-sync.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let itemType = query.first { $0.name.caseInsensitiveCompare("includeItemTypes") == .orderedSame }?.value
        let parentID = query.first { $0.name.caseInsensitiveCompare("parentId") == .orderedSame }?.value
        guard (itemType == "Season" && parentID == "series") || (itemType == "Episode" && parentID == "season") else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let itemJSON = itemType == "Season"
            ? #"{"Id":"season","Name":"Season","Type":"Season","SeriesId":"series"}"#
            : #"{"Id":"episode","Name":"E","Type":"Episode","SeriesId":"series"}"#
        let body = #"{"Items":["# + itemJSON + #"],"TotalRecordCount":1,"StartIndex":0}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
