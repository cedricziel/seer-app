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
        reject("key", scope: .jellyseerr)

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertEqual(appState.jellyfinAccessToken, "token")
        XCTAssertNil(appState.jellyseerrAPIKey)
        XCTAssertEqual(appState.jellyseerrUserPermissions, 0)
        XCTAssertEqual(appState.sessionExpiredMessage?.contains("Reconnect Jellyseerr"), true)
    }

    func testRejectedJellyfinLoginSignsOutAndKeepsServer() {
        reject("token", scope: .jellyfin)

        XCTAssertFalse(appState.isAuthenticated)
        XCTAssertNil(appState.jellyfinAccessToken)
        XCTAssertEqual(appState.jellyseerrAPIKey, "key")
        XCTAssertEqual(appState.servers.map(\.id), [server.id])
    }

    func testRejectedOldTokenKeepsTheNewerLogin() {
        storeToken("newer-token")
        let before = appState.serviceConfigurationID

        reject("token", scope: .jellyfin)

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertEqual(appState.jellyfinAccessToken, "newer-token")
        XCTAssertNil(appState.sessionExpiredMessage)
        let refreshed = appState.serviceConfigurationID
        XCTAssertNotEqual(refreshed, before)

        reject("token", scope: .jellyfin)
        XCTAssertEqual(appState.serviceConfigurationID, refreshed)
    }

    func testRejectedOldJellyseerrKeyKeepsTheNewerKey() {
        KeychainManager.shared.saveCredential("newer-key", for: server.id, key: .jellyseerrAPIKey)

        reject("key", scope: .jellyseerr)

        XCTAssertEqual(appState.jellyseerrAPIKey, "newer-key")
        XCTAssertEqual(appState.jellyseerrUserPermissions, 2)
        XCTAssertNil(appState.sessionExpiredMessage)
    }

    func testRejectedTokenThatCouldNotBeDeletedStaysSignedOut() {
        reject("token", scope: .jellyfin)
        // Same state as a refused delete: the rejected token is still stored.
        storeToken("token")

        appState.refreshAfterSync()

        XCTAssertFalse(appState.isAuthenticated)
        XCTAssertFalse(appState.isSignedIn(to: server.id))
    }

    func testNewerTokenArrivingLaterSignsInAgain() {
        reject("token", scope: .jellyfin)
        storeToken("newer-token")

        appState.refreshAfterSync()

        XCTAssertTrue(appState.isAuthenticated)
    }

    func testSigningInAgainAcceptsAReissuedToken() {
        reject("token", scope: .jellyfin)

        appState.saveJellyfinCredentials(serverID: server.id, accessToken: "token", userID: "user", deviceID: "device")

        XCTAssertTrue(appState.isAuthenticated)
    }

    func testExpiryEventIdentifiesTheCredentialWithoutContainingIt() async throws {
        let url = try XCTUnwrap(URL(string: "https://event-\(UUID().uuidString.lowercased()).invalid"))
        let received = expectation(
            forNotification: AuthSessionEvent.expired, object: nil
        ) { notification in
            guard AuthSessionEvent.serverURL(from: notification) == url else { return false }
            return AuthSessionEvent.credentialFingerprint(from: notification)
                == AuthSessionEvent.fingerprint(of: "secret-token")
                && !String(describing: notification.userInfo).contains("secret-token")
        }

        AuthSessionEvent.postExpired(scope: .jellyfin, serverURL: url, credential: "secret-token")

        await fulfillment(of: [received], timeout: 30)
    }

    private func reject(_ credential: String, scope: AuthSessionEvent.Scope) {
        appState.handleSessionExpired(
            scope: scope,
            serverURL: scope == .jellyfin ? server.jellyfinURL : server.jellyseerrURL,
            credentialFingerprint: AuthSessionEvent.fingerprint(of: credential)
        )
    }

    private func storeToken(_ token: String) {
        KeychainManager.shared.saveCredential(token, for: server.id, key: .jellyfinAccessToken)
    }
}
