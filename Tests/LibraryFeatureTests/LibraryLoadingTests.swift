import JellyfinClient
import OfflineSync
import os
@testable import SeerApp
import SeerCore
import SwiftData
import XCTest

/// Overlapping and failing library requests, against a server whose responses
/// the test releases by hand.
@MainActor
final class LibraryLoadingTests: XCTestCase {
    private var container: ModelContainer!
    private var appState: AppState!
    private var server: ServerConfiguration!
    private var session: URLSession!
    private var model: LibraryViewModel!

    override func setUp() async throws {
        LibraryLoadingStub.state.withLock { $0 = .init() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryLoadingStub.self]
        session = URLSession(configuration: configuration)
        let schema = Schema([
            ServerConfiguration.self, CachedLibrary.self, CachedMediaItem.self,
            CachedUserProgress.self, CachedRequest.self
        ])
        container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        server = try ServerConfiguration(
            name: "Test", jellyfinURL: XCTUnwrap(URL(string: "https://library-loading.invalid")),
            jellyfinUserID: "test-user", isActive: true
        )
        container.mainContext.insert(server)
        try container.mainContext.save()
        KeychainManager.shared.saveCredential("test-token", for: server.id, key: .jellyfinAccessToken)
        KeychainManager.shared.saveCredential("test-device", for: server.id, key: .jellyfinDeviceID)
        appState = AppState()
        appState.setModelContext(container.mainContext)
        model = LibraryViewModel(appState: appState, session: session)
    }

    override func tearDown() async throws {
        LibraryLoadingStub.releaseAll()
        session.invalidateAndCancel()
        KeychainManager.shared.deleteServerCredentials(for: server.id)
        model = nil
        appState = nil
        server = nil
        container = nil
    }

    // MARK: - Overlapping queries

    func testEarlierFilterResponseNeverReplacesTheCurrentOne() async {
        LibraryLoadingStub.hold("IsUnplayed")
        LibraryLoadingStub.hold("IsFavorite")
        model.watchStatusFilter = .unwatched
        let earlier = Task { await model.filterChanged() }
        await LibraryLoadingStub.waitForHeld(1)
        model.watchStatusFilter = .favorites
        let current = Task { await model.filterChanged() }
        await LibraryLoadingStub.waitForHeld(2)

        LibraryLoadingStub.release("IsUnplayed")
        await earlier.value

        XCTAssertEqual(model.mediaItems.map(\.id), [])
        XCTAssertTrue(model.isLoading)
        LibraryLoadingStub.release("IsFavorite")
        await current.value
        XCTAssertEqual(model.mediaItems.map(\.id), ["all-IsFavorite-DateCreated-0"])
    }

    func testEarlierLibraryResponseNeverReplacesTheCurrentOne() async throws {
        LibraryLoadingStub.hold("first")
        let first = try library("first")
        let earlier = Task { await model.selectLibrary(first) }
        await LibraryLoadingStub.waitForHeld(1)
        try await model.selectLibrary(library("second"))

        LibraryLoadingStub.release("first")
        await earlier.value

        XCTAssertEqual(model.mediaItems.map(\.id), ["second-all-DateCreated-0"])
    }

    func testEarlierPageNeverExtendsANewSort() async {
        await model.filterChanged()
        LibraryLoadingStub.hold("startIndex=50")
        let page = Task { await model.loadMoreItems() }
        await LibraryLoadingStub.waitForHeld(1)
        model.sortOption = .name
        await model.filterChanged()

        LibraryLoadingStub.release("startIndex=50")
        await page.value

        XCTAssertEqual(model.mediaItems.map(\.id), ["all-all-SortName-0"])
        XCTAssertFalse(model.isLoadingMore)
        await model.loadMoreItems()
        XCTAssertEqual(model.mediaItems.map(\.id), ["all-all-SortName-0", "all-all-SortName-50"])
    }

    func testNoFurtherPageIsRequestedWhileTheFirstIsLoading() async {
        LibraryLoadingStub.hold("startIndex=0")
        let first = Task { await model.filterChanged() }
        await LibraryLoadingStub.waitForHeld(1)

        await model.loadMoreItems()

        XCTAssertEqual(LibraryLoadingStub.requests(containing: "startIndex=50"), 0)
        LibraryLoadingStub.release("startIndex=0")
        await first.value
    }

    func testFilterAndSortChangesDoNotRepeatTheCacheSync() async throws {
        container.mainContext.insert(CachedLibrary(
            id: "movies", serverConfigurationID: server.id, name: "Movies", collectionType: "movies"
        ))
        try container.mainContext.save()
        model.setupOfflineSync(modelContext: container.mainContext, networkMonitor: NetworkMonitor(isConnected: true))

        try await model.selectLibrary(library("movies"))
        model.watchStatusFilter = .favorites
        await model.filterChanged()
        model.sortOption = .name
        await model.filterChanged()

        XCTAssertEqual(LibraryLoadingStub.requests(containing: "limit=500"), 1)
    }

    // MARK: - Recently Added

    func testBulkEpisodeImportDoesNotEmptyRecentlyAdded() async {
        LibraryLoadingStub.state.withLock { $0.bulkImport = true }

        await loadHome()

        XCTAssertEqual(model.latestItems.map(\.id), ["andor"] + (0 ..< 19).map { "film-\($0)" })
        XCTAssertEqual(model.latestItems.first?.type, .series)
        // The cache reuses the row's items instead of asking again.
        XCTAssertEqual(LibraryLoadingStub.requests(containing: "/Items/Latest"), 2)
    }

