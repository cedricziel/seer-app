import JellyfinClient
import MediaPlayer
@testable import PlaybackClient
import XCTest

@MainActor
final class PiPNowPlayingOwnershipTests: XCTestCase {
    override func tearDown() async throws {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try await super.tearDown()
    }

    func testOnlyTheCurrentOwnerClearsNowPlaying() {
        let manager = PiPPlaybackManager(artworkLoader: { _ in Data() })
        let closed = NSObject()
        let current = NSObject()
        publish(manager, owner: closed)
        publish(manager, owner: current)

        manager.clearNowPlayingInfo(for: closed)
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        manager.clearNowPlayingInfo(for: current)
        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
    }

    private func publish(_ manager: PiPPlaybackManager, owner: AnyObject) {
        manager.updateNowPlayingInfo(
            for: MediaItem(id: "item", name: "item", type: .movie),
            duration: nil, elapsed: 0, rate: 1, imageURL: nil, owner: owner
        )
    }
}
