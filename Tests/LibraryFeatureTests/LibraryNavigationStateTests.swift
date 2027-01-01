import JellyfinClient
@testable import SeerApp
import SwiftUI
import XCTest

@MainActor
final class LibraryNavigationStateTests: XCTestCase {
    private var navigation = LibraryNavigationState()

    // MARK: - Sidebar selection

    func testStartsAtHomeRoot() {
        XCTAssertEqual(navigation.section, .home)
        XCTAssertTrue(navigation.path.isEmpty)
    }

    func testSelectingALibraryShowsItsRoot() throws {
        navigation.show(movie)

        try navigation.select(.library(library("movies")))

        try XCTAssertEqual(navigation.section, .library(library("movies")))
        XCTAssertTrue(navigation.path.isEmpty)
    }

    func testSelectingTheSelectedEntryAgainReturnsToItsRoot() {
        navigation.show(movie)

        navigation.select(.home)

        XCTAssertTrue(navigation.path.isEmpty)
    }

    // MARK: - Narrowing to a single stack

    func testNarrowingPushesTheSelectedLibraryAndItsOpenTitle() throws {
        try navigation.select(.library(library("movies")))
        navigation.show(movie)

        navigation.adapt(toSidebar: false)

        XCTAssertEqual(navigation.section, .home)
        try XCTAssertEqual(navigation.path, path(library: "movies", title: movie))
    }

    func testNarrowingPushesTheSelectedLibrary() throws {
        try navigation.select(.library(library("movies")))

        navigation.adapt(toSidebar: false)

        try XCTAssertEqual(navigation.path, path(library: "movies"))
    }

    func testNarrowingFromHomeKeepsThePath() {
        navigation.show(movie)

        navigation.adapt(toSidebar: false)

        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    // MARK: - Widening to the sidebar

    func testWideningSelectsTheOpenLibraryAndKeepsItsTitle() throws {
        try navigation.open(library("movies"))
        navigation.show(movie)

        navigation.adapt(toSidebar: true)

        try XCTAssertEqual(navigation.section, .library(library("movies")))
        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    func testWideningFromHomeKeepsThePath() {
        navigation.show(movie)

        navigation.adapt(toSidebar: true)

        XCTAssertEqual(navigation.section, .home)
        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    func testWideningAfterLeavingTheLibraryStaysHome() throws {
        try navigation.open(library("movies"))
        navigation.path.removeLast()
        navigation.show(movie)

        navigation.adapt(toSidebar: true)

        XCTAssertEqual(navigation.section, .home)
        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    func testATitlePoppedOffTheStackIsNotReopened() throws {
        try navigation.open(library("movies"))
        navigation.show(movie)
        navigation.path.removeLast()

        navigation.adapt(toSidebar: true)

        XCTAssertTrue(navigation.path.isEmpty)
    }

    /// A cast member's page sits above the title, which stays the one to restore.
    func testWideningFromAPageAboveATitleKeepsTheTitle() throws {
        try navigation.open(library("movies"))
        navigation.show(movie)
        navigation.path.append("person")

        navigation.adapt(toSidebar: true)

        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    func testTitleRevealedByGoingBackBecomesTheOpenOne() throws {
        try navigation.select(.library(library("movies")))
        navigation.show(movie)
        navigation.show(series)
        navigation.path.removeLast()
        navigation.didShow(movie)

        navigation.adapt(toSidebar: false)

        try XCTAssertEqual(navigation.path, path(library: "movies", title: movie))
    }

    func testRepeatedLayoutChangesKeepTheLibraryAndTitle() throws {
        try navigation.select(.library(library("movies")))
        navigation.show(movie)

        navigation.adapt(toSidebar: false)
        navigation.adapt(toSidebar: true)

        try XCTAssertEqual(navigation.section, .library(library("movies")))
        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    /// The view draws this layout, so it must only change together with the
    /// rearranged section and path: a live stack drops its path when its root swaps.
    func testLayoutChangesTogetherWithTheArrangement() throws {
        XCTAssertNil(navigation.isSidebar)

        navigation.adapt(toSidebar: true)
        XCTAssertEqual(navigation.isSidebar, true)
        try navigation.select(.library(library("movies")))
        XCTAssertEqual(navigation.isSidebar, true)

        navigation.adapt(toSidebar: false)
        XCTAssertEqual(navigation.isSidebar, false)
    }

    // MARK: - Library list changes

    func testRemovedLibraryFallsBackToHome() throws {
        try navigation.select(.library(library("movies")))
        navigation.show(movie)

        try navigation.reconcile(libraries: [library("shows")])

        XCTAssertEqual(navigation.section, .home)
        XCTAssertTrue(navigation.path.isEmpty)
    }

    func testRenamedLibraryStaysSelectedWithItsNewName() throws {
        try navigation.select(.library(library("movies")))
        navigation.show(movie)

        try navigation.reconcile(libraries: [library("movies", name: "Films")])

        try XCTAssertEqual(navigation.section, .library(library("movies", name: "Films")))
        try XCTAssertEqual(navigation.path, path(title: movie))
    }

    func testRemovedLibraryIsNotSelectedWhenWidening() throws {
        try navigation.open(library("movies"))

        navigation.reconcile(libraries: [])
        navigation.adapt(toSidebar: true)

        XCTAssertEqual(navigation.section, .home)
    }

    // MARK: - Helpers

    private let movie = MediaItem(id: "movie", name: "Movie", type: .movie)
    private let series = MediaItem(id: "series", name: "Series", type: .series)

    private func library(_ id: String, name: String? = nil) throws -> Library {
        let json = #"{"Id":"\#(id)","Name":"\#(name ?? id)"}"#
        return try JSONDecoder().decode(Library.self, from: Data(json.utf8))
    }

    /// Appends with the values' static types, as the app does: `NavigationPath`
    /// treats the same value appended as `any Hashable` as a different element.
    private func path(library id: String? = nil, title: MediaItem? = nil) throws -> NavigationPath {
        var path = NavigationPath()
        if let id {
            try path.append(LibraryGridDestination.library(library(id)))
        }
        if let title {
            path.append(title)
        }
        return path
    }
}
