#!/bin/sh
set -eu
# Usage: request-flow-tests.sh SIMULATOR_RUNTIME_IDENTIFIER EVIDENCE_DIRECTORY [before]
# Drives the real genre screen, its detail sheet and the options sheet with an in-memory
# service on a disposable simulator. `before` takes the views from origin/main.
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
runtime=${1:?Pass an available iOS simulator runtime identifier}
evidence=${2:?Pass an evidence directory outside the checkout}
mode=${3:-after}
case "$evidence" in
 "$repo"|"$repo"/*) echo "Keep evidence outside the checkout" >&2; exit 1 ;;
 /*) ;;
 *) echo "Evidence directory must be absolute" >&2; exit 1 ;;
esac
work=$(mktemp -d /private/tmp/seer-request-flow.XXXXXX)
sim=
cleanup() {
 if [ -n "$sim" ]; then xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true; xcrun simctl delete "$sim" >/dev/null 2>&1 || true; fi
 rm -rf "$work"
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$work/App" "$work/Client" "$work/Core" "$work/UI" "$work/Notifications" "$work/Tests" "$evidence"

view() {
 if [ "$mode" = before ]; then git -C "$repo" show "origin/main:$1" > "$work/App/$(basename "$1")"; else cp "$repo/$1" "$work/App/"; fi
}
for path in Features/Discover/GenreBrowseView.swift Features/Discover/SharedRequestOptionsSheet.swift \
 Features/Discover/RequestSeasonSelection.swift Features/Search/SearchResultCard.swift \
 Features/Search/SearchResultDetailSheet.swift; do view "$path"; done
flow=Features/Discover/RequestFlow.swift
if [ "$mode" != before ] || git -C "$repo" cat-file -e "origin/main:$flow" 2>/dev/null; then view "$flow"; fi

client="$repo/Packages/JellyseerrClient/Sources/JellyseerrClient"
cp "$client"/Models/*.swift "$work/Client/"
sed -n '/^\/\/ MARK: - Additional Models/,$p' "$client/JellyseerrService.swift" > "$work/Client/Details.swift"
sed -i '' '1i\
import Foundation
' "$work/Client/Details.swift"
cat > "$work/Client/Service.swift" <<'SWIFT'
import Foundation

public actor JellyseerrService {
 public enum JellyseerrError: LocalizedError { case notAuthenticated, rejected
  public var errorDescription: String? { "The fixture rejected the request" }
 }
 public init(serverURL _: URL, apiKey _: String, session _: URLSession? = nil) {}
 private func page(_ type: String) throws -> DiscoverResponse {
  try JSONDecoder().decode(DiscoverResponse.self, from: Data(
   #"{"page":1,"totalPages":1,"totalResults":1,"results":[{"id":42,"mediaType":"\#(type)","title":"Test Title"}]}"#.utf8))
 }
 public func getMoviesByGenre(genreId _: Int, page _: Int = 1) throws -> DiscoverResponse { try page("movie") }
 public func getTVByGenre(genreId _: Int, page _: Int = 1) throws -> DiscoverResponse { try page("tv") }
 public func getTVDetails(tmdbId: Int) throws -> TVDetails {
  try JSONDecoder().decode(TVDetails.self, from: Data(
   #"{"id":\#(tmdbId),"name":"Test Title","seasons":[{"id":1,"seasonNumber":1,"name":"Season 1"}]}"#.utf8))
 }
 public func createRequest(mediaType _: SearchResult.MediaType, mediaId _: Int, is4k _: Bool = false) throws -> MediaRequest {
  try created()
 }
 public func createRequest<Seasons>(mediaType _: SearchResult.MediaType, mediaId _: Int, seasons _: Seasons?, is4k _: Bool = false) throws -> MediaRequest {
  try created()
 }
 private func created() throws -> MediaRequest {
  if ProcessInfo.processInfo.arguments.contains("fail") { throw JellyseerrError.rejected }
  return try JSONDecoder().decode(MediaRequest.self, from: Data(
   #"{"id":1,"status":1,"createdAt":"","updatedAt":"","type":"movie","is4k":false,"media":{"id":1},"requestedBy":{"id":1}}"#.utf8))
 }
}
SWIFT
cat > "$work/Core/AppState.swift" <<'SWIFT'
import Foundation

@MainActor
public final class AppState: ObservableObject {
 public typealias ServiceConfigurationID = UUID
 public let serviceConfigurationID = UUID()
 public let jellyseerrServerURL = URL(string: "https://seerr.invalid")
 public let jellyseerrAPIKey: String? = "fixture"
 // Admin, or only the plain request permission.
 public var jellyseerrUserPermissions: Int { ProcessInfo.processInfo.arguments.contains("4k") ? 2 : 32 }
 public init() {}
}
SWIFT
cat > "$work/Notifications/NotificationManager.swift" <<'SWIFT'
import Observation

@MainActor
@Observable
public final class NotificationManager {
 public private(set) var prompts = 0
 public init() {}
 public func promptForPermission() { prompts += 1 }
}
SWIFT
cp "$repo/Packages/SeerUI/Sources/SeerUI/MediaPlaceholderColor.swift" "$work/UI/"
cat > "$work/UI/Stubs.swift" <<'SWIFT'
import SwiftUI

public typealias MediaSizeClass = UserInterfaceSizeClass
public func mediaGridColumns(horizontalSizeClass _: MediaSizeClass?) -> [GridItem] { [GridItem(.flexible()), GridItem(.flexible())] }
public struct LoadingView: View {
 public init(message _: String) {}
 public var body: some View { ProgressView() }
}
public struct ErrorView: View {
 let error: String
 public init(error: String, retry _: @escaping () -> Void) { self.error = error }
 public var body: some View { Text(error) }
}
public struct EmptyContentView: View {
 let title: String
 public init(title: String, systemImage _: String, description _: String) { self.title = title }
 public var body: some View { Text(title) }
}
public struct PosterImage: View {
 public init(url _: URL?) {}
 public var body: some View { Color.gray.frame(height: 160) }
}
public struct MediaTypeBadge: View {
 public enum MediaType: Hashable { case movie, tvShow }
 let type: MediaType
 public init(type: MediaType) { self.type = type }
 public var body: some View { Text(type == .movie ? "Movie" : "TV Show") }
}
public struct RequestStatusBadge: View {
 public enum Status { case available, pending }
 public enum Style { case compact, full }
 public init(status _: Status, style _: Style) {}
 public var body: some View { Image(systemName: "clock") }
}
SWIFT
cat > "$work/App/Harness.swift" <<'SWIFT'
import JellyseerrClient
import NotificationClient
import SeerCore
import SeerUI
import SwiftUI

@main
struct Harness: App {
 @StateObject private var appState = AppState()
 @State private var notifications = NotificationManager()
 var body: some Scene {
  WindowGroup {
   NavigationStack {
    GenreBrowseView(
     genre: DiscoverGenre(id: 1, name: "Drama"),
     mediaType: ProcessInfo.processInfo.arguments.contains("tv") ? .tvShow : .movie,
     appState: appState
    )
   }
   .environment(notifications)
   .safeAreaInset(edge: .bottom) { Text("Permission prompts \(notifications.prompts)") }
  }
 }
}
SWIFT
cat > "$work/Tests/FlowTests.swift" <<'SWIFT'
import XCTest

final class FlowTests: XCTestCase {
 @MainActor func launch(_ arguments: String...) -> XCUIApplication {
  let app = XCUIApplication(); app.launchArguments = arguments; app.launch()
  XCTAssertTrue(app.staticTexts["Test Title"].waitForExistence(timeout: 15))
  return app
 }
 @MainActor func openDetail(_ app: XCUIApplication) {
  app.staticTexts["Test Title"].firstMatch.tap()
  XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
  app.buttons["Request"].firstMatch.tap()
 }
 @MainActor func expectOptions(_ app: XCUIApplication, _ name: String) {
  let options = app.navigationBars["Request Options"]
  XCTAssertTrue(options.waitForExistence(timeout: 5))
  capture("\(name)-options")
  options.buttons["Request"].tap()
  XCTAssertTrue(app.alerts["Request Submitted"].waitForExistence(timeout: 5))
  capture("\(name)-submitted")
  app.alerts.buttons["OK"].tap()
  XCTAssertFalse(app.buttons["Done"].exists)
  XCTAssertTrue(app.staticTexts["Permission prompts 1"].waitForExistence(timeout: 5))
 }
 @MainActor func testShowRequestFromDetail() {
  let app = launch("tv")
  openDetail(app)
  expectOptions(app, "show")
 }
 @MainActor func test4KMovieRequestFromDetail() {
  let app = launch("movie", "4k")
  openDetail(app)
  expectOptions(app, "movie-4k")
 }
 @MainActor func testMovieRequestFromDetail() {
  let app = launch("movie")
  openDetail(app)
  XCTAssertTrue(app.alerts["Request Submitted"].waitForExistence(timeout: 5))
 }
 @MainActor func testFailedRequestKeepsDetailOpen() {
  let app = launch("movie", "fail")
  openDetail(app)
  XCTAssertTrue(app.alerts["Request Failed"].waitForExistence(timeout: 5))
  capture("failed")
  app.alerts.buttons["OK"].tap()
  XCTAssertTrue(app.buttons["Done"].exists)
  app.buttons["Done"].tap()
  XCTAssertTrue(app.staticTexts["Permission prompts 0"].waitForExistence(timeout: 5))
 }
 @MainActor func testShowRequestFromCardMenu() {
  let app = launch("tv")
  app.staticTexts["Test Title"].firstMatch.press(forDuration: 1.5)
  XCTAssertTrue(app.buttons["Request"].waitForExistence(timeout: 5))
  app.buttons["Request"].tap()
  expectOptions(app, "card-menu")
 }
 @MainActor func capture(_ name: String) {
  let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
 }
}
SWIFT
cat > "$work/project.yml" <<'YAML'
name: RequestFlowVerification
options:
  deploymentTarget:
    iOS: "26.0"
settings:
  base:
    SWIFT_VERSION: "6.2"
    CODE_SIGNING_ALLOWED: NO
    GENERATE_INFOPLIST_FILE: YES
targets:
  JellyseerrClient:
    type: framework
    platform: iOS
    sources: [Client]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: test.seer.flow.client
  SeerCore:
    type: framework
    platform: iOS
    sources: [Core]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: test.seer.flow.core
  SeerUI:
    type: framework
    platform: iOS
    sources: [UI]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: test.seer.flow.ui
  NotificationClient:
    type: framework
    platform: iOS
    sources: [Notifications]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: test.seer.flow.notifications
  Harness:
    type: application
    platform: iOS
    sources: [App]
    dependencies:
      - target: JellyseerrClient
      - target: NotificationClient
      - target: SeerCore
      - target: SeerUI
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: test.seer.flow.harness
        INFOPLIST_KEY_UILaunchScreen_Generation: YES
  FlowTests:
    type: bundle.ui-testing
    platform: iOS
    sources: [Tests]
    dependencies:
      - target: Harness
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: test.seer.flow.tests
schemes:
  Harness:
    build:
      targets:
        Harness: all
    test:
      targets: [FlowTests]
YAML
xcodegen generate --quiet --spec "$work/project.yml"
sim=$(xcrun simctl create "Seer isolated request flow" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
set +e
xcodebuild test -project "$work/RequestFlowVerification.xcodeproj" -scheme Harness \
 -destination "platform=iOS Simulator,id=$sim" -jobs 4 -parallel-testing-enabled NO \
 -collect-test-diagnostics never -test-timeouts-enabled YES \
 -default-test-execution-time-allowance 120 -derivedDataPath "$work/DerivedData" \
 -resultBundlePath "$work/Result.xcresult" CODE_SIGNING_ALLOWED=NO > "$evidence/build.log" 2>&1
result=$?
set -e
xcrun xcresulttool export attachments --path "$work/Result.xcresult" --output-path "$evidence" || true
grep -E "error:|Test Case .*(passed|failed)|Executed" "$evidence/build.log" | tail -20
exit "$result"
