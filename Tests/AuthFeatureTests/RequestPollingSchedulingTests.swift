import BackgroundTasks
import JellyseerrClient
@testable import NotificationClient
@testable import SeerApp
import SwiftData
import XCTest

@MainActor
final class RequestPollingSchedulingTests: XCTestCase {
    private var configuration: RequestPollingConfiguration? = .fixture()
    private var pollers: [FakePoller] = []
    private var retiredNotificationKeys: [String] = []
    private var cancelledBackgroundRefreshes = 0
    private var pollResult = true

    func testAuthenticatedBackgroundLaunchReschedulesBeforePollerExists() {
        let delegate = makeDelegate()
        var scheduledIdentifier: String?

        delegate.scheduleRequestPollTask { scheduledIdentifier = $0.identifier }

        XCTAssertTrue(pollers.isEmpty)
        XCTAssertEqual(scheduledIdentifier, SeerAppDelegate.requestPollTaskIdentifier)
    }

    func testLoggedOutSessionDoesNotScheduleBackgroundPolling() {
        configuration = nil
        let delegate = makeDelegate()
        var submitted = false

        delegate.scheduleRequestPollTask { _ in submitted = true }

        XCTAssertFalse(submitted)
    }

    func testBackgroundPollingIsScheduledAsAppRefresh() {
        let delegate = makeDelegate()
        var request: BGTaskRequest?

        delegate.scheduleRequestPollTask { request = $0 }

        XCTAssertTrue(request is BGAppRefreshTaskRequest)
    }

    func testColdLaunchConfiguresPollerAndPollsOnceWithoutUI() async {
        let delegate = makeDelegate()
        var scheduled = false

        let success = await runRefresh(delegate) { _ in scheduled = true }

        XCTAssertTrue(scheduled)
        XCTAssertEqual(success, [true])
        let events = await pollers.first?.events
        XCTAssertEqual(events, ["configure key", "poll"])
    }

    func testFailedPollIsReportedAsFailure() async {
        pollResult = false
        let delegate = makeDelegate()

        let success = await runRefresh(delegate)

        XCTAssertEqual(success, [false])
    }

    func testExpirationCompletesExactlyOnceWithFailure() async {
        var results: [Bool] = []
        var release: CheckedContinuation<Void, Never>?
        let started = expectation(description: "started")
        let completed = expectation(description: "completed")
        let run = BackgroundRefreshRun(
            operation: {
                await withCheckedContinuation { continuation in
                    release = continuation
                    started.fulfill()
                }
                return true
            },
            complete: {
                results.append($0)
                completed.fulfill()
            }
        )
        await fulfillment(of: [started], timeout: 1)

        run.expire()
        await fulfillment(of: [completed], timeout: 1)
        release?.resume()
        await run.finished()

        XCTAssertEqual(results, [false])
    }

    func testUnchangedConfigurationKeepsThePoller() async {
        let coordinator = makeCoordinator()

        _ = await coordinator.pollOnce()
        _ = await coordinator.pollOnce()

        XCTAssertEqual(pollers.count, 1)
    }

    func testChangedAPIKeyReplacesThePoller() async {
        let coordinator = makeCoordinator()
        _ = await coordinator.pollOnce()

        configuration = .fixture(apiKey: "rotated")
        _ = await coordinator.pollOnce()

        XCTAssertEqual(pollers.count, 2)
        XCTAssertEqual(retiredNotificationKeys, ["key"])
        await assertEventually(pollers[0], contains: "retire")
        let events = await pollers[1].events
        XCTAssertEqual(events, ["configure rotated", "poll"])
    }

    func testAnotherSignedInUserReplacesThePoller() async {
        let coordinator = makeCoordinator()
        _ = await coordinator.pollOnce()

        configuration = .fixture(jellyfinUserID: "other")
        _ = await coordinator.pollOnce()

        XCTAssertEqual(pollers.count, 2)
        await assertEventually(pollers[0], contains: "retire")
        let userID = await pollers[1].jellyfinUserID
        XCTAssertEqual(userID, "other")
    }

    func testConnectingJellyseerrStartsPolling() async {
        configuration = nil
        let coordinator = makeCoordinator()
        coordinator.startPolling()
        XCTAssertTrue(pollers.isEmpty)

        configuration = .fixture()
        coordinator.startPolling()

        await assertEventually(pollers[0], contains: "start")
    }

    func testLosingConfigurationRetiresPollerAndCancelsBackgroundRefresh() async {
        let coordinator = makeCoordinator()
        _ = await coordinator.pollOnce()
        XCTAssertEqual(cancelledBackgroundRefreshes, 0)

        configuration = nil
        coordinator.startPolling()

        XCTAssertEqual(retiredNotificationKeys, ["key"])
        XCTAssertEqual(cancelledBackgroundRefreshes, 1)
        await assertEventually(pollers[0], contains: "retire")
    }

    func testPollerReportsFetchFailure() async throws {
        let container = try ModelContainer(
            for: CachedRequestStatus.self, NotificationPreferences.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let poller = RequestStatusPoller(
            modelContainer: container,
            serverID: "server",
            fetchRequests: { throw URLError(.notConnectedToInternet) },
            notify: { _, _, _ in .delivered }
        )

        let success = await poller.poll()

        XCTAssertFalse(success)
    }

    // MARK: - Helpers

    private func makeCoordinator() -> RequestPollingCoordinator {
        RequestPollingCoordinator(
            configuration: { self.configuration },
            makePoller: { configuration in
                let poller = FakePoller(result: self.pollResult)
                self.pollers.append(poller)
                return (poller, { self.retiredNotificationKeys.append(configuration.apiKey) })
            },
            cancelBackgroundRefresh: { self.cancelledBackgroundRefreshes += 1 }
        )
    }

    private func makeDelegate() -> SeerAppDelegate {
        let delegate = SeerAppDelegate()
        delegate.requestPolling = makeCoordinator()
        return delegate
    }

    private func runRefresh(
        _ delegate: SeerAppDelegate,
        submit: (BGTaskRequest) throws -> Void = { _ in }
    ) async -> [Bool] {
        var results: [Bool] = []
        let run = delegate.runRequestPoll(submit: submit) { results.append($0) }
        await run.finished()
        return results
    }

    private func assertEventually(
        _ poller: FakePoller,
        contains event: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0 ..< 100 {
            if await poller.events.contains(event) {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Poller never received \(event)", file: file, line: line)
    }
}

private extension RequestPollingConfiguration {
    static func fixture(apiKey: String = "key", jellyfinUserID: String = "user") -> Self {
        Self(
            serverKey: "server", serverURL: URL(fileURLWithPath: "/jellyseerr"), apiKey: apiKey,
            jellyfinUserID: jellyfinUserID
        )
    }
}

private actor FakePoller: RequestStatusPolling {
    private(set) var events: [String] = []
    private(set) var jellyfinUserID: String?
    private let result: Bool

    init(result: Bool) {
        self.result = result
    }

    func configure(serverURL _: URL, apiKey: String, jellyfinUserID: String?) {
        events.append("configure \(apiKey)")
        self.jellyfinUserID = jellyfinUserID
    }

    func startPolling() {
        events.append("start")
    }

    func retire() {
        events.append("retire")
    }

    func poll() -> Bool {
        events.append("poll")
        return result
    }
}
