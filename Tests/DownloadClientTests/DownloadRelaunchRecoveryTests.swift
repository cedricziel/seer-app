@testable import DownloadClient
import Foundation
import SwiftData
import XCTest

/// A background relaunch can reconcile rows before the finished task's session event arrives.
@MainActor
final class DownloadRelaunchRecoveryTests: XCTestCase {
    /// Not a real session task, and unlikely to match a parked file.
    private let finishedTask = 900_007

    private var manager: DownloadManager!
    private var sessionManager: BackgroundSessionManager!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let schema = Schema([Download.self, AutoDownloadRule.self])
        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
            )
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnansweredRequest.self]
        sessionManager = BackgroundSessionManager(configuration: configuration)
        manager = try DownloadManager(
            modelContainer: container, storage: DownloadStorage(downloadsDirectory: directory),
            sessionManager: sessionManager, queue: DownloadQueue()
        )
        await manager.pauseQueue()
    }

    override func tearDown() async throws {
        sessionManager.session.invalidateAndCancel()
        manager = nil
        sessionManager = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testFinishedFileSurvivesRecoveryThatRanBeforeItsEvent() async throws {
        let download = try await insertRunningDownload()
        await manager.requeuePendingDownloads()

        try await deliverCompletion()

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .completed)
        let isQueued = await manager.queue.isInQueue(download.id)
        XCTAssertFalse(isQueued)
    }

    func testRecoveryDoesNotResetARowThatCompletedSinceItWasRead() async throws {
        let download = try await insertRunningDownload()
        try await manager.store.updateState(downloadID: download.id, state: .completed)

        let wasReset = try await manager.store.resetInterruptedDownload(
            downloadID: download.id, taskIdentifier: finishedTask
        )

        XCTAssertFalse(wasReset)
        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .completed)
    }

    func testRestartedTransferIsCancelledWhenTheOldEventCompletesTheRow() async throws {
        let download = try await insertRunningDownload()
        await manager.requeuePendingDownloads()
        let restarted = try sessionManager.startDownload(
            url: XCTUnwrap(URL(string: "https://download.invalid/video")), downloadID: download.id
        )
        try await manager.store.updateState(downloadID: download.id, state: .downloading)
        try await manager.store.updateTaskIdentifier(
            downloadID: download.id, taskIdentifier: restarted.taskIdentifier
        )

        try await deliverCompletion()

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .completed)
        XCTAssertNotEqual(restarted.state, .running)
        XCTAssertNil(sessionManager.downloadID(forTask: restarted.taskIdentifier))
    }

    private func insertRunningDownload() async throws -> Download {
        let download = Download(
            serverID: "test-server", itemID: "episode", mediaSourceID: "source",
            name: "Episode", mediaType: "Episode"
        )
        download.state = .downloading
        download.taskIdentifier = finishedTask
        try await manager.store.insert(download)
        return download
    }

    private func deliverCompletion() async throws {
        let file = directory.appendingPathComponent("transfer.tmp")
        try Data(repeating: 1, count: 4096).write(to: file)
        manager.downloadDidComplete(taskIdentifier: finishedTask, tempFileURL: file)
        for _ in 0 ..< 200 where FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(200))
    }
}

/// Keeps a transfer running without touching the network.
private class UnansweredRequest: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {}

    override func stopLoading() {}
}
