// NotificationClient - Local notifications for Seer
//
// This package provides:
// - Local notification management for downloads and requests
// - Permission handling with contextual requests
// - Background request status polling
// - Configurable notification preferences

@_exported import Foundation
import SwiftData
@_exported import UserNotifications

// MARK: - SwiftData Container

var notificationSchema: Schema {
    Schema([NotificationPreferences.self, CachedRequestStatus.self, RequestPollState.self])
}

/// Create a model container for notifications (no CloudKit)
/// - Parameter url: Store location. Defaults to the app's notification store.
public func createNotificationModelContainer(url: URL? = nil) throws -> ModelContainer {
    let schema = notificationSchema

    let configuration = if let url {
        ModelConfiguration("Notifications", schema: schema, url: url, cloudKitDatabase: .none)
    } else {
        ModelConfiguration(
            "Notifications",
            schema: schema,
            isStoredInMemoryOnly: false,
            allowsSave: true,
            groupContainer: .none, // Per-device, no shared container
            cloudKitDatabase: .none // No CloudKit sync
        )
    }

    return try ModelContainer(for: schema, configurations: [configuration])
}