    // MARK: - Freshness

    func testSuccessfulLoadReplacesTheCachedNotice() async throws {
        try cacheLibrary()

        await loadHome()

        XCTAssertFalse(model.isShowingCachedData)
        XCTAssertNotNil(model.lastSyncDate)
    }

    func testUnreachableServerKeepsTheCachedNotice() async throws {
        try cacheLibrary()
        LibraryLoadingStub.fail("library-loading.invalid")

        await loadHome()

        XCTAssertTrue(model.isShowingCachedData)
        XCTAssertNil(model.lastSyncDate)
    }

    func testOneFailedSectionIsNotReportedAsFresh() async throws {
        try cacheLibrary()
        for section in ["/UserViews", "/Items/Latest", "/UserItems/Resume"] {
            LibraryLoadingStub.state.withLock { $0.failing = [section] }
            await loadHome()

            XCTAssertTrue(model.isShowingCachedData, section)
            XCTAssertNil(model.lastSyncDate, section)
        }
    }

    func testFailedRefreshKeepsThePreviousSyncTime() async throws {
        try cacheLibrary()
        await loadHome()
        let synced = try XCTUnwrap(model.lastSyncDate)
        LibraryLoadingStub.fail("library-loading.invalid")

        await model.refresh()

        XCTAssertTrue(model.isShowingCachedData)
        XCTAssertEqual(model.lastSyncDate, synced)
    }

    // MARK: - Helpers

    private func loadHome() async {
        await model.loadHome(modelContext: container.mainContext, networkMonitor: NetworkMonitor(isConnected: true))
    }

    private func cacheLibrary() throws {
        container.mainContext.insert(CachedLibrary(id: "movies", serverConfigurationID: server.id, name: "Movies"))
        try container.mainContext.save()
    }

    private func library(_ id: String) throws -> Library {
        try JSONDecoder().decode(Library.self, from: Data(#"{"Id":"\#(id)","Name":"\#(id)"}"#.utf8))
    }
}

/// Item IDs encode the query as `[library]-filter-sort-startIndex`.
private final class LibraryLoadingStub: URLProtocol, @unchecked Sendable {
    struct State {
        var holding: [String] = []
        var failing: [String] = []
        var held: [LibraryLoadingStub] = []
        var requests: [String] = []
        var bulkImport = false
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    static func hold(_ fragment: String) {
        state.withLock { $0.holding.append(fragment) }
    }

    static func fail(_ fragment: String) {
        state.withLock { $0.failing.append(fragment) }
    }

    static func requests(containing fragment: String) -> Int {
        state.withLock { $0.requests.count { $0.contains(fragment) } }
    }

    static func waitForHeld(_ count: Int) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while state.withLock({ $0.held.count < count }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Expected \(count) held requests") }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    static func release(_ fragment: String) {
        let released = state.withLock { state in
            state.holding.removeAll { $0 == fragment }
            let matches = state.held.filter { $0.matches(fragment) }
            state.held.removeAll { $0.matches(fragment) }
            return matches
        }
        released.forEach { $0.respond() }
    }

    static func releaseAll() {
        let released = state.withLock { state in
            defer { state = State() }
            return state.held
        }
        released.forEach { $0.respond() }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let held = Self.state.withLock { state in
            state.requests.append(request.url?.absoluteString ?? "")
            // The cache sync (limit=500) is not the query under test.
            guard query("limit") != "500", state.holding.contains(where: matches) else { return false }
            state.held.append(self)
            return true
        }
        if !held {
            respond()
        }
    }

    override func stopLoading() {}

    private func matches(_ fragment: String) -> Bool {
        request.url?.absoluteString.contains(fragment) == true
    }

    private func query(_ name: String) -> String? {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        return items?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func respond() {
        guard let url = request.url, !Self.state.withLock({ $0.failing.contains(where: matches) }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let id = [query("parentId") ?? "all", query("filters") ?? "all", query("sortBy"), query("startIndex")]
            .compactMap(\.self).joined(separator: "-")
        let item = #"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie"}"#
        var body = url.path.hasSuffix("/Items/Latest") ? "[\(item)]"
            : #"{"Items":[\#(item)],"TotalRecordCount":100,"StartIndex":0}"#
        if Self.state.withLock({ $0.bulkImport }) {
            body = bulkImportBody(for: url) ?? body
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// 150 episodes of one series, newer than 30 movies. As on a real server,
    /// `limit` counts files, before any grouping by series.
    private func bulkImportBody(for url: URL) -> String? {
        let series = #"{"Id":"andor","Name":"Andor","Type":"Series"}"#
        if query("ids") == "andor" {
            return #"{"Items":[\#(series)],"TotalRecordCount":1,"StartIndex":0}"#
        }
        guard url.path.hasSuffix("/Items/Latest"), let limit = query("limit").flatMap(Int.init) else { return nil }
        let episodes = (0 ..< 150).map {
            #"{"Id":"episode-\#($0)","Name":"Episode","Type":"Episode","SeriesId":"andor"}"#
        }
        let movies = (0 ..< 30).map { #"{"Id":"film-\#($0)","Name":"Film","Type":"Movie"}"# }
        var files = Array((episodes + movies).prefix(limit))
        if query("groupItems") != "false" {
            files = [series] + files.filter { $0.contains("Movie") }
        }
        return "[\(files.joined(separator: ","))]"
    }
}
