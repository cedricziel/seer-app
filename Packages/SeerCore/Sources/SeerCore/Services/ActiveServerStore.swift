import Foundation

/// The server choice of this device. It lives outside the synced database so
/// that switching servers here never switches the user's other devices.
struct ActiveServerStore {
    private enum Key {
        static let serverID = "activeServer.id"
    }

    let defaults: UserDefaults

    var serverID: UUID? {
        get { defaults.string(forKey: Key.serverID).flatMap(UUID.init) }
        nonmutating set { defaults.set(newValue?.uuidString, forKey: Key.serverID) }
    }
}
