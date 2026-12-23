import XCTest

/// Functional checks against the local mock Jellyfin server
/// (/tmp/finlet-mock/mock_jellyfin.py): trickplay scrub thumbnails, the
/// skip-intro/skip-credits pills, and the subtitle picker listing external
/// SRT + PGS streams. Set TEST_RUNNER_MT_MOCK_URL (e.g. http://127.0.0.1:8096)
/// to run; skipped otherwise.
final class MockPlaybackUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The player controls auto-hide after ~3s; make sure a control is
    /// on-screen and hittable before poking it. Tapping the video surface
    /// toggles visibility, so only tap it while the control is NOT hittable.
    private func ensureHittable(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        for _ in 0..<4 {
            if element.exists && element.isHittable { return true }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            if element.waitForExistence(timeout: 2), element.isHittable { return true }
        }
        return element.exists && element.isHittable
    }

    /// Menu rows render differently across OS versions (buttons on some,
    /// cells/static texts on others) — match any element by label.
    private func menuItem(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
            .firstMatch
    }

    /// Open the subtitle menu, retrying around the auto-hide window.
    private func openSubtitlesMenu(_ app: XCUIApplication) -> Bool {
        let subs = app.buttons["player-subtitles"]
        for _ in 0..<3 {
            guard ensureHittable(app, subs) else { continue }
            subs.tap()
            if menuItem(app, "English (SRT)").waitForExistence(timeout: 3) { return true }
        }
        return false
    }

    func testTrickplaySegmentsAndSubtitlePicker() throws {
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"] else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to run mock playback checks")
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "--mt-reset",
            "--mt-demo-server=\(mock)",
            "--mt-start=player-episode",
        ]
        app.launch()

        // The hook plays the first Keep Watching episode straight away.
        let close = app.buttons["player-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 25), "player opens")

        // --- 1) Skip-intro pill (mock intro segment runs 1s–9s) ---
        let pill = app.buttons["player-skip-segment"]
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "skip-intro pill appears")
        XCTAssertTrue(pill.label.contains("Skip intro"), "pill label: \(pill.label)")
        sleep(2) // hold steady for the external screenshot burst
        shot(app, "01-skip-intro-pill")

        // --- 2) Subtitle picker lists external SRT + PGS + Off ---
        XCTAssertTrue(openSubtitlesMenu(app), "subtitle menu opens with the external SRT listed")
        XCTAssertTrue(menuItem(app, "English (PGS)").exists, "PGS listed")
        XCTAssertTrue(menuItem(app, "Off").exists, "Off always available")
        XCTAssertFalse(menuItem(app, "English (Embedded)").exists,
                       "embedded text stays native on direct play")
        shot(app, "02-subtitle-picker")
        // Close the menu (it may already have auto-dismissed with the
        // controls' auto-hide — that's fine).
        let off = menuItem(app, "Off")
        if off.exists && off.isHittable {
            off.tap()
        }

        // --- 3) Scrub → trickplay thumbnail above the knob ---
        let scrubber = app.otherElements["Progress"].firstMatch
        XCTAssertTrue(ensureHittable(app, scrubber), "scrubber visible")
        let from = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        let to = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        // Slow drag + a long hold at the target: the trickplay bubble stays
        // up the whole time for the external screenshot burst.
        from.press(forDuration: 0.4, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 3.0)
        shot(app, "03-after-scrub")

        // --- 4) Landing past 70% puts us in the credits segment ---
        let credits = app.buttons["player-skip-segment"]
        XCTAssertTrue(credits.waitForExistence(timeout: 10), "skip-credits pill")
        XCTAssertTrue(credits.label.contains("Skip credits"), "pill label: \(credits.label)")
        sleep(1)
        shot(app, "04-skip-credits-pill")
        credits.tap()

        // Skip credits fast-paths to the Up Next overlay (next episode
        // exists on the mock series).
        XCTAssertTrue(app.buttons["player-upnext-play"].waitForExistence(timeout: 10),
                      "Up Next overlay after skip-credits")
        sleep(2)
        shot(app, "05-upnext-after-skip-credits")
        app.buttons["player-upnext-cancel"].tap()
    }
}
