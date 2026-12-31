import JellyfinClient
import os
@testable import SeerApp
import SeerCore
import SeerUI
import SwiftData
import XCTest

@MainActor
final class OnboardingServerSelectionTests: XCTestCase {
    private var appState: AppState!
    private var modelContainer: ModelContainer!

    override func setUp() async throws {
        try await super.setUp()
        modelContainer = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        appState = AppState()
        appState.setModelContext(ModelContext(modelContainer))
    }

    override func tearDown() async throws {
        appState = nil
        modelContainer = nil
        try await super.tearDown()
    }

    // MARK: - Choosing another server while a check is running

    func testLatePasswordCheckDoesNotReplaceNewerServer() async throws {
        try await assertLateCheckIsIgnored(slowServerHasQuickConnect: false)
    }

    func testLateQuickConnectCheckDoesNotReplaceNewerServer() async throws {
        try await assertLateCheckIsIgnored(slowServerHasQuickConnect: true)
    }

    private func assertLateCheckIsIgnored(slowServerHasQuickConnect: Bool) async throws {
        try addServer(named: "Slow", url: "https://slow.invalid")
        try addServer(named: "Fast", url: "https://fast.invalid")
        let slow = SuspendedAvailabilityTransport()
        let model = makeModel(
            quickConnectTransportFactory: { url -> any QuickConnectTransport in
                if url.host == "slow.invalid" {
                    return slow
                }
                return UnavailableQuickConnectTransport()
            }
        )
        defer { model.stop() }

        try model.selectSuggestion(suggestion(named: "Slow", in: model))
        try await Self.waitFor(timeout: 1) { slow.availability != nil }
        try model.selectSuggestion(suggestion(named: "Fast", in: model))
        try await Self.waitFor(timeout: 1) { model.phase == .password(serverDisplay: "Fast") }
        model.passwordUsername = "typed"
        slow.finish(isEnabled: slowServerHasQuickConnect)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(model.phase, .password(serverDisplay: "Fast"))
        XCTAssertEqual(model.passwordUsername, "typed")
        XCTAssertEqual(model.selectedServer?.displayName, "Fast")
    }

    func testLateCheckDoesNotLeaveManualEntry() async throws {
        try addServer(named: "Slow", url: "https://slow.invalid")
        let slow = SuspendedAvailabilityTransport()
        let model = makeModel(quickConnectTransportFactory: { _ in slow })
        defer { model.stop() }

        try model.selectSuggestion(suggestion(named: "Slow", in: model))
        try await Self.waitFor(timeout: 1) { slow.availability != nil }
        model.tapManualEntry()
        slow.finish(isEnabled: false)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(model.phase, .manualEntry)
    }

    func testLatePasswordResponseDoesNotSignInAfterChoosingAnotherServer() async throws {
        try addServer(named: "First", url: "https://first.invalid")
        try addServer(named: "Second", url: "https://second.invalid")
        var pending: CheckedContinuation<OnboardingViewModel.PasswordAuthResult, Never>?
        let model = makeModel(
            passwordAuthenticator: { _, _, _ in await withCheckedContinuation { pending = $0 } }
        )
        defer { model.stop() }
        try model.selectSuggestion(suggestion(named: "First", in: model))
        try await Self.waitFor(timeout: 1) { model.phase == .password(serverDisplay: "First") }
        model.passwordUsername = "tester"
        let submission = Task { await model.submitPassword() }
        try await Self.waitFor(timeout: 1) { pending != nil }

        model.backToWelcome()
        XCTAssertFalse(model.isAuthenticating)
        try model.selectSuggestion(suggestion(named: "Second", in: model))
        try await Self.waitFor(timeout: 1) { model.phase == .password(serverDisplay: "Second") }
        let response = try JSONDecoder().decode(AuthResponse.self, from: Data("""
        {"User": {"Id": "user", "Name": "tester"}, "AccessToken": "token", "ServerId": "server"}
        """.utf8))
        pending?.resume(returning: .init(response: response, deviceID: "device"))
        await submission.value

        XCTAssertEqual(model.phase, .password(serverDisplay: "Second"))
        XCTAssertFalse(appState.isAuthenticated)
    }

    // MARK: - Adding a server that is already saved

