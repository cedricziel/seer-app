import Combine
import CoreData
import Foundation

extension AppState {
    /// Used until this device has recorded a choice, and when the chosen server
    /// was deleted on another device.
    ///
    /// The synced `isActive` flag seeds the first choice. Two devices running
    /// older versions can leave more than one row flagged, so a server that is
    /// signed in here wins over one that would ask for a password.
    func fallbackActiveServer() -> ServerConfiguration? {
        let rows = servers
        let signedIn = rows.filter {
            KeychainManager.shared.getServerCredentials(for: $0.id).hasJellyfinCredentials
        }
        let signedInAndFlagged = signedIn.first(where: \.isActive)
        let flagged = rows.first(where: \.isActive)

        if activeServerStore.serverID == nil {
            return signedInAndFlagged ?? flagged ?? signedIn.first
        }
        return signedInAndFlagged ?? signedIn.first ?? flagged ?? rows.first
    }

    /// Records the server in use, so later changes to synced data cannot move
    /// this device to another one.
    func recordActiveServer() {
        guard let id = activeServerID, id != activeServerStore.serverID else { return }
        activeServerStore.serverID = id
    }

    /// Re-reads servers and credentials that iCloud may have changed.
    public func refreshAfterSync() {
        guard sharedModelContext != nil else { return }
        let previousID = activeServerStore.serverID
        recordActiveServer()
        if activeServerStore.serverID != previousID {
            clearJellyseerrPermissions()
        }
        objectWillChange.send()
        updateAuthenticationState()
    }

    func observeCloudImports() -> AnyCancellable {
        NotificationCenter.default
            .publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .filter { notification in
                let key = NSPersistentCloudKitContainer.eventNotificationUserInfoKey
                guard let event = notification.userInfo?[key] as? NSPersistentCloudKitContainer.Event
                else { return false }
                return event.type == .import && event.succeeded
            }
            .map { _ in () }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.refreshAfterSync() }
            }
    }
}
