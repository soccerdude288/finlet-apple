import XCTest
@testable import Finlet

// MARK: - The settings entry gate
//
// The gate VIEW decides nothing — `unlockSettings(answer:guess:)` judges the
// answer, calls `openGate()` itself, and feeds the same persisted 3-strike
// ladder the 16 app's tests already cover. What is new in the fork, and
// covered nowhere else, is the RELOCK boundary.
//
// AppStore's `relockIfLeftSettings()` reads `router.routeStack` — the one part
// of the store the fork deliberately does not use. So the fork restates the
// same contract against tabs, and this is where that restatement is pinned.
// A wrong answer here is silent in exactly the direction that matters: the
// window simply stays open, and a kid who waits out a parent walks into the
// parental rows.

final class FinletSettingsGateRelockTests: XCTestCase {

    // MARK: Leaving relocks

    func testLeavingSettingsWhileUnlockedRelocks() {
        XCTAssertTrue(
            FinletSettingsGate.shouldRelock(arrivingAt: .home, unlocked: true)
        )
    }

    /// Every non-settings tab is "left", not just Home — the 16 app's check is
    /// `!routeStack.contains(.settings)`, which has no per-destination arm.
    func testEveryOtherTabRelocks() {
        for tab in [FinletTab.home, .browse, .downloads, .search] {
            XCTAssertTrue(
                FinletSettingsGate.shouldRelock(arrivingAt: tab, unlocked: true),
                "\(tab) should relock"
            )
        }
    }

    // MARK: Staying does not

    /// The boundary is the TAB, not the path. Pushing Playback or Parental
    /// keeps `.settings` selected, exactly as those sub-screens keep
    /// `.settings` in the 16 app's route stack — relocking there would throw a
    /// parent out of the screen they just opened.
    func testStayingOnSettingsDoesNotRelock() {
        XCTAssertFalse(
            FinletSettingsGate.shouldRelock(arrivingAt: .settings, unlocked: true)
        )
    }

    // MARK: Already locked

    /// `relockIfLeftSettings` guards on `settingsUnlocked` before calling
    /// `lockSettings()`, and so does this. It matters: `lockSettings()` also
    /// clears `parentProofExpires`, so firing it on every tab change would
    /// silently expire a parent proof that has nothing to do with the gate.
    func testALockedGateIsNotRelocked() {
        for tab in [FinletTab.home, .browse, .downloads, .search, .settings] {
            XCTAssertFalse(
                FinletSettingsGate.shouldRelock(arrivingAt: tab, unlocked: false),
                "\(tab) should not relock when already locked"
            )
        }
    }
}

// MARK: - Switch Profile sits above the wall
//
// 2026-10-02: the profile header moved from Home's title bar into Settings,
// ABOVE the grown-up gate. What must hold: a kid reaches Switch Profile
// without unlocking anything, the action only raises the picker, and the
// picker still walls every grown-up profile — so moving the button opened a
// door to the picker, never past it.

@MainActor
final class FinletSettingsProfileSwitchTests: XCTestCase {

    private let kid = JellyfinUser(id: "nina", name: "Nina")
    private let parent = JellyfinUser(id: "parent", name: "Alex", hasPassword: true)
    private var stateDirectory: URL!
    private var defaultsSuite: String!

    override func setUp() {
        super.setUp()
        stateDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinletSettingsProfileSwitchTests-\(UUID().uuidString)")
        defaultsSuite = "FinletSettingsProfileSwitchTests-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: stateDirectory)
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        super.tearDown()
    }

    /// Isolated state: a temp state directory and a throwaway defaults suite
    /// for the keychain, so setting `profile` here never lands in the test
    /// host app's own session.
    private func makeStore(profile: JellyfinUser) -> AppStore {
        let store = AppStore(
            api: JellyfinClient(),
            downloads: DownloadManager(api: JellyfinClient()),
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: PersistenceStore(directory: stateDirectory),
            keychain: KeychainStore(useUserDefaults: true, userDefaults: UserDefaults(suiteName: defaultsSuite)!)
        )
        store.profile = profile
        return store
    }

