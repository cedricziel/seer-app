import Foundation
import JellyfinClient
import XCTest

/// The server counts raw files against `limit`, so the client groups episodes itself.
final class LatestItemsTests: XCTestCase {
    func testBulkImportStillYieldsTheRequestedNumberOfTitles() async throws {
        let bulk = (0 ..< 100).map { episode("bulk-\($0)", series: "andor") }
        let server = SDKStubServer(status: 200, body: "[\(bulk.joined(separator: ","))]")
        let older = (bulk + [movie("film"), episode("solo", series: "severance"), movie("older")])
        server.enqueue(status: 200, body: "[\(older.joined(separator: ","))]")
        server.enqueue(
            status: 200,
            body: #"{"Items":[{"Id":"andor","Name":"Andor","Type":"Series"}],"TotalRecordCount":1,"StartIndex":0}"#
        )

        let items = try await server.service().getLatestItems(limit: 3)

        XCTAssertEqual(items.map(\.id), ["andor", "film", "solo"])
        XCTAssertEqual(items.map(\.type), [.series, .movie, .episode])
        XCTAssertEqual(server.requests.map { query($0, "limit") }, ["100", "500", nil])
        guard server.requests.count == 3 else { return }
        XCTAssertEqual(server.requests[0].url?.path, "/jellyfin/Items/Latest")
        XCTAssertEqual(query(server.requests[0], "groupItems"), "false")
        XCTAssertEqual(query(server.requests[2], "ids"), "andor")
    }

    func testAnExhaustedFeedIsNotRequestedAgain() async throws {
        let server = SDKStubServer(status: 200, body: "[\(movie("film")),\(episode("solo", series: "severance"))]")

        let items = try await server.service().getLatestItems(limit: 20)

        XCTAssertEqual(items.map(\.id), ["film", "solo"])
        XCTAssertEqual(server.requests.count, 1)
    }

    private func movie(_ id: String) -> String {
        #"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie"}"#
    }

    private func episode(_ id: String, series: String) -> String {
        #"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"\#(series)"}"#
    }

    private func query(_ request: URLRequest, _ name: String) -> String? {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        return items?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}
