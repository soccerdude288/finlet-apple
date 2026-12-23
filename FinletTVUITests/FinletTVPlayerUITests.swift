import XCTest

/// The player's Menu matrix and its overlays, driven with the Siri
/// Remote against `scripts/mock_jellyfin.py`. Skips unless
/// `TEST_RUNNER_MT_MOCK_URL` is set.
///
/// The signal for "left the player" is the player screen leaving the tree;
/// `--mt-player-state` adds a test-only readout (`player-debug-state`) so a
/// press that only hid the transport bar can be told apart from one that
/// did nothing.
final class FinletTVPlayerUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"], !mock.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to the mock server URL")
        }
        try MockServerReset.reset(mock)
        app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(mock)", "--mt-player-state"]
    }

    // MARK: Helpers

    private var player: XCUIElement { app.descendants(matching: .any)["finlet-tv-player"] }
    private var stateElement: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'bar='")).firstMatch
    }

    private var state: String {
        stateElement.exists ? stateElement.label : ""
    }

    private func press(_ button: XCUIRemote.Button, settle: TimeInterval = 1.0) {
        remote.press(button)
        Thread.sleep(forTimeInterval: settle)
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @discardableResult
    private func waitForState(_ fragment: String, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if state.contains(fragment) { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    private var playhead: Int? {
        state.components(separatedBy: "t=").last.flatMap { Int($0) }
    }

    private func waitForTime(in range: ClosedRange<Int>, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let time = playhead, range.contains(time) { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    /// Launches straight into the player on `item` and waits for playback.
    private func launchPlayer(_ item: String = "player-episode", extra: [String] = [], waitForBarToHide: Bool = true) {
        app.launchArguments += ["--mt-start=\(item)"] + extra
        app.launch()
        XCTAssertTrue(player.waitForExistence(timeout: 30), "player never appeared")
        XCTAssertTrue(waitForState("playing=1", timeout: 20), "playback never started (\(state))")
        guard waitForBarToHide else { return }
        // Let AVKit's launch-time transport bar fade on its own.
        XCTAssertTrue(waitForState("bar=0", timeout: 12), "bar never hid after launch (\(state))")
    }

    /// The press must leave the player: the screen goes from the tree.
    private func assertLeft(_ context: String) {
        let gone = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: gone, object: player)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, "\(context): still in the player (\(state))")
    }

    /// The press must keep the player up, for a few seconds after.
    private func assertStayed(_ context: String) {
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(player.exists, "\(context): left the player")
    }

    /// The innermost focused element: AVKit marks its full-screen
    /// container focused too, so the smallest frame is the real focus.
    private var focusedElement: XCUIElement? {
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).allElementsBoundByIndex
        return all.filter(\.exists).min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private var focusedLabel: String {
        guard let focused = focusedElement else { return "" }
        return "\(focused.identifier)|\(focused.label)"
    }

    // MARK: Menu matrix

    /// The bar AVKit flashes as playback starts is not the viewer's: Menu
    /// two seconds in leaves (what the focus-restore tests rely on).
    func testMenuDuringLaunchBarLeaves() {
        app.launchArguments += ["--mt-start=player-episode", "--mt-player-seek=20"]
        app.launch()
        XCTAssertTrue(player.waitForExistence(timeout: 30), "player never appeared")
        XCTAssertTrue(waitForState("bar=1 playing=1", timeout: 20), "no launch bar (\(state))")
        press(.menu, settle: 0.2)
        assertLeft("playing, launch bar")
    }

    /// Paused with the bar showing. Menu hides the bar and
    /// stays; the press after that, with nothing up, leaves.
    func testMenuWhilePausedWithBarHidesBarThenLeaves() {
        launchPlayer()
        press(.playPause, settle: 1.5)
        XCTAssertTrue(waitForState("bar=1 playing=0"), "pause did not show the bar (\(state))")
        press(.menu, settle: 1.5)
        assertStayed("paused, bar up")
        XCTAssertTrue(waitForState("bar=0 playing=0"), "Menu did not hide the bar (\(state))")
        snapshot("paused-bar-hidden")
        press(.menu, settle: 0.5)
        assertLeft("paused, nothing up")
    }

    /// Paused, then a Right press on the bar.
    func testMenuWhilePausedAfterRightPressStays() {
        launchPlayer()
        press(.playPause, settle: 1.5)
        press(.right, settle: 1.5)
        print("STATE after right: \(state)")
        press(.menu, settle: 1.5)
        assertStayed("paused after Right")
        print("STATE after menu: \(state)")
    }

    /// Playing with the bar up: AVKit hides it; we must not leave.
    func testMenuWhilePlayingWithBarHidesBar() {
        // Start mid-episode: the mock keeps the last position across runs,
        // and inside the Outro segment AVKit's "Skip credits" action takes
        // Up instead of raising the bar.
        launchPlayer(extra: ["--mt-player-seek=20"])
        // Up raises the bar without pausing (Right skips, Select pauses).
        press(.up, settle: 0.8)
        XCTAssertTrue(waitForState("bar=1 playing=1", timeout: 3), "Up did not show the bar (\(state))")
        press(.menu, settle: 1.5)
        assertStayed("playing, bar up")
        XCTAssertTrue(waitForState("bar=0"), "Menu did not hide the bar (\(state))")
        XCTAssertTrue(state.contains("playing=1"), "Menu stopped playback (\(state))")
    }

    /// The info panel (swipe down): Menu closes it and stays.
    func testMenuClosesInfoPanel() {
        launchPlayer()
        press(.playPause, settle: 1.5)
        press(.down, settle: 2)
        print("STATE info focus: \(focusedLabel) | \(state)")
        snapshot("info-panel")
        press(.menu, settle: 1.5)
        assertStayed("info panel open")
        print("STATE after menu: \(focusedLabel) | \(state)")
        snapshot("info-panel-closed")
    }

    /// One of our transport menus (Sleep timer): Menu closes it and stays.
    func testMenuClosesTransportMenu() {
        launchPlayer()
        press(.playPause, settle: 1.5)
        press(.up, settle: 1)
        print("STATE after up: \(focusedLabel)")
        for _ in 0..<4 where !focusedLabel.contains("Sleep") {
            press(.right, settle: 0.8)
            print("STATE moving: \(focusedLabel)")
        }
        XCTAssertTrue(focusedLabel.contains("Sleep"), "never reached the Sleep timer menu (\(focusedLabel))")
        press(.select, settle: 1.5)
        snapshot("sleep-menu-open")
        print("STATE menu open: \(focusedLabel) | \(state)")
        press(.menu, settle: 1.5)
        assertStayed("transport menu open")
        print("STATE menu closed: \(focusedLabel) | \(state)")
    }

    /// Playing with nothing showing: Menu leaves.
    func testMenuWhilePlayingWithNothingUpLeaves() {
        launchPlayer()
        press(.menu, settle: 0.5)
        assertLeft("playing, nothing up")
    }

    // MARK: Up Next over the credits

    private func elementNamed(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// The mock's episodes carry an Outro segment at 126 s of 180 s. Up
    /// Next rises there, over the still-playing credits, with Play now
    /// focused; Menu returns to the credits without leaving.
    func testUpNextRisesOverCreditsAndMenuReturnsToThem() {
        launchPlayer(extra: ["--mt-player-seek=118"])
        XCTAssertTrue(waitForState("upnext=1", timeout: 20), "Up Next never rose (\(state))")
        XCTAssertTrue(elementNamed("player-upnext-play").waitForExistence(timeout: 5), "no Play now")
        Thread.sleep(forTimeInterval: 1.5)
        snapshot("upnext-over-credits")
        XCTAssertTrue(state.contains("playing=1"), "credits stopped behind Up Next (\(state))")
        let time = Int(state.components(separatedBy: "t=").last ?? "") ?? 0
        XCTAssertLessThan(time, 170, "Up Next rose too late (\(state))")
        XCTAssertTrue(focusedLabel.contains("player-upnext-play"), "Play now not focused (\(focusedLabel))")
        press(.menu, settle: 1.5)
        assertStayed("Up Next up")
        XCTAssertTrue(waitForState("upnext=0"), "Menu did not close Up Next (\(state))")
        XCTAssertTrue(state.contains("playing=1"), "credits did not keep playing (\(state))")
        snapshot("upnext-cancelled")
    }

    /// Play now chains to the next episode in a fresh player.
    func testUpNextPlayNowChainsToNextEpisode() {
        launchPlayer(extra: ["--mt-player-seek=118"])
        XCTAssertTrue(waitForState("upnext=1", timeout: 20), "Up Next never rose (\(state))")
        XCTAssertTrue(elementNamed("player-upnext-play").waitForExistence(timeout: 5), "no Play now")
        Thread.sleep(forTimeInterval: 1.5)
        press(.select, settle: 3)
        XCTAssertTrue(player.exists, "Play now left the player")
        XCTAssertTrue(waitForState("item=ep-102", timeout: 10), "did not chain to the next episode (\(state))")
        XCTAssertTrue(state.contains("upnext=0"), "Up Next stayed up (\(state))")
    }

    // MARK: Skip Intro (contextualActions)

    /// The mock's Intro segment runs 1–9 s: AVKit's contextual "Skip
    /// Intro" appears, and Select on it seeks past the intro.
    func testSkipIntroAppearsAndSkips() {
        // AVKit shows contextual actions only with its bar down, and the bar
        // is up at launch: seek into the intro once it has faded.
        launchPlayer(extra: ["--mt-player-seek=1", "--mt-player-seek-delay=12"])
        XCTAssertTrue(waitForTime(in: 1...6, timeout: 20), "never reached the intro (\(state))")
        // AVKit's contextual-action button is not exposed to XCUITest, so
        // the check is the outcome: it takes focus as it appears, and
        // Select on it seeks past the intro's 9 s end.
        Thread.sleep(forTimeInterval: 1)
        snapshot("skip-intro")
        press(.select, settle: 2)
        let time = Int(state.components(separatedBy: "t=").last ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(time, 9, "Select did not skip the intro (\(state))")
    }

    // MARK: Episodes tab

    func testEpisodesTabPlaysAnotherEpisode() {
        launchPlayer()
        press(.playPause, settle: 1.5)
        press(.down, settle: 2)
        // Info → Episodes along the panel's tab bar.
        // AVKit's tab cells carry no label and XCUITest cannot read their
        // focus; the mock's items have chapters, so the tabs are Info ·
        // Chapters · Episodes.
        XCTAssertTrue(app.staticTexts["Episodes"].waitForExistence(timeout: 5), "no Episodes tab")
        press(.right, settle: 1)
        press(.right, settle: 1.5)
        snapshot("episodes-tab-selected")
        press(.down, settle: 1.5)
        snapshot("episodes-tab")
        // Focus lands on the playing episode (the first); one to the right.
        press(.right, settle: 1)
        press(.select, settle: 4)
        XCTAssertTrue(player.exists, "picking an episode left the player")
        XCTAssertTrue(waitForState("playing=1", timeout: 15), "the picked episode never played (\(state))")
        XCTAssertFalse(state.contains("item=ep-101"), "still on the first episode (\(state))")
        print("STATE after pick: \(state)")
    }
}

/// The same player checks against a REAL server, signed in as a kid
/// profile. Skips unless `TEST_RUNNER_MT_REAL_SERVER` (server URL),
/// `TEST_RUNNER_MT_REAL_USER` and `TEST_RUNNER_MT_REAL_EPISODE` (an episode
/// id that profile can see) are set. Reads and normal playback only.
final class FinletTVPlayerRealServerUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard let server = env["MT_REAL_SERVER"], let user = env["MT_REAL_USER"],
              let episode = env["MT_REAL_EPISODE"], !server.isEmpty
        else { throw XCTSkip("Set TEST_RUNNER_MT_REAL_SERVER/_USER/_EPISODE") }
        app = XCUIApplication()
        app.launchArguments = [
            "--mt-reset", "--mt-demo-server=\(server)", "--mt-demo-signin=\(user)",
            "--mt-player-state", "--mt-start=player-episode:\(episode)",
        ] + (env["MT_REAL_SEEK"].map { ["--mt-player-seek=\($0)"] } ?? [])
    }

    private var state: String {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'bar='")).firstMatch
        return element.exists ? element.label : ""
    }

    private func waitForState(_ fragment: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if state.contains(fragment) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Plays the episode, raises the bar, checks Menu hides it, opens the
    /// Episodes tab, then (with MT_REAL_SEEK near the end) waits for Up Next
    /// over the credits.
    func testRealEpisodePlaysWithMenuEpisodesAndUpNext() {
        app.launch()
        XCTAssertTrue(waitForState("playing=1", timeout: 60), "real playback never started (\(state))")
        print("REAL started: \(state)")
        snapshot("real-playing")
        remote.press(.playPause); Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(waitForState("bar=1 playing=0", timeout: 4), "pause did not show the bar (\(state))")
        remote.press(.menu); Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(app.descendants(matching: .any)["finlet-tv-player"].exists, "Menu left a paused player")
        XCTAssertTrue(state.contains("bar=0"), "Menu did not hide the bar (\(state))")
        remote.press(.down); Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(app.staticTexts["Episodes"].waitForExistence(timeout: 5), "no Episodes tab")
        snapshot("real-info-panel")
        remote.press(.menu); Thread.sleep(forTimeInterval: 1.5)
        remote.press(.playPause); Thread.sleep(forTimeInterval: 1)
        if ProcessInfo.processInfo.environment["MT_REAL_SEEK"] != nil {
            XCTAssertTrue(waitForState("upnext=1", timeout: 90), "Up Next never rose (\(state))")
            Thread.sleep(forTimeInterval: 2)
            print("REAL upnext: \(state)")
            snapshot("real-upnext")
            remote.press(.menu); Thread.sleep(forTimeInterval: 2)
            XCTAssertTrue(waitForState("upnext=0", timeout: 4), "Menu did not close Up Next (\(state))")
            XCTAssertTrue(app.descendants(matching: .any)["finlet-tv-player"].exists, "Menu on Up Next left the player")
        }
    }
}
