@testable import NotificationClient
import SwiftData
import XCTest

@MainActor
final class DownloadNotificationServiceTests: XCTestCase {
    #if !os(tvOS)
        /// A download can finish on a cold launch before the manager has loaded preferences.
        func testDisabledNotificationsStayOffBeforePreferencesAreLoaded() async throws {
            let schema = Schema([NotificationPreferences.self, CachedRequestStatus.self])
            let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            var preferences = NotificationPreferenceValues()
            preferences.downloadCompletionEnabled = false
            preferences.downloadFailureEnabled = false
            try await NotificationStore(modelContainer: container).savePreferences(preferences)
            let center = InMemoryNotificationCenter(status: .authorized)
            let service = DownloadNotificationService(
                notificationManager: NotificationManager(modelContainer: container, notificationCenter: center)
            )

            await service.notifyDownloadCompleted(downloadID: UUID(), title: "Episode", serverID: "server")
            await service.notifyDownloadFailed(
                downloadID: UUID(), title: "Episode", errorMessage: "No space", serverID: "server"
            )

            XCTAssertTrue(center.pendingRequests.isEmpty)
        }
    #endif
}
