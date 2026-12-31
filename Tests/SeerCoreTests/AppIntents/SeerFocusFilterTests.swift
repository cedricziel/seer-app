@testable import SeerCore
import SwiftData
import XCTest

@MainActor
final class SeerFocusFilterTests: XCTestCase {
    private let suiteName = "SeerFocusFilterTests"
    private var container: ModelContainer!
    private var defaults: UserDefaults!
    private var personal: ServerConfiguration!
    private var family: ServerConfiguration!
    private var guest: ServerConfiguration!

    override func setUp() async throws {
        try await super.setUp()
        container = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        personal = try insertServer("Personal", isActive: true)
        family = try insertServer("Family")
        guest = try insertServer("Guest")
        launchApp()
    }

    override func tearDown() async throws {
        AppIntentsContext.appState = nil
        AppIntentsContext.modelContainer = nil
        defaults.removePersistentDomain(forName: suiteName)
        personal = nil
        family = nil
        guest = nil
        defaults = nil
        container = nil
        try await super.tearDown()
    }

    func testFocusPinsServerAndRestoresThePreviousOne() async throws {
        try await runFilter(family)
        XCTAssertEqual(activeServerID, family.id)

        try await runFilter(nil)
        XCTAssertEqual(activeServerID, personal.id)
    }

    func testPreviousServerIsRestoredAfterARelaunch() async throws {
        try await runFilter(family)
        launchApp()
        XCTAssertEqual(activeServerID, family.id)

        try await runFilter(nil)

        XCTAssertEqual(activeServerID, personal.id)
    }

    func testRepeatedAndConsecutiveFiltersKeepTheOriginalServer() async throws {
        try await runFilter(family)
        try await runFilter(family)
        try await runFilter(guest)
        XCTAssertEqual(activeServerID, guest.id)

        try await runFilter(nil)

        XCTAssertEqual(activeServerID, personal.id)
    }

    func testServerChosenDuringFocusIsKept() async throws {
        try await runFilter(family)
        AppIntentsContext.appState?.switchServer(to: guest.id)

        try await runFilter(nil)

        XCTAssertEqual(activeServerID, guest.id)
    }

    func testEndingAFocusThatPinnedNothingKeepsTheServer() async throws {
        try await runFilter(nil)

        XCTAssertEqual(activeServerID, personal.id)
    }

    func testDeletedServerIsNotPinned() async throws {
        let filter = SeerFocusFilter(server: ServerEntity(id: UUID(), name: "Ghost"))
        _ = try await filter.perform()

        XCTAssertEqual(activeServerID, personal.id)
    }

    func testPreviousServerIsRestoredWhenThePinnedOneWasDeleted() async throws {
        try await runFilter(family)
        AppIntentsContext.appState?.deleteServer(family)

        try await runFilter(nil)

        XCTAssertEqual(activeServerID, personal.id)
    }

    private var activeServerID: UUID? {
        AppIntentsContext.appState?.activeServerID
    }

    private func launchApp() {
        let state = AppState(defaults: defaults)
        state.setModelContext(container.mainContext)
        AppIntentsContext.modelContainer = container
        AppIntentsContext.appState = state
    }

    private func runFilter(_ server: ServerConfiguration?) async throws {
        let entity = server.map { ServerEntity(id: $0.id, name: $0.name) }
        _ = try await SeerFocusFilter(server: entity).perform()
    }

    private func insertServer(_ name: String, isActive: Bool = false) throws -> ServerConfiguration {
        let server = try ServerConfiguration(
            name: name,
            jellyfinURL: XCTUnwrap(URL(string: "https://server.invalid")),
            isActive: isActive
        )
        container.mainContext.insert(server)
        try container.mainContext.save()
        return server
    }
}
