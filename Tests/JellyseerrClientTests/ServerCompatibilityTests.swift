@testable import JellyseerrClient
import XCTest

final class ServerCompatibilityTests: XCTestCase {
    override func tearDown() {
        StubServer.reset()
        super.tearDown()
    }

    // MARK: - Query encoding

    func testSearchEncodesEverythingButUnreservedCharacters() async throws {
        let queries = [
            ("Mission: Impossible", "Mission%3A%20Impossible"),
            ("Ocean's Eleven", "Ocean%27s%20Eleven"),
            ("AC/DC?! (#1)", "AC%2FDC%3F%21%20%28%231%29"),
            ("1+1 & 2=3", "1%2B1%20%26%202%3D3"),
            ("Amélie 千", "Am%C3%A9lie%20%E5%8D%83"),
            ("a-b_c.d~e", "a-b_c.d~e")
        ]
        StubServer.body = #"{"page":1,"totalPages":1,"totalResults":0,"results":[]}"#

        for (query, encoded) in queries {
            _ = try await makeService().search(query: query)
            XCTAssertEqual(StubServer.lastQuery, "query=\(encoded)&page=1", query)
        }
    }

    // MARK: - Media statuses

    func testOneUnexpectedStatusOrTypeKeepsTheRestOfThePage() async throws {
        StubServer.body = page("""
        {"id":1,"mediaType":"movie","mediaInfo":{"status":6,"jellyfinMediaId":null}},
        {"id":2,"mediaType":"tv","mediaInfo":{"status":7,"jellyfinMediaId":null}},
        {"id":3,"mediaType":"movie","mediaInfo":{"status":99,"jellyfinMediaId":null}},
        {"id":4,"mediaType":"collection","title":"A collection"},
        {"id":5,"mediaType":"something-new"},
        {"id":6,"mediaType":"person","name":"Somebody"}
        """)

        let results = try await makeService().search(query: "x").results

        XCTAssertEqual(results.map(\.id), [1, 2, 3, 6])
        XCTAssertEqual(results.map { $0.mediaInfo?.status }, [.blocklisted, .deleted, .unknown, nil])
    }

    func testSixMeansDeletedOnOverseerr() throws {
        let info = try decode(SearchResult.MediaInfo.self, #"{"status":6,"status4k":1}"#)
        XCTAssertEqual(info.status, .deleted)
    }

    func testRequestListMediaUsesTheSameStatusNumbers() throws {
        let seerr = try decode(
            MediaRequest.MediaDetails.self, #"{"id":1,"status":6,"jellyfinMediaId":"abc"}"#
        )
        let overseerr = try decode(MediaRequest.MediaDetails.self, #"{"id":1,"status":6}"#)
        let deleted = try decode(
            MediaRequest.MediaDetails.self, #"{"id":1,"status":7,"jellyfinMediaId":null}"#
        )

        XCTAssertEqual(seerr.availabilityStatus, .blocklisted)
        XCTAssertEqual(overseerr.availabilityStatus, .deleted)
        XCTAssertEqual(deleted.availabilityStatus, .deleted)
    }

    func testDeletedTitleIsRequestableAndBlocklistedTitleIsNot() async throws {
        StubServer.body = page("""
        {"id":1,"mediaType":"movie","mediaInfo":{"status":6,"jellyfinMediaId":null}},
        {"id":2,"mediaType":"movie","mediaInfo":{"status":7,"jellyfinMediaId":null}}
        """)

        let results = try await makeService().search(query: "x").results

        XCTAssertEqual(results.map { $0.isRequestable(is4k: false) }, [false, true])
    }

    // MARK: - Trending

    func testTrendingKeepsOnlyMoviesAndShows() async throws {
        StubServer.body = page("""
        {"id":1,"mediaType":"movie","title":"Film"},
        {"id":2,"mediaType":"person","name":"Somebody"},
        {"id":3,"mediaType":"collection","title":"Saga"},
        {"id":4,"mediaType":"tv","name":"Show"}
        """)

        let results = try await makeService().getTrending().results

        XCTAssertEqual(results.map(\.id), [1, 4])
        XCTAssertEqual(results.map(\.mediaType), [.movie, .tvShow])
    }

    // MARK: - Helpers

    private func page(_ results: String) -> String {
        #"{"page":1,"totalPages":1,"totalResults":9,"results":["# + results + "]}"
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func makeService() throws -> JellyseerrService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return try JellyseerrService(
            serverURL: XCTUnwrap(URL(string: "https://seerr.invalid")),
            apiKey: "test-key",
            session: URLSession(configuration: configuration)
        )
    }
}

/// Answers every request with `body` and records the query it received.
private final class StubServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var body = ""
    nonisolated(unsafe) static var lastQuery: String?

    static func reset() {
        body = ""
        lastQuery = nil
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        Self.lastQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
