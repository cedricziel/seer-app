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

    // MARK: - Helpers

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
