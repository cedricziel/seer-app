import NotificationClient
import UserNotifications

/// State for the notification settings screen. `NotificationManager` is
/// observable, so views reading these properties update with it.
@MainActor
struct NotificationSettingsViewModel {
    enum Permission: Equatable {
        case notAsked, denied, allowed
    }

    let manager: NotificationManager

    /// Nil until the system has been asked for its current state.
    var permission: Permission? {
        switch manager.authorizationStatus {
        case nil: nil
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    var preferences: NotificationPreferenceValues {
        manager.preferences ?? NotificationPreferenceValues()
    }

    /// False until the stored choices have been read, so a toggle can't
    /// overwrite them with defaults.
    var isLoaded: Bool {
        manager.preferences != nil
    }

    func refresh() async {
        await manager.refresh()
    }

    func requestPermission() async {
        await manager.requestPermissionIfNeeded()
    }

    func set(_ keyPath: WritableKeyPath<NotificationPreferenceValues, Bool> & Sendable, to value: Bool) async throws {
        try await manager.updatePreferences { $0[keyPath: keyPath] = value }
    }
}
