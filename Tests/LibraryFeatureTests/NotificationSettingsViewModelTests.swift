#if os(iOS)
    @testable import NotificationClient
    @testable import SeerApp
    import SwiftData
    import UserNotifications
    import XCTest

    @MainActor
    final class NotificationSettingsViewModelTests: XCTestCase {
        func testPermissionIsUnknownUntilRefreshed() async throws {
            let model = try makeModel(center: PermissionCenter(.notDetermined))
            XCTAssertNil(model.permission)

            await model.refresh()

            XCTAssertEqual(model.permission, .notAsked)
        }

        func testAskingUpdatesThePermissionState() async throws {
            let center = PermissionCenter(.notDetermined)
            let model = try makeModel(center: center)
            await model.refresh()

            await model.requestPermission()

            XCTAssertEqual(center.requests, 1)
            XCTAssertEqual(model.permission, .allowed)
        }

        func testRefreshPicksUpAChangeMadeInSystemSettings() async throws {
            let center = PermissionCenter(.denied)
            let model = try makeModel(center: center)
            await model.refresh()
            XCTAssertEqual(model.permission, .denied)

            center.status = .authorized
            await model.refresh()

            XCTAssertEqual(model.permission, .allowed)
        }

        func testTogglesPersist() async throws {
            let container = try makeContainer()
            let model = try makeModel(center: PermissionCenter(.authorized), container: container)
            await model.refresh()
            XCTAssertFalse(model.preferences.everyonesRequestsEnabled)

            try await model.set(\.everyonesRequestsEnabled, to: true)
            try await model.set(\.downloadFailureEnabled, to: false)

            let relaunched = try makeModel(center: PermissionCenter(.authorized), container: container)
            await relaunched.refresh()
            XCTAssertTrue(relaunched.preferences.everyonesRequestsEnabled)
            XCTAssertFalse(relaunched.preferences.downloadFailureEnabled)
            XCTAssertTrue(relaunched.preferences.downloadCompletionEnabled)
        }

        private func makeContainer() throws -> ModelContainer {
            // The app host is signed with the iCloud entitlement, so CloudKit must be off.
            try ModelContainer(
                for: notificationSchema,
                configurations: [ModelConfiguration(
                    schema: notificationSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
                )]
            )
        }

        private func makeModel(
            center: PermissionCenter,
            container: ModelContainer? = nil
        ) throws -> NotificationSettingsViewModel {
            let manager = try NotificationManager(
                modelContainer: container ?? makeContainer(), notificationCenter: center
            )
            return NotificationSettingsViewModel(manager: manager)
        }
    }

    @MainActor
    private final class PermissionCenter: NotificationCenterClient {
        var status: UNAuthorizationStatus
        private(set) var requests = 0

        init(_ status: UNAuthorizationStatus) {
            self.status = status
        }

        func authorizationStatus() async -> UNAuthorizationStatus {
            status
        }

        func requestAuthorization() async throws -> Bool {
            requests += 1
            status = .authorized
            return true
        }

        func setup(delegate _: any UNUserNotificationCenterDelegate) {}
        func add(_: UNNotificationRequest) async throws {}
        func removePendingNotificationRequests(withIdentifiers _: [String]) {}
        func removeAllDeliveredNotifications() {}
    }
#endif
