@testable import DownloadClient
import Foundation
import SwiftData
import XCTest

/// The fixture is a 60 second fragmented MP4, the layout a Jellyfin transcode arrives in.
@MainActor
final class DownloadCompletenessTests: XCTestCase {
    private var manager: DownloadManager!
    private var sessionManager: BackgroundSessionManager!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let schema = Schema([Download.self, AutoDownloadRule.self])
        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
            )
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadRequestTrap.self]
        sessionManager = BackgroundSessionManager(configuration: configuration)
        manager = try DownloadManager(
            modelContainer: container,
            // Deleting the last file also removes an empty downloads directory
            storage: DownloadStorage(downloadsDirectory: directory.appendingPathComponent("Downloads")),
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

    func testCutShortFileFailsAndCanBeRetried() async throws {
        let video = try fixture()

        let saved = try await finalize(video.prefix(video.count / 2), runtimeSeconds: 60)

        XCTAssertEqual(saved.state, .failed)
        XCTAssertEqual(saved.errorMessage, DownloadManager.DownloadError.incompleteFile.errorDescription)
        XCTAssertNil(saved.relativePath)
        XCTAssertEqual(storedFiles(), [])
        try await manager.resumeDownload(saved.id)
        let retried = try await manager.store.fetchDownload(id: saved.id)
        XCTAssertEqual(retried?.state, .pending)
    }

    func testSmallRuntimeDifferenceCompletes() async throws {
        let saved = try await finalize(fixture(), runtimeSeconds: 62)

        XCTAssertEqual(saved.state, .completed)
    }

    func testUnknownRuntimeAcceptsAnyLength() async throws {
        let video = try fixture()

        for runtime in [nil, 0] as [Int64?] {
            let saved = try await finalize(video.prefix(video.count / 2), runtimeSeconds: runtime)

            XCTAssertEqual(saved.state, .completed, "\(String(describing: runtime))")
        }
    }

    func testUnreadableDurationIsAccepted() async throws {
        let saved = try await finalize(Data(repeating: 1, count: 4096), runtimeSeconds: 60)

        XCTAssertEqual(saved.state, .completed)
    }

    func testEmptyFileFails() async throws {
        let saved = try await finalize(Data(), runtimeSeconds: nil)

        XCTAssertEqual(saved.state, .failed)
    }

    private func finalize(_ contents: Data, runtimeSeconds: Int64?) async throws -> Download {
        let download = Download(
            serverID: "test-server", itemID: UUID().uuidString, mediaSourceID: "source",
            name: "Episode", mediaType: "Episode", runTimeTicks: runtimeSeconds.map { $0 * 10_000_000 }
        )
        try await manager.store.insert(download)
        let file = directory.appendingPathComponent("transfer.tmp")
        try contents.write(to: file)

        await manager.finalizeDownload(downloadID: download.id, tempFileURL: file)

        let saved = try await manager.store.fetchDownload(id: download.id)
        return try XCTUnwrap(saved)
    }

    private func fixture() throws -> Data {
        let url = Bundle(for: Self.self).url(forResource: "transcode-60s", withExtension: "mp4")
        return try Data(contentsOf: XCTUnwrap(url))
    }

    private func storedFiles() -> [String] {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        return files.filter { !$0.hasDirectoryPath }.map(\.lastPathComponent)
    }
}