    func testKidSeesProfileHeaderAndTheGateButNoSettings() {
        XCTAssertEqual(
            FinletSettingsPart.resolve(hasProfile: true, accessGranted: false),
            [.profile, .gate]
        )
        XCTAssertEqual(
            FinletSettingsPart.resolve(hasProfile: true, accessGranted: true),
            [.profile, .settings]
        )
    }

    /// The real store, not just the pure layout: a kid profile is locked, and
    /// the layout it produces still carries the header.
    func testKidProfileReachesSwitchProfileWithoutUnlocking() {
        let store = makeStore(profile: kid)
        XCTAssertFalse(store.settingsAccessGranted, "precondition: a kid profile is gated")
        XCTAssertTrue(
            FinletSettingsPart.resolve(
                hasProfile: store.profile != nil,
                accessGranted: store.settingsAccessGranted
            ).contains(.profile)
        )

        FinletSettingsScreen.beginProfileSwitch(store)

        XCTAssertTrue(store.showProfilePicker, "Switch Profile raises the picker")
        XCTAssertFalse(store.settingsAccessGranted, "and unlocks nothing on the way")
        XCTAssertEqual(store.profile?.id, kid.id, "raising the picker is not a switch")
    }

    /// Choosing a grown-up from the picker a kid raised still meets the
    /// grown-up wall — the password here (no PIN is set on this store); the
    /// PIN when one is. Either way the kid stays the kid until it is passed.
    func testChoosingAGrownUpFromAKidStillTriggersTheGate() async {
        let store = makeStore(profile: kid)
        FinletSettingsScreen.beginProfileSwitch(store)

        await store.selectProfile(parent)

        XCTAssertEqual(store.profile?.id, kid.id, "no grown-up session without proof")
        let walledBy = store.pendingPINUser ?? store.pendingAuthUser
        XCTAssertEqual(walledBy?.id, parent.id, "the grown-up gate is raised")
        XCTAssertFalse(store.settingsAccessGranted)
    }

    /// A locked window opened by a grown-up does not ride into the picker:
    /// raising it relocks, so the kid cannot carry an unlock across.
    func testSwitchProfileRelocksAnOpenWindow() {
        let store = makeStore(profile: kid)
        store.openGate()
        XCTAssertTrue(store.settingsAccessGranted, "precondition: a grown-up unlocked")

        FinletSettingsScreen.beginProfileSwitch(store)

        XCTAssertFalse(store.settingsAccessGranted)
    }

    /// Review R4: offline + no PIN + a stored grown-up token used to let a
    /// kid straight into the grown-up profile. The math gate (presented by
    /// FinletProofSheet for `pendingKidGateUser`) now stands in front; a
    /// grown-up switching to another grown-up keeps the direct entry.
    func testOfflineKidToGrownUpWithStoredTokenNeedsTheMathGate() async {
        let store = makeStore(profile: kid)
        store.activeServerID = "srv1"
        KeychainStore(useUserDefaults: true, userDefaults: UserDefaults(suiteName: defaultsSuite)!)
            .setToken("tok-parent", serverID: "srv1", userID: parent.id)
        XCTAssertTrue(store.offline)
        XCTAssertFalse(store.parentPINIsSet)

        await store.selectProfile(parent)

        XCTAssertEqual(store.profile?.id, kid.id, "no grown-up session without proof")
        XCTAssertEqual(store.pendingKidGateUser?.id, parent.id)
        XCTAssertFalse(store.settingsAccessGranted)

        XCTAssertTrue(store.unlockSettings(answer: 6, guess: 6))
        await store.selectProfile(parent)
        XCTAssertEqual(store.profile?.id, parent.id)
        XCTAssertNil(store.pendingKidGateUser)
    }

    func testOfflineGrownUpToGrownUpWithStoredTokenStillEntersDirectly() async {
        let store = makeStore(profile: parent)
        store.activeServerID = "srv1"
        let other = JellyfinUser(id: "sam", name: "Sam", hasPassword: true)
        KeychainStore(useUserDefaults: true, userDefaults: UserDefaults(suiteName: defaultsSuite)!)
            .setToken("tok-sam", serverID: "srv1", userID: other.id)

        await store.selectProfile(other)

        XCTAssertEqual(store.profile?.id, other.id)
        XCTAssertNil(store.pendingKidGateUser)
    }
}
