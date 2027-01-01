import Foundation
import SwiftData

@MainActor
public final class AppState {
    public typealias ServiceConfigurationID = UUID
    public var serviceConfigurationID = UUID()
    public func logout() {
        serviceConfigurationID = UUID()
    }

    public var activeServerID: UUID?
    public var jellyseerrServerURL: URL?
    public var jellyseerrAPIKey: String?
    public var sharedModelContext: ModelContext?
    public var jellyseerrUserPermissions = 0
    public var canManageRequests: Bool {
        jellyseerrUserPermissions & 18 != 0
    }

    public func setJellyseerrPermissions(_ permissions: Int) {
        jellyseerrUserPermissions = permissions
    }

    public func setModelContext(_ context: ModelContext) {
        sharedModelContext = context
    }

    public init() {}
}
