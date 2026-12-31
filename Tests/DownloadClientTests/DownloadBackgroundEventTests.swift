@testable import DownloadClient
import Foundation
import SwiftData
import XCTest

/// The system suspends the app once the background completion handler runs.
@MainActor
final class DownloadBackgroundEventTests: XCTestCase {
    private var manager: DownloadManager!
    private var sessionManager: BackgroundSessionManager!
    private var notifications: GatedDownloadNotifications!
    private var directory: URL!
    private var handlerCalls = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let schema = Schema([Download.self, AutoDownloadRule.self])
        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadRequestTrap.self]
        sessionManager = BackgroundSessionManager(configuration: configuration)
        manager = try DownloadManager(
            modelContainer: container, storage: DownloadStorage(downloadsDirectory: directory),
            sessionManager: sessionManager, queue: DownloadQueue()
        )
        notifications = GatedDownloadNotifications()
        manager.notificationDelegate = notifications
        await manager.pauseQueue()
        handlerCalls = 0
    }

    override func tearDown() async throws {
        notifications.release()
        sessionManager.session.invalidateAndCancel()
        manager = nil
        sessionManager = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testHandlerWaitsForCompletedDownloadToBeSavedAndAnnounced() async throws {
        let download = try await insertRunningDownload(taskIdentifier: 7)
        let file = try makeTransferredFile()

        manager.downloadDidComplete(taskIdentifier: 7, tempFileURL: file)
        let handlerCalled = finishSessionEvents()
        try await assertHandlerHeldWhileAnnouncing()

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .completed)
        notifications.release()
        await fulfillment(of: [handlerCalled], timeout: 5)
        XCTAssertTrue(notifications.delivered)
    }

    func testHandlerWaitsForFailedDownloadToBeAnnounced() async throws {
        let download = try await insertRunningDownload(taskIdentifier: 8)

        manager.downloadDidFail(taskIdentifier: 8, error: URLError(.badServerResponse), resumeData: nil)
        let handlerCalled = finishSessionEvents()
        try await assertHandlerHeldWhileAnnouncing()

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .failed)
        notifications.release()
        await fulfillment(of: [handlerCalled], timeout: 5)
        XCTAssertTrue(notifications.delivered)
    }

    /// Launch-time reconciliation can claim a parked file before its session event is handled.
    func testHandlerWaitsForFinalizationStartedOutsideTheSessionEvent() async throws {
        let download = try await insertRunningDownload(taskIdentifier: 9)
        let file = try makeTransferredFile()
        let reconcile = Task { await manager.finalizeDownload(downloadID: download.id, tempFileURL: file) }
        try await waitUntil { self.notifications.isHolding }

        let handlerCalled = finishSessionEvents()
        try await assertHandlerHeldWhileAnnouncing()

        notifications.release()
        await fulfillment(of: [handlerCalled], timeout: 5)
        await reconcile.value
    }

    func testHandlerRunsWithoutPendingWorkAndOnlyOnce() async throws {
        let handlerCalled = finishSessionEvents()
        sessionManager.urlSessionDidFinishEvents(forBackgroundURLSession: sessionManager.session)

        await fulfillment(of: [handlerCalled], timeout: 5)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(handlerCalls, 1)
    }

    /// The queue hands transfers to the session on its own task, after `resumeDownload` returns.
    func testRetryReturnsOnlyOnceTheTransferReachedTheSession() async throws {
        let download = try await insertRunningDownload(taskIdentifier: 10)
        try await manager.store.updateState(downloadID: download.id, state: .failed)
        var returned = false
        let retry = Task {
            try await manager.retryDownload(download.id)
            returned = true
        }
        for _ in 0 ..< 500 {
            if try await manager.store.fetchDownload(id: download.id)?.state == .pending {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        // What the queue does next, before the task exists.
        try await manager.store.updateState(downloadID: download.id, state: .downloading)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(returned)

        try await manager.store.updateTaskIdentifier(downloadID: download.id, taskIdentifier: 11)
        try await retry.value
        XCTAssertTrue(returned)
    }

    /// A queue that never starts the transfer, e.g. WiFi-only on cellular.
    func testRetryGivesUpWhenTheTransferDoesNotStart() async throws {
        let download = try await insertRunningDownload(taskIdentifier: 12)
        try await manager.store.updateState(downloadID: download.id, state: .failed)

        try await manager.retryDownload(download.id, timeout: .milliseconds(200))

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .pending)
    }

    /// Hands over the system handler and ends the session's events, as a background launch does.
    private func finishSessionEvents() -> XCTestExpectation {
        let called = expectation(description: "system completion handler")
        sessionManager.setBackgroundCompletionHandler { [unowned self] in
            XCTAssertTrue(Thread.isMainThread)
            handlerCalls += 1
            called.fulfill()
        }
        sessionManager.urlSessionDidFinishEvents(forBackgroundURLSession: sessionManager.session)
        return called
    }

    private func assertHandlerHeldWhileAnnouncing() async throws {
        try await waitUntil { self.notifications.isHolding }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(handlerCalls, 0)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }

    private func insertRunningDownload(taskIdentifier: Int) async throws -> Download {
        let download = Download(
            serverID: "test-server", itemID: "episode", mediaSourceID: "source",
            name: "Episode", mediaType: "Episode"
        )
        download.state = .downloading
        download.taskIdentifier = taskIdentifier
        try await manager.store.insert(download)
        return download
    }

    private func makeTransferredFile() throws -> URL {
        let file = directory.appendingPathComponent("transfer.tmp")
        try Data(repeating: 1, count: 64).write(to: file)
        return file
    }
}

/// Holds each announcement open, like a permission prompt nobody has answered.
@MainActor
private final class GatedDownloadNotifications: DownloadNotificationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var delivered = false

    var isHolding: Bool {
        continuation != nil
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }

    func downloadDidComplete(downloadID _: UUID, title _: String, serverID _: String, isAutoDownload _: Bool) async {
        await hold()
    }

    func downloadDidFail(downloadID _: UUID, title _: String, errorMessage _: String, serverID _: String) async {
        await hold()
    }

    private func hold() async {
        await withCheckedContinuation { continuation = $0 }
        delivered = true
    }
}
