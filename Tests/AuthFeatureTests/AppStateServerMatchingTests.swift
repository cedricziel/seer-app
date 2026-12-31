@testable import SeerCore
import SwiftData
import XCTest

@MainActor
final class AppStateServerMatchingTests: XCTestCase {
    private let suiteName = "AppStateServerMatchingTests"
    private var container: ModelContainer!
    private var appState: AppState!

    override func setUp() async throws {
        try await super.setUp()
        container = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        appState = try AppState(defaults: XCTUnwrap(UserDefaults(suiteName: suiteName)))
        appState.setModelContext(container.mainContext)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        appState = nil
        container = nil
        try await super.tearDown()
    }

    func testMatchesTheSameAddressWrittenDifferently() async throws {
        let saved = try addServer(url: "https://media.invalid/jellyfin", userID: "user")

        let match = try await match(url: "HTTPS://Media.invalid:443/jellyfin/", userID: "user")

        XCTAssertEqual(match, saved.id)
    }

    func testMatchesTheInternalAddress() async throws {
        let saved = try addServer(url: "https://media.invalid", userID: "user", internalURL: "http://10.0.0.2:8096")

        let match = try await match(url: "http://10.0.0.2:8096/", userID: "user")

        XCTAssertEqual(match, saved.id)
    }

    func testMatchesAnotherAddressOfTheSameServer() async throws {
        let saved = try addServer(url: "https://media.invalid", userID: "user")

        let match = try await match(
            url: "http://10.0.0.2:8096", userID: "user", reported: ["media.invalid": "server"]
        )

        XCTAssertEqual(match, saved.id)
    }

    func testDifferentUserOnTheSameServerStaysSeparate() async throws {
        try addServer(url: "https://media.invalid", userID: "user")

        let match = try await match(
            url: "https://media.invalid", userID: "other", reported: ["media.invalid": "server"]
        )

        XCTAssertNil(match)
    }

    func testDifferentServersStaySeparate() async throws {
        try addServer(url: "https://media.invalid", userID: "user")
        try addServer(url: "https://offline.invalid", userID: "user")

        let match = try await match(
            url: "https://media.invalid:8920", userID: "user", reported: ["media.invalid": "another-server"]
        )

        XCTAssertNil(match)
    }

    func testPrefersTheActiveEntryAmongExistingDuplicates() async throws {
        try addServer(url: "https://media.invalid", userID: "user")
        let active = try addServer(url: "https://media.invalid", userID: "user")
        try addServer(url: "https://media.invalid", userID: "user")
        appState.switchServer(to: active.id)

        let match = try await match(url: "https://media.invalid", userID: "user")

        XCTAssertEqual(match, active.id)
    }

    private func match(
        url: String,
        userID: String,
        reported: [String: String] = [:]
    ) async throws -> UUID? {
        try await appState.savedServer(
            matching: XCTUnwrap(URL(string: url)),
            serverID: "server",
            userID: userID,
            serverInfoFetcher: ServerInfoFetcher(transport: ReportedServerIDs(idsByHost: reported))
        )?.id
    }

    @discardableResult
    private func addServer(url: String, userID: String, internalURL: String? = nil) throws -> ServerConfiguration {
        let server = try ServerConfiguration(
            name: "Saved",
            jellyfinURL: XCTUnwrap(URL(string: url)),
            jellyfinUserID: userID,
            internalJellyfinURL: internalURL.flatMap(URL.init(string:))
        )
        appState.addServer(server)
        return server
    }
}

private struct ReportedServerIDs: ServerInfoTransport {
    let idsByHost: [String: String]

    func fetchPublicInfo(from baseURL: URL) async throws -> Data {
        guard let host = baseURL.host, let id = idsByHost[host] else {
            throw URLError(.cannotConnectToHost)
        }
        return Data(#"{"Id": "\#(id)", "ProductName": "Jellyfin Server"}"#.utf8)
    }
}
