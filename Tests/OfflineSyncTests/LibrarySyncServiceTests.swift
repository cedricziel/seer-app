import JellyfinClient
@testable import OfflineSync
import SeerCore
import SwiftData
import XCTest

@MainActor
final class LibrarySyncServiceTests: XCTestCase {
    func testSyncCollapsesDuplicateLibrariesAndKeepsTheirItems() async throws {
        let schema = Schema([
            ServerConfiguration.self, CachedLibrary.self, CachedMediaItem.self,
            CachedUserProgress.self, CachedRequest.self
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        let context = container.mainContext
        let server = try ServerConfiguration(
            name: "Test", jellyfinURL: XCTUnwrap(URL(string: "https://library-rows.invalid"))
        )
        context.insert(server)
        // What an iCloud import from a second device leaves behind.
        for itemID in ["a", "b"] {
            let library = CachedLibrary(id: "movies", serverConfigurationID: server.id, name: "Movies")
            context.insert(library)
            context.insert(CachedMediaItem(
                id: itemID, serverConfigurationID: server.id, name: itemID, mediaType: "Movie",
                libraryId: library.id, library: library
            ))
        }
        try context.save()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LibraryRowsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = JellyfinService(
            serverURL: server.jellyfinURL,
            accessToken: "test-token", userID: "test-user", deviceID: "test-device", session: session
        )

        try await LibrarySyncService(modelContext: context).syncLibraries(serverConfig: server, service: client)

        let libraries = try context.fetch(FetchDescriptor<CachedLibrary>())
        XCTAssertEqual(libraries.map(\.id), ["movies"])
        XCTAssertEqual(Set((libraries.first?.items ?? []).map(\.id)), ["a", "b"])
        XCTAssertEqual(try context.fetch(FetchDescriptor<CachedMediaItem>()).count, 2)
    }
}

private class LibraryRowsProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "library-rows.invalid"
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
        let body = #"{"Items":[{"Id":"movies","Name":"Movies","CollectionType":"movies"}]}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
