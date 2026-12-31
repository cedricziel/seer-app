import JellyseerrClient

/// Who a request belongs to, as far as this device can tell.
enum RequestOwner: Equatable, Sendable {
    case own
    case other
    case unknown
}

/// Decides which request changes this device should hear about. The Jellyseerr
/// API key acts as one account and sees everyone's requests.
struct RequestOwnership: Equatable, Sendable {
    /// Account the API key acts as, which requests made in this app are
    /// attributed to. Nil while the server could not be asked.
    let apiUserID: Int?
    /// Jellyfin user signed in on the active server.
    let jellyfinUserID: String?

    func owner(of requester: MediaRequest.User) -> RequestOwner {
        if requester.id == apiUserID {
            return .own
        }
        if let mine = Self.normalized(jellyfinUserID), mine == Self.normalized(requester.jellyfinUserId) {
            return .own
        }
        return apiUserID == nil ? .unknown : .other
    }

    /// The changes to announce for one request.
    ///
    /// Nil means the request may be the user's own but that can't be told yet:
    /// keep its cached baseline so a later poll finds the same changes again.
    func changesToAnnounce(
        _ changes: [RequestStatusChange],
        from requester: MediaRequest.User,
        includingOthers: Bool
    ) -> [RequestStatusChange]? {
        let owner = owner(of: requester)
        if changes.isEmpty || owner == .own {
            return changes
        }
        if includingOthers {
            return changes.map(\.forAnotherUser)
        }
        return owner == .unknown ? nil : []
    }

    /// Jellyfin writes the same ID with and without dashes.
    private static func normalized(_ userID: String?) -> String? {
        userID?.replacingOccurrences(of: "-", with: "").lowercased()
    }
}
