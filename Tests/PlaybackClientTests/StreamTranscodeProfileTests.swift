@testable import PlaybackClient
import XCTest

/// Transcode profile selection and HLS URL construction. Kept in its own
/// class so `StreamURLBuilderTests` stays under the type body limit.
final class StreamTranscodeProfileTests: XCTestCase {
    private let serverURL = URL(string: "https://jellyfin.example.com")!
    private let accessToken = "test-access-token"
    private let deviceID = "test-device-id"

    func testBuildHLSURLDefaultsToH264InTransportStream() {
        let url = makeURL()

        let items = queryItems(of: url)
        XCTAssertEqual(items["videoCodec"], "h264")
        XCTAssertEqual(items["audioCodec"], "aac")
        XCTAssertEqual(items["segmentContainer"], "ts")
        XCTAssertNil(items["MaxStreamingBitrate"])
    }

    func testBuildHLSURLHEVCProfileUsesFragmentedMP4() {
        let url = makeURL(transcode: .hevc)

        let items = queryItems(of: url)
        XCTAssertEqual(items["videoCodec"], "hevc")
        XCTAssertEqual(items["segmentContainer"], "mp4")
    }

    func testBuildHLSURLIncludesBitrateCapWhenProvided() {
        let profile = StreamURLBuilder.TranscodeProfile(
            videoCodec: "hevc",
            audioCodec: "aac",
            segmentContainer: "mp4",
            maxVideoBitrate: 40_000_000
        )

        let items = queryItems(of: makeURL(transcode: profile))

        XCTAssertEqual(items["MaxStreamingBitrate"], "40000000")
    }

    func testPreferredProfileKeepsHEVCForHEVCSource() {
        let source = makeMediaSource(videoCodec: "hevc")

        XCTAssertEqual(StreamURLBuilder.TranscodeProfile.preferred(for: source), .hevc)
    }

    func testPreferredProfileFallsBackToH264WhenHEVCNotAllowed() {
        let source = makeMediaSource(videoCodec: "hevc")

        let profile = StreamURLBuilder.TranscodeProfile.preferred(
            for: source,
            allowedVideoCodecs: ["h264"]
        )

        XCTAssertEqual(profile, .h264)
    }

    func testPreferredProfileKeepsH264ForH264Source() {
        let source = makeMediaSource(videoCodec: "h264")

        XCTAssertEqual(StreamURLBuilder.TranscodeProfile.preferred(for: source), .h264)
    }

    // MARK: - Helpers

    private func makeURL(transcode: StreamURLBuilder.TranscodeProfile = .h264) -> URL {
        StreamURLBuilder.buildHLSURL(
            itemId: "item-1",
            mediaSourceId: "source-1",
            serverURL: serverURL,
            accessToken: accessToken,
            deviceID: deviceID,
            transcode: transcode
        )
    }

    private func queryItems(of url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    private func makeMediaSource(videoCodec: String) -> MediaSource {
        MediaSource(
            id: "source-1",
            name: "Test Media",
            container: "mkv",
            supportsDirectPlay: false,
            supportsDirectStream: false,
            supportsTranscoding: true,
            mediaStreams: [
                MediaStream(
                    index: 0,
                    type: .video,
                    codec: videoCodec,
                    width: 3840,
                    height: 2160
                )
            ]
        )
    }
}
