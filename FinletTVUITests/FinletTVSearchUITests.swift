import XCTest

/// Kid and grown-up Search, person pages and the Grid's A–Z rail, against
/// `scripts/mock_jellyfin.py`. Skips unless `TEST_RUNNER_MT_MOCK_URL` is set.
/// The demo session is the kid "Maya" unless `--mt-demo-grownup` is passed.
final class FinletTVSearchUITests: XCTestCase {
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

    @discardableResult
    private func waitForFocusID(timeout: TimeInterval = 8, where predicate: (String) -> Bool) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var id = ""
        while Date() < deadline {
            id = focusedID(timeout: 1)
            if predicate(id) { return id }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return id
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launchToHome() {
        app.launch()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, focused.label.isEmpty { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertFalse(focused.label.isEmpty, "nothing focused after launch")
    }

    private func goToTab(_ title: String) {
        move(.up, max: 10) { _ in app.tabBars.buttons.matching(NSPredicate(format: "hasFocus == true")).count > 0 }
        for _ in 0..<6 where focused.label != title {
            let tabs = ["Home", "Browse", "Live TV", "Search", "Saved", "Settings"]
            let here = tabs.firstIndex(of: focused.label) ?? 0
            let there = tabs.firstIndex(of: title) ?? 0
            press(there > here ? .right : .left, settle: 1)
        }
        XCTAssertEqual(focused.label, title)
    }

    // MARK: Kid search

    /// A misspelled, partial query still finds the title, as a large poster.
    func testKidSearchForgivesMisspelling() {
        // "Rocket Pups", typed badly. Seeded: tvOS keyboard entry is flaky in XCUITest.
        app.launchArguments.append("--mt-search-query=rockit pup")
        launchToHome()
        goToTab("Search")
        press(.down, settle: 2)
        let result = move(.down, max: 10, until: { $0.hasPrefix("search-result-") })
        snapshot("kid-search-misspelled")
        XCTAssertEqual(result, "search-result-movie-001", "the misspelled query should reach Rocket Pups")
        XCTAssertFalse(app.staticTexts["People"].exists, "a kid never sees a People group")
    }

    /// Before typing, a kid gets picture suggestions to pick from.
    func testKidSearchShowsSuggestionsBeforeTyping() {
        launchToHome()
        goToTab("Search")
        press(.down, settle: 2)
        let pick = move(.down, max: 10, until: { $0.hasPrefix("kid-") || $0.hasPrefix("search-tile-") })
        snapshot("kid-search-empty")
        XCTAssertTrue(pick.hasPrefix("kid-") || pick.hasPrefix("search-tile-"), "no suggestion to focus (at \(pick))")
    }

    // MARK: Grown-up search

    /// People are a group of their own, and a person opens their page.
    func testGrownUpPersonResultOpensPersonPage() {
        app.launchArguments += ["--mt-demo-grownup", "--mt-search-query=Milo"]
        launchToHome()
        goToTab("Search")
        press(.down, settle: 2)
        let person = move(.down, max: 10, until: { $0.hasPrefix("search-person-") })
        snapshot("grownup-search-people")
        XCTAssertEqual(person, "search-person-person-milo", "Milo Finch should be under People")
        press(.select, settle: 1.5)
        let poster = waitForFocusID(timeout: 10) { $0.hasPrefix("grid-poster-") }
        snapshot("person-page")
        XCTAssertTrue(poster.hasPrefix("grid-poster-"), "the person page should list titles (at \(poster))")
        XCTAssertTrue(app.staticTexts["Milo Finch"].exists, "the person page names the person")
        press(.menu, settle: 1.5)
        let back = waitForFocusID { $0 == person }
        XCTAssertEqual(back, person, "Menu from the person page should restore the person card")
    }

    // MARK: Grid A–Z

    /// Right off the last column reaches the letter rail; Select jumps.
    func testGridLetterRailJumps() {
        launchToHome()
        goToTab("Browse")
        press(.down, settle: 1)
        press(.select, settle: 2)
        let first = waitForFocusID(timeout: 10) { $0.hasPrefix("grid-poster-") }
        XCTAssertTrue(first.hasPrefix("grid-poster-"), "Browse tile did not open a grid (at \(first))")
        let letter = move(.right, max: 8, until: { $0.hasPrefix("grid-letter-") })
        XCTAssertTrue(letter.hasPrefix("grid-letter-"), "no letter rail right of the grid (at \(letter))")
        press(.down, 3)
        let target = focusedID()
        press(.select, settle: 1.5)
        let landed = waitForFocusID { $0.hasPrefix("grid-poster-") }
        snapshot("grid-after-jump-\(target)")
        XCTAssertTrue(landed.hasPrefix("grid-poster-"), "Select on \(target) should land on a poster (at \(landed))")
        XCTAssertNotEqual(landed, first, "the jump should move down the grid")
    }
}
