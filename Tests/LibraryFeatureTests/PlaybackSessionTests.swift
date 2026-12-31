import AVFoundation
import AVKit
import Foundation
import JellyfinClient
import MediaPlayer
import os
@testable import PlaybackClient
@testable import SeerApp
import SeerCore
import SwiftData
import XCTest

/// Negotiates with a stubbed server that streams a local silent file, so the
/// session reports are observable while a real player holds a position.
@MainActor
final class PlaybackSessionTests: XCTestCase {
    private var container: ModelContainer!
    private var state: AppState!
    private var server: ServerConfiguration!
    private var model: VideoPlayerViewModel!
    private var configuration: URLSessionConfiguration!
    private var media: URL!

    override func setUp() async throws {
        media = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        try writeSilence(to: media)
        PlaybackServerStub.reset(media: media)
        let schema = Schema([ServerConfiguration.self])
        container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        server = ServerConfiguration(
            name: "Test", jellyfinURL: URL(string: "https://playback.invalid")!,
            jellyfinUserID: "test-user", isActive: true
        )
        container.mainContext.insert(server)
        try container.mainContext.save()
        state = AppState()
        state.setModelContext(container.mainContext)
        state.saveJellyfinCredentials(
            serverID: server.id, accessToken: "test-token", userID: "test-user", deviceID: "test-device"
        )
        configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlaybackServerStub.self]
        model = makeModel()
    }

    private func makeModel(audioSession: PlaybackAudioSession = .shared) -> VideoPlayerViewModel {
        VideoPlayerViewModel(
            item: MediaItem(id: "movie", name: "Movie", type: .movie),
            appState: state,
            sessionConfiguration: configuration,
            audioSession: audioSession
        )
    }

    override func tearDown() async throws {
        model.stop()
        model = nil
        PiPPlaybackManager.shared.clearPlayer()
        KeychainManager.shared.deleteServerCredentials(for: server.id)
        state = nil
        container = nil
        try FileManager.default.removeItem(at: media)
    }

    func testRetryStopsTheOldSessionAndResumesAtTheLastPosition() async throws {
        try await load(seekingTo: 30)

        model.retry()
        try await waitUntil { PlaybackServerStub.requests(to: "PlaybackInfo").count == 2 }

        let paths = PlaybackServerStub.requests.map(\.path)
        let stopped = try XCTUnwrap(paths.firstIndex { $0.hasSuffix("/Stopped") })
        let reload = try XCTUnwrap(paths.lastIndex { $0.hasSuffix("/PlaybackInfo") })
        XCTAssertLessThan(stopped, reload, "The old session must stop before the new one is negotiated")
        XCTAssertEqual(PlaybackServerStub.requests[stopped].ticks("PositionTicks"), 300_000_000)
        XCTAssertEqual(PlaybackServerStub.requests[reload].ticks("StartTimeTicks"), 300_000_000)
    }

    func testRetryAfterAFailedReloadKeepsTheLastPosition() async throws {
        try await load(seekingTo: 30)
        PlaybackServerStub.playbackInfoStatus = 500
        model.retry()
        try await waitUntil { self.model.errorMessage != nil }

        model.retry()
        try await waitUntil { PlaybackServerStub.requests(to: "PlaybackInfo").count == 3 }

        let reload = try XCTUnwrap(PlaybackServerStub.requests(to: "PlaybackInfo").last)
        XCTAssertEqual(reload.ticks("StartTimeTicks"), 300_000_000)
    }

    func testRetryReloadsWhenTheStopReportGetsNoAnswer() async throws {
        try await load(seekingTo: 30)
        PlaybackServerStub.holdsStopReports = true

        model.retry()

        try await waitUntil { PlaybackServerStub.requests(to: "PlaybackInfo").count == 2 }
    }

    func testStopClearsNowPlaying() async {
        await model.loadMedia()
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)

        model.stop()

        XCTAssertNil(MPNowPlayingInfoCenter.default().nowPlayingInfo)
    }

    #if canImport(UIKit)
        func testRetryReloadsWhenItsOwnPlayerIsInPictureInPicture() async throws {
            try await load(seekingTo: 30)
            try startPictureInPicture(of: model)

            model.retry()

            try await waitUntil { PlaybackServerStub.requests(to: "PlaybackInfo").count == 2 && self.model.isReady }
            XCTAssertFalse(PiPPlaybackManager.shared.isInPictureInPicture(model.player))
        }

        func testTakingOverFromPictureInPictureKeepsTheAudioSessionActive() async throws {
            var changes: [Bool] = []
            let session = PlaybackAudioSession { changes.append($0) }
            let first = makeModel(audioSession: session)
            let second = makeModel(audioSession: session)
            await first.loadMedia()
            try startPictureInPicture(of: first)

            await second.loadMedia()

            XCTAssertFalse(changes.contains(false), "The session was released between the two videos")
            second.stop()
            XCTAssertEqual(changes.last, false, "The first video must have released the session")
        }

        private func startPictureInPicture(of model: VideoPlayerViewModel) throws {
            try PiPPlaybackManager.shared.pipDidStart(
                player: XCTUnwrap(model.player),
                item: MediaItem(id: "movie", name: "Movie", type: .movie),
                controller: AVPlayerViewController(),
                delegate: PictureInPictureDelegate(),
                onClosed: { model.stop() }
            )
        }
    #endif

    /// Seeks only once the item is ready: AVPlayer never completes a seek on a failed item.
    private func load(seekingTo seconds: Double) async throws {
        await model.loadMedia()
        try await waitUntil { self.model.player?.currentItem?.status == .readyToPlay }
        await model.seek(to: seconds)
    }

    private func writeSilence(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000))
        buffer.floatChannelData?.pointee.initialize(repeating: 0, count: 480_000)
        buffer.frameLength = 480_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 1500 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out")
        throw CancellationError()
    }
}

