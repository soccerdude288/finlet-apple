import XCTest

/// Drives the real app against a real Jellyfin server. Configure with
/// TEST_RUNNER_MT_E2E_SERVER / _USER / _PASS env vars (xcodebuild passes
/// TEST_RUNNER_-prefixed vars through to the test runner); skipped otherwise.
final class EndToEndTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private struct E2EConfig {
        var server: String
        var user: String
        var pass: String
    }

    private func e2eConfig() throws -> E2EConfig {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["MT_E2E_SERVER"],
              let user = env["MT_E2E_USER"],
              let pass = env["MT_E2E_PASS"] else {
            throw XCTSkip("Set MT_E2E_SERVER/MT_E2E_USER/MT_E2E_PASS to run E2E")
        }
        return E2EConfig(server: server, user: user, pass: pass)
    }

    /// Fresh launch → manual connect → manual sign-in (hidden-users server).
    private func connectAndSignIn(_ app: XCUIApplication, _ config: E2EConfig) {
        // Pin kid mode: real test accounts have passwords, which reads as
        // grown-up (isGrownUp = hasPassword) and would flip the whole UI.
        app.launchArguments = ["--mt-reset", "--mt-ui-mode=kid"]
        app.launch()

        let manual = app.buttons["Enter address manually"]
        XCTAssertTrue(manual.waitForExistence(timeout: 12), "server setup scan screen")
        manual.tap()
        let addressField = app.textFields.firstMatch
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        addressField.tap()
        addressField.typeText(config.server)
        app.buttons["Connect"].tap()

        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 20), "manual sign-in panel")
        username.tap()
        username.typeText(config.user)
        let password = app.secureTextFields["Password"]
        password.tap()
        password.typeText(config.pass)
        app.buttons["Sign in"].tap()
        dismissPINSetupIfOffered(app)
    }

    /// A fresh grown-up password sign-in offers parent-PIN setup;
    /// decline it so the flows keep moving.
    private func dismissPINSetupIfOffered(_ app: XCUIApplication) {
        let notNow = app.buttons["pin-setup-not-now"]
        if notNow.waitForExistence(timeout: 8) {
            notNow.tap()
        }
    }

    func testConnectSignInBrowseDownloadAndPlay() throws {
        let config = try e2eConfig()
        let app = XCUIApplication()

        // Kid mode pinned: the test exercises the kid experience; real test
        // accounts have passwords, which would otherwise read as grown-up.
        app.launchArguments = ["--mt-reset", "--mt-ui-mode=kid"]
        app.launch()

        // --- Server setup: go manual for determinism ---
        let manual = app.buttons["Enter address manually"]
        XCTAssertTrue(manual.waitForExistence(timeout: 12), "server setup scan screen")
        manual.tap()
        let addressField = app.textFields.firstMatch
        XCTAssertTrue(addressField.waitForExistence(timeout: 5))
        addressField.tap()
        addressField.typeText(config.server)
        shot(app, "01-server-setup-manual")
        app.buttons["Connect"].tap()

        // --- Profile picker: hidden-users server -> manual sign-in panel ---
        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 20), "manual sign-in panel")
        shot(app, "02-signin-panel")
        username.tap()
        username.typeText(config.user)
        let password = app.secureTextFields["Password"]
        password.tap()
        password.typeText(config.pass)
        app.buttons["Sign in"].tap()
        dismissPINSetupIfOffered(app)

        // --- Home: greeting + at least one row of cards ---
        let greeting = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Good '")
        ).firstMatch
        XCTAssertTrue(greeting.waitForExistence(timeout: 25), "home greeting")
        let firstCard = app.buttons.matching(identifier: "media-card").firstMatch
        XCTAssertTrue(firstCard.waitForExistence(timeout: 25), "home shows content cards")
        shot(app, "03-home")

        // --- Detail: open the first card ---
        firstCard.tap()
        let detailBack = app.buttons["detail-back"]
        let saveCaption = app.staticTexts["Save"]
        XCTAssertTrue(
            saveCaption.waitForExistence(timeout: 15) || detailBack.waitForExistence(timeout: 5),
            "detail screen visible"
        )
        shot(app, "04-detail")

        // --- Download: tap the save button, then check the Downloads screen ---
        let downloadButton = app.buttons["download-button"].firstMatch
        if downloadButton.waitForExistence(timeout: 5) {
            downloadButton.tap()
        }
        let downloadsRail = app.buttons["rail-Downloads"]
        XCTAssertTrue(downloadsRail.waitForExistence(timeout: 5), "nav rail Downloads")
        downloadsRail.tap()
        let downloadsTitle = app.staticTexts["Downloads"].firstMatch
        XCTAssertTrue(downloadsTitle.waitForExistence(timeout: 10))
        // Either still saving or already done — both prove the pipeline.
        let saving = app.staticTexts["Saving now"]
        let ready = app.staticTexts["Ready to watch offline"]
        XCTAssertTrue(
            saving.waitForExistence(timeout: 20) || ready.waitForExistence(timeout: 5),
            "download appears on Downloads screen"
        )
        shot(app, "05-downloads")

        // --- Search ---
        app.buttons["rail-Search"].tap()
        let searchField = app.textFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 10))
        shot(app, "06-search")

        // --- Settings: identity-based gating ---
        // This account has a password, so it reads as a grown-up PROFILE —
        // settings open directly with no math gate, even though the UI is
        // pinned to the kid look (the override is purely cosmetic). The math
        // gate now only guards settings for kid (password-less) profiles.
        app.buttons["rail-Grown-ups"].tap()
        let settingsTitle = app.staticTexts["Grown-up settings"]
        XCTAssertTrue(
            settingsTitle.waitForExistence(timeout: 10),
            "settings open directly for a grown-up profile"
        )
        shot(app, "08-settings")

        // --- Profile picker: previously-used profile re-enters with no gate ---
        app.buttons["Switch profile"].tap()
        let differentAccount = app.buttons["Sign in with a different account"]
        XCTAssertTrue(differentAccount.waitForExistence(timeout: 10), "picker offers manual sign-in")
        let avatar = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", config.user)
        ).firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 5), "previously-used profile shown")
        shot(app, "08b-picker-returning")
        avatar.tap()
        // Re-tapping the active profile goes straight back to where we were
        // (Settings) with no password gate — that's the deliberate
        // "keep their place" behavior in AppStore.selectProfile.
        XCTAssertTrue(settingsTitle.waitForExistence(timeout: 20), "re-entered without password gate")

        // --- Player: back home, play the first card's item ---
        app.buttons["rail-Home"].tap()
        let homeCard = app.buttons.matching(identifier: "media-card").firstMatch
        XCTAssertTrue(homeCard.waitForExistence(timeout: 15))
        homeCard.tap()
        let playButton = app.buttons.matching(
            NSPredicate(format: "label == 'Play' OR label == 'Resume' OR label BEGINSWITH 'Play '")
        ).firstMatch
        XCTAssertTrue(playButton.waitForExistence(timeout: 15), "detail play button")
        playButton.tap()
        // Player overlay: transport appears, then auto-hides; tap to bring back.
        let pause = app.buttons["player-playpause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 30), "player transport visible")
        sleep(8) // let it actually play a few seconds
        shot(app, "09-player")
        // Controls auto-hide after 3.2s — tap the screen to bring them back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let closePlayer = app.buttons["player-close"]
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 8))
        closePlayer.tap()
        // Player dismisses back to the detail screen it was opened from.
        let backOnDetail = app.buttons["detail-back"]
        XCTAssertTrue(backOnDetail.waitForExistence(timeout: 10), "back on detail after player")
        backOnDetail.tap()
        XCTAssertTrue(homeCard.waitForExistence(timeout: 10), "back home from detail")
    }

    /// The make-or-break feature: download an episode, relaunch with the
    /// network forced off, browse Downloads offline, play from the local file.
    /// Searches for MT_E2E_SERIES (default "Peppa") — pick a short-episode
    /// series that exists on the test server.
    func testDownloadCompletesAndPlaysOffline() throws {
        let config = try e2eConfig()
        let seriesQuery = ProcessInfo.processInfo.environment["MT_E2E_SERIES"] ?? "Peppa"
        let app = XCUIApplication()
        connectAndSignIn(app, config)

        // Home loaded.
        let firstCard = app.buttons.matching(identifier: "media-card").firstMatch
        XCTAssertTrue(firstCard.waitForExistence(timeout: 25), "home content")

        // Search for the series and open it.
        app.buttons["rail-Search"].tap()
        let searchField = app.textFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 10))
        searchField.tap()
        searchField.typeText(seriesQuery)
        let result = app.buttons.matching(identifier: "media-card").firstMatch
        guard result.waitForExistence(timeout: 15) else {
            throw XCTSkip("No '\(seriesQuery)' on this server — set MT_E2E_SERIES")
        }
        result.tap()

        // Episode rows each carry a download button; index 0 is the series-level
        // header button (downloads everything) — use the first episode's instead.
        let episodeDownload = app.buttons.matching(identifier: "download-button").element(boundBy: 1)
        XCTAssertTrue(episodeDownload.waitForExistence(timeout: 20), "episode download button")
        episodeDownload.tap()

        // Wait for it to land in "Ready to watch offline".
        app.buttons["rail-Downloads"].tap()
        let ready = app.staticTexts["Ready to watch offline"]
        XCTAssertTrue(ready.waitForExistence(timeout: 150), "download completed")
        let downloadedTile = app.buttons.matching(identifier: "media-card").firstMatch
        XCTAssertTrue(downloadedTile.waitForExistence(timeout: 10))
        shot(app, "10-downloaded")

        // Relaunch with the network forced off — pure offline mode.
        app.terminate()
        app.launchArguments = ["--mt-force-offline", "--mt-ui-mode=kid"]
        app.launch()

        // Straight into the shell (profile persisted); offline banner on Home.
        let offlineNote = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'offline'")
        ).firstMatch
        XCTAssertTrue(offlineNote.waitForExistence(timeout: 20), "offline banner/pill")
        shot(app, "11-home-offline")

        // Downloads renders from the manifest; tap the saved tile to play.
        app.buttons["rail-Downloads"].tap()
        let savedTile = app.buttons.matching(identifier: "media-card").firstMatch
        XCTAssertTrue(savedTile.waitForExistence(timeout: 10), "saved tile offline")
        savedTile.tap()

        // A series tile opens its (offline-rendered) detail screen; tap Play
        // there. Movie/video tiles play directly.
        let detailPlay = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Play' OR label == 'Resume'")
        ).firstMatch
        if detailPlay.waitForExistence(timeout: 5) {
            detailPlay.tap()
        }

        // Plays from the local file with no network.
        let pause = app.buttons["player-playpause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 20), "offline playback started")
        sleep(5)
        shot(app, "12-offline-playback")
        // Controls auto-hide after 3.2s — tap the screen to bring them back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let closePlayer = app.buttons["player-close"]
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 8))
        closePlayer.tap()
    }
}
