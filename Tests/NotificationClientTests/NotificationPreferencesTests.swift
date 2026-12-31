@testable import NotificationClient
import SwiftData
import XCTest

@MainActor
final class NotificationPreferencesTests: XCTestCase {
    private var storeURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storeURL = directory.appendingPathComponent("Notifications.store")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent())
        try await super.tearDown()
    }

    func testStoreFromBeforeEveryonesRequestsStillOpensAndKeepsOptOuts() throws {
        try writeLegacyStore()

        let container = try createNotificationModelContainer(url: storeURL)

        let rows = try ModelContext(container).fetch(FetchDescriptor<NotificationPreferences>())
        let preferences = try XCTUnwrap(rows.first)
        XCTAssertFalse(preferences.downloadFailureEnabled)
        XCTAssertTrue(preferences.downloadCompletionEnabled)
        XCTAssertFalse(preferences.everyonesRequestsEnabled)
    }

    func testPreferenceChangesSurviveARelaunch() async throws {
        let first = try makeManager()
        try await first.updatePreferences { $0.everyonesRequestsEnabled = true }
        try await first.updatePreferences { $0.requestApprovedEnabled = false }

        let second = try makeManager()
        await second.refresh()

        XCTAssertEqual(second.preferences?.everyonesRequestsEnabled, true)
        XCTAssertEqual(second.preferences?.requestApprovedEnabled, false)
    }

    func testOverlappingChangesAreNotLost() async throws {
        let manager = try makeManager()
        await manager.refresh()

        async let first: Void = manager.updatePreferences { $0.requestApprovedEnabled = false }
        async let second: Void = manager.updatePreferences { $0.requestDeclinedEnabled = false }
        _ = try await (first, second)

        XCTAssertEqual(manager.preferences?.requestApprovedEnabled, false)
        XCTAssertEqual(manager.preferences?.requestDeclinedEnabled, false)
    }

    private func makeManager() throws -> NotificationManager {
        try NotificationManager(
            modelContainer: createNotificationModelContainer(url: storeURL),
            notificationCenter: InMemoryNotificationCenter(status: .authorized)
        )
    }

    private func writeLegacyStore() throws {
        let schema = Schema([LegacySchema.NotificationPreferences.self, CachedRequestStatus.self])
        let configuration = ModelConfiguration("Notifications", schema: schema, url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.insert(LegacySchema.NotificationPreferences())
        try context.save()
    }
}

/// The preferences row as shipped before `everyonesRequestsEnabled`.
private enum LegacySchema {
    @Model
    final class NotificationPreferences {
        var downloadCompletionEnabled: Bool = true
        var downloadFailureEnabled: Bool = false
        var requestApprovedEnabled: Bool = true
        var requestAvailableEnabled: Bool = true
        var requestDeclinedEnabled: Bool = true
        var autoDownloadEnabled: Bool = true

        init() {}
    }
}
