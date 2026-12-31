@testable import PlaybackClient
import XCTest

@MainActor
final class PlaybackAudioSessionTests: XCTestCase {
    private var changes: [Bool] = []
    private lazy var session = PlaybackAudioSession { [unowned self] in changes.append($0) }

    func testSessionIsReleasedWithTheLastPlayer() {
        let pictureInPicture = NSObject()
        let second = NSObject()
        session.activate(for: pictureInPicture)
        session.activate(for: second)

        session.deactivate(for: second)
        XCTAssertEqual(changes, [true, true], "The other player keeps playing audio")

        session.deactivate(for: pictureInPicture)
        XCTAssertEqual(changes, [true, true, false])
    }

    func testAPlayerThatNeverActivatedDoesNotReleaseTheSession() {
        session.deactivate(for: NSObject())

        XCTAssertEqual(changes, [])
    }
}
