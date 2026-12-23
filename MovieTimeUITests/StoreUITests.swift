import XCTest

/// Rental-store checks against the local mock Jellyfin server
/// (scripts/mock_jellyfin.py). Set TEST_RUNNER_MT_MOCK_URL (e.g.
/// http://127.0.0.1:8096) to run; skipped otherwise.
///
/// Covers entering, exiting, the opt-in gating around the toggle and card,
/// and walking to a box and opening it.
final class StoreUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func mockURL() throws -> String {
        guard let mock = ProcessInfo.processInfo.environment["MT_MOCK_URL"] else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to run rental-store checks")
        }
        return mock
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Case 1 — smoke: the hook opts in and enters; the store owns the
    /// screen; the exit button returns to the shell.
    func testEnterAndExitViaHook() throws {
        let mock = try mockURL()
        let app = XCUIApplication()
        app.launchArguments = [
            "--mt-reset",
            "--mt-demo-server=\(mock)",
            "--mt-start=store",
        ]
        app.launch()

        let scene = app.descendants(matching: .any)["store-scene"].firstMatch
        XCTAssertTrue(scene.waitForExistence(timeout: 15), "store overlay mounts")
        shot(app, "01-store-placeholder")

        let exit = app.buttons["store-exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 5), "exit control present")
        exit.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["home-rental-store"].firstMatch
                .waitForExistence(timeout: 10),
            "back on Home, with the entry card present (toggle stayed on)"
        )
        shot(app, "02-home-after-exit")
    }

    /// Case 2 — opt-in flow: toggle OFF → no Home card; enable in Settings
    /// (Experiments) → card appears → card enters the store.
    func testOptInToggleRevealsHomeCard() throws {
        let mock = try mockURL()
        let app = XCUIApplication()
        // Grown-up demo profile: Settings on the kid profile sits behind
        // the parent gate, which is not this test's subject. A cold launch
        // NEVER silently restores a grown-up session (AppStore.bootstrap
        // rule), so sign in through the picker like a real parent — the
        // mock accepts any non-empty password for Alex.
        app.launchArguments = [
            "--mt-reset",
            "--mt-demo-server=\(mock)",
            "--mt-demo-grownup",
        ]
        app.launch()

        let alex = app.buttons["Alex, grown-up profile"].firstMatch
        XCTAssertTrue(alex.waitForExistence(timeout: 15), "picker shows the parent")
        alex.tap()
        let password = app.secureTextFields.firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 10), "password gate raised")
        password.tap()
        password.typeText("demo-pass")
        app.buttons["Unlock"].firstMatch.tap()
        // A fresh grown-up password sign-in offers parent-PIN setup; decline.
        let notNow = app.buttons["pin-setup-not-now"]
        if notNow.waitForExistence(timeout: 8) { notNow.tap() }

        let card = app.descendants(matching: .any)["home-rental-store"].firstMatch
        XCTAssertTrue(app.buttons["rail-Home"].waitForExistence(timeout: 15), "home reached")
        XCTAssertFalse(card.exists, "no store entry before opt-in")

        // Experiments toggle lives in Settings (iPad rail id is stable).
        app.buttons["rail-Settings"].tap()
        let row = app.descendants(matching: .any)["experiments-rental-store"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Experiments row present")
        // The section sits below the fold. The row EXISTS while off-screen
        // (the settings VStack isn't lazy), but a coordinate tap on an
        // off-screen frame is a silent no-op — scroll until hittable.
        for _ in 0..<8 where !row.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(row.isHittable, "Experiments row scrolled on-screen")
        // The row is one combined a11y element; the switch sits at its
        // trailing edge — tap there, not the (inert) row center.
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        shot(app, "03-experiments-toggle-on")

        app.buttons["rail-Home"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10), "entry card appears after opt-in")
        card.tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["store-scene"].firstMatch
                .waitForExistence(timeout: 10),
            "card enters the store"
        )
    }

    /// Case 4 — the walkable slice: step forward until a box highlights,
    /// take it, land on the real DetailScreen, come back, and find the SAME
    /// box still highlighted — proving the parked pose (and gaze) restored.
    func testWalkSelectDetailAndPoseRestore() throws {
        let mock = try mockURL()
        let app = XCUIApplication()
        app.launchArguments = [
            "--mt-reset",
            "--mt-demo-server=\(mock)",
            "--mt-start=store",
        ]
        app.launch()

        XCTAssertTrue(
            app.descendants(matching: .any)["store-scene"].firstMatch
                .waitForExistence(timeout: 20),
            "walkable store mounts"
        )

        // Walk the spawn-aligned line toward the shelves via the a11y
        // stepper until the gaze reticle catches a box.
        let select = app.buttons["store-select"]
        let forward = app.buttons["store-move-forward"]
        XCTAssertTrue(forward.waitForExistence(timeout: 10), "a11y walker present")
        var steps = 0
        while !select.exists && steps < 16 {
            forward.tap()
            steps += 1
        }
        XCTAssertTrue(select.waitForExistence(timeout: 5), "a box highlights on the walk-in line")
        let takenLabel = select.label
        shot(app, "04-box-highlighted")

        select.tap()
        let back = app.buttons["detail-back"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "real DetailScreen opens")
        shot(app, "05-detail-from-store")
        back.tap()

        // Back from the hand-off detail returns STRAIGHT to the store —
        // same spot, same box highlighted, no Home detour.
        XCTAssertTrue(
            app.descendants(matching: .any)["store-scene"].firstMatch
                .waitForExistence(timeout: 10),
            "back returns directly into the store"
        )
        XCTAssertTrue(select.waitForExistence(timeout: 10), "highlight restored without walking")
        XCTAssertEqual(select.label, takenLabel, "same box, same spot")
        shot(app, "06-pose-restored")
    }

    /// Case 3 — persistence: the toggle survives relaunch (no --mt-reset on
    /// the second launch) and the Home card is present immediately.
    func testOptInSurvivesRelaunch() throws {
        let mock = try mockURL()
        let app = XCUIApplication()
        app.launchArguments = [
            "--mt-reset",
            "--mt-demo-server=\(mock)",
            "--mt-start=store",
        ]
        app.launch()
        XCTAssertTrue(
            app.descendants(matching: .any)["store-scene"].firstMatch
                .waitForExistence(timeout: 15),
            "first launch enters the store (and flips the toggle)"
        )

        app.terminate()
        app.launchArguments = ["--mt-demo-server=\(mock)"]
        app.launch()
        XCTAssertTrue(
            app.descendants(matching: .any)["home-rental-store"].firstMatch
                .waitForExistence(timeout: 15),
            "entry card present on relaunch without the hook"
        )
        XCTAssertFalse(
            app.descendants(matching: .any)["store-scene"].firstMatch.exists,
            "the overlay itself is session state and does NOT auto-reopen"
        )
    }
}
