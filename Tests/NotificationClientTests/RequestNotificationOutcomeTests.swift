@testable import NotificationClient
import SwiftData
import XCTest

#if !os(tvOS)

    @MainActor
    final class RequestNotificationOutcomeTests: XCTestCase {
        private var center: InMemoryNotificationCenter!
        private var manager: NotificationManager!
        private var service: RequestNotificationService!

        override func setUp() async throws {
            let container = try ModelContainer(
                for: notificationSchema,
                configurations: [ModelConfiguration(schema: notificationSchema, isStoredInMemoryOnly: true)]
            )
            center = InMemoryNotificationCenter(status: .authorized)
            manager = NotificationManager(modelContainer: container, notificationCenter: center)
            service = RequestNotificationService(notificationManager: manager)
        }

        func testScheduledChangeIsDelivered() async {
            let outcome = await send(.declined(requestID: 7, title: "Movie"))

            XCTAssertEqual(outcome, .delivered)
            XCTAssertEqual(center.pendingRequests.map(\.identifier), ["request-status-A-7"])
        }

        func testMissingTitleUsesGenericWording() async {
            await send(.approved(requestID: 7, title: nil))
            await send(.available(requestID: 8, title: nil))
            await send(.declined(requestID: 9, title: nil))

            XCTAssertEqual(center.pendingRequests.map(\.content.body), [
                "A requested title has been approved and will be processed.",
                "A requested title is now available to watch.",
                "A media request was declined."
            ])
        }

        func testDisabledAndDeniedChangesAreSuppressed() async throws {
            try await manager.updatePreferences { $0.requestApprovedEnabled = false }
            let disabled = await send(.approved(requestID: 7, title: "Movie"))
            center.status = .denied
            let denied = await send(.declined(requestID: 7, title: "Movie"))

            XCTAssertEqual([disabled, denied], [.suppressed, .suppressed])
        }

        func testUndeterminedPermissionDefersTheChange() async {
            center.status = .notDetermined
            center.authorizationError = URLError(.unknown)

            let outcome = await send(.declined(requestID: 7, title: "Movie"))

            XCTAssertEqual(outcome, .deferred)
        }

        func testSchedulingFailureDefersTheChange() async {
            center.addError = URLError(.unknown)

            let outcome = await send(.declined(requestID: 7, title: "Movie"))

            XCTAssertEqual(outcome, .deferred)
        }

        func testRetiredSessionDefersTheChange() async {
            service.retire()

            let outcome = await send(.declined(requestID: 7, title: "Movie"))

            XCTAssertEqual(outcome, .deferred)
        }

        @discardableResult
        private func send(_ change: RequestStatusChange) async -> NotificationDeliveryOutcome {
            await service.notifyRequestStatusChanged(change, serverID: "A")
        }
    }

#endif
