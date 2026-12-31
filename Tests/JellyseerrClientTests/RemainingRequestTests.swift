import JellyseerrClient
import XCTest

final class RemainingRequestTests: XCTestCase {
    func testShowWithOneRequestedSeasonKeepsARequestAction() throws {
        for status in [2, 3, 4] {
            XCTAssertTrue(try result("tv", status: status).canRequest(allows4K: false), "status \(status)")
        }
        XCTAssertFalse(try result("tv", status: 5).canRequest(allows4K: false))
    }

    func testMovieIsRequestedOnce() throws {
        for status in [2, 3, 5] {
            XCTAssertFalse(try result("movie", status: status).canRequest(allows4K: false), "status \(status)")
        }
    }

    func testFourKNeedsPermissionAndAnUncoveredFourKStatus() throws {
        let inHD = try result("movie", status: 5, status4k: 1)
        XCTAssertTrue(inHD.canRequest(allows4K: true))
        XCTAssertFalse(inHD.canRequest(allows4K: false))
        XCTAssertFalse(try result("movie", status: 5, status4k: 5).canRequest(allows4K: true))
        XCTAssertFalse(try result("movie", status: 6, status4k: 1).canRequest(allows4K: true))
    }

    func testRequestedAndTrackedSeasonsAreNotOfferedAgain() throws {
        // Season 1 is requested, the request for 2 was declined, 3 is in the library,
        // 4 is requested in 4K, 5 has no episodes yet, 6 was deleted.
        let show = try details("""
        "status":4,
        "requests":[
          {"id":1,"status":2,"is4k":false,"seasons":[{"seasonNumber":1,"status":2}]},
          {"id":2,"status":3,"is4k":false,"seasons":[{"seasonNumber":2,"status":3}]},
          {"id":3,"status":1,"is4k":true,"seasons":[{"seasonNumber":4,"status":1}]}
        ],
        "seasons":[
          {"seasonNumber":3,"status":5,"status4k":1},
          {"seasonNumber":6,"status":7,"status4k":1}
        ]
        """)

        XCTAssertEqual(show.openSeasons(is4k: false).map(\.seasonNumber), [2, 4, 6])
        XCTAssertEqual(show.openSeasons(is4k: true).map(\.seasonNumber), [1, 2, 3, 6])
    }

    func testRequestActionEndsOnceEveryRegularSeasonIsCovered() throws {
        let requested = [1, 2, 3, 4, 6]
            .map { #"{"seasonNumber":\#($0),"status":1}"# }
            .joined(separator: ",")
        let covered = try details("""
        "status":2,"requests":[{"id":1,"status":1,"is4k":false,"seasons":[\(requested)]}]
        """)
        let pending = try result("tv", status: 2)

        XCTAssertTrue(pending.canRequest(allows4K: false))
        XCTAssertFalse(pending.canRequest(allows4K: false, details: covered))
        XCTAssertTrue(pending.canRequest(allows4K: true, details: covered))
    }

    // MARK: - Helpers

    private func result(_ type: String, status: Int, status4k: Int = 1) throws -> SearchResult {
        try decode("""
        {"id":7,"mediaType":"\(type)",
         "mediaInfo":{"status":\(status),"status4k":\(status4k),"jellyfinMediaId":null}}
        """)
    }

    /// A show with specials and seasons 1 to 6, of which 5 has no episodes.
    private func details(_ mediaInfo: String) throws -> TVDetails {
        let seasons = (0 ... 6).map {
            #"{"id":\#($0),"seasonNumber":\#($0),"episodeCount":\#($0 == 5 ? 0 : 8)}"#
        }
        return try decode("""
        {"id":7,"name":"Show","seasons":[\(seasons.joined(separator: ","))],
         "mediaInfo":{"jellyfinMediaId":null,\(mediaInfo)}}
        """)
    }

    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
