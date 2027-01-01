import AVKit
@testable import JellyfinClient
@testable import PlaybackClient
import Synchronization
import XCTest

/// Mock delegate for testing
@MainActor
class MockAVPlayerViewControllerDelegate: NSObject, AVPlayerViewControllerDelegate {}

@MainActor
final class PiPPlaybackManagerTests: XCTestCase {
    var mockDelegate: MockAVPlayerViewControllerDelegate!
    var sut: PiPPlaybackManager!

    override func setUp() async throws {
        try await super.setUp()
        mockDelegate = MockAVPlayerViewControllerDelegate()
        sut = PiPPlaybackManager.shared
        // Reset state before each test
        sut.clearPlayer()
    }

    override func tearDown() async throws {
        sut.clearPlayer()
        sut = nil
        mockDelegate = nil
        try await super.tearDown()
    }

    // MARK: - Initial State Tests

    func testInitialState() {
        XCTAssertNil(sut.pipPlayer)
        XCTAssertNil(sut.pipItem)
        XCTAssertNil(sut.pipController)
        XCTAssertFalse(sut.isPiPActive)
        XCTAssertFalse(sut.shouldRestorePlayer)
        XCTAssertFalse(sut.isRestoring)
    }

    // MARK: - PiP Start Tests

    func testPipDidStart_setsStateCorrectly() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()

        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)

        XCTAssertIdentical(sut.pipPlayer, player)
        XCTAssertEqual(sut.pipItem?.id, item.id)
        XCTAssertIdentical(sut.pipController, controller)
        XCTAssertTrue(sut.isPiPActive)
        XCTAssertFalse(sut.isRestoring)
    }

    // MARK: - PiP Stop Tests (Normal - Not Restoring)

    func testPipDidStop_whenNotRestoring_clearsState() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()
        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)

        sut.pipDidStop()

        XCTAssertNil(sut.pipPlayer)
        XCTAssertNil(sut.pipItem)
        XCTAssertNil(sut.pipController)
        XCTAssertFalse(sut.isPiPActive)
        XCTAssertFalse(sut.shouldRestorePlayer)
    }

    func testPipDidStop_whenRestoring_preservesPlayer() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()
        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)

        // Enter the restoring state directly. The full requestRestoreUI flow
        // depends on UIKit presentation, which fails synchronously in unit
        // tests (no window scene); we exercise the state-machine contract here.
        sut.beginRestoration()

        sut.pipDidStop()

        // While restoring, pipDidStop must not clear the player/item/controller —
        // the restoring code path is responsible for handing them off.
        XCTAssertNotNil(sut.pipPlayer)
        XCTAssertNotNil(sut.pipItem)
        XCTAssertNotNil(sut.pipController)
        XCTAssertTrue(sut.isRestoring)
        XCTAssertFalse(sut.isPiPActive)
    }

    func testRestoringPausedPiPDoesNotResumePlayback() {
        let player = RestorationPlayer(status: .paused)
        sut.pipDidStart(
            player: player, item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate
        )

        sut.requestRestoreUI { _ in }

        XCTAssertEqual(player.playCalls, 0)
    }

    func testRestoringBufferingPiPDoesNotRestartPlayback() {
        let player = RestorationPlayer(status: .waitingToPlayAtSpecifiedRate)
        sut.pipDidStart(
            player: player, item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate
        )

        sut.requestRestoreUI { _ in }

        XCTAssertEqual(player.playCalls, 0)
    }

    func testRestoringPlayingPiPDoesNotRestartPlayback() {
        let player = RestorationPlayer(status: .playing)
        sut.pipDidStart(
            player: player, item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate
        )

        sut.requestRestoreUI { _ in }

        XCTAssertEqual(player.playCalls, 0)
    }

    func testPipDidStop_afterCompletedRestore_keepsTheRestoredVideo() {
        let player = AVPlayer()
        var closed = false
        sut.pipDidStart(
            player: player, item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate,
            onClosed: {
                closed = true
                return nil
            }
        )
        sut.beginRestoration()
        sut.signalRestorationComplete()

        // AVKit reports the stop after the restore completion handler ran.
        sut.pipDidStop()

        XCTAssertFalse(closed)
        XCTAssertIdentical(sut.pipPlayer, player)
    }

    func testPipDidStop_afterFailedRestore_closesTheVideo() {
        var closed = false
        sut.pipDidStart(
            player: AVPlayer(), item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate,
            onClosed: {
                closed = true
                return nil
            }
        )
        // Fails here because a unit test has no window to present into.
        sut.requestRestoreUI { _ in }

        sut.pipDidStop()

        XCTAssertTrue(closed)
        XCTAssertNil(sut.pipPlayer)
    }

    // MARK: - One Video At A Time

    func testIsInPictureInPicture_isTrueOnlyForTheHandedOffPlayer() {
        let player = AVPlayer()
        sut.pipDidStart(
            player: player, item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate
        )

        XCTAssertTrue(sut.isInPictureInPicture(player))
        XCTAssertFalse(sut.isInPictureInPicture(AVPlayer()))
        XCTAssertFalse(sut.isInPictureInPicture(nil))
    }

    func testEndSessionStopsTheVideoInPictureInPicture() {
        let player = RestorationPlayer(status: .playing)
        let controller = AVPlayerViewController()
        controller.player = player
        var closed = false
        sut.pipDidStart(
            player: player, item: createTestMediaItem(), controller: controller, delegate: mockDelegate,
            onClosed: {
                closed = true
                return nil
            }
        )

        sut.endSession()

        XCTAssertTrue(closed)
        XCTAssertNil(controller.player, "Detaching the player closes the Picture in Picture window")
        XCTAssertNil(sut.pipPlayer)
        XCTAssertFalse(sut.isPiPActive)
    }

    // MARK: - Interruption Tests

    func testInterruptionEndLeavesAPausedVideoPaused() {
        let player = RestorationPlayer(status: .paused)
        startPiP(player)

        interrupt()
        endInterruption()

        XCTAssertEqual(player.playCalls, 0)
    }

    func testInterruptionEndResumesAPlayingVideo() {
        let player = RestorationPlayer(status: .playing)
        startPiP(player)

        interrupt()
        endInterruption()

        XCTAssertEqual(player.playCalls, 1)
    }

    func testInterruptionEndResumesAVideoTheSystemPausedFirst() {
        let player = RestorationPlayer(status: .paused)
        startPiP(player)

        sut.handleRateChange(of: ObjectIdentifier(player), reason: .audioSessionInterrupted)
        interrupt()
        endInterruption()

        XCTAssertEqual(player.playCalls, 1)
    }

    private func startPiP(_ player: AVPlayer) {
        sut.pipDidStart(
            player: player, item: createTestMediaItem(),
            controller: AVPlayerViewController(), delegate: mockDelegate
        )
    }

    private func interrupt() {
        sut.handleAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.began.rawValue, optionsValue: nil
        )
    }

    private func endInterruption() {
        sut.handleAudioSessionInterruption(
            typeValue: AVAudioSession.InterruptionType.ended.rawValue,
            optionsValue: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
    }

    // MARK: - Restore UI Flow Tests

    func testRequestRestoreUI_withController_setsIsRestoring() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()
        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)

        // In test environment, completion is called immediately with false (no window)
        var completionResult: Bool?
        sut.requestRestoreUI { result in
            completionResult = result
        }

        // Should have attempted restoration
        XCTAssertNotNil(completionResult)
        // In test env without proper window, result is false
        XCTAssertFalse(completionResult ?? true)
    }

    func testRequestRestoreUI_withoutController_callsCompletionWithFalse() {
        // Don't call pipDidStart, so there's no controller
        var completionCalled = false
        var completionResult: Bool?

        sut.requestRestoreUI { result in
            completionCalled = true
            completionResult = result
        }

        XCTAssertTrue(completionCalled)
        XCTAssertEqual(completionResult, false)
    }

    func testSignalRestorationComplete_clearsRestoringState() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()
        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)

        // Manually set up restoration state for this test
        // (In real usage, requestRestoreUI would set this)
        sut.requestRestoreUI { _ in }

        sut.signalRestorationComplete()

        XCTAssertFalse(sut.isRestoring)
        XCTAssertFalse(sut.isPiPActive)
        XCTAssertFalse(sut.shouldRestorePlayer)
        // Player and controller should still be available for the restored view
        XCTAssertNotNil(sut.pipPlayer)
        XCTAssertNotNil(sut.pipController)
    }

    // MARK: - Edge Cases

    func testClearPlayer_clearsEverything() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()
        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)
        sut.requestRestoreUI { _ in }

        sut.clearPlayer()

        XCTAssertNil(sut.pipPlayer)
        XCTAssertNil(sut.pipItem)
        XCTAssertNil(sut.pipController)
        XCTAssertFalse(sut.isPiPActive)
        XCTAssertFalse(sut.isRestoring)
        XCTAssertFalse(sut.shouldRestorePlayer)
    }

    func testClearRestoreRequest_clearsShouldRestore() {
        let player = AVPlayer()
        let item = createTestMediaItem()
        let controller = AVPlayerViewController()
        sut.pipDidStart(player: player, item: item, controller: controller, delegate: mockDelegate)

        // Request restore sets shouldRestorePlayer = true before attempting presentation
        // but in tests it will be cleared quickly

        sut.clearRestoreRequest()

        XCTAssertFalse(sut.shouldRestorePlayer)
    }

    // MARK: - Helpers

    private func createTestMediaItem() -> MediaItem {
        MediaItem(
            id: "test-id-\(UUID().uuidString)",
            name: "Test Movie",
            type: .movie
        )
    }
}

private final class RestorationPlayer: AVPlayer, @unchecked Sendable {
    private let simulatedStatus: AVPlayer.TimeControlStatus
    private let playCounter = Mutex(0)

    var playCalls: Int {
        playCounter.withLock { $0 }
    }

    init(status: AVPlayer.TimeControlStatus) {
        simulatedStatus = status
        super.init()
    }

    override var timeControlStatus: AVPlayer.TimeControlStatus {
        simulatedStatus
    }

    override func play() {
        playCounter.withLock { $0 += 1 }
    }
}
