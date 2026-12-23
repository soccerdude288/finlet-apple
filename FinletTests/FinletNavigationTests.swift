import XCTest
@testable import Finlet

// MARK: - FinletNavigation
// The seam the fork introduced: independent NavigationStack paths where
// the 16 app had one bespoke route stack. The invariant worth pinning is that
// a push lands on the ACTIVE tab — a link opened from Browse must not teleport
// the user to Home, which is the failure the old single-stack model could not
// express.

@MainActor
final class FinletNavigationTests: XCTestCase {

    func testStartsOnHomeWithEmptyPaths() {
        let nav = FinletNavigation()
        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(nav.homePath.isEmpty)
        XCTAssertTrue(nav.browsePath.isEmpty)
        XCTAssertTrue(nav.downloadsPath.isEmpty)
        XCTAssertTrue(nav.searchPath.isEmpty)
        XCTAssertTrue(nav.settingsPath.isEmpty)
    }

    func testPushLandsOnTheActiveTabAndNoOther() {
        let cases: [(FinletTab, KeyPath<FinletNavigation, [FinletRoute]>)] = [
            (.home, \.homePath),
            (.browse, \.browsePath),
            (.downloads, \.downloadsPath),
            (.search, \.searchPath),
            (.settings, \.settingsPath),
        ]

        for (tab, active) in cases {
            let nav = FinletNavigation()
            nav.selection = tab
            nav.push(.detail(itemID: "item-1"))

            XCTAssertEqual(nav[keyPath: active], [.detail(itemID: "item-1")],
                           "push on \(tab) should append to its own path")

            let all: [KeyPath<FinletNavigation, [FinletRoute]>] =
                [\.homePath, \.browsePath, \.downloadsPath, \.searchPath, \.settingsPath]
            for other in all where other != active {
                XCTAssertTrue(nav[keyPath: other].isEmpty,
                              "push on \(tab) leaked into another tab's path")
            }
        }
    }

    func testPushesStackInOrder() {
        let nav = FinletNavigation()
        nav.push(.detail(itemID: "a"))
        nav.push(.grid(title: "Favorites", kind: .favorites))
        XCTAssertEqual(nav.homePath, [
            .detail(itemID: "a"),
            .grid(title: "Favorites", kind: .favorites),
        ])
    }

    func testResetForNewSessionClearsEveryPathAndReturnsHome() {
        let nav = FinletNavigation()
        for tab in [FinletTab.home, .browse, .downloads, .search, .settings] {
            nav.selection = tab
            nav.push(.detail(itemID: "parked-\(tab)"))
        }
        XCTAssertEqual(nav.selection, .settings)

        nav.resetForNewSession()

        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(nav.homePath.isEmpty)
        XCTAssertTrue(nav.browsePath.isEmpty)
        XCTAssertTrue(nav.downloadsPath.isEmpty)
        XCTAssertTrue(nav.searchPath.isEmpty)
        XCTAssertTrue(nav.settingsPath.isEmpty)
    }

    // A profile switch must not leave one kid's parked detail screen sitting
    // behind another kid's tab — the fork's twin of AppRouter.resetForNewSession.
    func testResetIsSafeToCallOnAnAlreadyEmptyNavigation() {
        let nav = FinletNavigation()
        nav.resetForNewSession()
        nav.resetForNewSession()
        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(nav.homePath.isEmpty)
    }
}

// MARK: - The detail hook

@MainActor
final class FinletDetailHookTests: XCTestCase {

    func testHookPushesTheItemIDOntoTheActiveTab() {
        let nav = FinletNavigation()
        nav.selection = .browse
        let hook = FinletComposition.detailHook(nav: nav)

        hook(MediaItem(id: "tt-42", name: "Paddington", type: .movie))

        XCTAssertEqual(nav.browsePath, [.detail(itemID: "tt-42")])
        XCTAssertTrue(nav.homePath.isEmpty)
    }

    // The hook holds the navigation by reference, so a deep link arriving long
    // after wiring still drives the live object rather than a stale copy.
    func testHookKeepsDrivingTheSameNavigationAcrossTabChanges() {
        let nav = FinletNavigation()
        let hook = FinletComposition.detailHook(nav: nav)

        hook(MediaItem(id: "a", name: "A", type: .movie))
        nav.selection = .downloads
        hook(MediaItem(id: "b", name: "B", type: .movie))

        XCTAssertEqual(nav.homePath, [.detail(itemID: "a")])
        XCTAssertEqual(nav.downloadsPath, [.detail(itemID: "b")])
    }
}

// MARK: - Regressions

final class FinletReviewBugfixTests: XCTestCase {
    // B1: tabs are disabled only while the overlay is really up.
    func testStoreRequestedButNotVisibleDoesNotDisableTabs() {
        XCTAssertFalse(FinletRentalStorePresentation.isPresented(requested: true, visible: false))
        XCTAssertTrue(FinletRentalStorePresentation.isPresented(requested: true, visible: true))
        XCTAssertFalse(FinletRentalStorePresentation.isPresented(requested: false, visible: true))
    }

    func testLapsedStoreRequestIsClosedNotLeftPending() {
        XCTAssertTrue(FinletRentalStorePresentation.shouldClose(requested: true, presented: false))
        XCTAssertFalse(FinletRentalStorePresentation.shouldClose(requested: false, presented: false))
        XCTAssertFalse(FinletRentalStorePresentation.shouldClose(requested: true, presented: true))
    }

    // B2: skeleton gate.
    func testGateStartsOpenOnlyWithRows() {
        XCTAssertFalse(FinletHomeLoadGate(hasRows: false).done)
        XCTAssertTrue(FinletHomeLoadGate(hasRows: true).done)
    }

    func testProfileSwitchWithoutCacheRestartsSkeleton() {
        var gate = FinletHomeLoadGate(hasRows: true)
        gate.profileChanged(hasRows: false)
        XCTAssertFalse(gate.done)
        gate.rowsPublished(isEmpty: true)   // loadUserState's empty publish
        XCTAssertFalse(gate.done)
        gate.rowsPublished(isEmpty: false)
        XCTAssertTrue(gate.done)
    }

    func testSettleEndsSkeletonForGenuinelyEmptyLibrary() {
        var gate = FinletHomeLoadGate(hasRows: false)
        gate.settle()
        XCTAssertTrue(gate.done)
    }
}