    func testAddingAKnownServerRefreshesItsLogin() async throws {
        let saved = try addServer(named: "Saved", url: "https://media.invalid", userID: "user")
        appState.saveJellyfinCredentials(
            serverID: saved.id, accessToken: "old-token", userID: "user", deviceID: "shared-device"
        )
        defer { KeychainManager.shared.deleteServerCredentials(for: saved.id) }

        try await signIn(url: "http://found.local:8096", token: "new-token", userID: "user", deviceID: "local-device")

        XCTAssertEqual(appState.servers.map(\.id), [saved.id])
        XCTAssertEqual(appState.activeServerID, saved.id)
        XCTAssertEqual(saved.name, "Saved")
        XCTAssertEqual(saved.jellyfinURL.host, "media.invalid")
        XCTAssertEqual(appState.jellyfinAccessToken, "new-token")
        XCTAssertEqual(appState.jellyfinDeviceID, "local-device")
    }

    func testAddingAnotherUserKeepsTheSavedLogin() async throws {
        let saved = try addServer(named: "Saved", url: "https://media.invalid", userID: "user")
        appState.saveJellyfinCredentials(
            serverID: saved.id, accessToken: "old-token", userID: "user", deviceID: "shared-device"
        )
        defer { appState.servers.forEach { KeychainManager.shared.deleteServerCredentials(for: $0.id) } }

        try await signIn(url: "https://media.invalid", token: "other-token", userID: "other", deviceID: "local-device")

        XCTAssertEqual(appState.servers.count, 2)
        let credentials = appState.jellyfinCredentials(for: saved.id)
        XCTAssertEqual(credentials?.accessToken, "old-token")
        XCTAssertEqual(credentials?.deviceId, "shared-device")
    }

    private func signIn(url: String, token: String, userID: String, deviceID: String) async throws {
        let response = try JSONDecoder().decode(AuthResponse.self, from: Data("""
        {"User": {"Id": "\(userID)", "Name": "tester"}, "AccessToken": "\(token)", "ServerId": "server"}
        """.utf8))
        let model = makeModel(
            serverInfoFetcher: ServerInfoFetcher(transport: SameServerInfoTransport()),
            passwordAuthenticator: { _, _, _ in .init(response: response, deviceID: deviceID) }
        )
        defer { model.stop() }
        model.tapManualEntry()
        model.manualURL = url
        await model.validateManualURLAndAdvance()
        model.passwordUsername = "tester"
        await model.submitPassword()
    }

    // MARK: - Servers found after the first render

    func testDiscoveredServerUpdatesTheWelcomeScreen() async throws {
        let engine = ManualBonjourEngine()
        let model = makeModel(bonjour: BonjourDiscovery(engine: engine))
        defer { model.stop() }
        model.start()
        XCTAssertNil(model.welcomeSuggestions.primary)
        var updates = 0
        let observation = model.objectWillChange.sink { updates += 1 }
        defer { observation.cancel() }

        try engine.report(.discovered(DiscoveredJellyfinServer(
            id: "found",
            name: "Found",
            host: "found.local",
            port: 8096,
            url: XCTUnwrap(URL(string: "http://found.local:8096"))
        )))
        try await Self.waitFor(timeout: 1) { model.welcomeSuggestions.primary?.title == "Found" }

        XCTAssertGreaterThan(updates, 0)
    }

    // MARK: - Returning to a server that is still signed in

    func testChoosingSignedInServerReturnsToItWithoutPassword() throws {
        let working = try addServer(named: "Working", url: "https://working.invalid")
        let signedOut = try addServer(named: "Signed out", url: "https://signed-out.invalid")
        appState.saveJellyfinCredentials(
            serverID: working.id, accessToken: "token", userID: "user", deviceID: "device"
        )
        defer { KeychainManager.shared.deleteServerCredentials(for: working.id) }
        appState.switchServer(to: signedOut.id)
        XCTAssertFalse(appState.isAuthenticated)
        let model = makeModel()
        defer { model.stop() }

        try model.selectSuggestion(suggestion(named: "Working", in: model))

        XCTAssertTrue(appState.isAuthenticated)
        XCTAssertEqual(appState.activeServerID, working.id)
        XCTAssertEqual(appState.jellyfinAccessToken, "token")
        XCTAssertEqual(appState.servers.count, 2)
    }

