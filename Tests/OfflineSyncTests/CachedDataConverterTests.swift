import Foundation
@testable import OfflineSync
@testable import SeerCore
import SwiftData
import XCTest

@MainActor
final class CachedDataConverterTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private let converter = CachedDataConverter()

    override func setUp() async throws {
        try await super.setUp()
        let schema = Schema([
            ServerConfiguration.self,
            CachedLibrary.self,
            CachedMediaItem.self,
            CachedUserProgress.self,
            CachedRequest.self
        ])
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = container.mainContext
    }

    override func tearDown() async throws {
        context = nil
        container = nil
        try await super.tearDown()
    }

    func testConvertToUserDataPreservesEveryField() throws {
        let lastPlayed = Date(timeIntervalSince1970: 1_700_000_000)
        let cached = makeCachedItem()
        cached.playbackPositionTicks = 2_400_000_000
        cached.playCount = 3
        cached.isFavorite = true
        cached.isPlayed = true
        cached.lastPlayedDate = lastPlayed

        let userData = converter.convertToUserData(cached)

        XCTAssertEqual(userData.playbackPositionTicks, 2_400_000_000)
        XCTAssertEqual(userData.playCount, 3)
        XCTAssertEqual(userData.isFavorite, true)
        XCTAssertEqual(userData.played, true)
        XCTAssertEqual(userData.lastPlayedDate, lastPlayed)
    }

    func testConvertToUserDataKeepsPositionWhenLastPlayedDateIsSet() throws {
        // Regression: an ISO-8601 string in the last-played field failed to
        // decode and discarded the whole payload, losing resume position.
        let cached = makeCachedItem()
        cached.playbackPositionTicks = 123_456
        cached.lastPlayedDate = Date(timeIntervalSince1970: 1_000)

        let userData = converter.convertToUserData(cached)

        XCTAssertEqual(userData.playbackPositionTicks, 123_456)
        XCTAssertNotNil(userData.lastPlayedDate)
    }

    func testConvertToUserDataHandlesMissingOptionalFields() throws {
        let userData = converter.convertToUserData(makeCachedItem())

        XCTAssertNil(userData.playbackPositionTicks)
        XCTAssertNil(userData.playCount)
        XCTAssertNil(userData.lastPlayedDate)
        XCTAssertEqual(userData.isFavorite, false)
        XCTAssertEqual(userData.played, false)
    }

    func testConvertToMediaItemCarriesUserData() throws {
        let cached = makeCachedItem()
        cached.playbackPositionTicks = 999

        let item = converter.convertToMediaItem(cached)

        XCTAssertEqual(item.id, cached.id)
        XCTAssertEqual(item.userData?.playbackPositionTicks, 999)
    }

    func testCreateUserDataRoundTripsLastPlayedDate() {
        let date = Date(timeIntervalSince1970: 1_234_567_890)

        let userData = converter.createUserData(
            playbackPositionTicks: 42,
            playCount: 1,
            isFavorite: false,
            played: true,
            lastPlayedDate: date
        )

        XCTAssertEqual(userData.lastPlayedDate, date)
        XCTAssertEqual(userData.playbackPositionTicks, 42)
        XCTAssertEqual(userData.played, true)
    }

    private func makeCachedItem() -> CachedMediaItem {
        let item = CachedMediaItem(
            id: "item-1",
            serverConfigurationID: UUID(),
            name: "Test Movie",
            mediaType: "Movie"
        )
        context.insert(item)
        return item
    }
}
