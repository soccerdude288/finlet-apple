import simd
import XCTest
@testable import FinletTV

// MARK: - Rental store
// Pins the FinletTV port of the 3D store: Settings row id, Menu cascade /
// dead-remote fallback, back-to-aisle restore, Home card gating, launch hooks.

@MainActor
final class FinletTVRentalStoreTests: XCTestCase {

    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
        harness.goOnline()
        harness.enterGrownUp()
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    // Experiments row id (UI tests / VoiceOver)

    func testExperimentsRowAccessibilityIdentifierIsStable() {
        XCTAssertEqual(
            FinletTVRentalStoreChrome.experimentsRowID,
            "experiments-rental-store"
        )
    }

    func testRentalStoreToggleDefaultsOffAndIsAvailableOnTV26() {
        XCTAssertFalse(harness.store.settings.rentalStoreEnabled)
        XCTAssertTrue(harness.store.rentalStoreAvailable)
    }

    // Menu cascade + dead-remote safety net

    func testMenuCascadeExitsBrowseBeforeLeavingStore() {
        XCTAssertEqual(
            FinletTVStoreMenuCascade.action(browseSelection: "box-1"),
            .exitBrowse
        )
        XCTAssertEqual(
            FinletTVStoreMenuCascade.action(browseSelection: nil),
            .leaveStore
        )
    }

    func testRemoteFallbackEnablesInteractionWhenNoPad() {
        XCTAssertTrue(
            FinletTVStoreRemoteFallback.shouldEnableUserInteraction(padAttached: false)
        )
        XCTAssertFalse(
            FinletTVStoreRemoteFallback.shouldEnableUserInteraction(padAttached: true)
        )
    }

    func testRemoteFallbackTimerOnlyEnablesAnActiveHostWithoutPad() async throws {
        let timer = FinletTVStoreRemoteFallbackTimer()
        var padAttached = false
        var enableCount = 0
        let firstExpiry = expectation(description: "active host enables interaction")

        timer.start(timeoutNanoseconds: 30_000_000, shouldEnable: {
            !padAttached
        }, onEnable: {
            enableCount += 1
            firstExpiry.fulfill()
        })
        await fulfillment(of: [firstExpiry], timeout: 2)
        XCTAssertEqual(enableCount, 1)

        padAttached = true
        timer.start(timeoutNanoseconds: 30_000_000, shouldEnable: {
            !padAttached
        }, onEnable: {
            enableCount += 1
        })
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(enableCount, 1, "an attached pad keeps interaction disabled")

        padAttached = false
        timer.start(timeoutNanoseconds: 1_000_000_000, shouldEnable: {
            !padAttached
        }, onEnable: {
            enableCount += 1
        })
        timer.stop()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(enableCount, 1, "a stopped host cannot enable interaction")

        timer.start(timeoutNanoseconds: 1_000_000_000, shouldEnable: {
            !padAttached
        }, onEnable: {
            enableCount += 1
        })
        let restartedExpiry = expectation(description: "restarted host enables interaction")
        timer.start(timeoutNanoseconds: 30_000_000, shouldEnable: {
            !padAttached
        }, onEnable: {
            enableCount += 1
            restartedExpiry.fulfill()
        })
        await fulfillment(of: [restartedExpiry], timeout: 2)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(enableCount, 2, "only the new timer can enable interaction")
        timer.stop()
    }

    // park flag + path pop restores showRentalStore (gated)

    func testHandoffPopRestoresRentalStoreOverlay() {
        let nav = harness.navigation
        let store = harness.store
        store.settings.rentalStoreEnabled = true
        store.showRentalStore = true
        store.storeParkedWalker = WalkerState(position: .zero, yaw: 1.2)

        store.showRentalStore = false
        nav.beginRentalStoreHandoff(itemID: "movie-9")
        nav.openDetailOnHome(itemID: "movie-9")
        XCTAssertEqual(nav.homePath, [.detail(itemID: "movie-9")])
        XCTAssertEqual(nav.rentalStoreReturnItemID, "movie-9")

        let previous = nav.homePath
        nav.homePath = []
        // Same decision FinletTVRoot's onChange uses — including the gate.
        XCTAssertTrue(
            FinletTVRootHandoff.shouldReraise(
                previous: previous,
                current: nav.homePath,
                returnItemID: nav.rentalStoreReturnItemID,
                enabled: store.settings.rentalStoreEnabled,
                available: store.rentalStoreAvailable,
                offline: store.offline
            )
        )
        _ = nav.consumeRentalStoreReturnIfNeeded(previous: previous, current: nav.homePath)
        store.showRentalStore = true
        XCTAssertTrue(store.showRentalStore)
        XCTAssertNil(nav.rentalStoreReturnItemID)
        XCTAssertNotNil(store.storeParkedWalker)
    }

