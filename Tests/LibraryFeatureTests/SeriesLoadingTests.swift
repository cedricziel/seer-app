import JellyfinClient
import OfflineSync
import os
@testable import SeerApp
import SeerCore
import SwiftData
import XCTest

/// Opening a series: what appears before the offline cache is filled, and what
/// happens to that background sync when the server changes.
@MainActor
final class SeriesLoadingTests: XCTestCase {
    private var container: ModelContainer!
    private var appState: AppState!
    private var server: ServerConfiguration!
    private var otherServer: ServerConfiguration!
    private var session: URLSession!
    private var model: SeriesDetailViewModel!

    override func setUp() async throws {
        SeriesLoadingStub.state.withLock { $0 = .init() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SeriesLoadingStub.self]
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
            name: "First", jellyfinURL: XCTUnwrap(URL(string: "https://series-loading.invalid")),
            jellyfinUserID: "test-user", isActive: true
        )
        otherServer = try ServerConfiguration(
            name: "Second", jellyfinURL: XCTUnwrap(URL(string: "https://other.invalid")),
            jellyfinUserID: "test-user"
        )
        container.mainContext.insert(server)
        container.mainContext.insert(otherServer)
        try container.mainContext.save()
        KeychainManager.shared.saveCredential("test-token", for: server.id, key: .jellyfinAccessToken)
        KeychainManager.shared.saveCredential("test-device", for: server.id, key: .jellyfinDeviceID)
        appState = AppState()
        appState.setModelContext(container.mainContext)
        model = SeriesDetailViewModel(
            series: MediaItem(id: "series", name: "Show", type: .series), appState: appState, session: session
        )
        model.setupOfflineSync(modelContext: container.mainContext, networkMonitor: NetworkMonitor(isConnected: true))
    }

    override func tearDown() async throws {
        SeriesLoadingStub.releaseAll()
        session.invalidateAndCancel()
        KeychainManager.shared.deleteServerCredentials(for: server.id)
        model = nil
        appState = nil
        server = nil
        otherServer = nil
        container = nil
    }

    func testSeasonsAndResumeAppearBeforeTheCacheSync() async throws {
        // Only the cache sync asks for the second season.
        SeriesLoadingStub.hold("parentId=s2")
        let loading = Task { await model.loadSeasons() }
        await SeriesLoadingStub.waitForHeld()

        XCTAssertFalse(model.isLoadingSeasons)
        XCTAssertEqual(model.seasons.map(\.id), ["s1", "s2", "s3"])
        XCTAssertEqual(model.selectedSeasonID, "s1")
        XCTAssertEqual(model.nextUpEpisode(for: "s1")?.id, "s1-e1")

        SeriesLoadingStub.releaseAll()
        await loading.value
        XCTAssertEqual(try cachedIDs(), ["s1", "s2", "s3", "s1-e1", "s2-e1", "s3-e1"])
    }

    func testServerSwitchStopsTheCacheSync() async throws {
        SeriesLoadingStub.hold("parentId=s2")
        let loading = Task { await model.loadSeasons() }
        await SeriesLoadingStub.waitForHeld()

        appState.switchServer(to: otherServer.id)
        SeriesLoadingStub.releaseAll()
        await loading.value

        XCTAssertEqual(SeriesLoadingStub.requests(containing: "parentId=s3"), 0)
        XCTAssertFalse(try cachedIDs().contains("s2-e1"))
    }

    func testSeasonsFromThePreviousServerAreDropped() async throws {
        SeriesLoadingStub.hold("parentId=series")
        let loading = Task { await model.loadSeasons() }
        await SeriesLoadingStub.waitForHeld()

        appState.switchServer(to: otherServer.id)
        SeriesLoadingStub.releaseAll()
        await loading.value

        XCTAssertEqual(model.seasons.map(\.id), [])
        XCTAssertFalse(model.isLoadingSeasons)
        XCTAssertEqual(try cachedIDs(), [])
    }

    private func cachedIDs() throws -> Set<String> {
        try Set(container.mainContext.fetch(FetchDescriptor<CachedMediaItem>()).map(\.id))
    }
}

/// Three seasons with one unplayed episode each.
private final class SeriesLoadingStub: URLProtocol, @unchecked Sendable {
    struct State {
        var holding: [String] = []
        var held: [SeriesLoadingStub] = []
        var requests: [String] = []
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    static func hold(_ fragment: String) {
        state.withLock { $0.holding.append(fragment) }
    }

    static func requests(containing fragment: String) -> Int {
        state.withLock { $0.requests.count { $0.contains(fragment) } }
    }

    static func waitForHeld() async {
        let deadline = ContinuousClock.now + .seconds(5)
        while state.withLock({ $0.held.isEmpty }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Expected a held request") }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    static func releaseAll() {
        let released = state.withLock { state in
            defer {
                state.holding = []
                state.held = []
            }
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
        let url = request.url?.absoluteString ?? ""
        let held = Self.state.withLock { state in
            state.requests.append(url)
            guard state.holding.contains(where: url.contains) else { return false }
            state.held.append(self)
            return true
        }
        if !held {
            respond()
        }
    }

    override func stopLoading() {}

    private func respond() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let parentID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("parentId") == .orderedSame }?.value ?? ""
        let items = parentID == "series"
            ? (1 ... 3).map { #"{"Id":"s\#($0)","Name":"Season \#($0)","Type":"Season","SeriesId":"series"}"# }
            : [#"{"Id":"\#(parentID)-e1","Name":"Episode","Type":"Episode","SeriesId":"series"}"#]
        let body = #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count),"StartIndex":0}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
