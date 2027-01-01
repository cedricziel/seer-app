@testable import NotificationClient
import SwiftData
import XCTest

#if !os(tvOS)

    /// Runs the poller as the app builds it, with only the server stubbed.
    @MainActor
    final class RequestPollServerTests: XCTestCase {
        override func tearDown() {
            SeerrStub.requestStatus = 1
            super.tearDown()
        }

        func testConfiguredPollerFetchesRequestsAndTitlesFromTheServer() async throws {
            let container = try ModelContainer(
                for: notificationSchema,
                configurations: [ModelConfiguration(
                    schema: notificationSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
                )]
            )
            let center = InMemoryNotificationCenter(status: .authorized)
            let manager = NotificationManager(modelContainer: container, notificationCenter: center)
            let poller = RequestStatusPoller(
                modelContainer: container,
                notificationService: RequestNotificationService(notificationManager: manager),
                serverID: "A"
            )
            let session = URLSessionConfiguration.ephemeral
            session.protocolClasses = [SeerrStub.self]
            try await poller.configure(
                serverURL: XCTUnwrap(URL(string: "https://seerr.invalid")),
                apiKey: "test-key",
                session: URLSession(configuration: session)
            )

            await poller.poll()
            SeerrStub.requestStatus = 3
            await poller.poll()

            XCTAssertEqual(center.pendingRequests.map(\.content.body), [
                "Your request for \"Stub Movie\" was declined.",
                "Your request for \"Stub Show\" was declined."
            ])
        }
    }

    /// A movie and a show request whose media carries no title, and their details.
    private final class SeerrStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var requestStatus = 1

        override static func canInit(with _: URLRequest) -> Bool {
            true
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            let body: String? = switch request.url?.path {
            case "/api/v1/request":
                """
                {"pageInfo":{"pages":1,"pageSize":50,"results":2,"page":1},
                "results":[\(Self.request(7, type: "movie")),\(Self.request(8, type: "tv"))]}
                """
            case "/api/v1/auth/me":
                """
                {"id":1,"userType":3,"permissions":32,"createdAt":"2026-01-01",
                "updatedAt":"2026-01-01","requestCount":2}
                """
            case "/api/v1/movie/507": #"{"id":507,"title":"Stub Movie"}"#
            case "/api/v1/tv/508": #"{"id":508,"name":"Stub Show"}"#
            default: nil
            }
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil
                  )
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private static func request(_ id: Int, type: String) -> String {
            """
            {"id":\(id),"status":\(requestStatus),"createdAt":"2026-01-01","updatedAt":"2026-01-01",
            "type":"\(type)","is4k":false,"requestedBy":{"id":1},"modifiedBy":{"id":2},
            "media":{"id":\(id),"tmdbId":\(500 + id),"status":3,"jellyfinMediaId":null}}
            """
        }
    }

#endif
