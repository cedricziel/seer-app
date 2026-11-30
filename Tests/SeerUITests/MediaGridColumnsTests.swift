import SeerUI
import SwiftUI
import XCTest

final class MediaGridColumnsTests: XCTestCase {
    func testCompactWidthUsesThreeColumns() {
        let columns = mediaGridColumns(horizontalSizeClass: .compact)

        XCTAssertEqual(columns.count, 3)
    }

    func testRegularWidthUsesOneAdaptiveColumn() {
        let columns = mediaGridColumns(horizontalSizeClass: .regular)

        XCTAssertEqual(columns.count, 1)
        guard case let .some(.adaptive(minimum, _)) = columns.first?.size else {
            return XCTFail("Expected an adaptive column at regular width")
        }
        XCTAssertEqual(minimum, 180)
    }

    func testUnknownSizeClassFallsBackToCompact() {
        XCTAssertEqual(mediaGridColumns(horizontalSizeClass: nil).count, 3)
    }
}
