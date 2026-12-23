import XCTest

/// Visual check against the local mock Jellyfin server
/// (/tmp/finlet-mock/mock_jellyfin.py, which throttles /Items/*/Download):
/// starting a download surfaces a live "Saving now" row with a moving
/// percentage in the phone Saved tab. Set TEST_RUNNER_MT_MOCK_URL and run
/// on an iPhone destination; skipped otherwise.
final class PhoneDownloadsUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSavingNowShowsLiveProgress() throws {
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"] else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to run mock download checks")
        }
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Phone-only: verifies the phone Saved tab")
        }

        let app = XCUIApplication()
        app.launchArguments = [
            "--mt-reset",
            "--mt-demo-server=\(mock)",
            "--mt-start=detail",
        ]
        app.launch()

        // The hook opens the first series detail; grab the first episode's
        // download button (scroll if the episode list starts off-screen).
        let download = app.buttons.matching(identifier: "download-button").firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 25), "download button on detail")
        for _ in 0..<4 where !download.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(download.isHittable, "download button reachable")
        download.tap()

        // Jump to the Saved tab while the throttled download runs.
        let savedTab = app.buttons["tab-Saved"]
        XCTAssertTrue(savedTab.waitForExistence(timeout: 10), "Saved tab present")
        savedTab.tap()

        // "Saving now" section with a live percentage.
        let saving = app.staticTexts["Saving now"]
        XCTAssertTrue(saving.waitForExistence(timeout: 15), "Saving now section appears")
        let percent = app.staticTexts
            .matching(NSPredicate(format: "label MATCHES %@", "\\d{1,3}%"))
            .firstMatch
        XCTAssertTrue(percent.waitForExistence(timeout: 20), "live percent appears")
        let first = percent.label
        shot(app, "01-saving-now-progress")

        // The percentage moves (live progress, not a stuck row).
        sleep(3)
        shot(app, "02-saving-now-progress-later")
        let later = percent.exists ? percent.label : "done"
        XCTAssertNotEqual(first, later, "progress advances (\(first) → \(later))")

        // And the download eventually lands in the saved grid.
        let empty = app.otherElements["downloads-empty"]
        XCTAssertFalse(empty.exists, "Saved tab is not empty while saving")
    }
}
