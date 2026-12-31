import JellyfinClient
@testable import OfflineSync
import os
import SeerCore
import SwiftData
import XCTest

/// `syncLibraryItems` against a fixture server with more items than one page.
/// The store syncs through CloudKit, so a wrongly deleted row is deleted on
/// every device.
@MainActor
final class LibraryItemSyncTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var serverConfig: ServerConfiguration!
    private var session: URLSession!

    override func setUp() async throws {
        try await super.setUp()
        let schema = Schema([
            ServerConfiguration.self, CachedLibrary.self, CachedMediaItem.self,
            CachedUserProgress.self, CachedRequest.self
        ])
        container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        context = container.mainContext
        serverConfig = try ServerConfiguration(
            name: "Test", jellyfinURL: XCTUnwrap(URL(string: "https://library-sync.invalid"))
        )
        context.insert(serverConfig)
        try context.save()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryFixtureProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        session.invalidateAndCancel()
        LibraryFixtureProtocol.catalog.withLock { $0 = [] }
        context = nil
        container = nil
        serverConfig = nil
        try await super.tearDown()
    }

    func testLargeTVLibraryKeepsEverySeries() async throws {
        // Episode sort names start with digits, so they precede the series.
        serve(episodes(600) + [("s1", "Series"), ("s2", "Series")])
        let library = try makeLibrary(collectionType: "tvshows")
        try cache("s1", type: "Series", in: library)

        try await sync(library)

        XCTAssertEqual(try cachedIDs(), ["s1", "s2"])
    }

    func testTruncatedResponseDeletesNothing() async throws {
        serve((0 ..< 501).map { ("m\($0)", "Movie") })
        let library = try makeLibrary(collectionType: "movies")
        try cache("m500", type: "Movie", in: library)
        try cache("removed", type: "Movie", in: library)

        try await sync(library)

        let ids = try cachedIDs()
        XCTAssertTrue(ids.isSuperset(of: ["m0", "m500", "removed"]))
        XCTAssertEqual(ids.count, 502)
    }

    func testCompleteListPrunesOnlyTheRequestedType() async throws {
        serve([("s1", "Series")])
        let library = try makeLibrary(collectionType: "tvshows")
        try cache("removed", type: "Series", in: library)
        try cache("season", type: "Season", in: library)
        try cache("episode", type: "Episode", in: library)

        try await sync(library)

        XCTAssertEqual(try cachedIDs(), ["s1", "season", "episode"])
    }

    func testLargeMixedLibraryKeepsMoviesAndSeries() async throws {
        serve(episodes(600) + [("m1", "Movie"), ("s1", "Series")])
        let library = try makeLibrary(collectionType: nil)
        try cache("removed", type: "Movie", in: library)
        try cache("e599", type: "Episode", in: library)

        try await sync(library)

        let ids = try cachedIDs()
        XCTAssertTrue(ids.isSuperset(of: ["m1", "s1", "e0", "e599"]))
        XCTAssertFalse(ids.contains("removed"))
    }

    func testOtherLibraryTypesCacheEveryItem() async throws {
        serve([("album", "MusicAlbum"), ("song", "Audio")])
        let library = try makeLibrary(collectionType: "music")
        try cache("removed", type: "Audio", in: library)

        try await sync(library)

        XCTAssertEqual(try cachedIDs(), ["album", "song"])
    }

    // MARK: - Helpers

    private func episodes(_ count: Int) -> [(String, String)] {
        (0 ..< count).map { ("e\($0)", "Episode") }
    }

    private func serve(_ items: [(String, String)]) {
        LibraryFixtureProtocol.catalog.withLock { $0 = items.map { .init(id: $0.0, type: $0.1) } }
    }

    private func makeLibrary(collectionType: String?) throws -> CachedLibrary {
        let library = CachedLibrary(
            id: "library", serverConfigurationID: serverConfig.id, name: "Library", collectionType: collectionType
        )
        context.insert(library)
        try context.save()
        return library
    }

    private func cache(_ id: String, type: String, in library: CachedLibrary) throws {
        context.insert(CachedMediaItem(
            id: id, serverConfigurationID: serverConfig.id, name: id, mediaType: type,
            libraryId: library.id, library: library
        ))
        try context.save()
    }

    private func sync(_ library: CachedLibrary) async throws {
        let client = JellyfinService(
            serverURL: serverConfig.jellyfinURL,
            accessToken: "test-token", userID: "test-user", deviceID: "test-device", session: session
        )
        try await MediaItemSyncService(modelContext: context)
            .syncLibraryItems(library: library, serverConfig: serverConfig, service: client)
    }

    private func cachedIDs() throws -> Set<String> {
        try Set(context.fetch(FetchDescriptor<CachedMediaItem>()).map(\.id))
    }
}

/// Serves `/Items` from `catalog`, which is in the server's sort order.
private class LibraryFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Item {
        let id: String
        let type: String
    }

    static let catalog = OSAllocatedUnfairLock<[Item]>(initialState: [])

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "library-sync.invalid"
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
        func values(_ name: String) -> [String] {
            query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                .flatMap { ($0.value ?? "").split(separator: ",").map(String.init) }
        }
        let types = values("includeItemTypes")
        let matches = Self.catalog.withLock { $0 }.filter { types.isEmpty || types.contains($0.type) }
        let start = values("startIndex").first.flatMap { Int($0) } ?? 0
        let limit = values("limit").first.flatMap { Int($0) } ?? matches.count
        let items = matches.dropFirst(start).prefix(limit)
            .map { #"{"Id":"\#($0.id)","Name":"\#($0.id)","Type":"\#($0.type)"}"# }
            .joined(separator: ",")
        let body = #"{"Items":[\#(items)],"TotalRecordCount":\#(matches.count),"StartIndex":\#(start)}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
