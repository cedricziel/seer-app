import Combine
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

    func testMoreRowsLoadWhilePermissionsAreStillLoading() async {
        let api = PagedRequestService(count: 30)
        let permissionsStarted = expectation(description: "Permission check started")
        var releasePermissions: CheckedContinuation<Void, Never>?
        api.beforeAuth = {
            await withCheckedContinuation {
                releasePermissions = $0
                permissionsStarted.fulfill()
            }
        }
        let model = makeModel(api: api)
        let firstPage = expectation(description: "First page shown")
        let rows = model.$requests.filter { !$0.isEmpty }.first().sink { _ in firstPage.fulfill() }

        let load = Task { await model.loadRequests() }
        await fulfillment(of: [permissionsStarted, firstPage], timeout: 10)
        await model.loadMoreRequests()

        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.requests.count, 30)
        rows.cancel()
        releasePermissions?.resume()
        await load.value
        await model.detailsTask?.value
    }

    func testSilentRefreshKeepsEveryLoadedRow() async {
        let api = PagedRequestService(count: 50)
        let model = makeModel(api: api)
        await model.loadRequests()
        await model.loadMoreRequests()

        await model.silentRefresh()
        XCTAssertEqual(model.requests.map(\.id), Array(1 ... 40))

        await model.loadMoreRequests()
        XCTAssertEqual(model.requests.map(\.id), Array(1 ... 50))
    }

    func testRefreshAfterAFilterChangeStartsFromTheFirstPage() async {
        let api = PagedRequestService(count: 50)
        let model = makeModel(api: api)
        await model.loadRequests()
        await model.loadMoreRequests()

        model.selectedFilter = .pending
        await model.filterChanged()

        XCTAssertEqual(model.requests.count, 20)
    }

    func testLaterRowsGetTheirTitles() async throws {
        let model = makeModel(api: PagedRequestService(count: 30))
        await model.loadRequests()
        await model.loadMoreRequests()

        let row = try XCTUnwrap(model.requests.last)
        await model.detailsTask?.value
        XCTAssertEqual(model.displayTitle(for: row), "Movie 30")
    }

    func testMovieAndShowWithTheSameIDKeepTheirOwnTitles() async {
        let api = PagedRequestService(count: 2)
        api.tmdbID = { _ in 7 }
        api.type = { $0 == 1 ? "movie" : "tv" }
        let model = makeModel(api: api)

        await model.loadRequests()
        await model.detailsTask?.value

        XCTAssertEqual(model.requests.map { model.displayTitle(for: $0) }, ["Movie 7", "Show 7"])
    }

    func testCachedRequestsCarryTitlesAndRequestDates() async throws {
        let container = try ModelContainer(
            for: CachedRequest.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let state = AppState()
        state.setModelContext(container.mainContext)
        let model = makeModel(state: state, api: PagedRequestService(count: 1))

        await model.loadRequests()

        let cached = { try? container.mainContext.fetch(FetchDescriptor<CachedRequest>()).first }
        await model.detailsTask?.value
        XCTAssertEqual(cached()?.title, "Movie 1")
        XCTAssertEqual(cached()?.requestedAt, Date(timeIntervalSince1970: 1_767_225_601))

        await model.silentRefresh()
        // A lookup that outlives the container would crash on its released context.
        await model.detailsTask?.value
        XCTAssertEqual(cached()?.title, "Movie 1")
    }

    func testServerSwitchDoesNotWaitForTheOldServersTitles() async {
        let api = PagedRequestService(count: 1)
        var serverID = UUID()
        let model = RequestsViewModel(appState: AppState(), service: api, serverIdentity: { serverID })
        let oldLookup = expectation(description: "Old server lookup started")
        var releaseOldLookup: CheckedContinuation<Void, Never>?
        api.beforeDetails = {
            await withCheckedContinuation {
                releaseOldLookup = $0
                oldLookup.fulfill()
            }
        }
        await model.loadRequests()
        await fulfillment(of: [oldLookup], timeout: 10)
        await model.silentRefresh()
        let queuedLookup = model.detailsTask
        await model.silentRefresh()

        let newLookup = expectation(description: "New server lookup started")
        var releaseNewLookup: CheckedContinuation<Void, Never>?
        var newLookups = 0
        api.beforeDetails = {
            newLookups += 1
            guard newLookups == 1 else { return }
            await withCheckedContinuation {
                releaseNewLookup = $0
                newLookup.fulfill()
            }
        }
        serverID = UUID()
        await model.handleActiveServerChange()
        model.stopAutoRefresh()

        await fulfillment(of: [newLookup], timeout: 10)
        releaseOldLookup?.resume()
        await queuedLookup?.value
        XCTAssertEqual(newLookups, 1, "A lookup queued for the old server ran on the new one")
        releaseNewLookup?.resume()
        await model.detailsTask?.value
        XCTAssertEqual(model.requests.map { model.displayTitle(for: $0) }, ["Movie 1"])
    }

    // MARK: - Helpers

    private func makeModel(state: AppState = AppState(), api: PagedRequestService) -> RequestsViewModel {
        let serverID = UUID()
        return RequestsViewModel(appState: state, service: api, serverIdentity: { serverID })
    }
}

/// Serves `count` requests in pages. Seerr sends no titles with them.
@MainActor
private final class PagedRequestService: RequestService {
    let count: Int
    var tmdbID: (Int) -> Int = { $0 }
    var type: (Int) -> String = { _ in "movie" }
    var beforeDetails: () async -> Void = {}
    var beforeAuth: () async -> Void = {}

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
        await beforeDetails()
        return try decode(["id": tmdbId, "title": "Movie \(tmdbId)"])
    }

    func getTVDetails(tmdbId: Int) async throws -> TVDetails {
        try decode(["id": tmdbId, "name": "Show \(tmdbId)"])
    }

    func verifyAuth() async throws -> UserInfo {
        await beforeAuth()
        return try decode([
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
