@testable import DownloadClient
import XCTest

final class DownloadNetworkPolicyTests: XCTestCase {
    func testAllowsWiFi() {
        XCTAssertTrue(allows(wifi: true, wired: false, expensive: false))
    }

    func testAllowsWiredEthernet() {
        XCTAssertTrue(allows(wifi: false, wired: true, expensive: false))
    }

    func testBlocksCellular() {
        XCTAssertFalse(allows(wifi: false, wired: false, expensive: true))
    }

    /// A hotspot tethered by cable shows up as wired Ethernet.
    func testBlocksExpensiveWiredConnection() {
        XCTAssertFalse(allows(wifi: false, wired: true, expensive: true))
    }

    func testAllowsExpensiveWiFi() {
        XCTAssertTrue(allows(wifi: true, wired: false, expensive: true))
    }

    private func allows(wifi: Bool, wired: Bool, expensive: Bool) -> Bool {
        DownloadNetworkPolicy.allowsWiFiOnlyTransfers(
            usesWiFi: wifi, usesWiredEthernet: wired, isExpensive: expensive
        )
    }
}
