import JellyseerrClient
@testable import SeerApp
import SeerCore
import SwiftData
import XCTest

@MainActor
final class RequestsListTests: XCTestCase {
    func testOpeningRequestsFirstLoadsAdminPermissions() async {
        let state = AppState()
        let model = makeModel(state: state, api: PagedRequestService(count: 1))

        await model.loadRequests()

        XCTAssertTrue(state.canManageRequests)
    }

    // MARK: - Helpers

    private func makeModel(state: AppState = AppState(), api: PagedRequestService) -> RequestsViewModel {
        let serverID = UUID()
        return RequestsViewModel(appState: state, service: api, serverIdentity: { serverID })
    }

    private func waitUntil(
        _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async {
        for _ in 0 ..< 200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }
}

/// Serves `count` requests in pages. Seerr sends no titles with them.
@MainActor
private final class PagedRequestService: RequestService {
    let count: Int
    var tmdbID: (Int) -> Int = { $0 }
    var type: (Int) -> String = { _ in "movie" }

    init(count: Int) {
        self.count = count
    }

    func getRequests(
        take: Int,
        skip: Int,
        filter _: JellyseerrService.RequestFilter,
        sort _: JellyseerrService.RequestSort
    ) async throws -> RequestsResponse {
        let ids = (1 ... count).dropFirst(skip).prefix(take)
        let requests = ids.map { id -> [String: Any] in
            [
                "id": id, "status": 1, "createdAt": "2026-01-01T00:00:01.000Z",
                "updatedAt": "2026-01-01T00:00:01.000Z", "type": type(id), "is4k": false,
                "media": ["id": id, "tmdbId": tmdbID(id)], "requestedBy": ["id": 1]
            ]
        }
        return try decode([
            "pageInfo": ["pages": 3, "pageSize": take, "results": count, "page": skip / take + 1],
            "results": requests
        ])
    }

    func getMovieDetails(tmdbId: Int) async throws -> MovieDetails {
        try decode(["id": tmdbId, "title": "Movie \(tmdbId)"])
    }

    func getTVDetails(tmdbId: Int) async throws -> TVDetails {
        try decode(["id": tmdbId, "name": "Show \(tmdbId)"])
    }

    func verifyAuth() async throws -> UserInfo {
        try decode([
            "id": 1, "userType": 3, "permissions": 2, "createdAt": "", "updatedAt": "", "requestCount": 0
        ])
    }

    func cancelRequest(id _: Int) async throws {
        throw URLError(.unsupportedURL)
    }

    func approveRequest(id _: Int) async throws -> MediaRequest {
        throw URLError(.unsupportedURL)
    }

    func declineRequest(id _: Int) async throws -> MediaRequest {
        throw URLError(.unsupportedURL)
    }

    private func decode<T: Decodable>(_ json: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
