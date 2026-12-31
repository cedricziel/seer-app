// Stand-ins for SeerCore's AppState and KeychainManager, so the library view
// models run without user preferences or the keychain.
import Combine
import Foundation
import SwiftData

public enum KeychainKey: Sendable {
    case jellyfinAccessToken, jellyfinDeviceID
}

public final class KeychainManager: @unchecked Sendable {
    public static let shared = KeychainManager()
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public func getString(for key: KeychainKey) -> String? {
        lock.withLock { values["\(key)"] }
    }

    @discardableResult
    public func save(_ value: String, for key: KeychainKey) -> Bool {
        lock.withLock { values["\(key)"] = value }
        return true
    }

    @discardableResult
    public func saveCredential(_ value: String, for serverID: UUID, key: KeychainKey) -> Bool {
        lock.withLock { values["\(serverID)-\(key)"] = value }
        return true
    }

    public func getCredential(for serverID: UUID, key: KeychainKey) -> String? {
        lock.withLock { values["\(serverID)-\(key)"] }
    }

    public func deleteServerCredentials(for serverID: UUID) {
        lock.withLock { values = values.filter { !$0.key.hasPrefix("\(serverID)-") } }
    }
}

@MainActor
public final class AppState: ObservableObject {
    public struct ServiceConfigurationID: Hashable, Sendable {
        let serverID: UUID?
    }

    private var modelContext: ModelContext?

    public init() {}

    public func setModelContext(_ context: ModelContext) {
        modelContext = context
    }

    public var activeServer: ServerConfiguration? {
        let descriptor = FetchDescriptor<ServerConfiguration>(predicate: #Predicate { $0.isActive })
        return try? modelContext?.fetch(descriptor).first
    }

    public var activeServerID: UUID? {
        activeServer?.id
    }

    public func switchServer(to serverID: UUID) {
        for server in (try? modelContext?.fetch(FetchDescriptor<ServerConfiguration>())) ?? [] {
            server.isActive = server.id == serverID
        }
        try? modelContext?.save()
    }

    public var serviceConfigurationID: ServiceConfigurationID {
        ServiceConfigurationID(serverID: activeServerID)
    }

    public var jellyfinServerURL: URL? {
        activeServer?.jellyfinURL
    }

    public var jellyfinUserID: String? {
        activeServer?.jellyfinUserID
    }

    public var jellyfinAccessToken: String? {
        activeServerID.flatMap { KeychainManager.shared.getCredential(for: $0, key: .jellyfinAccessToken) }
    }

    public var jellyfinDeviceID: String? {
        activeServerID.flatMap { KeychainManager.shared.getCredential(for: $0, key: .jellyfinDeviceID) }
    }
}
