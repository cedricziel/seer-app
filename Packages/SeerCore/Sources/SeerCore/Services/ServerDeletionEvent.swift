import Foundation

/// Posted when a server configuration is deleted, so device-local data that
/// belongs to it (downloads, notification state, offline caches) can be
/// removed. `AppState` cannot do this itself: SeerCore does not depend on the
/// download or sync packages.
public enum ServerDeletionEvent {
    public static let deleted = Notification.Name("com.cedricziel.seer.server.deleted")

    private static let serverIDKey = "serverID"

    public static func post(serverID: UUID) {
        NotificationCenter.default.post(
            name: deleted,
            object: nil,
            userInfo: [serverIDKey: serverID]
        )
    }

    public static func serverID(from notification: Notification) -> UUID? {
        notification.userInfo?[serverIDKey] as? UUID
    }
}
