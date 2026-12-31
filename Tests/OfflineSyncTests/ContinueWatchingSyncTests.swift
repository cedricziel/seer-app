import JellyfinClient
@testable import OfflineSync
import os
import SeerCore
import SwiftData
import XCTest

/// The cached Continue Watching row follows the server, except for progress
/// this device has not uploaded yet.
@MainActor
final class ContinueWatchingSyncTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var service: MediaItemSyncService!
    private var server: ServerConfiguration!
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
        service = MediaItemSyncService(modelContext: context)
        server = try ServerConfiguration(
            name: "Test", jellyfinURL: XCTUnwrap(URL(string: "https://resume.invalid"))
        )
        context.insert(server)
        try context.save()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResumeFixtureProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        session.invalidateAndCancel()
        ResumeFixtureProtocol.positions.withLock { $0 = [] }
        service = nil
        context = nil
        container = nil
        server = nil
        try await super.tearDown()
    }

    func testItemsFinishedElsewhereLeaveContinueWatching() async throws {
        try cache("finished", position: 100)
        serve([("watching", 50)])

        try await sync()

        XCTAssertEqual(try continueWatching(), ["watching": 50])
    }

    func testServerPositionReplacesAFurtherCachedOne() async throws {
        try cache("rewound", position: 100)
        serve([("rewound", 10)])

        try await sync()

        XCTAssertEqual(try continueWatching(), ["rewound": 10])
    }

    func testUnsyncedProgressIsKept() async throws {
        try cache("missing", position: 100)
        try cache("older-on-server", position: 100)
        for id in ["missing", "older-on-server"] {
            context.insert(CachedUserProgress(
                mediaItemId: id, serverConfigurationID: server.id, playbackPositionTicks: 100
            ))
        }
        try context.save()
        serve([("older-on-server", 10)])

        try await sync()

        XCTAssertEqual(try continueWatching(), ["missing": 100, "older-on-server": 100])
    }

    func testAFullResponseClearsNothing() async throws {
        try cache("beyond-the-limit", position: 100)
        serve((0 ..< 200).map { ("r\($0)", 1) })

        try await sync()

        XCTAssertEqual(try cachedPosition("beyond-the-limit"), 100)
    }

    // MARK: - Helpers

    private func cache(_ id: String, position: Int64) throws {
        context.insert(CachedMediaItem(
            id: id, serverConfigurationID: server.id, name: id, mediaType: "Movie",
            playbackPositionTicks: position
        ))
        try context.save()
    }

    private func serve(_ positions: [(String, Int64)]) {
        ResumeFixtureProtocol.positions.withLock { $0 = positions }
    }

    private func sync() async throws {
        let client = JellyfinService(
            serverURL: server.jellyfinURL,
            accessToken: "test-token", userID: "test-user", deviceID: "test-device", session: session
        )
        try await service.syncContinueWatching(serverConfig: server, service: client)
    }

    private func continueWatching() throws -> [String: Int64] {
        let items = try service.getCachedContinueWatching(serverConfigurationID: server.id)
        return Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.playbackPositionTicks ?? 0) })
    }

    private func cachedPosition(_ id: String) throws -> Int64? {
        try service.getCachedItem(id: id, serverConfigurationID: server.id)?.playbackPositionTicks
    }
}

/// Serves the resume list, honoring its `limit`.
private class ResumeFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let positions = OSAllocatedUnfairLock<[(String, Int64)]>(initialState: [])

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "resume.invalid"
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
        let limit = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("limit") == .orderedSame }?.value.flatMap(Int.init)
        let all = Self.positions.withLock { $0 }
        let items = all.prefix(limit ?? all.count).map { id, position in
            #"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","UserData":{"PlaybackPositionTicks":\#(position)}}"#
        }.joined(separator: ",")
        let body = #"{"Items":[\#(items)],"TotalRecordCount":\#(all.count),"StartIndex":0}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
