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

    /// Switches to the Focus filter's server and remembers the one to return to.
    func pinServerForFocus(_ serverID: UUID) {
        guard configuration(for: serverID) != nil, let currentID = activeServerID else { return }
        let pin = activeServerStore.focusPin
        // The system can run the filter again, or move straight from one Focus
        // to another, while a server is pinned.
        let previousID = pin?.pinnedServerID == currentID ? pin?.previousServerID : currentID
        activeServerStore.focusPin = .init(
            previousServerID: previousID ?? currentID,
            pinnedServerID: serverID
        )
        if currentID != serverID {
            switchServer(to: serverID)
        }
    }

    /// Returns to the server used before the Focus, unless the user picked
    /// another one while it was on.
    func restoreServerAfterFocus() {
        guard let pin = activeServerStore.focusPin else { return }
        activeServerStore.focusPin = nil
        let pinnedServerWasDeleted = configuration(for: pin.pinnedServerID) == nil
        guard activeServerID == pin.pinnedServerID || pinnedServerWasDeleted,
              activeServerID != pin.previousServerID
        else { return }
        switchServer(to: pin.previousServerID)
    }

    /// CloudKit posts these events off the main thread. `@Sendable` keeps the
    /// closures from being treated as main-actor code, which would trap there.
    func observeCloudImports() -> AnyCancellable {
        NotificationCenter.default
            .publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .filter { @Sendable notification in
                let key = NSPersistentCloudKitContainer.eventNotificationUserInfoKey
                guard let event = notification.userInfo?[key] as? NSPersistentCloudKitContainer.Event
                else { return false }
                return event.type == .import && event.succeeded
            }
            .map { @Sendable _ in () }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.refreshAfterSync() }
            }
    }
}
