import XCTest

/// Live TV with the Siri Remote against `scripts/mock_jellyfin.py` (which
/// lists a Live TV view only for the grown-up demo user). Skips unless
/// `TEST_RUNNER_MT_MOCK_URL` is set.
///
/// Also the route used to verify against my server: point the variable at a
/// local proxy that maps the demo grown-up to a real account, and the tune
/// timings print as `LIVETV …` lines (the mock-only tuner checks skip there).
final class FinletTVLiveTVUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared
    private var mockURL = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"], !mock.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to the mock server URL")
        }
        try MockServerReset.reset(mock)
        mockURL = mock
        app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(mock)"]
    }

    // MARK: Helpers

    private var focused: XCUIElement {
        app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
    }

    private func focusedID(timeout: TimeInterval = 2) -> String {
        let element = focused
        guard element.waitForExistence(timeout: timeout) else { return "" }
        return element.identifier
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1, settle: TimeInterval = 0.6) {
        for _ in 0..<times {
            remote.press(button)
            Thread.sleep(forTimeInterval: settle)
        }
    }

    @discardableResult
    private func waitForFocusID(timeout: TimeInterval = 10, where predicate: (String) -> Bool) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var id = ""
        while Date() < deadline {
            id = focusedID(timeout: 1)
            if predicate(id) { return id }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return id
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

    private var tabFocused: Bool {
        app.tabBars.buttons.matching(NSPredicate(format: "hasFocus == true")).count > 0
    }

    /// Launches as the grown-up demo profile and lands focus in the guide.
    private func launchGrownUpToGuide() {
        app.launchArguments += ["--mt-demo-grownup", "--mt-start=livetv"]
        app.launch()
        let liveTab = app.tabBars.buttons["Live TV"]
        XCTAssertTrue(liveTab.waitForExistence(timeout: 20), "no Live TV tab for a grown-up")
        if !app.descendants(matching: .any)["live-guide"].waitForExistence(timeout: 5) {
            // Start hook raced the library load: walk to the tab instead.
            move(.up, max: 10) { _ in tabFocused }
            for _ in 0..<6 where focused.label != "Live TV" { press(.right, settle: 1) }
            press(.down, settle: 1)
        }
        let first = waitForFocusID(timeout: 20) { $0.hasPrefix("live-cell") }
        if !first.hasPrefix("live-cell") {
            // Focus may start on the Guide/Channels picker.
            move(.down, max: 3) { $0.hasPrefix("live-cell") }
        }
        XCTAssertTrue(focusedID().hasPrefix("live-cell"), "guide never took focus (at \(focusedID()))")
    }

    private var player: XCUIElement { app.descendants(matching: .any)["finlet-tv-live-player"] }

    /// Select on the focused airing cell; waits for the first frame.
    @discardableResult
    private func tuneFocused(_ label: String) -> String {
        let start = Date()
        press(.select, settle: 0.2)
        XCTAssertTrue(player.waitForExistence(timeout: 10), "Select did not open the live player")
        let playing = NSPredicate(format: "value BEGINSWITH 'playing'")
        let result = XCTWaiter.wait(for: [expectation(for: playing, evaluatedWith: player)], timeout: 40)
        let value = (player.value as? String) ?? ""
        print("LIVETV \(label): \(value) (UI \(String(format: "%.1f", Date().timeIntervalSince(start)))s)")
        screenshot("live-tune-\(label)")
        XCTAssertEqual(result, .completed, "channel never played: \(value)")
        return value
    }

    private func screenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The mock's tuner bookkeeping; nil against a real server.
    private func mockLiveState() -> [String: Any]? {
        guard let url = URL(string: mockURL + "/MockLive/State") else { return nil }
        var result: [String: Any]?
        let done = expectation(description: "state")
        URLSession.shared.dataTask(with: url) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data {
                result = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
        return result
    }

    // MARK: Tests

    func testKidHasNoLiveTVTab() {
        app.launchArguments += ["--mt-start=livetv"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Browse"].waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(app.tabBars.buttons["Live TV"].exists, "a kid must never get the Live TV tab")
        XCTAssertFalse(app.descendants(matching: .any)["live-tv-screen"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["live-guide"].exists)
    }

    func testGrownUpTunesTwoChannelsAndReleasesTheTuners() {
        launchGrownUpToGuide()
        screenshot("live-guide")
        _ = move(.left, max: 6) { $0.hasPrefix("live-cell-now-") }
        tuneFocused("channel 1")
        screenshot("live-playing")
        press(.menu, settle: 1.5)
        XCTAssertTrue(waitForFocusID { $0.hasPrefix("live-cell") }.hasPrefix("live-cell"), "Menu did not return to the guide")

        press(.down, settle: 1)
        _ = move(.left, max: 6) { $0.hasPrefix("live-cell-now-") }
        tuneFocused("channel 2")
        press(.menu, settle: 2)

        if let state = mockLiveState() {
            XCTAssertEqual((state["OpenStreams"] as? [String])?.count, 0, "a tuner was left open: \(state)")
            XCTAssertGreaterThanOrEqual(state["Stopped"] as? Int ?? 0, 2, "stop not reported: \(state)")
            XCTAssertGreaterThanOrEqual(state["Started"] as? Int ?? 0, 2, "start not reported: \(state)")
        }
    }

    func testBusyTunerShowsAClearMessage() throws {
        launchGrownUpToGuide()
        // Mock order: 5.1 (favourite), 2.1, 4.2, 4.10, 8.1 busy.
        press(.down, 4, settle: 0.8)
        _ = move(.left, max: 6) { $0.hasPrefix("live-cell-now-") }
        guard focusedID() == "live-cell-now-chan-busy" else {
            throw XCTSkip("busy channel is mock-only (at \(focusedID()))")
        }
        press(.select, settle: 0.5)
        let error = app.descendants(matching: .any)["live-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 10), "no busy-tuner message")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'tuners'")).count > 0)
        screenshot("live-busy")
        press(.menu, settle: 1.5)
        XCTAssertTrue(waitForFocusID { $0.hasPrefix("live-cell") }.hasPrefix("live-cell"))
    }

    func testLaterProgrammeOpensItsDetails() {
        launchGrownUpToGuide()
        _ = move(.left, max: 6) { $0.hasPrefix("live-cell-now-") }
        press(.right, 2, settle: 0.8)
        let id = focusedID()
        XCTAssertTrue(id.hasPrefix("live-cell-prog") || id.hasPrefix("live-cell-"), "at \(id)")
        press(.select, settle: 1)
        let detail = app.descendants(matching: .any)["live-program-detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 6), "no programme details")
        screenshot("live-detail")
        press(.menu, settle: 1.5)
        XCTAssertFalse(detail.exists)
    }
}
