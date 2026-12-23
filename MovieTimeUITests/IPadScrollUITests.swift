import XCTest

/// iPad scrolling regression check against the local mock Jellyfin server:
/// Home must scroll vertically and its card shelves horizontally, whether
/// the finger lands on a poster or on the page between them. Set
/// TEST_RUNNER_MT_MOCK_URL and run on an iPad destination; skipped otherwise.
final class IPadScrollUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchHome(start: String = "home") throws -> XCUIApplication {
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"] else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to run mock scroll checks")
        }
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("iPad-only: verifies the rail shell")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(mock)", "--mt-start=\(start)"]
        app.launch()
        if start == "home" {
            let card = app.buttons.matching(identifier: "media-card").firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 25), "Home cards load")
        }
        return app
    }

    /// A drag in the page area left of the first shelf (no card under the
    /// finger) moves Home vertically.
    func testHomeScrollsVerticallyFromThePage() throws {
        let app = try launchHome()
        let card = app.buttons.matching(identifier: "media-card").firstMatch
        let before = card.frame.minY
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        XCTAssertNotEqual(card.frame.minY, before, "Home scrolled vertically")
    }

    /// A vertical drag that starts ON a poster still scrolls the page.
    func testHomeScrollsVerticallyFromACard() throws {
        let app = try launchHome()
        let card = app.buttons.matching(identifier: "media-card").firstMatch
        let before = card.frame.minY
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: -400))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        XCTAssertNotEqual(card.frame.minY, before, "Home scrolled vertically from a card")
    }

    /// A horizontal drag on a shelf moves its cards sideways.
    func testShelfScrollsHorizontally() throws {
        let app = try launchHome()
        let cards = app.buttons.matching(identifier: "media-card")
        // The widest shelf on the mock is a library row well past Keep
        // Watching; pick a card that is on screen and not the first.
        let card = cards.element(boundBy: min(4, cards.count - 1))
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        for _ in 0..<3 where !card.isHittable { app.swipeUp() }
        let before = card.frame.minX
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: -500, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        XCTAssertNotEqual(card.frame.minX, before, "shelf scrolled horizontally")
    }

    /// Swipe-back still works: a rightward drag starting in the thin strip
    /// at the content's leading edge pops Detail.
    func testLeadingEdgeSwipePopsDetail() throws {
        let app = try launchHome(start: "detail")
        let back = app.buttons["detail-back"]
        XCTAssertTrue(back.waitForExistence(timeout: 25), "Detail opened")
        // The strip is the content's leftmost 20pt; Detail's back button
        // sits 24pt in from that edge.
        let start = back.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -14, dy: 120))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 300, dy: 0)))
        XCTAssertTrue(back.waitForNonExistence(timeout: 5), "swipe from the leading edge went back")
    }
}
