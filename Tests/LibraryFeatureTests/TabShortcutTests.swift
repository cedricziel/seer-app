@testable import SeerApp
import XCTest

@MainActor
final class TabShortcutTests: XCTestCase {
    func testCommandNumbersFollowTheTabBarOrder() {
        XCTAssertEqual(MainTabView.shortcutTabs, [.library, .discover, .search, .downloads, .requests])
    }
}
