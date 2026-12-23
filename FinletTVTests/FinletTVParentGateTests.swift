import XCTest
@testable import FinletTV

// MARK: - Parent gate
// FinletTVParentGate is presentation only: Method chooses PIN vs math,
// AppStore judges. usesPIN itself is private inside the View — pinned here
// via the store contracts the gate calls, plus the static lockout formatter
// and the settings-tab relock rule.

final class FinletTVParentGateLockoutTextTests: XCTestCase {

    func testLockoutTextIsMinutesAndPaddedSeconds() {
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 0), "0:00")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 5), "0:05")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 59), "0:59")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 60), "1:00")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 61), "1:01")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 300), "5:00")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 900), "15:00")
    }

    func testPartialSecondsRoundUpSoTheCountdownNeverLies() {
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 0.3), "0:01")
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: 59.2), "1:00")
    }

    func testNegativeRemainingClampsToZero() {
        XCTAssertEqual(FinletTVParentGate.lockoutText(remaining: -10), "0:00")
    }
}

@MainActor
final class FinletTVParentGateStoreTests: XCTestCase {

    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
        harness.installActiveServer()
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    /// .pinOrMath uses the PIN when one is set; .mathOnly never does.
    /// The View's usesPIN is private — pinOrMath's input is parentPINIsSet.
    func testPinOrMathInputTracksWhetherAParentPINIsSet() {
        let h = harness!
        XCTAssertFalse(h.store.parentPINIsSet)
        XCTAssertTrue(h.store.setParentPIN("1234"))
        XCTAssertTrue(h.store.parentPINIsSet)
        // Method cases themselves are the gate's public decision surface.
        XCTAssertNotNil(FinletTVParentGate.Method.pinOrMath)
        XCTAssertNotNil(FinletTVParentGate.Method.mathOnly)
    }

    func testCorrectMathUnlocksSettings() {
        let h = harness!
        h.enterKid()
        XCTAssertFalse(h.store.settingsAccessGranted)
        XCTAssertTrue(h.store.unlockSettings(answer: 12, guess: 12))
        XCTAssertTrue(h.store.settingsAccessGranted)
    }

    func testIncorrectMathDoesNotUnlock() {
        let h = harness!
        h.enterKid()
        XCTAssertFalse(h.store.unlockSettings(answer: 12, guess: 3))
        XCTAssertFalse(h.store.settingsAccessGranted)
    }

    func testCorrectPINVerifiesThroughTheSharedPath() {
        let h = harness!
        XCTAssertTrue(h.store.setParentPIN("4321"))
        XCTAssertTrue(h.store.verifyParentPIN("4321"))
        XCTAssertFalse(h.store.verifyParentPIN("0000"))
    }

    func testRepeatedWrongAnswersEngageLockout() {
        let h = harness!
        h.enterKid()
        for _ in 0..<AppStore.maxGateAttempts {
            XCTAssertFalse(h.store.unlockSettings(answer: 9, guess: 1))
        }
        XCTAssertTrue(h.store.gateLockoutRemaining > 0)
        XCTAssertFalse(h.store.unlockSettings(answer: 9, guess: 9),
                       "even the right answer waits out the lockout")
        XCTAssertFalse(h.store.settingsAccessGranted)
    }

    func testPINFailuresShareTheSameLockoutLadder() {
        let h = harness!
        XCTAssertTrue(h.store.setParentPIN("1234"))
        for _ in 0..<AppStore.maxGateAttempts {
            XCTAssertFalse(h.store.verifyParentPIN("0000"))
        }
        XCTAssertTrue(h.store.gateLockoutRemaining > 0)
        XCTAssertFalse(h.store.verifyParentPIN("1234"))
    }
}

// MARK: - Settings gate condition

@MainActor
final class FinletTVSettingsAccessTests: XCTestCase {

    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    /// Kid profile → gate (settingsAccessGranted false until math unlocks).
    func testKidProfileMeetsTheGate() {
        let h = harness!
        h.enterKid()
        XCTAssertFalse(h.store.settingsAccessGranted)
        XCTAssertFalse(h.store.profileIsGrownUp)
    }

    /// Grown-up profile → Form (identity grants access with no unlock).
    func testGrownUpProfileSkipsTheGate() {
        let h = harness!
        h.enterGrownUp()
        XCTAssertTrue(h.store.settingsAccessGranted)
        XCTAssertTrue(h.store.profileIsGrownUp)
    }

