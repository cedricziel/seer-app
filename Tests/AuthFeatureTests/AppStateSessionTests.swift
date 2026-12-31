@testable import SeerCore
import SwiftData
import XCTest

@MainActor
final class AppStateSessionTests: XCTestCase {
    private var appState: AppState!
    private var container: ModelContainer!
    private var server: ServerConfiguration!

    override func setUp() async throws {
        try await super.setUp()
        container = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        appState = AppState()
        appState.setModelContext(ModelContext(container))
        server = try ServerConfiguration(
            name: "Home",
            jellyfinURL: XCTUnwrap(URL(string: "https://jellyfin.invalid")),
            jellyseerrURL: URL(string: "https://requests.invalid")
        )
        appState.addServer(server)
        appState.saveJellyfinCredentials(serverID: server.id, accessToken: "token", userID: "user", deviceID: "device")
        appState.saveJellyseerrCredentials(serverID: server.id, apiKey: "key", permissions: 2)
    }

    override func tearDown() async throws {
        KeychainManager.shared.deleteServerCredentials(for: server.id)
        server = nil
        appState = nil
        container = nil
        try await super.tearDown()
    }

    func testRejectedJellyseerrLoginKeepsJellyfinSession() {
        appState.handleSessionExpired(scope: .jellyseerr, serverURL: server.jellyseerrURL)

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertEqual(appState.jellyfinAccessToken, "token")
        XCTAssertNil(appState.jellyseerrAPIKey)
        XCTAssertEqual(appState.jellyseerrUserPermissions, 0)
        XCTAssertEqual(appState.sessionExpiredMessage?.contains("Reconnect Jellyseerr"), true)
    }

    func testRejectedJellyfinLoginSignsOutAndKeepsServer() {
        appState.handleSessionExpired(scope: .jellyfin, serverURL: server.jellyfinURL)

        XCTAssertFalse(appState.isAuthenticated)
        XCTAssertNil(appState.jellyfinAccessToken)
        XCTAssertEqual(appState.jellyseerrAPIKey, "key")
        XCTAssertEqual(appState.servers.map(\.id), [server.id])
    }
}
