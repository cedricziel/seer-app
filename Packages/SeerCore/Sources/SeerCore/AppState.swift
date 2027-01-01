import Combine
import Foundation
import SwiftData
import SwiftUI

/// Global application state shared across the app
@MainActor
public final class AppState: ObservableObject {
    // MARK: - Published Properties

    @Published public var isAuthenticated: Bool = false
    @Published public var isLoading: Bool = false
    @Published public var errorMessage: String?

    /// Set when a server rejects the stored credentials, so the UI can explain
    /// why the user was returned to sign-in.
    @Published public var sessionExpiredMessage: String?

    // MARK: - App Intents

    /// Whether the user has opted in to Spotlight / Siri semantic indexing
    /// of cached media items. Device-local, matching `CSSearchableIndex`,
    /// and not mirrored to iCloud KVS. Defaults to `false`.
    @Published public var appIntentsIndexingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(
                appIntentsIndexingEnabled,
                forKey: AppIntentsKeys.indexingEnabled
            )
        }
    }

    /// UserDefaults keys for App Intents preferences. Kept on `AppState`
    /// for visibility; tests can read these directly to assert per-device
    /// persistence semantics.
    public enum AppIntentsKeys {
        public static let indexingEnabled = "appIntents.indexingEnabled"
    }

    // MARK: - Jellyseerr User State

    /// The current Jellyseerr user's permissions (stored as raw value)
    @Published public var jellyseerrUserPermissions: Int = 0

    /// Whether the current user can manage requests (approve/decline)
    public var canManageRequests: Bool {
        let permissions = JellyseerrPermissions(rawValue: jellyseerrUserPermissions)
        return permissions.canManageRequests
    }

    /// Whether the current user can request 4K content
    public var canRequest4K: Bool {
        let permissions = JellyseerrPermissions(rawValue: jellyseerrUserPermissions)
        return permissions.canRequest4K
    }

    /// Whether the current user is an admin
    public var isJellyseerrAdmin: Bool {
        let permissions = JellyseerrPermissions(rawValue: jellyseerrUserPermissions)
        return permissions.contains(.admin)
    }

    /// Update the Jellyseerr user permissions
    public func setJellyseerrPermissions(_ permissions: Int) {
        jellyseerrUserPermissions = permissions
    }

    /// Clear the Jellyseerr user permissions (on logout or server switch)
    public func clearJellyseerrPermissions() {
        jellyseerrUserPermissions = 0
    }

    // MARK: - SwiftData Context

    private var modelContext: ModelContext?
    let activeServerStore: ActiveServerStore
    private var cloudImportObservation: AnyCancellable?
    /// Fingerprints of Jellyfin tokens the server refused, by server. The
    /// Keychain can fail to delete one, and it must not sign the user in again.
    private var rejectedTokens: [UUID: String] = [:]
    private var lastRefreshedCredential: String?

    /// Public read-only accessor for the SwiftData context. Allows
    /// feature-layer view models to upsert records into shared models
    /// (e.g., `RequestsViewModel` populating `CachedRequest` for the
    /// AppEntity query). Returns nil before `setModelContext` is called.
    public var sharedModelContext: ModelContext? {
        modelContext
    }

    // MARK: - Computed Properties (from SwiftData)

    public var servers: [ServerConfiguration] {
        guard let context = modelContext else { return [] }
        let descriptor = FetchDescriptor<ServerConfiguration>(
            sortBy: [SortDescriptor(\.lastUsed, order: .reverse), SortDescriptor(\.name)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    public var activeServer: ServerConfiguration? {
        guard let context = modelContext else { return nil }
        if let id = activeServerStore.serverID {
            var descriptor = FetchDescriptor<ServerConfiguration>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            if let server = try? context.fetch(descriptor).first {
                return server
            }
        }
        return fallbackActiveServer()
    }

    /// Changes whenever the active service endpoints, user, or saved credentials change.
    public struct ServiceConfigurationID: Hashable, Sendable {
        let serverID: UUID?
        let jellyfinURL: URL?
        let jellyseerrURL: URL?
        let userID: String?
        let credentialRevision: UUID
    }

    @Published private var credentialRevision = UUID()

    public var serviceConfigurationID: ServiceConfigurationID {
        ServiceConfigurationID(
            serverID: activeServerID, jellyfinURL: jellyfinServerURL,
            jellyseerrURL: jellyseerrServerURL, userID: jellyfinUserID,
            credentialRevision: credentialRevision
        )
    }

    public var activeServerID: UUID? {
        activeServer?.id
    }

    /// Stable string key for the active server, used to scope per-server
    /// on-device records such as downloads and auto-download rules. This is
    /// the configuration UUID, never a host name: the host flips between the
    /// internal and external URL depending on the current network.
    public var activeServerKey: String? {
        activeServerID?.uuidString
    }

    /// Host-based keys earlier versions used for the active server's
    /// downloads. Used once to migrate existing rows to `activeServerKey`.
    /// A host that another configuration also uses (same machine, different
    /// port or path) is ambiguous and is left out so the other server's
    /// downloads are not re-keyed to this one.
    public var legacyServerKeys: [String] {
        guard let server = activeServer else { return [] }
        let otherHosts = Set(
            servers
                .filter { $0.id != server.id }
                .flatMap { [$0.jellyfinURL.host, $0.internalJellyfinURL?.host] }
                .compactMap(\.self)
        )
        return [server.jellyfinURL.host, server.internalJellyfinURL?.host]
            .compactMap(\.self)
            .filter { !otherHosts.contains($0) }
    }

    public var jellyfinServerURL: URL? {
        guard let server = activeServer else { return nil }
        return ServerURLResolver.shared.resolveJellyfinURL(for: server)
    }

    /// Whether currently using the internal URL for the active server
    public var isUsingInternalURL: Bool {
        guard let server = activeServer else { return false }
        return ServerURLResolver.shared.isUsingInternalURL(for: server)
    }

    public var jellyfinUserID: String? {
        activeServer?.jellyfinUserID
    }

    public var jellyfinAccessToken: String? {
        guard let serverID = activeServerID else { return nil }
        return KeychainManager.shared.getCredential(for: serverID, key: .jellyfinAccessToken)
    }

    public var jellyfinDeviceID: String? {
        guard let serverID = activeServerID else { return nil }
        return KeychainManager.shared.getCredential(for: serverID, key: .jellyfinDeviceID)
    }

    public var jellyseerrServerURL: URL? {
        activeServer?.jellyseerrURL
    }

    public var jellyseerrAPIKey: String? {
        guard let serverID = activeServerID else { return nil }
        return KeychainManager.shared.getCredential(for: serverID, key: .jellyseerrAPIKey)
    }

    public var sortedConfigurations: [ServerConfiguration] {
        servers
    }

    public var hasServers: Bool {
        !servers.isEmpty
    }

    /// Convenience struct for accessing Jellyfin credentials
    public struct JellyfinCredentials: Sendable {
        public let serverURL: URL
        public let accessToken: String
        public let userId: String
        public let deviceId: String
    }

    /// Combined Jellyfin credentials for convenience
    public var jellyfinCredentials: JellyfinCredentials? {
        guard let serverURL = jellyfinServerURL,
              let accessToken = jellyfinAccessToken,
              let userId = jellyfinUserID,
              let deviceId = jellyfinDeviceID
        else {
            return nil
        }
        return JellyfinCredentials(
            serverURL: serverURL,
            accessToken: accessToken,
            userId: userId,
            deviceId: deviceId
        )
    }

    /// Resolve credentials for a specific server id (not necessarily
    /// the currently active one). Used by App Intents that target a
    /// non-active server explicitly via a `ServerEntity` parameter.
    public func jellyfinCredentials(for serverID: UUID) -> JellyfinCredentials? {
        guard let server = configuration(for: serverID),
              let userID = server.jellyfinUserID,
              let token = KeychainManager.shared.getCredential(
                  for: serverID,
                  key: .jellyfinAccessToken
              ),
              let device = KeychainManager.shared.getCredential(
                  for: serverID,
                  key: .jellyfinDeviceID
              )
        else { return nil }
        let serverURL = ServerURLResolver.shared.resolveJellyfinURL(for: server)
        return JellyfinCredentials(
            serverURL: serverURL,
            accessToken: token,
            userId: userID,
            deviceId: device
        )
    }

    /// Resolves and publishes a configured address for view and background clients.
    /// Returns nil if the configuration or network changes during the probe.
    public func resolveJellyfinURL(for serverID: UUID) async -> URL? {
        guard let server = configuration(for: serverID) else { return nil }
        let resolver = ServerURLResolver.shared
        let context = resolver.context(for: server)
        let serverURL = await resolver.probeAndResolve(for: server)
        guard !Task.isCancelled,
              let current = configuration(for: serverID),
              context == resolver.context(for: current)
        else { return nil }
        objectWillChange.send()
        return serverURL
    }

    /// Resolves the configured address before reading credentials for that server.
    /// Returns nil if the configuration changes while the probe is in flight.
    public func resolvedJellyfinCredentials(for serverID: UUID) async -> JellyfinCredentials? {
        guard await resolveJellyfinURL(for: serverID) != nil else { return nil }
        return jellyfinCredentials(for: serverID)
    }

    // MARK: - Initialization

    public init(defaults: UserDefaults = .standard) {
        // ModelContext will be set via setModelContext
        activeServerStore = ActiveServerStore(defaults: defaults)
        appIntentsIndexingEnabled = UserDefaults.standard.bool(
            forKey: AppIntentsKeys.indexingEnabled
        )
    }

    /// Set the model context for SwiftData operations
    public func setModelContext(_ context: ModelContext) {
        modelContext = context
        recordActiveServer()
        updateAuthenticationState()
        cloudImportObservation = observeCloudImports()
    }

    // MARK: - Server Management

    /// Switch this device to a different server. Other devices keep theirs.
    public func switchServer(to serverID: UUID) {
        guard let context = modelContext, let server = configuration(for: serverID) else { return }

        activeServerStore.serverID = serverID
        server.lastUsed = Date()

        try? context.save()
        objectWillChange.send()
        updateAuthenticationState()
        clearJellyseerrPermissions() // Permissions need to be re-fetched for the new server
    }

    /// Add a new server, and switch to it if it is the first one or marked active
    public func addServer(_ configuration: ServerConfiguration) {
        guard let context = modelContext else { return }

        let others = servers
        if others.isEmpty || configuration.isActive {
            activeServerStore.serverID = configuration.id
        }
        context.insert(configuration)
        // Older versions on other devices show the flagged server, so exactly
        // one row stays flagged and an existing flag is not moved.
        configuration.isActive = !others.contains(where: \.isActive)

        try? context.save()
        objectWillChange.send()
    }

    /// Update a server configuration
    public func updateServer(_ configuration: ServerConfiguration) {
        guard let context = modelContext else { return }
        try? context.save()
        if configuration.id == activeServerID {
            clearJellyseerrPermissions()
            credentialRevision = UUID()
        }
        objectWillChange.send()
    }

    /// Delete a server and its credentials
    public func deleteServer(_ configuration: ServerConfiguration) {
        guard let context = modelContext else { return }

        let wasFlagged = configuration.isActive
        if configuration.id == activeServerID {
            clearJellyseerrPermissions()
        }
        KeychainManager.shared.deleteServerCredentials(for: configuration.id)
        context.delete(configuration)

        // Older versions on other devices need one flagged server
        if wasFlagged {
            servers.first?.isActive = true
        }

        try? context.save()
        recordActiveServer()
        objectWillChange.send()
        updateAuthenticationState()
        ServerDeletionEvent.post(serverID: configuration.id)
    }

    /// Delete a server by ID
    public func deleteServer(id: UUID) {
        guard let server = servers.first(where: { $0.id == id }) else { return }
        deleteServer(server)
    }

    /// Handle a server rejecting the stored credentials.
    ///
    /// A stored credential that differs from the rejected one is newer, often
    /// synced from another device. It is kept, and services are rebuilt with it.
    /// Otherwise clears only that credential and surfaces a message explaining
    /// what stopped working. A rejected Jellyfin token also signs the user out,
    /// but keeps the configuration so onboarding can offer "Sign back in" for
    /// the same server. A rejected Jellyseerr key leaves the library usable.
    /// Events from a server other than the active one are ignored: a slow 401
    /// from the previous server must not sign the user out of the new one.
    public func handleSessionExpired(
        scope: AuthSessionEvent.Scope,
        serverURL: URL?,
        credentialFingerprint: String
    ) {
        guard let server = activeServer else { return }
        if let serverURL, !Self.matches(server, url: serverURL, scope: scope) {
            return
        }

        let key: KeychainManager.ServerCredentialKey = scope == .jellyfin ? .jellyfinAccessToken : .jellyseerrAPIKey
        if let stored = KeychainManager.shared.getCredential(for: server.id, key: key)
            .map(AuthSessionEvent.fingerprint(of:)), stored != credentialFingerprint {
            useNewerCredential(stored)
            return
        }

        switch scope {
        case .jellyfin:
            rejectedTokens[server.id] = credentialFingerprint
            KeychainManager.shared.deleteCredential(for: server.id, key: .jellyfinAccessToken)
            updateAuthenticationState()
        case .jellyseerr:
            KeychainManager.shared.deleteCredential(for: server.id, key: .jellyseerrAPIKey)
            clearJellyseerrPermissions()
        }

        credentialRevision = UUID()
        objectWillChange.send()

        sessionExpiredMessage = switch scope {
        case .jellyfin:
            "Your Jellyfin session expired. Sign in again to keep watching."
        case .jellyseerr:
            "Your Jellyseerr API key is no longer accepted. Reconnect Jellyseerr in Settings."
        }
    }

    /// Rebuilds services once per credential: several requests that were sent
    /// with the old one can fail together.
    private func useNewerCredential(_ fingerprint: String) {
        updateAuthenticationState()
        guard fingerprint != lastRefreshedCredential else { return }
        lastRefreshedCredential = fingerprint
        credentialRevision = UUID()
    }

    /// Whether a reported URL belongs to this server's configured endpoints.
    private static func matches(
        _ server: ServerConfiguration,
        url: URL,
        scope: AuthSessionEvent.Scope
    ) -> Bool {
        let candidates: [URL?] = switch scope {
        case .jellyfin: [server.jellyfinURL, server.internalJellyfinURL]
        case .jellyseerr: [server.jellyseerrURL]
        }
        return candidates.compactMap(\.self).contains { sameOrigin($0, url) }
    }

    /// Host-based comparison: the app may resolve the internal or external
    /// address for the same server, but never a different host.
    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsHost = lhs.host?.lowercased(),
              let rhsHost = rhs.host?.lowercased()
        else { return false }
        return lhsHost == rhsHost && lhs.port == rhs.port
    }

    /// Get a configuration by ID
    public func configuration(for id: UUID) -> ServerConfiguration? {
        servers.first { $0.id == id }
    }

    /// Mark a server as recently used
    public func markAsUsed(_ id: UUID) {
        guard let context = modelContext,
              let server = servers.first(where: { $0.id == id })
        else { return }

        server.lastUsed = Date()
        try? context.save()
        objectWillChange.send()
    }

    // MARK: - Credential Management

    /// Whether this device holds a Jellyfin login for the server that has not been rejected
    public func isSignedIn(to serverID: UUID) -> Bool {
        let credentials = KeychainManager.shared.getServerCredentials(for: serverID)
        guard credentials.hasJellyfinCredentials, let token = credentials.jellyfinAccessToken else { return false }
        return AuthSessionEvent.fingerprint(of: token) != rejectedTokens[serverID]
    }

    /// Update authentication state based on active server
    public func updateAuthenticationState() {
        let isSignedIn = activeServerID.map(isSignedIn(to:)) ?? false
        if isAuthenticated != isSignedIn {
            isAuthenticated = isSignedIn
        }
    }

    /// Save Jellyfin credentials for a server
    ///
    /// Returns `false` if the Keychain rejected either write, so onboarding can
    /// avoid presenting a signed-in session whose credentials are missing.
    @discardableResult
    public func saveJellyfinCredentials(
        serverID: UUID,
        accessToken: String,
        userID: String,
        deviceID: String
    ) -> Bool {
        let keychain = KeychainManager.shared
        let tokenSaved = keychain.saveCredential(accessToken, for: serverID, key: .jellyfinAccessToken)
        let deviceSaved = keychain.saveCredential(deviceID, for: serverID, key: .jellyfinDeviceID)

        // A server can issue the same token again after a new sign-in.
        if tokenSaved {
            rejectedTokens[serverID] = nil
        }

        // Update user ID in server configuration
        if let config = configuration(for: serverID) {
            config.jellyfinUserID = userID
            try? modelContext?.save()
            objectWillChange.send()
        }

        if serverID == activeServerID {
            credentialRevision = UUID()
        }
        updateAuthenticationState()
        return tokenSaved && deviceSaved
    }

    /// Save Jellyfin credentials (creates or updates server config)
    public func saveJellyfinCredentials(
        serverURL: URL,
        accessToken: String,
        userID: String,
        deviceID: String
    ) {
        // Find existing server or create new one
        if let existingServer = servers.first(where: { $0.jellyfinURL == serverURL }) {
            saveJellyfinCredentials(
                serverID: existingServer.id,
                accessToken: accessToken,
                userID: userID,
                deviceID: deviceID
            )
        } else {
            // This shouldn't happen in normal flow - server should be created first
            // But keep for backward compatibility
            let config = ServerConfiguration(
                name: serverURL.host ?? "Server",
                jellyfinURL: serverURL,
                jellyfinUserID: userID
            )
            addServer(config)
            saveJellyfinCredentials(
                serverID: config.id,
                accessToken: accessToken,
                userID: userID,
                deviceID: deviceID
            )
        }
    }

    /// Save Jellyseerr credentials for a server
    public func saveJellyseerrCredentials(serverID: UUID, apiKey: String, permissions: Int? = nil) {
        KeychainManager.shared.saveCredential(apiKey, for: serverID, key: .jellyseerrAPIKey)
        if serverID == activeServerID {
            jellyseerrUserPermissions = permissions ?? 0
            credentialRevision = UUID()
        }
    }

    /// Save Jellyseerr credentials (updates active server)
    public func saveJellyseerrCredentials(serverURL: URL, apiKey: String, permissions: Int? = nil) {
        guard let serverID = activeServerID,
              let config = activeServer
        else {
            return
        }

        config.jellyseerrURL = serverURL
        try? modelContext?.save()
        objectWillChange.send()
        saveJellyseerrCredentials(serverID: serverID, apiKey: apiKey, permissions: permissions)
    }

    /// Clear all stored credentials and log out
    public func logout() {
        // Delete credentials for active server only
        if let serverID = activeServerID {
            KeychainManager.shared.deleteServerCredentials(for: serverID)
        }
        credentialRevision = UUID()
        isAuthenticated = false
        clearJellyseerrPermissions()
    }

    /// Log out from all servers
    public func logoutAll() {
        for config in servers {
            KeychainManager.shared.deleteServerCredentials(for: config.id)
        }
        credentialRevision = UUID()
        isAuthenticated = false
        clearJellyseerrPermissions()
    }

    // MARK: - Error Handling

    /// Show an error message
    public func showError(_ message: String) {
        errorMessage = message
    }

    /// Clear the current error message
    public func clearError() {
        errorMessage = nil
    }

    // MARK: - Legacy Compatibility

    /// Load stored credentials (now handled by SwiftData)
    public func loadStoredCredentials() {
        updateAuthenticationState()
    }
}
