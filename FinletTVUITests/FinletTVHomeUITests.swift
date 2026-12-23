import XCTest

/// Home focus flows against `scripts/mock_jellyfin.py`:
/// launch focus on the billboard, the long-press card menu and
/// Play/Pause on a card, and the unreachable state.
/// Skips unless `TEST_RUNNER_MT_MOCK_URL` is set.
final class FinletTVHomeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared
    private var mock = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let url = ProcessInfo.processInfo.environment["MT_MOCK_URL"], !url.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to the mock server URL")
        }
        try MockServerReset.reset(url)
        mock = url
        app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(url)"]
    }

    private var focused: XCUIElement {
        app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
    }

    private func focusedID() -> String {
        let element = focused
        guard element.waitForExistence(timeout: 2) else { return "" }
        return element.identifier
    }

    @discardableResult
    private func waitForFocusID(timeout: TimeInterval = 10, where predicate: (String) -> Bool) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var id = ""
        while Date() < deadline {
            id = focusedID()
            if predicate(id) { return id }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return id
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1, settle: TimeInterval = 0.6) {
        for _ in 0..<times {
            remote.press(button)
            Thread.sleep(forTimeInterval: settle)
        }
    }

    @discardableResult
    private func move(_ button: XCUIRemote.Button, max: Int = 8, until predicate: (String) -> Bool) -> String {
        var id = focusedID()
        var tries = 0
        while !predicate(id), tries < max {
            press(button)
            id = focusedID()
            tries += 1
        }
        return id
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: Tests

    /// Launch lands on the billboard's Play, not the tab pill.
    func testLaunchFocusLandsOnHeroPlay() {
        app.launch()
        let id = waitForFocusID(timeout: 20) { $0 == "home-hero-play" }
        snapshot("home-launch")
        XCTAssertEqual(id, "home-hero-play", "launch focus should be the hero's Play")
        XCTAssertTrue(app.descendants(matching: .any)["home-hero-more"].exists)
    }

    // tvOS context-menu items are invisible to XCUIElement queries (the same
    // is true of `Menu` on the iOS simulator), so these
    // tests drive the menu with the remote and check what it did.

    /// Long-press on a grown-up's Continue Watching card opens
    /// the menu instead of playing, and Remove takes the card off the row
    /// through the server (the mock), which is then put back.
    func testLongPressRemoveFromContinueWatching() throws {
        app.launchArguments.append("--mt-demo-grownup")
        app.launch()
        waitForFocusID(timeout: 20) { $0 == "home-hero-play" }
        let thumb = move(.down, until: { $0.hasPrefix("home-thumb-") })
        XCTAssertTrue(thumb.hasPrefix("home-thumb-"), "never reached Continue Watching (at \(thumb))")
        let itemID = String(thumb.dropFirst("home-thumb-".count))
        let saved = try userData(itemID)

        remote.press(.select, forDuration: 1.6)
        Thread.sleep(forTimeInterval: 1.2)
        snapshot("grownup-card-menu")
        XCTAssertFalse(app.descendants(matching: .any)["finlet-tv-player"].exists, "long-press must not play")
        // Go to Show, Play from Beginning, Mark as Watched, Remove.
        press(.down, 3)
        press(.select, settle: 1.5)

        let card = app.descendants(matching: .any)[thumb]
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: card)
        waitForExpectations(timeout: 10)
        let after = try userData(itemID)
        XCTAssertEqual(after["PlaybackPositionTicks"] as? Int, 0, "the server's position was reset")
        XCTAssertEqual(after["Played"] as? Bool, saved["Played"] as? Bool, "played state untouched")

        try restore(itemID, from: saved)
    }

    /// A kid's menu is Go to Show and Play from Beginning only; Go
    /// to Show opens the series.
    func testKidCardMenuGoesToShow() {
        app.launch()
        waitForFocusID(timeout: 20) { $0 == "home-hero-play" }
        let thumb = move(.down, until: { $0.hasPrefix("home-thumb-ep-") })
        XCTAssertTrue(thumb.hasPrefix("home-thumb-ep-"), "no episode in Continue Watching (at \(thumb))")
        remote.press(.select, forDuration: 1.6)
        Thread.sleep(forTimeInterval: 1.2)
        snapshot("kid-card-menu")
        XCTAssertFalse(app.descendants(matching: .any)["finlet-tv-player"].exists, "long-press must not play")
        press(.select, settle: 2)
        let detail = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'detail-'")).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10), "Go to Show should open the series")
        XCTAssertFalse(app.descendants(matching: .any)["home-hero-play"].isHittable, "Detail is on top")
        press(.menu, settle: 1.5)
        XCTAssertEqual(waitForFocusID(timeout: 8) { $0 == thumb }, thumb, "back lands on the card")
    }

    // MARK: Mock helpers (UI tests only ever point at the mock)

    private func userData(_ itemID: String) throws -> [String: Any] {
        let url = URL(string: "\(mock)/UserItems/\(itemID)/UserData")!
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func restore(_ itemID: String, from saved: [String: Any]) throws {
        var request = URLRequest(url: URL(string: "\(mock)/UserItems/\(itemID)/UserData")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["PlaybackPositionTicks": saved["PlaybackPositionTicks"] ?? 0]
        if let last = saved["LastPlayedDate"] { body["LastPlayedDate"] = last }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let done = expectation(description: "restored")
        URLSession.shared.dataTask(with: request) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 5)
    }

    /// Play/Pause on a poster plays it; Select still opens Detail.
    func testPlayPauseOnAPosterPlays() {
        app.launch()
        waitForFocusID(timeout: 20) { $0 == "home-hero-play" }
        let poster = move(.down, until: { $0.hasPrefix("home-poster-") })
        XCTAssertTrue(poster.hasPrefix("home-poster-"), "never reached a poster (at \(poster))")
        press(.playPause, settle: 0.2)
        let player = app.descendants(matching: .any)["finlet-tv-player"]
        XCTAssertTrue(player.waitForExistence(timeout: 12), "Play/Pause on a poster should start playback")
        Thread.sleep(forTimeInterval: 2)
        press(.menu, settle: 0.2)
        XCTAssertEqual(waitForFocusID(timeout: 8) { $0 == poster }, poster, "leaving the player lands on the poster")
    }

    /// A server that doesn't answer is named, and focus lands on
    /// Try Again with Change Server beside it.
    func testUnreachableServerNamesItAndFocusesTryAgain() {
        // Port 9 (discard) refuses the connection at once.
        app.launchArguments = ["--mt-reset", "--mt-demo-server=http://127.0.0.1:9"]
        app.launch()
        let id = waitForFocusID(timeout: 30) { $0 == "home-try-again" }
        snapshot("home-unreachable")
        XCTAssertEqual(id, "home-try-again", "focus should land on Try Again")
        XCTAssertTrue(app.descendants(matching: .any)["home-change-server"].exists)
        let named = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Living Room Server")).firstMatch
        XCTAssertTrue(named.exists, "the panel names the server")
    }
}
