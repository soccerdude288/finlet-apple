import XCTest

/// Siri Remote navigation against `scripts/mock_jellyfin.py`: forward into a
/// screen, Menu back out, and land where you were. Skips unless
/// `TEST_RUNNER_MT_MOCK_URL` is set (an environment variable of xcodebuild).
final class FinletTVNavigationUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"], !mock.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to the mock server URL")
        }
        try MockServerReset.reset(mock)
        app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(mock)"]
    }

    // MARK: Helpers

    private var focused: XCUIElement {
        app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
    }

    /// Label of the focused element, or "" when nothing reports focus.
    private func focusedLabel(timeout: TimeInterval = 3) -> String {
        let element = focused
        guard element.waitForExistence(timeout: timeout) else { return "" }
        return element.label
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1, settle: TimeInterval = 0.6) {
        for _ in 0..<times {
            remote.press(button)
            Thread.sleep(forTimeInterval: settle)
        }
    }

    /// Waits until the focused element's label satisfies `predicate`.
    @discardableResult
    private func waitForFocus(
        timeout: TimeInterval = 8,
        _ description: String,
        where predicate: (String) -> Bool
    ) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var label = ""
        while Date() < deadline {
            label = focusedLabel(timeout: 1)
            if predicate(label) { return label }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return label
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launchToHome() {
        app.launch()
        // Home's default focus is the hero's Play/More Info button.
        let first = waitForFocus(timeout: 20, "home ready") { !$0.isEmpty }
        XCTAssertFalse(first.isEmpty, "nothing focused after launch")
    }

    private func focusedID(timeout: TimeInterval = 2) -> String {
        let element = focused
        guard element.waitForExistence(timeout: timeout) else { return "" }
        return element.identifier
    }

    /// Presses `button` until the focused element's identifier matches.
    @discardableResult
    private func move(
        _ button: XCUIRemote.Button,
        max: Int = 8,
        until predicate: (String) -> Bool
    ) -> String {
        var id = focusedID()
        var tries = 0
        while !predicate(id), tries < max {
            press(button)
            id = focusedID()
            tries += 1
        }
        return id
    }

    @discardableResult
    private func waitForFocusID(
        timeout: TimeInterval = 8,
        where predicate: (String) -> Bool
    ) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var id = ""
        while Date() < deadline {
            id = focusedID(timeout: 1)
            if predicate(id) { return id }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return id
    }

    /// Hero → down to the first library poster row → `right` cards along.
    private func focusHomePoster(right: Int = 2) -> String {
        let first = move(.down, until: { $0.hasPrefix("home-poster-") })
        XCTAssertTrue(first.hasPrefix("home-poster-"), "never reached a poster row (at \(first))")
        press(.right, right)
        let id = focusedID()
        XCTAssertTrue(id.hasPrefix("home-poster-"), "right moved off the row (at \(id))")
        return id
    }

    /// Up to the tab bar, then sideways to the named tab.
    private func goToTab(_ title: String) {
        move(.up, max: 10) { _ in app.tabBars.buttons.matching(NSPredicate(format: "hasFocus == true")).count > 0 }
        for _ in 0..<5 where focused.label != title {
            let tabs = ["Home", "Browse", "Live TV", "Search", "Saved", "Settings"]
            let here = tabs.firstIndex(of: focused.label) ?? 0
            let there = tabs.firstIndex(of: title) ?? 0
            press(there > here ? .right : .left, settle: 1)
        }
        XCTAssertEqual(focused.label, title)
    }

    /// Presses Select and waits for the player screen to be up.
    private func startPlaybackFromFocus() {
        let start = Date()
        press(.select, settle: 0.2)
        let player = app.descendants(matching: .any)["finlet-tv-player"]
        XCTAssertTrue(player.waitForExistence(timeout: 12), "Select did not start playback")
        print("NAV player up after \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
        Thread.sleep(forTimeInterval: 2)
    }

    // MARK: Tests

    /// Home poster → Detail → Menu returns focus to the same poster.
    func testBackFromDetailRestoresHomePoster() {
        launchToHome()
        let card = focusHomePoster()
        snapshot("home-before")
        press(.select, settle: 1.5)
        let onDetail = waitForFocusID { $0.hasPrefix("detail-") }
        snapshot("detail")
        XCTAssertTrue(onDetail.hasPrefix("detail-"), "Select did not open Detail (focus \(onDetail))")

        press(.menu, settle: 1.5)
        let back = waitForFocusID { $0 == card }
        snapshot("home-after-back")
        XCTAssertEqual(back, card, "Menu from Detail should restore the poster that opened it")
    }

    /// Home → Detail A → More Like This → Detail B → Menu → Menu: each level
    /// restores its own card.
    func testTwoLevelBackRestoresEachLevel() {
        launchToHome()
        let homeCard = focusHomePoster(right: 1)
        press(.select, settle: 1.5)
        _ = waitForFocusID { $0.hasPrefix("detail-") }

        var similar = move(.down, max: 10, until: { $0.hasPrefix("detail-similar-") })
        XCTAssertTrue(similar.hasPrefix("detail-similar-"), "no More Like This row (at \(similar))")
        press(.right)
        similar = focusedID()
        snapshot("detail-A")
        press(.select, settle: 0.3)
        let onB = waitForFocusID { $0 == "detail-play" }
        XCTAssertEqual(onB, "detail-play", "Select on More Like This did not open Detail B")
        snapshot("detail-B")

        press(.menu, settle: 1.5)
        let backOnA = waitForFocusID { $0 == similar }
        snapshot("detail-A-after-back")
        XCTAssertEqual(backOnA, similar, "Menu from Detail B should restore focus on Detail A's card")

        press(.menu, settle: 1.5)
        let backOnHome = waitForFocusID { $0 == homeCard }
        snapshot("home-after-two-backs")
        XCTAssertEqual(backOnHome, homeCard, "second Menu should restore the Home poster")
    }

    /// Browse → All grid → a few rows down → Detail → Menu keeps the place.
    func testBackFromDetailRestoresGridPlace() {
        launchToHome()
        goToTab("Browse")
        press(.down, settle: 1)
        press(.select, settle: 2)
        let first = waitForFocusID(timeout: 10) { $0.hasPrefix("grid-poster-") }
        XCTAssertTrue(first.hasPrefix("grid-poster-"), "Browse tile did not open a grid (at \(first))")
        press(.down, 3)
        press(.right, 2)
        let card = focusedID()
        snapshot("grid-before")
        press(.select, settle: 1.5)
        XCTAssertTrue(app.buttons["detail-play"].waitForExistence(timeout: 5), "grid Select did not open Detail")
        snapshot("grid-detail")
        press(.menu, settle: 1.5)
        let back = waitForFocusID { $0 == card }
        snapshot("grid-after-back")
        XCTAssertEqual(back, card, "Menu from Detail should restore the grid poster")
    }

    /// Leaving Home for another tab and coming back keeps Home's Detail open.
    func testTabRoundTripKeepsStack() {
        launchToHome()
        _ = focusHomePoster()
        press(.select, settle: 1.5)
        _ = waitForFocusID { $0.hasPrefix("detail-") }
        goToTab("Browse")
        press(.left, settle: 1.5)
        press(.down, settle: 1.5)
        snapshot("after-tab-roundtrip")
        XCTAssertTrue(app.buttons["detail-play"].exists, "Home's Detail should still be on top")
        let after = waitForFocusID { $0 == "detail-play" }
        XCTAssertEqual(after, "detail-play", "returning to the tab should restore Detail's focused button")
    }

    /// A title with two versions (the mock's movie-013 has 2D and 3D): the
    /// Version menu sits beside Play, picking 3D changes what it shows, and
    /// Play then streams that version (the mock logs `mediaSourceId`).
    func testVersionMenuPicksThreeDAndPlaysIt() {
        app.launchArguments += ["--mt-start=detail", "--mt-detail-item=movie-013"]
        app.launch()
        XCTAssertTrue(app.buttons["detail-play"].waitForExistence(timeout: 20), "Detail did not open")
        // The start hook lands with focus on the tab bar; a viewer presses Down.
        let play = move(.down, max: 6) { $0 == "detail-play" }
        XCTAssertEqual(play, "detail-play", "never reached Play (focus \(play))")

        // tvOS reports no focus identity for a Menu, so the pill is found by
        // the text it shows rather than by what holds focus.
        func pill(_ text: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
        }
        XCTAssertTrue(pill("2D").waitForExistence(timeout: 10), "a two-version title should show the 2D Version pill")
        snapshot("version-menu-2d")

        press(.right, settle: 1)
        snapshot("after-right")
        press(.select, settle: 1.5)
        snapshot("version-menu-open")
        press(.down, settle: 0.8)
        press(.select, settle: 2)
        snapshot("version-menu-3d")
        XCTAssertTrue(pill("3D").waitForExistence(timeout: 8), "after picking 3D the pill should read 3D")
        XCTAssertFalse(pill("2D").exists, "the pill should no longer read 2D")

        press(.left, settle: 1)
        XCTAssertEqual(focusedID(), "detail-play")
        startPlaybackFromFocus()
        snapshot("version-3d-playing")
    }

    /// Play from Detail, leave the player, land back on Detail's Play.
    func testBackFromPlayerRestoresDetailPlay() {
        launchToHome()
        _ = focusHomePoster()
        press(.select, settle: 1.5)
        let play = waitForFocusID { $0 == "detail-play" }
        XCTAssertEqual(play, "detail-play")
        startPlaybackFromFocus()
        snapshot("player")
        press(.menu, settle: 0.2)
        let back = waitForFocusID(timeout: 6) { $0 == "detail-play" }
        snapshot("detail-after-player")
        XCTAssertEqual(back, "detail-play", "leaving the player should restore Detail's Play")
    }

    /// Keep Watching plays on Select; leaving the player lands on that card.
    func testBackFromPlayerRestoresHomeThumb() {
        launchToHome()
        let thumb = move(.down, until: { $0.hasPrefix("home-thumb-") })
        XCTAssertTrue(thumb.hasPrefix("home-thumb-"))
        startPlaybackFromFocus()
        snapshot("player-from-thumb")
        press(.menu, settle: 0.2)
        let back = waitForFocusID(timeout: 6) { $0 == thumb }
        snapshot("home-after-player")
        XCTAssertEqual(back, thumb, "leaving the player should restore the Keep Watching card")
    }

    /// Browse → a genre chip → its grid → Menu lands back on that chip.
    func testBackFromGridRestoresBrowseChip() {
        launchToHome()
        goToTab("Browse")
        press(.down, settle: 1)
        press(.down, settle: 1)
        press(.right, 2)
        let chip = focused.label
        snapshot("browse-chip-\(chip)")
        press(.select, settle: 2)
        let inGrid = waitForFocusID(timeout: 10) { $0.hasPrefix("grid-poster-") }
        XCTAssertTrue(inGrid.hasPrefix("grid-poster-"), "chip \(chip) did not open a grid (at \(inGrid))")
        press(.menu, settle: 1.5)
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline, focused.label != chip { Thread.sleep(forTimeInterval: 0.3) }
        snapshot("browse-after-back")
        XCTAssertEqual(focused.label, chip, "Menu from the grid should land on the chip that opened it")
    }

    /// Menu on a tab's root content goes up to the tab bar, not out of the app.
    func testMenuAtTabRootGoesToTabBar() {
        launchToHome()
        goToTab("Browse")
        press(.down, settle: 1)
        XCTAssertFalse(focused.label == "Browse", "Down should leave the tab bar")
        press(.menu, settle: 1.5)
        XCTAssertEqual(app.state, .runningForeground, "Menu at a tab root must not leave the app")
        XCTAssertEqual(focused.label, "Browse", "Menu at a tab root should focus the tab bar")
    }

    /// Search → type → a result → Detail → Menu lands back on that result.
    func testBackFromDetailRestoresSearchResult() {
        // Seeded, not typed: XCUITest text entry into the tvOS keyboard is flaky.
        app.launchArguments.append("--mt-search-query=Rocket")
        launchToHome()
        goToTab("Search")
        press(.down, settle: 2)
        // Results replace the empty state after the 300 ms debounce.
        let result = move(.down, max: 10, until: { $0.hasPrefix("search-result-") })
        snapshot("search-results")
        XCTAssertTrue(result.hasPrefix("search-result-"), "no search result to focus (at \(result))")
        press(.select, settle: 1.5)
        XCTAssertTrue(app.buttons["detail-play"].waitForExistence(timeout: 5), "Select on a result did not open Detail")
        snapshot("search-detail")
        press(.menu, settle: 1.5)
        // The system search controller claims focus for its keyboard
        // a moment after the pop; Search re-asserts the opened card.
        let back = waitForFocusID { $0 == result }
        snapshot("search-after-back")
        XCTAssertEqual(back, result, "Menu from Detail should restore the search result")
    }

    /// Saved with no downloads: the tab opens, and Menu goes back to the tab
    /// bar rather than out of the app.
    func testSavedTabWithNoDownloadsKeepsMenuInApp() {
        launchToHome()
        goToTab("Saved")
        press(.down, settle: 1)
        snapshot("saved-empty")
        press(.menu, settle: 1.5)
        XCTAssertEqual(app.state, .runningForeground, "Menu on Saved must not leave the app")
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, focused.label != "Saved" { press(.menu, settle: 1) }
        XCTAssertEqual(focused.label, "Saved", "Menu on Saved should end on the tab bar")
    }

    /// Settings → Change Picture → pick with the remote → Menu closes the
    /// picker without leaving Settings.
    func testAvatarPickerPicksAndMenuCloses() {
        app.launchArguments += ["--mt-start=settings"]
        app.launch()
        let first = waitForFocus(timeout: 20, "settings ready") { !$0.isEmpty }
        XCTAssertFalse(first.isEmpty, "nothing focused on Settings")
        snapshot("avatar-settings-start")
        // Settings opens locked (the gate's keypad); the Profile panel stays
        // usable without the grown-up check.
        // Out of the tab bar onto the keypad, across to its left edge, then
        // up: the panel sits above-left of the keys.
        press(.down, settle: 0.8)
        press(.left, 5)
        let change = move(.up, max: 6) { $0 == "settings-change-picture" }
        XCTAssertEqual(change, "settings-change-picture", "never reached Change Picture (at \(change))")
        press(.select, settle: 1.5)

        let picker = app.descendants(matching: .any)["avatar-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6), "the picker did not open")
        let tile = move(.down, max: 4) { $0.hasPrefix("avatar-animals.") }
        XCTAssertTrue(tile.hasPrefix("avatar-animals."), "focus never reached a tile (at \(tile))")
        press(.right, settle: 0.8)
        let picked = focusedID()
        press(.select, settle: 1.5)
        XCTAssertTrue(app.buttons[picked].isSelected, "\(picked) is not marked as the pick")
        snapshot("avatar-picker-picked")

        // Down to an image collection, so the art itself is on the shot.
        let art = move(.down, max: 30) { $0.hasPrefix("avatar-storybook.") }
        XCTAssertTrue(art.hasPrefix("avatar-storybook."), "never reached Storybook (at \(art))")
        snapshot("avatar-picker-storybook")

        press(.menu, settle: 1.5)
        XCTAssertFalse(picker.exists, "Menu should close the picker")
        XCTAssertEqual(app.state, .runningForeground, "Menu must not leave the app")
        snapshot("avatar-picker-closed")
    }

    /// The 3D store opens over Home and Menu leaves it back to Home.
    func testMenuLeavesTheStoreToHome() {
        app.launchArguments += ["--mt-start=store", "--mt-store-seed=7"]
        // Leave nothing running for the next test (see the Menu note below).
        addTeardownBlock { [app] in app?.terminate() }
        app.launch()
        let scene = app.descendants(matching: .any)["store-scene"]
        XCTAssertTrue(scene.waitForExistence(timeout: 20), "the store did not open")
        Thread.sleep(forTimeInterval: 2)
        snapshot("store")
        // The store captures the remote through GameController; XCUIRemote
        // in the simulator does not appear to drive GCController, so Menu
        // never reaches the store here. That needs checking by hand on an
        // Apple TV.
        XCTExpectFailure("XCUIRemote Menu does not reach the store's GameController capture")
        press(.menu, settle: 2)
        // In the simulator the store's first Menu often arrives at PineBoard
        // as an unhandled Menu, which sends the whole app to the tvOS Home
        // screen. A backgrounded app still answers `scene.exists`, so check
        // the app is still in front before a second press. A second Menu on
        // the Home screen starts the screen saver, and the next test's app
        // then launches behind it: black, with nothing focused. That was
        // the "load flake" in testSavedTabWithNoDownloadsKeepsMenuInApp.
        if app.state == .runningForeground, scene.exists {
            press(.menu, settle: 2)   // first Menu may only close shelf browsing
        }
        snapshot("after-store")
        XCTAssertEqual(app.state, .runningForeground, "leaving the store must not leave the app")
        XCTAssertFalse(scene.exists, "Menu should leave the store")
        let home = waitForFocus(timeout: 8, "home focus") { !$0.isEmpty }
        XCTAssertFalse(home.isEmpty, "nothing focused on Home after leaving the store")
    }
}
