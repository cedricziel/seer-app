import XCTest

/// UI test that drives the app through onboarding (using Jellyfin's public
/// demo server) and captures App Store screenshots at key tab destinations.
///
/// Run via `make fastlane-screenshots`. Output lands in
/// `fastlane/screenshots/<locale>/<device>/`.
///
/// Brittleness notes: this test depends on the public Jellyfin demo at
/// https://demo.jellyfin.org/stable being reachable and populated. If the
/// demo server is down or its content changes, the waits will hit their
/// timeouts and the screenshot will capture whatever's on screen. That's
/// fine for a manual run — re-run when the demo is healthy. For CI
/// reliability, consider a launch-arg-driven fixture mode instead.
@MainActor
final class SnapshotTests: XCTestCase {
    private static let serverURL: String = ProcessInfo.processInfo.environment["SCREENSHOT_JELLYFIN_URL"]
        ?? "http://localhost:8096"

    private static let username: String = ProcessInfo.processInfo.environment["SCREENSHOT_JELLYFIN_USER"] ?? "demo"

    private static let password: String = ProcessInfo.processInfo.environment["SCREENSHOT_JELLYFIN_PASS"] ?? "demo"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false

        let app = XCUIApplication()
        setupSnapshot(app)
        app.launch()
    }

    func testCaptureScreenshots() {
        let app = XCUIApplication()

        connectToDemoJellyfin(app: app)
        snapshotLibrary(app: app)
        // Search last: its keyboard covers the tab bar.
        snapshotDownloads(app: app)
        snapshotSearch(app: app)
    }

    // MARK: - Onboarding

    /// Drives welcome -> manual server entry -> password sign-in. Servers with
    /// Quick Connect enabled show a code first, so switch to the password form.
    private func connectToDemoJellyfin(app: XCUIApplication) {
        let manualEntry = app.buttons["welcome.manualEntry"]
        XCTAssertTrue(manualEntry.waitForExistence(timeout: 15), "Welcome screen never appeared")
        manualEntry.tap()

        let serverField = app.textFields["manual.url"]
        XCTAssertTrue(serverField.waitForExistence(timeout: 5))
        serverField.tap()
        serverField.typeText(Self.serverURL)
        app.buttons["manual.continue"].tap()

        let usePassword = app.buttons["quickconnect.usePassword"]
        let usernameField = app.textFields["Username"]
        // Wait generously: the public demo can be slow.
        let deadline = Date(timeIntervalSinceNow: 45)
        while !usePassword.exists, !usernameField.exists, Date() < deadline {
            _ = usernameField.waitForExistence(timeout: 1)
        }
        if usePassword.exists {
            usePassword.tap()
        }

        XCTAssertTrue(usernameField.waitForExistence(timeout: 5), "Password form never appeared")
        usernameField.tap()
        usernameField.typeText(Self.username)

        if !Self.password.isEmpty {
            let passwordField = app.secureTextFields["Password"]
            passwordField.tap()
            passwordField.typeText(Self.password)
        }

        app.buttons["Sign In"].tap()
        dismissSavePasswordPrompt()
    }

    /// iOS 18+ shows a Springboard "Save Password?" sheet whenever a
    /// SecureField is submitted. Without dismissing it, every screenshot
    /// from Library onward is overlaid with the sheet. Tap "Not Now" /
    /// "Später" / equivalents from outside the app process.
    private func dismissSavePasswordPrompt() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Apple uses different button labels across iOS versions and locales.
        // "Not Now" is the canonical English copy; "Später" is German.
        let candidates = ["Not Now", "Später", "Nicht jetzt", "Later", "Cancel", "Abbrechen"]
        for label in candidates {
            let button = springboard.buttons[label]
            if button.waitForExistence(timeout: 3) {
                button.tap()
                return
            }
        }
    }

    // MARK: - Tab screenshots

    private func snapshotLibrary(app: XCUIApplication) {
        XCTAssertTrue(
            app.buttons["settingsButton"].firstMatch.waitForExistence(timeout: 45),
            "Sign-in did not reach the Library"
        )
        // Give posters time to load.
        _ = app.images.firstMatch.waitForExistence(timeout: 30)
        snapshot("01-Library")
    }

    private func snapshotSearch(app: XCUIApplication) {
        openTab("Search", app: app)

        let searchField = app.searchFields.firstMatch
        if searchField.waitForExistence(timeout: 5) {
            searchField.tap()
            searchField.typeText("the")
            // Let the debounced search fire and results render.
            sleep(3)
        }
        snapshot("02-Search")
    }

    private func snapshotDownloads(app: XCUIApplication) {
        openTab("Downloads", app: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5))
        snapshot("03-Downloads")
    }

    /// iPad's adaptable tab bar is not exposed under `tabBars`.
    private func openTab(_ name: String, app: XCUIApplication) {
        let phoneTab = app.tabBars.buttons[name]
        let tab = phoneTab.exists ? phoneTab : app.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "\(name) tab not found")
        tab.tap()
    }
}
