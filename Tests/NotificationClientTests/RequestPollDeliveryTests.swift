import JellyseerrClient
@testable import NotificationClient
import SwiftData
import UserNotifications
import XCTest

#if !os(tvOS)

    /// Runs the poller against the real notification service and store. Media in
    /// these fixtures carries no title, exactly like Seerr's `GET /request`.
    @MainActor
    final class RequestPollDeliveryTests: XCTestCase {
        private var container: ModelContainer!
        private var center: InMemoryNotificationCenter!
        private var manager: NotificationManager!
        private var service: RequestNotificationService!
        private var lookups: TitleLookups!
        /// Server pages behind the last poller made.
        private var server: Pages!

        private let approvedBody = "\"Title 507\" has been approved and will be processed."
        private let availableBody = "\"Title 507\" is now available to watch."
        private let declinedBody = "Your request for \"Title 507\" was declined."

        override func setUp() async throws {
            container = try ModelContainer(
                for: notificationSchema,
                configurations: [ModelConfiguration(schema: notificationSchema, isStoredInMemoryOnly: true)]
            )
            center = InMemoryNotificationCenter(status: .authorized)
            manager = NotificationManager(modelContainer: container, notificationCenter: center)
            service = RequestNotificationService(notificationManager: manager)
            lookups = TitleLookups()
        }

        private var bodies: [String] {
            center.pendingRequests.map(\.content.body)
        }

        // MARK: - Titles

        func testNotificationUsesTheLookedUpMovieTitle() async throws {
            try await poll([request()], [request(status: 2)])

            XCTAssertEqual(bodies, [approvedBody])
            let calls = await lookups.calls
            XCTAssertEqual(calls, ["movie:507"])
        }

        func testShowsAreLookedUpAsShows() async throws {
            try await poll([request(type: "tv")], [request(status: 3, type: "tv")])

            XCTAssertEqual(bodies, [declinedBody])
            let calls = await lookups.calls
            XCTAssertEqual(calls, ["tv:507"])
        }

        func testNothingIsLookedUpWithoutSomethingToNotify() async throws {
            try await poll([request(), request(8, status: 2, media: 5)], [request(), request(8, status: 2, media: 5)])

            let calls = await lookups.calls
            XCTAssertTrue(calls.isEmpty)
        }

        func testCachedTitleIsReusedForLaterChanges() async throws {
            try await poll([request()], [request(status: 2)], [request(status: 5, media: 5)])

            XCTAssertEqual(bodies, [approvedBody, availableBody])
            let calls = await lookups.calls
            XCTAssertEqual(calls, ["movie:507"])
        }

        func testCachedUnknownPlaceholderIsNotATitle() async throws {
            try await NotificationStore(modelContainer: container).upsertCachedStatus(
                requestID: 7, status: 1, mediaTitle: "Unknown", mediaType: "movie", serverID: "A"
            )

            try await poll([request(status: 3)])

            XCTAssertEqual(bodies, [declinedBody])
        }

        func testFailedLookupStillNotifiesWithGenericWording() async throws {
            await lookups.fail()

            try await poll([request()], [request(status: 3)])

            XCTAssertEqual(bodies, ["A media request was declined."])
        }

        func testSlowLookupGivesWayToGenericWording() async throws {
            await lookups.hang()

            try await poll([request()], [request(status: 3)], titleTimeout: .milliseconds(20))

            XCTAssertEqual(bodies, ["A media request was declined."])
        }

        // MARK: - Changes that could not be delivered

        func testChangeIsRetriedWhilePermissionIsUndetermined() async throws {
            center.status = .notDetermined
            center.authorizationError = TestError()
            let poller = try makePoller([request()], [request(status: 3)], [request(status: 3)], [request(status: 3)])
            await poller.poll()
            await poller.poll()
            XCTAssertTrue(bodies.isEmpty)

            center.authorizationError = nil
            await poller.poll()
            await poller.poll()

            XCTAssertEqual(bodies, [declinedBody])
        }

        func testChangeIsRetriedAfterSchedulingFails() async throws {
            let poller = try makePoller([request()], [request(status: 3)])
            await poller.poll()
            center.addError = TestError()
            await poller.poll()
            XCTAssertTrue(bodies.isEmpty)

            center.addError = nil
            await poller.poll()
            await poller.poll()

            XCTAssertEqual(bodies, [declinedBody])
            let calls = await lookups.calls
            XCTAssertEqual(calls, ["movie:507"])
        }

        func testDisabledChangeIsNotReplayedWhenEnabledLater() async throws {
            try await manager.updatePreferences { $0.requestDeclinedEnabled = false }
            let poller = try makePoller([request()], [request(status: 3)])
            await poller.poll()
            await poller.poll()

            try await manager.updatePreferences { $0.requestDeclinedEnabled = true }
            await poller.poll()

            XCTAssertTrue(bodies.isEmpty)
            let calls = await lookups.calls
            XCTAssertTrue(calls.isEmpty)
        }

        func testDeniedChangeIsNotReplayedAfterAuthorization() async throws {
            center.status = .denied
            let poller = try makePoller([request()], [request(status: 3)])
            await poller.poll()
            await poller.poll()

            center.status = .authorized
            await poller.poll()

            XCTAssertTrue(bodies.isEmpty)
        }

        func testApprovalAndAvailabilityTogetherSendOnlyAvailability() async throws {
            try await poll([request()], [request(status: 2, media: 5)])

            XCTAssertEqual(bodies, [availableBody])
        }

        func testApprovalIsSentWhenAvailabilityIsDisabled() async throws {
            try await manager.updatePreferences { $0.requestAvailableEnabled = false }

            try await poll([request()], [request(status: 2, media: 5)])

            XCTAssertEqual(bodies, [approvedBody])
        }

        func testSuppressedAvailabilityIsNotReplayedWithADeferredApproval() async throws {
            try await manager.updatePreferences { $0.requestAvailableEnabled = false }
            let poller = try makePoller([request()], [request(status: 2, media: 5)])
            await poller.poll()
            center.addError = TestError()
            await poller.poll()

            try await manager.updatePreferences { $0.requestAvailableEnabled = true }
            center.addError = nil
            await poller.poll()
            await poller.poll()

            XCTAssertEqual(bodies, [approvedBody])
        }

        func testSessionRetiredMidPollKeepsUndeliveredChanges() async throws {
            let changed = [request(status: 3), request(8, status: 3)]
            let poller = try makePoller([request(), request(8)], changed)
            await poller.poll()
            await lookups.onLookup { [service] in
                await service?.retire()
                await poller.retire()
            }
            await poller.poll()
            XCTAssertTrue(bodies.isEmpty)

            await lookups.onLookup(nil)
            service = RequestNotificationService(notificationManager: manager)
            try await poll(changed)

            XCTAssertEqual(bodies, [declinedBody, "Your request for \"Title 508\" was declined."])
        }

        func testCancelledPollKeepsTheChangeForTheNextOne() async throws {
            let started = expectation(description: "lookup started")
            let poller = try makePoller([request()], [request(status: 3)])
            await poller.poll()
            await lookups.hang()
            await lookups.onLookup { started.fulfill() }
            let background = Task { await poller.poll() }
            await fulfillment(of: [started], timeout: 5)
            background.cancel()

            let completed = await background.value
            XCTAssertFalse(completed)
            XCTAssertTrue(bodies.isEmpty)
            await lookups.recover()
            let retried = await poller.poll()
            XCTAssertTrue(retried)
            XCTAssertEqual(bodies, [declinedBody])
        }

        func testOverlappingPollsNotifyOnce() async throws {
            let poller = try makePoller([request()], [request(status: 3)])
            await poller.poll()
            await server.hold()

            let first = Task { await poller.poll() }
            let second = Task { await poller.poll() }
            while await poller.pollCallCount < 3 {
                await Task.yield()
            }
            await server.release()
            let completed = await [first.value, second.value]

            XCTAssertEqual(completed, [true, true])
            XCTAssertEqual(bodies, [declinedBody])
            let fetches = await server.fetches
            XCTAssertEqual(fetches, 2)
        }

        func testCancellingAJoinedPollEndsIt() async throws {
            let started = expectation(description: "lookup started")
            let poller = try makePoller([request()], [request(status: 3)])
            await poller.poll()
            await lookups.hang()
            await lookups.onLookup { started.fulfill() }
            let foreground = Task { await poller.poll() }
            await fulfillment(of: [started], timeout: 5)
            let background = Task { await poller.poll() }
            background.cancel()

            let completed = await [foreground.value, background.value]

            XCTAssertEqual(completed, [false, false])
            XCTAssertTrue(bodies.isEmpty)
        }

        func testPollReportsFailure() async throws {
            let poller = try makePoller()

            let completed = await poller.poll()

            XCTAssertFalse(completed)
        }

        // MARK: - Statuses this app does not know

        func testUnknownStatusKeepsTheBaselineForALaterDecline() async throws {
            try await poll([request()], [request(status: 99)], [request(status: 3)])

            XCTAssertEqual(bodies, [declinedBody])
        }

        func testAvailabilityIsNotRepeatedWhileTheStatusIsUnknown() async throws {
            let unknown = [request(status: 99, media: 5)]

            try await poll([request()], unknown, unknown)

            XCTAssertEqual(bodies, [availableBody])
        }

        // MARK: - Requests resolved before they were first seen

        func testNewDeclinedRequestNotifies() async throws {
            try await poll([request(6)], [request(status: 3), request(6)])

            XCTAssertEqual(bodies, [declinedBody])
        }

        func testNewAvailableRequestNotifies() async throws {
            try await poll([request(6)], [request(status: 5, media: 5, approvedBy: 1), request(6)])

            XCTAssertEqual(bodies, [availableBody])
        }

        func testNewRequestApprovedBySomeoneElseNotifies() async throws {
            try await poll([request(6)], [request(status: 2, approvedBy: 2), request(6)])

            XCTAssertEqual(bodies, [approvedBody])
        }

        func testNewAutoApprovedRequestDoesNotAnnounceApproval() async throws {
            let autoApproved = request(status: 2, approvedBy: 1)

            try await poll([request(6)], [autoApproved, request(6)], [autoApproved, request(6)])

            XCTAssertTrue(bodies.isEmpty)
        }

        func testFirstPollWithoutRequestsStillEstablishesABaseline() async throws {
            try await poll([], [request(status: 3)])

            XCTAssertEqual(bodies, [declinedBody])
        }

        func testFirstPollStaysSilent() async throws {
            try await poll([request(status: 3), request(8, status: 5, media: 5)])

            XCTAssertTrue(bodies.isEmpty)
        }

        func testOlderRequestEnteringThePageStaysSilent() async throws {
            try await poll([request(9)], [request(status: 3), request(9)])

            XCTAssertTrue(bodies.isEmpty)
        }

        func testCacheFromBeforeTheMarkerStillRecognisesNewRequests() async throws {
            try await NotificationStore(modelContainer: container).upsertCachedStatus(
                requestID: 6, status: 1, mediaTitle: "Old", mediaType: "movie", serverID: "A", mediaStatus: 3
            )

            try await poll([request(status: 3), request(6)])

            XCTAssertEqual(bodies, [declinedBody])
        }

        func testUndeliveredNewRequestIsRetried() async throws {
            let poller = try makePoller([request(6)], [request(status: 3), request(6)])
            await poller.poll()
            center.addError = TestError()
            await poller.poll()

            center.addError = nil
            await poller.poll()
            await poller.poll()

            XCTAssertEqual(bodies, [declinedBody])
        }

        // MARK: - Helpers

        private func request(
            _ id: Int = 7,
            status: Int = 1,
            media: Int = 3,
            type: String = "movie",
            approvedBy: Int = 2
        ) -> [String: Any] {
            var request: [String: Any] = [
                "id": id, "status": status, "createdAt": "2026-01-01", "updatedAt": "2026-01-01",
                "type": type, "is4k": false,
                "media": ["id": id, "tmdbId": 500 + id, "status": media],
                "requestedBy": ["id": 1]
            ]
            if status != 1 {
                request["modifiedBy"] = ["id": approvedBy]
            }
            return request
        }

        /// A poller that serves one page per poll, repeating the last one.
        private func makePoller(
            _ pages: [[String: Any]]...,
            titleTimeout: Duration = .seconds(5)
        ) throws -> RequestStatusPoller {
            try makePoller(pages: pages, titleTimeout: titleTimeout)
        }

        private func makePoller(pages: [[[String: Any]]], titleTimeout: Duration) throws -> RequestStatusPoller {
            let responses = try Pages(pages.map { results in
                let json: [String: Any] = [
                    "pageInfo": ["pages": 1, "pageSize": 50, "results": results.count, "page": 1],
                    "results": results
                ]
                return try JSONDecoder().decode(
                    RequestsResponse.self, from: JSONSerialization.data(withJSONObject: json)
                )
            })
            server = responses
            return RequestStatusPoller(
                modelContainer: container,
                serverID: "A",
                fetchRequests: { try await responses.next() },
                fetchTitle: { [lookups = lookups!] type, tmdbId in
                    try await lookups.title(type: type, tmdbId: tmdbId)
                },
                titleTimeout: titleTimeout,
                notify: RequestStatusPoller.delivery(through: service)
            )
        }

        private func poll(_ pages: [[String: Any]]..., titleTimeout: Duration = .seconds(5)) async throws {
            let poller = try makePoller(pages: pages, titleTimeout: titleTimeout)
            for _ in pages {
                await poller.poll()
            }
        }
    }

    private struct TestError: Error {}

    private actor Pages {
        private var values: [RequestsResponse]
        private(set) var fetches = 0
        private var isHeld = false

        init(_ values: [RequestsResponse]) {
            self.values = values
        }

        func hold() {
            isHeld = true
        }

        func release() {
            isHeld = false
        }

        func next() async throws -> RequestsResponse {
            fetches += 1
            while isHeld {
                await Task.yield()
            }
            guard let value = values.first else { throw TestError() }
            if values.count > 1 {
                values.removeFirst()
            }
            return value
        }
    }

    private actor TitleLookups {
        private(set) var calls: [String] = []
        private var fails = false
        private var hangs = false
        private var hook: (@Sendable () async -> Void)?

        func fail() {
            fails = true
        }

        func hang() {
            hangs = true
        }

        func recover() {
            hangs = false
            hook = nil
        }

        func onLookup(_ hook: (@Sendable () async -> Void)?) {
            self.hook = hook
        }

        func title(type: MediaRequest.RequestType, tmdbId: Int) async throws -> String {
            calls.append("\(type.rawValue):\(tmdbId)")
            await hook?()
            if hangs {
                try await Task.sleep(for: .seconds(60))
            }
            if fails {
                throw TestError()
            }
            return "Title \(tmdbId)"
        }
    }

#endif
