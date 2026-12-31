import CoreData
@testable import SeerCore
import SwiftData
import XCTest

/// Two `AppState` instances with separate defaults over one container stand in
/// for two devices that share the synced database.
@MainActor
final class AppStateActiveServerTests: XCTestCase {
    private var container: ModelContainer!
    private var suiteNames: [String] = []
    private var credentialedIDs: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        container = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
    }

    override func tearDown() async throws {
        suiteNames.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        credentialedIDs.forEach { KeychainManager.shared.deleteServerCredentials(for: $0) }
        suiteNames = []
        credentialedIDs = []
        container = nil
        try await super.tearDown()
    }

    /// CloudKit posts its sync events from a background queue.
    func testSyncEventPostedOffTheMainThreadIsAccepted() async throws {
        let device = try makeDevice()

        await Task.detached {
            NotificationCenter.default.post(
                name: NSPersistentCloudKitContainer.eventChangedNotification,
                object: nil
            )
        }.value

        withExtendedLifetime(device) {}
    }

    func testSwitchingOnOneDeviceLeavesAnotherUnchanged() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let family = try insertServer("Family", signedIn: true)
        let phone = try makeDevice()
        let tablet = try makeDevice()

        phone.switchServer(to: family.id)
        tablet.refreshAfterSync()

        XCTAssertEqual(phone.activeServerID, family.id)
        XCTAssertEqual(tablet.activeServerID, home.id)
        XCTAssertTrue(tablet.isAuthenticated)
    }

    func testUpgradeKeepsActiveServerAndSession() throws {
        _ = try insertServer("Recent", lastUsed: .now, signedIn: true)
        let active = try insertServer("Active", isActive: true, lastUsed: .distantPast, signedIn: true)

        let upgraded = try makeDevice()

        XCTAssertEqual(upgraded.activeServerID, active.id)
        XCTAssertTrue(upgraded.isAuthenticated)
        XCTAssertEqual(upgraded.servers.count, 2)
        XCTAssertTrue(active.isActive)
    }

    func testUpgradeWithTwoActiveRowsPrefersTheSignedInServer() throws {
        _ = try insertServer("Signed out", isActive: true, lastUsed: .now)
        let working = try insertServer("Working", isActive: true, lastUsed: .distantPast, signedIn: true)

        let upgraded = try makeDevice()

        XCTAssertEqual(upgraded.activeServerID, working.id)
        XCTAssertTrue(upgraded.isAuthenticated)
    }

    func testSeedingHappensOnlyOnce() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let family = try insertServer("Family", signedIn: true)
        let defaults = try makeDefaults()
        _ = makeDevice(defaults: defaults)

        home.isActive = false
        family.isActive = true
        let relaunched = makeDevice(defaults: defaults)

        XCTAssertEqual(relaunched.activeServerID, home.id)
    }

    func testSwitchKeepsSyncedFlagForOlderVersions() throws {
        let home = try insertServer("Home", isActive: true)
        let family = try insertServer("Family")
        let device = try makeDevice()

        device.switchServer(to: family.id)

        XCTAssertTrue(home.isActive)
        XCTAssertFalse(family.isActive)
    }

    func testRemotelyDeletedActiveServerFallsBackToASignedInServer() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        _ = try insertServer("Signed out", lastUsed: .now)
        let family = try insertServer("Family", lastUsed: .distantPast, signedIn: true)
        let device = try makeDevice()
        device.setJellyseerrPermissions(2)

        container.mainContext.delete(home)
        try container.mainContext.save()
        device.refreshAfterSync()

        XCTAssertEqual(device.activeServerID, family.id)
        XCTAssertTrue(device.isAuthenticated)
        XCTAssertEqual(device.jellyseerrUserPermissions, 0)
    }

    func testRemotelyDeletedOnlyServerSignsOut() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let device = try makeDevice()

        container.mainContext.delete(home)
        try container.mainContext.save()
        device.refreshAfterSync()

        XCTAssertNil(device.activeServer)
        XCTAssertFalse(device.isAuthenticated)
    }

    func testServerImportedAfterLaunchSignsInOnANewDevice() throws {
        let device = try makeDevice()
        XCTAssertFalse(device.isAuthenticated)

        let home = try insertServer("Home", isActive: true, signedIn: true)
        device.refreshAfterSync()

        XCTAssertEqual(device.activeServerID, home.id)
        XCTAssertTrue(device.isAuthenticated)
    }

    func testDeletingTheFlaggedServerFlagsAnotherForOlderVersions() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let family = try insertServer("Family", signedIn: true)
        let device = try makeDevice()

        device.deleteServer(home)

        XCTAssertTrue(family.isActive)
        XCTAssertEqual(device.activeServerID, family.id)
    }

    func testDeletingAnInactiveServerKeepsTheActiveOne() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let family = try insertServer("Family", signedIn: true)
        let device = try makeDevice()
        device.switchServer(to: family.id)

        device.deleteServer(home)

        XCTAssertEqual(device.activeServerID, family.id)
        XCTAssertTrue(device.isAuthenticated)
    }

    func testAddingAServerDoesNotSwitchAwayFromTheActiveOne() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let device = try makeDevice()

        try device.addServer(ServerConfiguration(name: "New", jellyfinURL: url("new")))

        XCTAssertEqual(device.activeServerID, home.id)
        XCTAssertEqual(device.servers.filter(\.isActive).map(\.id), [home.id])
    }

    func testSwitchingToAnUnknownServerDoesNothing() throws {
        let home = try insertServer("Home", isActive: true, signedIn: true)
        let device = try makeDevice()

        device.switchServer(to: UUID())

        XCTAssertEqual(device.activeServerID, home.id)
        XCTAssertTrue(device.isAuthenticated)
    }

    // MARK: - Helpers

    private func makeDefaults() throws -> UserDefaults {
        let name = "AppStateActiveServerTests.\(UUID().uuidString)"
        suiteNames.append(name)
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func makeDevice() throws -> AppState {
        try makeDevice(defaults: makeDefaults())
    }

    private func makeDevice(defaults: UserDefaults) -> AppState {
        let state = AppState(defaults: defaults)
        state.setModelContext(container.mainContext)
        return state
    }

    private func url(_ host: String) throws -> URL {
        try XCTUnwrap(URL(string: "https://\(host).invalid"))
    }

    private func insertServer(
        _ name: String,
        isActive: Bool = false,
        lastUsed: Date? = nil,
        signedIn: Bool = false
    ) throws -> ServerConfiguration {
        let server = try ServerConfiguration(
            name: name,
            jellyfinURL: url("server"),
            jellyfinUserID: "user",
            lastUsed: lastUsed,
            isActive: isActive
        )
        container.mainContext.insert(server)
        try container.mainContext.save()
        if signedIn {
            credentialedIDs.append(server.id)
            KeychainManager.shared.saveCredential("token", for: server.id, key: .jellyfinAccessToken)
            KeychainManager.shared.saveCredential("device", for: server.id, key: .jellyfinDeviceID)
        }
        return server
    }
}
