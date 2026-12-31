import Foundation

/// The server choice of this device. It lives outside the synced database so
/// that switching servers here never switches the user's other devices.
struct ActiveServerStore {
    struct FocusPin: Codable, Equatable {
        let previousServerID: UUID
        let pinnedServerID: UUID
    }

    private enum Key {
        static let serverID = "activeServer.id"
        static let focusPin = "activeServer.focusPin"
    }

    let defaults: UserDefaults

    var serverID: UUID? {
        get { defaults.string(forKey: Key.serverID).flatMap(UUID.init) }
        nonmutating set { defaults.set(newValue?.uuidString, forKey: Key.serverID) }
    }

    /// Set while a Focus filter holds a server, and kept across launches so the
    /// previous server can still be restored after the app was terminated.
    var focusPin: FocusPin? {
        get {
            defaults.data(forKey: Key.focusPin)
                .flatMap { try? JSONDecoder().decode(FocusPin.self, from: $0) }
        }
        nonmutating set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.focusPin)
        }
    }
}
