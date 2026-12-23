import XCTest

/// The 16 app's Version menu on a title stored as several files, against the
/// mock server's two-version movie ("Moonbase Bakery": 2D and 3D). Reached
/// the way a kid would: Search, type, tap the card. Skipped unless
/// TEST_RUNNER_MT_MOCK_URL is set.
final class VersionMenuUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
            .firstMatch
    }

    func testVersionMenuOffersTwoDAndThreeDAndRemembersTheChoice() throws {
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"] else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to run mock checks")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--mt-reset", "--mt-demo-server=\(mock)", "--mt-start=search"]
        app.launch()

        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 25), "search field")
        field.tap()
        field.typeText("moon")

        let card = app.buttons["Moonbase Bakery"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "search finds the two-version movie")
        card.tap()

        // Starts on the primary version.
        let menu = app.descendants(matching: .any).matching(identifier: "detail-version").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15), "a two-version title shows the Version menu")
        XCTAssertEqual(menu.label, "Version, 2D")
        shot(app, "version-2d")

        menu.tap()
        let threeD = element(app, label: "3D")
        XCTAssertTrue(threeD.waitForExistence(timeout: 5), "menu lists 3D")
        shot(app, "version-menu-open")
        threeD.tap()

        let reads3D = NSPredicate(format: "label == 'Version, 3D'")
        expectation(for: reads3D, evaluatedWith: menu)
        waitForExpectations(timeout: 8)
        shot(app, "version-3d")
    }
}
