import JellyfinClient
@testable import SeerApp
import XCTest

final class RecentlyAddedCardTextTests: XCTestCase {
    func testEpisodePromotesSeriesNameToTitle() {
        let item = makeItem(
            name: "The Long Night", type: .episode, seriesName: "Game of Thrones", season: 8, episode: 3, year: 2019
        )

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "Game of Thrones")
        XCTAssertEqual(text.subtitle, "S8E3 · The Long Night")
    }

    func testEpisodeWithoutSeasonNumberUsesEpisodeNumberOnly() {
        let item = makeItem(name: "Pilot", type: .episode, seriesName: "The Show", episode: 1)

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "The Show")
        XCTAssertEqual(text.subtitle, "E1 · Pilot")
    }

    func testEpisodeWithoutNumbersShowsOnlyEpisodeTitle() {
        let item = makeItem(name: "Special", type: .episode, seriesName: "The Show")

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "The Show")
        XCTAssertEqual(text.subtitle, "Special")
    }

    func testEpisodeWithoutSeriesNameKeepsEpisodeNameAsTitle() {
        let item = makeItem(name: "Pilot", type: .episode, season: 1, episode: 1)

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "Pilot")
        XCTAssertEqual(text.subtitle, "S1E1")
    }

    func testEmptySeriesNameFallsBackToEpisodeName() {
        let item = makeItem(name: "Pilot", type: .episode, seriesName: "", season: 1, episode: 1)

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "Pilot")
        XCTAssertEqual(text.subtitle, "S1E1")
    }

    func testEpisodeTitleMatchingSeriesNameIsNotDuplicated() {
        let item = makeItem(name: "The Show", type: .episode, seriesName: "The Show", season: 2, episode: 4)

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "The Show")
        XCTAssertEqual(text.subtitle, "S2E4")
    }

    func testUnavailableOfflineEpisodeStillNamesTheSeries() {
        let item = makeItem(
            name: "The Long Night",
            type: .episode,
            seriesName: "Game of Thrones",
            season: 8,
            episode: 3
        )

        let text = RecentlyAddedCardText(item: item, isUnavailableOffline: true)

        XCTAssertEqual(text.title, "Game of Thrones")
        XCTAssertEqual(text.subtitle, "Not downloaded")
    }

    func testMovieKeepsNameAndYear() {
        let item = makeItem(name: "Dune", type: .movie, year: 2021)

        let text = RecentlyAddedCardText(item: item)

        XCTAssertEqual(text.title, "Dune")
        XCTAssertEqual(text.subtitle, "2021")
    }

    func testMovieWithoutYearHasNoSubtitleWhenAvailable() {
        let item = makeItem(name: "Dune", type: .movie)

        XCTAssertNil(RecentlyAddedCardText(item: item).subtitle)
    }

    private func makeItem(
        name: String,
        type: MediaItem.MediaType,
        seriesName: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        year: Int? = nil
    ) -> MediaItem {
        MediaItem(
            id: "item",
            name: name,
            year: year,
            type: type,
            seriesName: seriesName,
            indexNumber: episode,
            parentIndexNumber: season
        )
    }
}
