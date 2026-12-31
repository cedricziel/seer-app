@testable import NotificationClient
import SwiftData
import UserNotifications
import XCTest

@MainActor
final class NotificationManagerTests: XCTestCase {
    func testPermissionCheckUpdatesCacheAfterAuthorizationInSettings() async throws {
        let center = InMemoryNotificationCenter(status: .denied)
        let manager = try makeManager(center: center)
        await manager.refresh()
        center.status = .authorized

        let granted = await manager.requestPermissionIfNeeded()

        XCTAssertTrue(granted)
        XCTAssertTrue(manager.isAuthorized)
        XCTAssertEqual(center.authorizationRequests, 0)
    }

    func testPermissionCheckClearsCacheAfterRevocationInSettings() async throws {
        let center = InMemoryNotificationCenter(status: .authorized)
        let manager = try makeManager(center: center)
        await manager.refresh()
        center.status = .denied

        let granted = await manager.requestPermissionIfNeeded()

        XCTAssertFalse(granted)
        XCTAssertFalse(manager.isAuthorized)
        XCTAssertEqual(center.authorizationRequests, 0)
    }

    #if !os(tvOS)
        func testSchedulingUsesAuthorizationGrantedInSettings() async throws {
            let center = InMemoryNotificationCenter(status: .denied)
            let manager = try makeManager(center: center)
            await manager.refresh()
            center.status = .authorized

            try await manager.scheduleNotification(
                title: "Ready", body: "Download complete", category: .downloadCompleted, identifier: "download-1"
            )

            XCTAssertTrue(manager.isAuthorized)
            XCTAssertEqual(center.pendingRequests.map(\.identifier), ["download-1"])
            XCTAssertEqual(center.pendingRequests.first?.content.title, "Ready")
        }

        func testSchedulingStopsAfterAuthorizationRevokedInSettings() async throws {
            let center = InMemoryNotificationCenter(status: .authorized)
            let manager = try makeManager(center: center)
            await manager.refresh()
            center.status = .denied

            try await manager.scheduleNotification(
                title: "Ready", body: "Download complete", category: .downloadCompleted, identifier: "download-1"
            )

            XCTAssertFalse(manager.isAuthorized)
            XCTAssertTrue(center.pendingRequests.isEmpty)
        }

    #endif

    func testFirstPermissionRequestUpdatesAuthorizationCache() async throws {
        let center = InMemoryNotificationCenter(status: .notDetermined)
        let manager = try makeManager(center: center)

        let granted = await manager.requestPermissionIfNeeded()

        XCTAssertTrue(granted)
        XCTAssertTrue(manager.isAuthorized)
        XCTAssertEqual(center.authorizationRequests, 1)
    }

    #if !os(tvOS)
        func testProvisionalAuthorizationAllowsSchedulingWithoutPrompt() async throws {
            let center = InMemoryNotificationCenter(status: .provisional)
            let manager = try makeManager(center: center)

            let granted = await manager.requestPermissionIfNeeded()
            try await manager.scheduleNotification(
                title: "Ready", body: "Download complete", category: .downloadCompleted, identifier: "download-1"
            )

            XCTAssertTrue(granted)
            XCTAssertTrue(manager.isAuthorized)
            XCTAssertEqual(center.pendingRequests.map(\.identifier), ["download-1"])
            XCTAssertEqual(center.authorizationRequests, 0)
        }

    #endif

    func testForegroundPromptReturnsBeforeTheUserAnswers() async throws {
        let center = InMemoryNotificationCenter(status: .notDetermined)
        let manager = try makeManager(center: center)

        let prompt = manager.promptForPermission()
        XCTAssertEqual(center.authorizationRequests, 0)
        await prompt.value

        XCTAssertEqual(center.authorizationRequests, 1)
        XCTAssertEqual(manager.authorizationStatus, .authorized)
    }

    func testForegroundPromptDoesNotAskAgainAfterAnAnswer() async throws {
        let center = InMemoryNotificationCenter(status: .denied)
        let manager = try makeManager(center: center)

        await manager.promptForPermission().value

        XCTAssertEqual(center.authorizationRequests, 0)
        XCTAssertEqual(manager.authorizationStatus, .denied)
    }

    private func makeManager(center: InMemoryNotificationCenter) throws -> NotificationManager {
        let configuration = ModelConfiguration(schema: notificationSchema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: notificationSchema, configurations: [configuration])
        return NotificationManager(modelContainer: container, notificationCenter: center)
    }
}

@MainActor
final class InMemoryNotificationCenter: NotificationCenterClient {
    var onAuthorizationCheck: (() -> Void)?
    var authorizationError: (any Error)?
    var addError: (any Error)?
    var status: UNAuthorizationStatus
    private(set) var authorizationRequests = 0
    private(set) var pendingRequests: [UNNotificationRequest] = []

    init(status: UNAuthorizationStatus) {
        self.status = status
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        onAuthorizationCheck?()
        return status
    }

    func requestAuthorization() async throws -> Bool {
        authorizationRequests += 1
        if let authorizationError {
            throw authorizationError
        }
        status = .authorized
        return true
    }

    func setup(delegate _: any UNUserNotificationCenterDelegate) {}

    func add(_ request: UNNotificationRequest) async throws {
        if let addError {
            throw addError
        }
        pendingRequests.append(request)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        pendingRequests.removeAll { identifiers.contains($0.identifier) }
    }

    func removeAllDeliveredNotifications() {}
}
