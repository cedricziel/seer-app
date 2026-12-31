import JellyseerrClient
@testable import NotificationClient
import SwiftData
import XCTest

final class RequestOwnershipTests: XCTestCase {
    // MARK: - Identity

    func testRequestByTheAPIKeyUserIsOwn() throws {
        let ownership = RequestOwnership(apiUserID: 1, jellyfinUserID: nil)
        XCTAssertEqual(try ownership.owner(of: requester(id: 1)), .own)
    }

    func testRequestByTheSignedInJellyfinUserIsOwn() throws {
        let ownership = RequestOwnership(apiUserID: 1, jellyfinUserID: "0A1B2C3D-0000-0000-0000-00000000000F")
        let requester = try requester(id: 5, jellyfinUserID: "0a1b2c3d00000000000000000000000f")
        XCTAssertEqual(ownership.owner(of: requester), .own)
    }

    func testRequestByAnotherUserIsNotOwn() throws {
        let ownership = RequestOwnership(apiUserID: 1, jellyfinUserID: "aaaa")
        XCTAssertEqual(try ownership.owner(of: requester(id: 5, jellyfinUserID: "bbbb")), .other)
        XCTAssertEqual(try ownership.owner(of: requester(id: 6)), .other)
    }

    func testOwnershipIsUnknownWithoutTheAPIUser() throws {
        let ownership = RequestOwnership(apiUserID: nil, jellyfinUserID: nil)
        XCTAssertEqual(try ownership.owner(of: requester(id: 1)), .unknown)
    }

