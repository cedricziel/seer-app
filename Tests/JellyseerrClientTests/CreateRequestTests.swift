@testable import JellyseerrClient
import XCTest

final class CreateRequestTests: XCTestCase {
    override func tearDown() {
        RequestRecorder.reset()
        super.tearDown()
    }

    func testRequestingAShowAsksForAllSeasons() async throws {
        _ = try await makeService().requestEverything(result(type: "tv"))

        let body = try XCTUnwrap(RequestRecorder.lastBody)
        XCTAssertEqual(body["mediaType"] as? String, "tv")
        XCTAssertEqual(body["seasons"] as? String, "all")
    }

    func testRequestingAMovieSendsNoSeasons() async throws {
        _ = try await makeService().requestEverything(result(type: "movie"))

        let body = try XCTUnwrap(RequestRecorder.lastBody)
        XCTAssertEqual(Set(body.keys), ["mediaType", "mediaId", "is4k"])
    }

    func testChosenSeasonsAreSentAsNumbers() async throws {
        _ = try await makeService().createRequest(mediaType: .tvShow, mediaId: 7, seasons: .numbers([2, 3]))

        XCTAssertEqual(RequestRecorder.lastBody?["seasons"] as? [Int], [2, 3])
    }

    func testShowWithoutSeasonsIsRejectedBeforeSending() async throws {
        for seasons in [nil, RequestedSeasons.numbers([])] {
            do {
                _ = try await makeService().createRequest(mediaType: .tvShow, mediaId: 7, seasons: seasons)
                XCTFail("Expected \(String(describing: seasons)) to be rejected")
            } catch {
                XCTAssertNil(RequestRecorder.lastBody)
            }
        }
    }

    func testAcceptedWithoutNewRequestReportsNoSeasonsLeft() async throws {
        RequestRecorder.status = 202
        RequestRecorder.response = #"{"message":"No seasons available to request"}"#

        do {
            _ = try await makeService().createRequest(mediaType: .tvShow, mediaId: 7, seasons: .all)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Request failed: No seasons are left to request")
        }
    }

    // MARK: - Helpers

    private func result(type: String) throws -> SearchResult {
        try JSONDecoder().decode(SearchResult.self, from: Data(#"{"id":7,"mediaType":"\#(type)"}"#.utf8))
    }

    private func makeService() throws -> JellyseerrService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RequestRecorder.self]
        return try JellyseerrService(
            serverURL: XCTUnwrap(URL(string: "https://seerr.invalid")),
            apiKey: "test-key",
            session: URLSession(configuration: configuration)
        )
    }
}

/// Records the posted body and answers with `status` and `response`.
private final class RequestRecorder: URLProtocol, @unchecked Sendable {
    static let created = """
    {"id":1,"status":1,"createdAt":"","updatedAt":"","type":"tv","is4k":false,
    "media":{"id":1},"requestedBy":{"id":1}}
    """
    nonisolated(unsafe) static var status = 201
    nonisolated(unsafe) static var response = created
    nonisolated(unsafe) static var lastBody: [String: Any]?

    static func reset() {
        status = 201
        response = created
        lastBody = nil
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let reply = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)
        else { return }
        Self.lastBody = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any]
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// URLSession hands protocols the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
