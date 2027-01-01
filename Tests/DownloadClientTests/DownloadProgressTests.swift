@testable import DownloadClient
import Foundation
import XCTest

final class DownloadProgressTests: XCTestCase {
    func testKnownSizeShowsPercentage() {
        let download = makeDownload(totalBytes: 100, bytes: 45, progress: 0.45)

        XCTAssertEqual(download.knownProgress, 0.45)
        XCTAssertEqual(download.formattedProgress, "45%")
    }

    func testUnknownSizeShowsFetchedBytesInsteadOfZeroPercent() {
        let download = makeDownload(totalBytes: 0, bytes: 12_000_000, progress: 0)

        XCTAssertNil(download.knownProgress)
        XCTAssertEqual(
            download.formattedProgress, ByteCountFormatter.string(fromByteCount: 12_000_000, countStyle: .file)
        )
    }

    func testDownloadWithoutSamplesShowsNoNumber() {
        XCTAssertEqual(makeDownload(totalBytes: 0, bytes: 0, progress: 0).formattedProgress, "Starting")
    }

    private func makeDownload(totalBytes: Int64, bytes: Int64, progress: Double) -> Download {
        let download = Download(
            serverID: "server", itemID: "item", mediaSourceID: "source", name: "Episode", mediaType: "Episode"
        )
        download.totalBytes = totalBytes
        download.bytesDownloaded = bytes
        download.progress = progress
        return download
    }
}
