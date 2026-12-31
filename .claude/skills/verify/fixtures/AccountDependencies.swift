import Foundation

public final class KeychainManager: @unchecked Sendable {
    public static let shared = KeychainManager()

    public enum KeychainKey: String, Sendable {
        case jellyfinDeviceID
    }

    public enum ServerCredentialKey: String, Sendable, CaseIterable {
        case jellyfinAccessToken, jellyfinDeviceID, jellyseerrAPIKey
    }

    private let lock = NSLock()
    private var values: [String: String] = [:]

    private func name(_ serverID: UUID, _ key: ServerCredentialKey) -> String {
        "\(serverID.uuidString)_\(key.rawValue)"
    }

    @discardableResult
    public func saveCredential(_ value: String, for serverID: UUID, key: ServerCredentialKey) -> Bool {
        lock.withLock { values[name(serverID, key)] = value }
        return true
    }

    public func getCredential(for serverID: UUID, key: ServerCredentialKey) -> String? {
        lock.withLock { values[name(serverID, key)] }
    }

    @discardableResult
    public func deleteCredential(for serverID: UUID, key: ServerCredentialKey) -> Bool {
        lock.withLock { values[name(serverID, key)] = nil }
        return true
    }

    public func getServerCredentials(for serverID: UUID) -> ServerCredentials {
        ServerCredentials(
            jellyfinAccessToken: getCredential(for: serverID, key: .jellyfinAccessToken),
            jellyfinDeviceID: getCredential(for: serverID, key: .jellyfinDeviceID),
            jellyseerrAPIKey: getCredential(for: serverID, key: .jellyseerrAPIKey)
        )
    }

    public func deleteServerCredentials(for serverID: UUID) {
        ServerCredentialKey.allCases.forEach { deleteCredential(for: serverID, key: $0) }
    }

    public func deviceIDForNewLogin() -> String {
        "fixture-local-device"
    }

    @discardableResult
    public func save(_ value: String, for key: KeychainKey) -> Bool {
        lock.withLock { values[key.rawValue] = value }
        return true
    }

    public func getString(for key: KeychainKey) -> String? {
        lock.withLock { values[key.rawValue] }
    }
}

@MainActor
public final class WiFiSSIDMonitor: WiFiNetworkStatus {
    public static let shared = WiFiSSIDMonitor()
    public var currentSSID: String?
    public var isOnWiFi = false
    public var hasLocationPermission = false
    public func requestLocationPermission() {}
    public func refresh() {}
}

public final class TelemetryService: Sendable {
    public static let shared = TelemetryService()
    public enum OnboardingPath: Sendable { case bonjour, icloud, manual }
    public enum OnboardingAuthMethod: Sendable { case quickConnect, password }
    public func recordOnboardingWelcomeShown() {}
    public func recordOnboardingPathSelected(_: OnboardingPath) {}
    public func recordOnboardingAuthMethod(_: OnboardingAuthMethod) {}
    public func recordOnboardingCompleted() {}
}
