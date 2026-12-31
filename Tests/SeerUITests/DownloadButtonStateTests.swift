@testable import SeerUI
import XCTest

final class DownloadButtonStateTests: XCTestCase {
    func testKnownSizeShowsPercentageAndPausesDirectly() {
        let state = DownloadButtonState.downloading(progress: 0.45, bytesDownloaded: 7)

        XCTAssertEqual(state.progressText, "45%")
        XCTAssertFalse(state.pauseRestartsDownload)
    }

    func testUnknownSizeShowsFetchedBytesInsteadOfZeroPercent() {
        let state = DownloadButtonState.downloading(progress: nil, bytesDownloaded: 12_000_000)

        XCTAssertEqual(state.progressText, ByteCountFormatter.string(fromByteCount: 12_000_000, countStyle: .file))
        XCTAssertFalse(state.progressAccessibilityValue.contains("percent"))
        XCTAssertTrue(state.pauseRestartsDownload)
    }

    func testUnknownSizeWithoutBytesShowsNoNumber() {
        let state = DownloadButtonState.downloading(progress: nil)

        XCTAssertEqual(state.progressText, "Downloading")
        XCTAssertEqual(state.progressAccessibilityValue, "Size unknown")
    }
}