    func testHandoffPopDoesNotReraiseWhenGateFails() {
        let nav = harness.navigation
        harness.store.settings.rentalStoreEnabled = false
        nav.beginRentalStoreHandoff(itemID: "movie-9")
        let previous: [FinletRoute] = [.detail(itemID: "movie-9")]
        XCTAssertFalse(
            FinletTVRootHandoff.shouldReraise(
                previous: previous,
                current: [],
                returnItemID: "movie-9",
                enabled: false,
                available: true,
                offline: false
            )
        )
        XCTAssertFalse(
            FinletTVRootHandoff.shouldReraise(
                previous: previous,
                current: [],
                returnItemID: "movie-9",
                enabled: true,
                available: true,
                offline: true
            )
        )
    }

    func testResetForNewSessionClearsRentalStoreHandoff() {
        let nav = harness.navigation
        nav.beginRentalStoreHandoff(itemID: "movie-1")
        nav.homePath = [.detail(itemID: "movie-1")]
        nav.resetForNewSession()
        XCTAssertNil(nav.rentalStoreReturnItemID)
        XCTAssertTrue(nav.homePath.isEmpty)
        XCTAssertEqual(nav.selection, .home)
    }

    func testDeeperDetailPushDoesNotRestoreUntilOriginalPops() {
        let nav = harness.navigation
        nav.beginRentalStoreHandoff(itemID: "origin")
        nav.homePath = [
            .detail(itemID: "origin"),
            .detail(itemID: "similar"),
        ]
        let mid = nav.homePath
        nav.homePath = [.detail(itemID: "origin")]
        XCTAssertFalse(
            nav.consumeRentalStoreReturnIfNeeded(previous: mid, current: nav.homePath),
            "popping a deeper detail must not re-raise the store"
        )
        XCTAssertEqual(nav.rentalStoreReturnItemID, "origin")

        let previous = nav.homePath
        nav.homePath = []
        XCTAssertTrue(
            nav.consumeRentalStoreReturnIfNeeded(previous: previous, current: nav.homePath)
        )
    }

    func testLeavingHomeClearsStoreHandoff() {
        let nav = harness.navigation
        nav.beginRentalStoreHandoff(itemID: "movie-1")
        nav.homePath = [.detail(itemID: "movie-1")]
        nav.clearRentalStoreHandoff()
        XCTAssertNil(nav.rentalStoreReturnItemID)
        XCTAssertFalse(
            nav.consumeRentalStoreReturnIfNeeded(
                previous: [.detail(itemID: "movie-1")],
                current: []
            )
        )
    }

    // Home entry card gating

    func testHomeStoreEntryHiddenWhenToggleOffOrOffline() {
        XCTAssertFalse(
            FinletTVRentalStoreChrome.showHomeEntry(
                enabled: false, available: true, offline: false
            )
        )
        XCTAssertFalse(
            FinletTVRentalStoreChrome.showHomeEntry(
                enabled: true, available: true, offline: true
            )
        )
        XCTAssertFalse(
            FinletTVRentalStoreChrome.showHomeEntry(
                enabled: true, available: false, offline: false
            )
        )
        XCTAssertTrue(
            FinletTVRentalStoreChrome.showHomeEntry(
                enabled: true, available: true, offline: false
            )
        )
        XCTAssertEqual(FinletTVRentalStoreChrome.homeEntryID, "home-rental-store")
    }

    // Launch hooks

    func testApplyStoreStartOptsInAndRaisesOverlay() {
        let store = harness.store
        let nav = harness.navigation
        nav.selection = .browse
        FinletTVLaunchHooks.applyStoreStart(store: store, navigation: nav)
        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(store.settings.rentalStoreEnabled)
        XCTAssertTrue(store.showRentalStore)
    }

    func testParseStoreSeedReadsFlag() {
        XCTAssertEqual(
            FinletTVLaunchHooks.parseStoreSeed(from: ["--mt-store-seed=42"]),
            42
        )
        XCTAssertNil(FinletTVLaunchHooks.parseStoreSeed(from: ["--mt-start=store"]))
        XCTAssertNil(FinletTVLaunchHooks.parseStoreSeed(from: []))
    }

    func testApplyStoreSeedHookWithoutArgsIsNoOp() {
        let store = harness.store
        XCTAssertNil(store.storeLayoutSeedOverride)
        FinletTVLaunchHooks.applyStoreSeedHook(store: store)
        XCTAssertNil(store.storeLayoutSeedOverride)
    }
}
