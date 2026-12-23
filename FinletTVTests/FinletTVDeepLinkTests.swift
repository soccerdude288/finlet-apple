import XCTest
@testable import FinletTV

// MARK: - Deep links
// FinletTVApp's onOpenURL and FinletTVLaunchHooks.applyDeepLink both call
// AppStore.openDeepLink; FinletTVComposition wires showDetail →
// openDetailOnHome. That chain is what Top Shelf / Spotlight taps ride.

@MainActor
final class FinletTVDeepLinkTests: XCTestCase {

    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    func testItemDeepLinkOpensDetailOnHome() async {
        let h = harness!
        h.goOnline()
        h.enterKid()
        let movie = finletTVMovie("m1", name: "Paddington")
        h.api.itemByID["m1"] = movie
        h.navigation.selection = .browse

        await h.store.openDeepLink(URL(string: "finlet://item/m1")!)

        XCTAssertEqual(h.navigation.selection, .home)
        XCTAssertEqual(h.navigation.homePath, [.detail(itemID: "m1")])
        XCTAssertTrue(h.navigation.browsePath.isEmpty)
    }

    func testPlayDeepLinkAlsoLandsDetailOnHome() async {
        let h = harness!
        h.goOnline()
        h.enterGrownUp()
        h.api.itemByID["m2"] = finletTVMovie("m2")

        await h.store.openDeepLink(URL(string: "finlet://play/m2")!)

        XCTAssertEqual(h.navigation.selection, .home)
        XCTAssertEqual(h.navigation.homePath, [.detail(itemID: "m2")])
        XCTAssertEqual(h.store.playerTarget?.item.id, "m2")
    }

    func testUnknownHostIsANoOp() async {
        let h = harness!
        h.goOnline()
        h.enterKid()
        h.navigation.selection = .search

        await h.store.openDeepLink(URL(string: "finlet://topshelf/m1")!)

        XCTAssertEqual(h.navigation.selection, .search)
        XCTAssertTrue(h.navigation.homePath.isEmpty)
        XCTAssertNil(h.store.pendingDeepLink)
        XCTAssertNil(h.store.playerTarget)
    }

    func testWrongSchemeIsANoOp() async {
        let h = harness!
        h.goOnline()
        h.enterKid()

        await h.store.openDeepLink(URL(string: "https://example.com/item/m1")!)

        XCTAssertTrue(h.navigation.homePath.isEmpty)
        XCTAssertNil(h.store.pendingDeepLink)
    }

    func testMalformedItemURLWithoutIDIsANoOp() async {
        let h = harness!
        h.goOnline()
        h.enterKid()

        // Host present, no path component past "/".
        await h.store.openDeepLink(URL(string: "finlet://item")!)

        XCTAssertTrue(h.navigation.homePath.isEmpty)
        XCTAssertNil(h.store.pendingDeepLink)
    }

    func testBlockedItemNeverOpensForActiveKid() async {
        let h = harness!
        h.goOnline()
        h.enterKid(rating: .tvY)
        h.api.itemByID["r-rated"] = finletTVMovie("r-rated", rating: "R")

        await h.store.openDeepLink(URL(string: "finlet://item/r-rated")!)

        XCTAssertTrue(h.navigation.homePath.isEmpty)
        XCTAssertEqual(
            h.store.downloadError,
            AppCopy(mode: h.store.uiMode).deepLinkUnavailable
        )
    }

    func testDeepLinkWithoutSessionIsStashed() async {
        let h = harness!
        h.goOnline()
        // No profile yet.

        await h.store.openDeepLink(URL(string: "finlet://item/m1")!)

        XCTAssertNotNil(h.store.pendingDeepLink)
        XCTAssertTrue(h.navigation.homePath.isEmpty)
    }
}