    private func requester(id: Int, jellyfinUserID: String? = nil) throws -> MediaRequest.User {
        var json: [String: Any] = ["id": id]
        json["jellyfinUserId"] = jellyfinUserID
        return try JSONDecoder().decode(MediaRequest.User.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

#if !os(tvOS)

    /// Runs the poller against the real notification service. Media carries no
    /// title, as from Seerr, so a title lookup means a change is about to be sent.
    @MainActor
    final class RequestOwnershipDeliveryTests: XCTestCase {
        func testOnlyOwnRequestsNotifyByDefault() async throws {
            let harness = try Harness()
            await harness.poll([.pending(id: 1, requester: 1), .pending(id: 2, requester: 5)])
            await harness.poll([.declined(id: 1, requester: 1), .declined(id: 2, requester: 5)])

            XCTAssertEqual(harness.bodies, ["Your request for \"Title 501\" was declined."])
            let lookups = await harness.titles.lookups
            XCTAssertEqual(lookups, [501])
        }

        func testEveryonesRequestsUseNeutralWordingForOthers() async throws {
            let harness = try Harness()
            try await harness.manager.updatePreferences { $0.everyonesRequestsEnabled = true }
            await harness.poll([.pending(id: 1, requester: 1), .pending(id: 2, requester: 5)])
            await harness.poll([.declined(id: 1, requester: 1), .declined(id: 2, requester: 5)])

            XCTAssertEqual(harness.bodies, [
                "Your request for \"Title 501\" was declined.",
                "A request for \"Title 502\" was declined."
            ])
        }

        func testFilteredChangesAdvanceTheBaseline() async throws {
            let harness = try Harness()
            await harness.poll([.pending(id: 2, requester: 5)])
            await harness.poll([.declined(id: 2, requester: 5)])
            try await harness.manager.updatePreferences { $0.everyonesRequestsEnabled = true }
            await harness.poll([.declined(id: 2, requester: 5)])

            XCTAssertTrue(harness.bodies.isEmpty)
        }

        func testUnknownOwnerHoldsOnlyItsOwnChange() async throws {
            let harness = try Harness(apiUser: [nil, nil, 5], jellyfinUserID: "abc")
            let pending: [StubRequest] = [
                .pending(id: 1, requester: 5), .pending(id: 2, requester: 6, jellyfinUserID: "abc")
            ]
            let declined: [StubRequest] = [
                .declined(id: 1, requester: 5), .declined(id: 2, requester: 6, jellyfinUserID: "abc")
            ]
            await harness.poll(pending)

            let completed = await harness.poll(declined)

            XCTAssertTrue(completed)
            XCTAssertEqual(harness.bodies, ["Your request for \"Title 502\" was declined."])
            let lookups = await harness.titles.lookups
            XCTAssertEqual(lookups, [502])

            await harness.poll(declined)

            XCTAssertEqual(harness.bodies.last, "Your request for \"Title 501\" was declined.")
            XCTAssertEqual(harness.bodies.count, 2)
        }

        /// The highest seen request ID moves past it while its owner is unknown.
        func testNeverSeenRequestWithAnUnknownOwnerIsAnnouncedLater() async throws {
            let harness = try Harness(apiUser: [nil, nil, 1])
            await harness.poll([.pending(id: 6, requester: 1)])
            await harness.poll([.declined(id: 7, requester: 1), .pending(id: 6, requester: 1)])
            XCTAssertTrue(harness.bodies.isEmpty)

            await harness.poll([.declined(id: 7, requester: 1), .pending(id: 6, requester: 1)])

            XCTAssertEqual(harness.bodies, ["Your request for \"Title 507\" was declined."])
        }
    }

    private struct StubRequest {
        let id: Int
        let status: Int
        let requester: Int
        var jellyfinUserID: String?

        static func pending(id: Int, requester: Int, jellyfinUserID: String? = nil) -> Self {
            Self(id: id, status: 1, requester: requester, jellyfinUserID: jellyfinUserID)
        }

        static func declined(id: Int, requester: Int, jellyfinUserID: String? = nil) -> Self {
            Self(id: id, status: 3, requester: requester, jellyfinUserID: jellyfinUserID)
        }

        var json: [String: Any] {
            var user: [String: Any] = ["id": requester]
            user["jellyfinUserId"] = jellyfinUserID
            return [
                "id": id, "status": status, "createdAt": "2026-01-01", "updatedAt": "2026-01-01",
                "type": "movie", "is4k": false,
                "media": ["id": id, "tmdbId": 500 + id, "status": 3],
                "requestedBy": user
            ]
        }
    }

    @MainActor
    private struct Harness {
        let manager: NotificationManager
        let titles = Titles()
        private let center = InMemoryNotificationCenter(status: .authorized)
        private let source = Source()
        private let poller: RequestStatusPoller

        var bodies: [String] {
            center.pendingRequests.map(\.content.body)
        }

        /// - Parameter apiUser: Result of each successive identity lookup; nil means it failed.
        init(apiUser: [Int?] = [1], jellyfinUserID: String? = nil) throws {
            let container = try ModelContainer(
                for: notificationSchema,
                configurations: [ModelConfiguration(
                    schema: notificationSchema, isStoredInMemoryOnly: true, cloudKitDatabase: .none
                )]
            )
            manager = NotificationManager(modelContainer: container, notificationCenter: center)
            let identity = Identity(apiUser)
            poller = RequestStatusPoller(
                modelContainer: container,
                serverID: "A",
                jellyfinUserID: jellyfinUserID,
                fetchAPIUserID: { try await identity.next() },
                fetchRequests: { [source] in try await source.response() },
                fetchTitle: { [titles] _, tmdbId in await titles.title(tmdbId) },
                notify: RequestStatusPoller.delivery(
                    through: RequestNotificationService(notificationManager: manager)
                )
            )
        }

        @discardableResult
        func poll(_ requests: [StubRequest]) async -> Bool {
            await source.set([
                "pageInfo": ["pages": 1, "pageSize": 50, "results": requests.count, "page": 1],
                "results": requests.map(\.json)
            ])
            return await poller.poll()
        }
    }

    private actor Source {
        private var data = Data()

        func set(_ json: sending [String: Any]) {
            data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        }

        func response() throws -> RequestsResponse {
            try JSONDecoder().decode(RequestsResponse.self, from: data)
        }
    }

    private actor Identity {
        private var results: [Int?]

        init(_ results: [Int?]) {
            self.results = results
        }

        func next() throws -> Int {
            guard !results.isEmpty, let id = results.removeFirst() else { throw URLError(.timedOut) }
            return id
        }
    }

    private actor Titles {
        private(set) var lookups: [Int] = []

        func title(_ tmdbId: Int) -> String {
            lookups.append(tmdbId)
            return "Title \(tmdbId)"
        }
    }

#endif
