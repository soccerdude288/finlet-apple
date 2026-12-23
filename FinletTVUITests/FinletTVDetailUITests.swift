import XCTest

/// Detail focus flows against `scripts/mock_jellyfin.py`.
/// Skips unless `TEST_RUNNER_MT_MOCK_URL` is set.
final class FinletTVDetailUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"], !mock.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to the mock server URL")
        }
        try MockServerReset.reset(mock)
        app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(mock)", "--mt-start=detail"]
    }

    private func focusedID(timeout: TimeInterval = 2) -> String {
        let element = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        guard element.waitForExistence(timeout: timeout) else { return "" }
        return element.identifier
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

    private func press(_ button: XCUIRemote.Button, settle: TimeInterval = 0.8) {
        remote.press(button)
        Thread.sleep(forTimeInterval: settle)
    }

    private func open(_ itemID: String, grownUp: Bool = false) {
        app.launchArguments.append("--mt-detail-item=\(itemID)")
        if grownUp { app.launchArguments.append("--mt-demo-grownup") }
        app.launch()
    }

    /// A series opens with focus on Play — never on Save all — and
    /// stays there once the episodes land. Down from Play lands on
    /// the episode Play would start.
    func testSeriesOpensOnPlayAndDownReachesTheResumeEpisode() {
        open("series-1")
        let first = waitForFocusID(timeout: 20) { !$0.isEmpty }
        XCTAssertEqual(first, "detail-play", "series Detail opened focused on \(first)")
        XCTAssertTrue(app.descendants(matching: .any)["detail-episode-ep-101"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focusedID(), "detail-play", "focus moved off Play when the episodes landed")
        XCTAssertTrue(app.buttons["detail-play"].label.hasPrefix("Play S1 E1"), app.buttons["detail-play"].label)

        press(.down)
        let down = waitForFocusID { $0.hasPrefix("detail-episode-") || $0.hasPrefix("detail-season-") }
        XCTAssertEqual(down, "detail-episode-ep-101")
    }

    /// Save all on a series asks before queuing anything.
    func testSaveAllOnASeriesAsksFirst() {
        open("series-1", grownUp: true)
        XCTAssertEqual(waitForFocusID(timeout: 20) { !$0.isEmpty }, "detail-play")
        // series-1 has no Start Over (its 3 s position is under the
        // player's floor) and no trailer on the simulator, so Save is the
        // next button. tvOS doesn't expose a focused Menu's identifier to
        // XCUI, so check we left Play and didn't reach Favorite.
        press(.right)
        let onSave = focusedID()
        XCTAssertNotEqual(onSave, "detail-play")
        XCTAssertNotEqual(onSave, "detail-favorite")
        press(.select, settle: 1.2)
        // The quality menu; pick its first entry.
        press(.select, settle: 1.2)
        let confirm = app.buttons["detail-save-all-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Save all queued without a confirmation")
        // Cancel is the default: a second stray Select backs out.
        let onAlert = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        XCTAssertEqual(onAlert.label, "Cancel", "the confirmation opened focused on \(onAlert.label)")
        press(.select, settle: 1.2)
        XCTAssertFalse(confirm.exists)
        XCTAssertFalse(app.buttons["detail-save"].label.contains("%"), "a download started after Cancel")
    }

    /// A server trailer shows a Trailer button for a kid too; the
    /// YouTube route never does. A kid has no cast row.
    func testKidGetsTheLocalTrailerButNoYouTubeAndNoCast() {
        open("movie-001")
        XCTAssertEqual(waitForFocusID(timeout: 20) { !$0.isEmpty }, "detail-play")
        XCTAssertTrue(app.buttons["detail-trailer"].waitForExistence(timeout: 10), "no local Trailer button")
        XCTAssertFalse(app.buttons["detail-trailer-youtube"].exists)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'detail-person-'")).firstMatch.exists)
    }

    /// A movie with progress reads "Resume" and offers Start Over.
    func testMovieWithProgressOffersStartOver() {
        open("movie-003", grownUp: true)
        XCTAssertEqual(waitForFocusID(timeout: 20) { !$0.isEmpty }, "detail-play")
        XCTAssertTrue(app.buttons["detail-start-over"].waitForExistence(timeout: 10), "no Start Over")
        XCTAssertTrue(app.buttons["detail-play"].label.hasPrefix("Resume "), app.buttons["detail-play"].label)
    }

    /// A grown-up's cast tile is a button that opens the person page.
    func testGrownUpCastTileOpensThePersonPage() {
        open("movie-001", grownUp: true)
        XCTAssertEqual(waitForFocusID(timeout: 20) { !$0.isEmpty }, "detail-play")
        var id = focusedID()
        for _ in 0..<10 where !id.hasPrefix("detail-person-") {
            press(.down)
            id = focusedID()
        }
        XCTAssertTrue(id.hasPrefix("detail-person-"), "never reached the cast row (at \(id))")
        let castName = app.descendants(matching: .any)[id].label
        press(.select, settle: 2)
        // The person page is FinletTVDiscoveryScreen, whose grid
        // cells are `grid-poster-<item id>`; the mock credits every person
        // on every movie and episode, so it must list titles.
        XCTAssertTrue(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'grid-poster-'")).firstMatch
                .waitForExistence(timeout: 10),
            "person page showed no titles"
        )
        let poster = waitForFocusID { $0.hasPrefix("grid-poster-") }
        XCTAssertTrue(poster.hasPrefix("grid-poster-"), "focus did not land on a title (at \(poster))")
        // The tile reads "Name, Role"; the page header starts with the name.
        let name = castName.components(separatedBy: ",")[0]
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(
                format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'detail-')", name
            )).firstMatch.exists,
            "the person page should name \(name)"
        )
        press(.menu, settle: 1.5)
        XCTAssertEqual(waitForFocusID { $0 == id }, id, "Menu should land back on the cast tile")
    }
}
