@testable import NotificationClient
import SwiftData
import XCTest

/// `SeerApp` cannot start if the notification store fails to open, so a schema
/// change must migrate stores written by earlier releases.
final class NotificationStoreMigrationTests: XCTestCase {
    private var directory: URL!
    private var url: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("Notifications.store")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Covers the container the app ships with, not only the schema the tests build.
    func testAppContainerStoresThePollState() async throws {
        let store = try NotificationStore(modelContainer: createNotificationModelContainer(url: url))

        try await store.saveHighestSeenRequestID(7, serverID: "A")

        let saved = try await store.fetchHighestSeenRequestID(serverID: "A")
        XCTAssertEqual(saved, 7)
    }

    func testStoreFromThePreviousSchemaOpensAndKeepsItsRows() async throws {
        try writePreviousStore(at: url)

        let store = try NotificationStore(modelContainer: createNotificationModelContainer(url: url))

        let cached = try await store.fetchCachedStatus(requestID: 7, serverID: "A")
        XCTAssertEqual(cached?.mediaTitle, "Title")
        let preferences = try await store.fetchPreferences()
        XCTAssertFalse(preferences.requestDeclinedEnabled)
        let before = try await store.fetchHighestSeenRequestID(serverID: "A")
        XCTAssertNil(before)
        try await store.saveHighestSeenRequestID(7, serverID: "A")
        let after = try await store.fetchHighestSeenRequestID(serverID: "A")
        XCTAssertEqual(after, 7)
    }

    private func writePreviousStore(at url: URL) throws {
        let schema = Schema([NotificationPreferences.self, CachedRequestStatus.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        context.insert(NotificationPreferences(requestDeclinedEnabled: false))
        context.insert(CachedRequestStatus(
            requestID: 7, status: 1, mediaTitle: "Title", mediaType: "movie", serverID: "A"
        ))
        try context.save()
    }
}
