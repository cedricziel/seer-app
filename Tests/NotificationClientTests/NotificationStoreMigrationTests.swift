@testable import NotificationClient
import SwiftData
import XCTest

/// `SeerApp` cannot start if the notification store fails to open, so a schema
/// change must migrate stores written by earlier releases.
final class NotificationStoreMigrationTests: XCTestCase {
    func testStoreFromThePreviousSchemaOpensAndKeepsItsRows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Notifications.store")
        try writePreviousStore(at: url)

        let container = try ModelContainer(
            for: notificationSchema,
            configurations: [ModelConfiguration(schema: notificationSchema, url: url, cloudKitDatabase: .none)]
        )
        let store = NotificationStore(modelContainer: container)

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
