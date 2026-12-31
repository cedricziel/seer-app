@testable import DownloadClient
import Foundation
import JellyfinClient
import SwiftData
import XCTest

@MainActor
final class DownloadRegressionTests: XCTestCase {
    private var manager: DownloadManager!
    private var queue: DownloadQueue!
    private var sessionManager: BackgroundSessionManager!
    private var directory: URL!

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
        queue = DownloadQueue(monitorsNetwork: false)
        manager = try DownloadManager(
            modelContainer: container, storage: DownloadStorage(downloadsDirectory: directory),
            sessionManager: sessionManager, queue: queue
        )
        manager.configure(
            serverURL: URL(string: "https://download.invalid")!, accessToken: "test-token",
            userID: "test-user", deviceID: "test-device", serverID: "test-server"
        )
        await manager.pauseQueue()
    }

    override func tearDown() async throws {
        sessionManager.session.invalidateAndCancel()
        manager = nil
        sessionManager = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testStoppingARunningDownloadPausesItAndKeepsTheRow() async throws {
        let download = makeDownload()
        download.state = .downloading
        try await manager.store.insert(download)

        try await manager.stopDownload(download.id)

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .paused)
    }

    func testStoppingAQueuedDownloadRemovesIt() async throws {
        for state in [DownloadState.pending, .waitingForWiFi] {
            let download = makeDownload()
            download.state = state
            try await manager.store.insert(download)

            try await manager.stopDownload(download.id)

            let saved = try await manager.store.fetchDownload(id: download.id)
            XCTAssertNil(saved, "\(state)")
        }
    }

    func testStoppingAFinishedDownloadLeavesItAlone() async throws {
        let download = makeDownload()
        download.state = .completed
        try await manager.store.insert(download)

        try await manager.stopDownload(download.id)

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .completed)
    }

    func testCompletedUnknownLengthUsesActualFileBytes() async throws {
        let download = makeDownload()
        try await manager.store.insert(download)
        try await manager.store.updateProgress(downloadID: download.id, progress: 0, bytesDownloaded: 7, totalBytes: -1)
        let file = directory.appendingPathComponent("transfer.tmp")
        try Data(repeating: 1, count: 4096).write(to: file)

        await manager.finalizeDownload(downloadID: download.id, tempFileURL: file)

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .completed)
        XCTAssertEqual(saved?.totalBytes, 4096)
        XCTAssertEqual(saved?.bytesDownloaded, 4096)
        let total = try await manager.store.totalDownloadedSize()
        XCTAssertEqual(total, 4096)
    }

    func testUnknownLengthProgressNeverPersistsNegativeSize() async throws {
        let download = makeDownload()
        try await manager.store.insert(download)
        try await manager.store.updateProgress(downloadID: download.id, progress: 0, bytesDownloaded: 7, totalBytes: -1)
        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.totalBytes, 0)
    }

    func testResumeReusesExistingDownloadRow() async throws {
        let download = makeDownload()
        download.state = .paused
        download.resumeData = Data("saved resume data".utf8)
        try await manager.store.insert(download)
        let item = MediaItem(id: "episode", name: "Episode", type: .episode)

        try await manager.downloadItem(item, serverID: "test-server", quality: .high)

        let rows = try await manager.store.fetchAllDownloads()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, download.id)
        XCTAssertEqual(rows.first?.state, .pending)
        XCTAssertEqual(rows.first?.resumeData, Data("saved resume data".utf8))
    }

    func testRetryReusesExistingDownloadRow() async throws {
        let download = makeDownload()
        download.state = .failed
        try await manager.store.insert(download)
        let item = MediaItem(id: "episode", name: "Episode", type: .episode)

        try await manager.downloadItem(item, serverID: "test-server", quality: .high)

        let rows = try await manager.store.fetchAllDownloads()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, download.id)
        XCTAssertEqual(rows.first?.state, .pending)
    }

    func testRelaunchOnAllowedNetworkResumesDownloadWaitingForWiFi() async throws {
        manager.wifiOnlyEnabled = true
        let download = try await insertDownload(state: .waitingForWiFi)
        await queue.updateNetworkStatus(connected: true, allowsWiFiOnly: true)

        await manager.requeuePendingDownloads()

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .pending)
        let isQueued = await queue.isInQueue(download.id)
        XCTAssertTrue(isQueued)
    }

    func testRelaunchOnCellularKeepsDownloadWaitingForWiFi() async throws {
        manager.wifiOnlyEnabled = true
        let download = try await insertDownload(state: .waitingForWiFi)
        await queue.updateNetworkStatus(connected: true, allowsWiFiOnly: false)

        await manager.requeuePendingDownloads()

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .waitingForWiFi)
        let isQueued = await queue.isInQueue(download.id)
        XCTAssertFalse(isQueued)
    }

    func testNetworkChangeResumesWaitingDownloadBeforeListIsLoaded() async throws {
        manager.wifiOnlyEnabled = true
        let download = try await insertDownload(state: .waitingForWiFi)
        await queue.updateNetworkStatus(connected: true, allowsWiFiOnly: true)

        await manager.handleNetworkStatusChanged(isConnected: true, allowsWiFiOnly: true)

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .pending)
    }

    func testNetworkChangeLeavesOtherServersDownloadWaiting() async throws {
        manager.wifiOnlyEnabled = true
        let download = makeDownload()
        download.serverID = "other-server"
        download.state = .waitingForWiFi
        try await manager.store.insert(download)
        await queue.updateNetworkStatus(connected: true, allowsWiFiOnly: true)

        await manager.handleNetworkStatusChanged(isConnected: true, allowsWiFiOnly: true)

        let saved = try await manager.store.fetchDownload(id: download.id)
        XCTAssertEqual(saved?.state, .waitingForWiFi)
    }

    func testRepeatedDownloadAddsNoRowInAnyState() async throws {
        let states: [DownloadState] = [.pending, .downloading, .paused, .waitingForWiFi, .completed, .failed]
        let item = MediaItem(id: "episode", name: "Episode", type: .episode)

        for state in states {
            let download = try await insertDownload(state: state)

            try? await manager.downloadItem(item, serverID: "test-server", quality: .high)

            let rows = try await manager.store.fetchAllDownloads()
            XCTAssertEqual(rows.map(\.id), [download.id], "\(state)")
            for row in rows {
                try await manager.store.delete(downloadID: row.id)
            }
        }
    }

    private func insertDownload(state: DownloadState) async throws -> Download {
        let download = makeDownload()
        download.state = state
        try await manager.store.insert(download)
        return download
    }

    private func makeDownload() -> Download {
        Download(
            serverID: "test-server",
            itemID: "episode",
            mediaSourceID: "source",
            name: "Episode",
            mediaType: "Episode"
        )
    }
}

class DownloadRequestTrap: URLProtocol, @unchecked Sendable {
    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        XCTFail("Unexpected transfer request")
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    override func stopLoading() {}
}