    func testKidUnlockFlipsAccessUntilRelock() {
        let h = harness!
        h.enterKid()
        XCTAssertTrue(h.store.unlockSettings(answer: 4, guess: 4))
        XCTAssertTrue(h.store.settingsAccessGranted)
        h.store.lockSettings()
        XCTAssertFalse(h.store.settingsAccessGranted)
    }

    func testVisibleProfileSwitchRelocksSettingsAndGatesAnAdult() async {
        let h = harness!
        h.installActiveServer()
        h.enterKid()
        XCTAssertTrue(h.store.setParentPIN("4321"))
        XCTAssertTrue(h.store.unlockSettings(answer: 4, guess: 4))

        FinletTVSettingsScreen.openProfilePicker(store: h.store)
        XCTAssertTrue(h.store.showProfilePicker)
        XCTAssertFalse(h.store.settingsAccessGranted)

        let adult = JellyfinUser(id: "adult", name: "Alex", hasPassword: true)
        await h.store.selectProfile(adult)
        XCTAssertEqual(h.store.pendingPINUser?.id, adult.id)
        XCTAssertEqual(h.store.profile?.id, "kid-1")
        XCTAssertFalse(h.store.settingsAccessGranted)
    }

    // MARK: Offline + no PIN + stored grown-up token

    /// A kid must not walk into a grown-up profile on a stored token just
    /// because the server is unreachable and no PIN exists: the math gate
    /// (`pendingKidGateUser`, presented by FinletTVParentGate) stands in front.
    func testOfflineKidToGrownUpWithStoredTokenNeedsTheMathGate() async {
        let h = harness!
        h.installActiveServer()
        XCTAssertTrue(h.store.offline)
        XCTAssertFalse(h.store.parentPINIsSet)
        let adult = JellyfinUser(id: "adult", name: "Alex", hasPassword: true)
        KeychainStore(useUserDefaults: true, userDefaults: h.keychainDefaults)
            .setToken("tok-adult", serverID: "srv1", userID: adult.id)
        h.enterKid()

        await h.store.selectProfile(adult)

        XCTAssertEqual(h.store.profile?.id, "kid-1", "no grown-up session without proof")
        XCTAssertEqual(h.store.pendingKidGateUser?.id, adult.id)
        XCTAssertFalse(h.store.settingsAccessGranted)

        // Solving the gate opens the window; the gate's re-select now enters.
        XCTAssertTrue(h.store.unlockSettings(answer: 4, guess: 4))
        await h.store.selectProfile(adult)
        XCTAssertEqual(h.store.profile?.id, adult.id)
        XCTAssertNil(h.store.pendingKidGateUser)
    }

    /// Grown-up → grown-up offline keeps today's direct stored-token entry.
    func testOfflineGrownUpToGrownUpStillEntersDirectly() async {
        let h = harness!
        h.installActiveServer()
        let other = JellyfinUser(id: "adult2", name: "Sam", hasPassword: true)
        KeychainStore(useUserDefaults: true, userDefaults: h.keychainDefaults)
            .setToken("tok-2", serverID: "srv1", userID: other.id)
        h.enterGrownUp()

        await h.store.selectProfile(other)

        XCTAssertEqual(h.store.profile?.id, other.id)
        XCTAssertNil(h.store.pendingKidGateUser)
    }
}

final class FinletTVSettingsGateRelockTests: XCTestCase {

    func testLeavingSettingsWhileUnlockedRelocks() {
        XCTAssertTrue(FinletTVSettingsGate.shouldRelock(arrivingAt: .home, unlocked: true))
    }

    func testEveryOtherTabRelocks() {
        for tab in [FinletTVTab.home, .browse, .search, .saved] {
            XCTAssertTrue(
                FinletTVSettingsGate.shouldRelock(arrivingAt: tab, unlocked: true),
                "\(tab) should relock"
            )
        }
    }

    func testStayingOnSettingsDoesNotRelock() {
        XCTAssertFalse(
            FinletTVSettingsGate.shouldRelock(arrivingAt: .settings, unlocked: true)
        )
    }

    func testALockedGateIsNotRelocked() {
        for tab in [FinletTVTab.home, .browse, .search, .saved, .settings] {
            XCTAssertFalse(
                FinletTVSettingsGate.shouldRelock(arrivingAt: tab, unlocked: false),
                "\(tab) should not relock when already locked"
            )
        }
    }
}
