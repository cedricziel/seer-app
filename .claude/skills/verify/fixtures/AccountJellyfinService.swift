import Foundation
import SeerCore

public actor JellyfinService {
    public enum JellyfinError: LocalizedError, Sendable {
        case invalidCredentials
        case notAuthenticated
    }

    private let deviceID: String

    public init(serverURL _: URL, accessToken _: String? = nil, userID _: String? = nil, deviceID: String? = nil) {
        self.deviceID = deviceID ?? "fixture-device"
    }

    public func authenticate(username _: String, password _: String) async throws -> AuthResponse {
        throw JellyfinError.notAuthenticated
    }

    public func getDeviceID() -> String {
        deviceID
    }
}

public struct URLSessionQuickConnectTransport: QuickConnectTransport {
    public init(deviceID _: String) {}
    public func isEnabled(serverURL _: URL) async throws -> Bool {
        false
    }

    public func initiate(serverURL _: URL) async throws -> QuickConnectInitiateResponse {
        throw QuickConnectSession.QuickConnectError.invalidResponse
    }

    public func pollState(serverURL _: URL, secret _: String) async throws -> QuickConnectStateResponse {
        throw QuickConnectSession.QuickConnectError.invalidResponse
    }

    public func authenticate(serverURL _: URL, secret _: String) async throws -> AuthResponse {
        throw QuickConnectSession.QuickConnectError.invalidResponse
    }
}
