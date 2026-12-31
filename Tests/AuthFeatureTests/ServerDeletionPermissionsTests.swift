@testable import SeerCore
import SwiftData
import XCTest

@MainActor
final class ServerDeletionPermissionsTests: XCTestCase {
    private var container: ModelContainer!
    private var suiteName: String!
    private var state: AppState!
    private var active: ServerConfiguration!
    private var other: ServerConfiguration!

    override func setUp() async throws {
        try await super.setUp()
        container = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        suiteName = "server-deletion-\(UUID().uuidString)"
        state = try AppState(defaults: XCTUnwrap(UserDefaults(suiteName: suiteName)))
        state.setModelContext(container.mainContext)

        let url = try XCTUnwrap(URL(string: "https://media.invalid"))
        active = ServerConfiguration(name: "Active", jellyfinURL: url, isActive: true)
        other = ServerConfiguration(name: "Other", jellyfinURL: url)
        state.addServer(active)
        state.addServer(other)
        state.setJellyseerrPermissions(JellyseerrPermissions.admin.rawValue)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        state = nil
        container = nil
        try await super.tearDown()
    }

    func testDeletingTheActiveServerForgetsItsPermissions() {
        state.deleteServer(active)

        XCTAssertFalse(state.canManageRequests)
    }

    func testDeletingAnotherServerKeepsPermissions() {
        state.deleteServer(other)

        XCTAssertTrue(state.canManageRequests)
    }
}
