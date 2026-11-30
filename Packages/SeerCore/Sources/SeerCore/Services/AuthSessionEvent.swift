import Foundation

/// Broadcasts an authentication failure from an API client to `AppState`.
///
/// Clients are value-scoped actors that never hold app state, so a 401 is
/// reported here and `AppState` decides what to clear and how to route the
/// user back to sign-in. The event carries the server that rejected the
/// request so a late 401 from a server the user has already switched away
/// from cannot sign them out of the active one.
public enum AuthSessionEvent {
    /// Which credential the server rejected.
    public enum Scope: Sendable {
        case jellyfin
        case jellyseerr
    }

    public static let expired = Notification.Name("com.cedricziel.seer.auth.sessionExpired")

    private static let scopeKey = "scope"
    private static let serverURLKey = "serverURL"

    /// Posted by a client when an authenticated request returns 401/403.
    ///
    /// Delivery happens on the main actor: clients call this from actor
    /// contexts, and subscribers update main-actor state.
    public static func postExpired(scope: Scope, serverURL: URL) {
        Task { @MainActor in
            NotificationCenter.default.post(
                name: expired,
                object: nil,
                userInfo: [
                    scopeKey: scope == .jellyfin ? "jellyfin" : "jellyseerr",
                    serverURLKey: serverURL.absoluteString
                ]
            )
        }
    }

    /// Reads the scope back out of a notification posted by `postExpired`.
    public static func scope(from notification: Notification) -> Scope {
        let raw = notification.userInfo?[scopeKey] as? String
        return raw == "jellyseerr" ? .jellyseerr : .jellyfin
    }

    /// The server whose credential was rejected, when the client knew it.
    public static func serverURL(from notification: Notification) -> URL? {
        guard let raw = notification.userInfo?[serverURLKey] as? String else { return nil }
        return URL(string: raw)
    }
}
