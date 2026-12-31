import Foundation

public extension AppState {
    /// The saved configuration a completed login belongs to, so that adding a
    /// known server refreshes it instead of creating a second entry.
    ///
    /// The user must match: another account on the same server stays separate.
    /// A different address for the same server is recognized by asking the
    /// saved address for its server ID.
    func savedServer(
        matching serverURL: URL,
        serverID: String,
        userID: String,
        serverInfoFetcher: ServerInfoFetcher = ServerInfoFetcher()
    ) async -> ServerConfiguration? {
        let activeID = activeServerID
        let sameUser = servers.filter { $0.jellyfinUserID == userID }
        let candidates = sameUser.filter { $0.id == activeID } + sameUser.filter { $0.id != activeID }

        let address = serverURL.normalizedServerAddress
        if let match = candidates.first(where: {
            $0.jellyfinURL.normalizedServerAddress == address
                || $0.internalJellyfinURL?.normalizedServerAddress == address
        }) {
            return match
        }

        for (id, url) in candidates.map({ ($0.id, $0.jellyfinURL) }) {
            if let info = try? await serverInfoFetcher.fetch(from: url), info.serverID == serverID {
                return configuration(for: id)
            }
        }
        return nil
    }
}

extension URL {
    /// Equal for spellings of one address: ignores the case of scheme and host,
    /// a default port, trailing slashes, and any query or fragment.
    var normalizedServerAddress: String {
        let scheme = scheme?.lowercased() ?? ""
        let port = port ?? (scheme == "https" ? 443 : 80)
        let path = pathComponents.filter { $0 != "/" }.joined(separator: "/")
        return "\(scheme)://\(host?.lowercased() ?? ""):\(port)/\(path)"
    }
}
