@testable import SeerApp
import SeerCore
import SwiftData
import XCTest

@MainActor
final class IntentSeamsTests: XCTestCase {
    func testInstalledHandlersReplaceTheUnavailableDefaults() async throws {
        let container = try ModelContainer(
            for: ServerConfiguration.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let state = AppState()
        state.setModelContext(container.mainContext)
        let updater = MarkAsWatchedIntent.updater
        let enqueuer = DownloadForOfflineIntent.enqueuer
        let submitter = RequestMediaIntent.submitter
        let supplement = SearchMediaIntent.discoverSupplement
        defer {
            MarkAsWatchedIntent.updater = updater
            DownloadForOfflineIntent.enqueuer = enqueuer
            RequestMediaIntent.submitter = submitter
            SearchMediaIntent.discoverSupplement = supplement
        }

        IntentSeams.install(appState: state, downloadManager: nil)

        do {
            try await MarkAsWatchedIntent.updater(.init(serverID: UUID(), itemID: "item", watched: true))
            XCTFail("Expected an error for an unknown server")
        } catch IntentError.needsConfiguration {}
    }
}