#if canImport(UIKit)
    private final class PictureInPictureDelegate: NSObject, AVPlayerViewControllerDelegate {}
#endif

private final class PlaybackServerStub: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let body: Data

        func ticks(_ key: String) -> Int64? {
            let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            return (object?[key] as? NSNumber)?.int64Value
        }
    }

    private struct State: Sendable {
        var requests: [Request] = []
        var playbackInfoStatus = 200
        var holdsStopReports = false
        var media: URL?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var requests: [Request] {
        state.withLock { $0.requests }
    }

    static var playbackInfoStatus: Int {
        get { state.withLock { $0.playbackInfoStatus } }
        set { state.withLock { $0.playbackInfoStatus = newValue } }
    }

    static var holdsStopReports: Bool {
        get { state.withLock { $0.holdsStopReports } }
        set { state.withLock { $0.holdsStopReports = newValue } }
    }

    static func requests(to endpoint: String) -> [Request] {
        requests.filter { $0.path.hasSuffix("/\(endpoint)") }
    }

    static func reset(media: URL) {
        state.withLock { $0 = State(media: media) }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let recorded = Request(path: url.path, body: body)
        Self.state.withLock { $0.requests.append(recorded) }
        if url.path.hasSuffix("/Stopped"), Self.holdsStopReports {
            return
        }
        let isNegotiation = url.path.hasSuffix("/PlaybackInfo")
        let status = isNegotiation ? Self.playbackInfoStatus : 204
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if isNegotiation {
            let media = Self.state.withLock { $0.media?.absoluteString ?? "" }
            let source = #"{"Id":"movie","Container":"mp4","SupportsDirectStream":true,"DirectStreamUrl":"\#(media)"}"#
            let negotiation = #"{"MediaSources":[\#(source)],"PlaySessionId":"session"}"#
            client?.urlProtocol(self, didLoad: Data(negotiation.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                return data
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