    func testRejectedLoginThatIsStillStoredAsksForThePassword() async throws {
        let server = try addServer(named: "Rejected", url: "https://rejected.invalid", userID: "user")
        appState.saveJellyfinCredentials(
            serverID: server.id, accessToken: "token", userID: "user", deviceID: "device"
        )
        defer { KeychainManager.shared.deleteServerCredentials(for: server.id) }
        appState.handleSessionExpired(
            scope: .jellyfin,
            serverURL: server.jellyfinURL,
            credentialFingerprint: AuthSessionEvent.fingerprint(of: "token")
        )
        KeychainManager.shared.saveCredential("token", for: server.id, key: .jellyfinAccessToken)
        let model = makeModel()
        defer { model.stop() }

        let entry = try suggestion(named: "Rejected", in: model)
        XCTAssertEqual(entry.subtitle, "Sign back in")
        model.selectSuggestion(entry)
        try await Self.waitFor(timeout: 30) { model.phase == .password(serverDisplay: "Rejected") }

        XCTAssertFalse(appState.isAuthenticated)
    }

    @discardableResult
    private func addServer(
        named name: String,
        url: String,
        userID: String? = nil
    ) throws -> ServerConfiguration {
        let server = try ServerConfiguration(
            name: name, jellyfinURL: XCTUnwrap(URL(string: url)), jellyfinUserID: userID
        )
        appState.addServer(server)
        return server
    }

    private func suggestion(
        named name: String,
        in model: OnboardingViewModel
    ) throws -> WelcomeView.Suggestion {
        let suggestions = model.welcomeSuggestions
        return try XCTUnwrap(([suggestions.primary].compactMap(\.self) + suggestions.secondary).first {
            $0.title == name
        })
    }

    private func makeModel(
        bonjour: BonjourDiscovery? = nil,
        serverInfoFetcher: ServerInfoFetcher = ServerInfoFetcher(),
        quickConnectTransportFactory: @escaping OnboardingViewModel.QuickConnectTransportFactory = { _ in
            UnavailableQuickConnectTransport()
        },
        passwordAuthenticator: OnboardingViewModel.PasswordAuthenticator? = nil
    ) -> OnboardingViewModel {
        OnboardingViewModel(
            appState: appState,
            onboardingManager: OnboardingManager(),
            bonjour: bonjour,
            serverInfoFetcher: serverInfoFetcher,
            quickConnectTransportFactory: quickConnectTransportFactory,
            passwordAuthenticator: passwordAuthenticator
        )
    }

    private static func waitFor(
        timeout: TimeInterval,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Condition not met within \(timeout)s")
    }
}

private struct SameServerInfoTransport: ServerInfoTransport {
    func fetchPublicInfo(from _: URL) async throws -> Data {
        Data(#"{"Id": "server", "ProductName": "Jellyfin Server", "ServerName": "Media"}"#.utf8)
    }
}

private final class ManualBonjourEngine: BonjourEngine {
    private let handler = OSAllocatedUnfairLock<(@Sendable (BonjourDiscoveryEvent) -> Void)?>(initialState: nil)

    func start(handler: @escaping @Sendable (BonjourDiscoveryEvent) -> Void) {
        self.handler.withLock { $0 = handler }
    }

    func cancel() {
        handler.withLock { $0 = nil }
    }

    func report(_ event: BonjourDiscoveryEvent) {
        handler.withLock { $0 }?(event)
    }
}

private struct UnavailableQuickConnectTransport: QuickConnectTransport {
    func isEnabled(serverURL _: URL) async throws -> Bool {
        false
    }

    func initiate(serverURL _: URL) async throws -> QuickConnectInitiateResponse {
        throw QuickConnectSession.QuickConnectError.notEnabled
    }

    func pollState(serverURL _: URL, secret _: String) async throws -> QuickConnectStateResponse {
        throw QuickConnectSession.QuickConnectError.notEnabled
    }

    func authenticate(serverURL _: URL, secret _: String) async throws -> AuthResponse {
        throw QuickConnectSession.QuickConnectError.notEnabled
    }
}

@MainActor
private final class SuspendedAvailabilityTransport: QuickConnectTransport {
    var availability: CheckedContinuation<Bool, Never>?

    func finish(isEnabled: Bool) {
        availability?.resume(returning: isEnabled)
        availability = nil
    }

    func isEnabled(serverURL _: URL) async throws -> Bool {
        await withCheckedContinuation { availability = $0 }
    }

    func initiate(serverURL _: URL) async throws -> QuickConnectInitiateResponse {
        .init(code: "SLOW12", secret: "slow-secret")
    }

    func pollState(serverURL _: URL, secret _: String) async throws -> QuickConnectStateResponse {
        .init(authenticated: false)
    }

    func authenticate(serverURL _: URL, secret _: String) async throws -> AuthResponse {
        throw QuickConnectSession.QuickConnectError.invalidResponse
    }
}
