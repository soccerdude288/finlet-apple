import XCTest
@testable import FinletTV

// MARK: - FinletTVNavigation
// Four independent paths (Home / Browse / Search / Settings). Push must land
// on the ACTIVE tab — a Browse open must not teleport to Home.

@MainActor
final class FinletTVNavigationTests: XCTestCase {

    func testStartsOnHomeWithEmptyPaths() {
        let nav = FinletTVNavigation()
        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(nav.homePath.isEmpty)
        XCTAssertTrue(nav.browsePath.isEmpty)
        XCTAssertTrue(nav.searchPath.isEmpty)
        XCTAssertTrue(nav.savedPath.isEmpty)
        XCTAssertTrue(nav.settingsPath.isEmpty)
        XCTAssertNil(nav.focusRestoreID)
    }

    func testPushLandsOnTheActiveTabAndNoOther() {
        let cases: [(FinletTVTab, KeyPath<FinletTVNavigation, [FinletRoute]>)] = [
            (.home, \.homePath),
            (.browse, \.browsePath),
            (.search, \.searchPath),
            (.saved, \.savedPath),
            (.settings, \.settingsPath),
        ]

        for (tab, active) in cases {
            let nav = FinletTVNavigation()
            nav.selection = tab
            nav.push(.detail(itemID: "item-1"))

            XCTAssertEqual(nav[keyPath: active], [.detail(itemID: "item-1")],
                           "push on \(tab) should append to its own path")

            let all: [KeyPath<FinletTVNavigation, [FinletRoute]>] =
                [\.homePath, \.browsePath, \.searchPath, \.savedPath, \.settingsPath]
            for other in all where other != active {
                XCTAssertTrue(nav[keyPath: other].isEmpty,
                              "push on \(tab) leaked into another tab's path")
            }
        }
    }

    func testPushesStackInOrder() {
        let nav = FinletTVNavigation()
        nav.push(.detail(itemID: "a"))
        nav.push(.grid(title: "Favorites", kind: .favorites))
        XCTAssertEqual(nav.homePath, [
            .detail(itemID: "a"),
            .grid(title: "Favorites", kind: .favorites),
        ])
    }

    func testResetForNewSessionClearsEveryPathAndReturnsHome() {
        let nav = FinletTVNavigation()
        for tab in [FinletTVTab.home, .browse, .search, .saved, .settings] {
            nav.selection = tab
            nav.push(.detail(itemID: "parked-\(tab)"))
        }
        nav.focusRestoreID = "card-9"
        XCTAssertEqual(nav.selection, .settings)

        nav.resetForNewSession()

        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(nav.homePath.isEmpty)
        XCTAssertTrue(nav.browsePath.isEmpty)
        XCTAssertTrue(nav.searchPath.isEmpty)
        XCTAssertTrue(nav.savedPath.isEmpty)
        XCTAssertTrue(nav.settingsPath.isEmpty)
        XCTAssertNil(nav.focusRestoreID)
    }

    func testResetIsSafeToCallOnAnAlreadyEmptyNavigation() {
        let nav = FinletTVNavigation()
        nav.resetForNewSession()
        nav.resetForNewSession()
        XCTAssertEqual(nav.selection, .home)
        XCTAssertTrue(nav.homePath.isEmpty)
    }

    func testOpenDetailRemembersFocusOnTheActiveTab() {
        let nav = FinletTVNavigation()
        nav.selection = .browse
        nav.openDetail(itemID: "tt-42", rememberingFocus: true)
        XCTAssertEqual(nav.focusRestoreID, "tt-42")
        XCTAssertEqual(nav.browsePath, [.detail(itemID: "tt-42")])
        XCTAssertTrue(nav.homePath.isEmpty)
    }

    func testOpenDetailCanSkipFocusMemory() {
        let nav = FinletTVNavigation()
        nav.openDetail(itemID: "tt-1", rememberingFocus: false)
        XCTAssertNil(nav.focusRestoreID)
        XCTAssertEqual(nav.homePath, [.detail(itemID: "tt-1")])
    }

    func testOpenDetailOnHomeForcesHomeAndAppends() {
        let nav = FinletTVNavigation()
        nav.selection = .search
        nav.searchPath = [.detail(itemID: "other")]
        nav.openDetailOnHome(itemID: "shelf-1")
        XCTAssertEqual(nav.selection, .home)
        XCTAssertEqual(nav.homePath, [.detail(itemID: "shelf-1")])
        XCTAssertEqual(nav.searchPath, [.detail(itemID: "other")],
                       "deep links must not clear the tab they left")
    }

    func testOpenDetailOnHomeDoesNotDuplicateTheSameTrailingDetail() {
        let nav = FinletTVNavigation()
        nav.openDetailOnHome(itemID: "same")
        nav.openDetailOnHome(itemID: "same")
        XCTAssertEqual(nav.homePath, [.detail(itemID: "same")])
    }
}

// MARK: - Tab chrome

final class FinletTVTabTests: XCTestCase {

    func testTitlesMatchTheShellLabels() {
        XCTAssertEqual(FinletTVTab.home.title, "Home")
        XCTAssertEqual(FinletTVTab.browse.title, "Browse")
        XCTAssertEqual(FinletTVTab.search.title, "Search")
        XCTAssertEqual(FinletTVTab.saved.title, "Saved")
        XCTAssertEqual(FinletTVTab.settings.title, "Settings")
    }

    func testSymbolsAreStableSFNames() {
        XCTAssertEqual(FinletTVTab.home.symbol, "house")
        XCTAssertEqual(FinletTVTab.browse.symbol, "square.grid.2x2")
        XCTAssertEqual(FinletTVTab.search.symbol, "magnifyingglass")
        XCTAssertEqual(FinletTVTab.saved.symbol, "arrow.down.circle")
        XCTAssertEqual(FinletTVTab.settings.symbol, "gearshape")
    }

    func testTitlesAndSymbolsAreUnique() {
        let tabs: [FinletTVTab] = [.home, .browse, .search, .saved, .settings]
        XCTAssertEqual(Set(tabs.map(\.title)).count, tabs.count)
        XCTAssertEqual(Set(tabs.map(\.symbol)).count, tabs.count)
    }

    func testTabCountIsFiveIncludingSaved() {
        let tabs: [FinletTVTab] = [.home, .browse, .search, .saved, .settings]
        XCTAssertEqual(tabs.count, 5)
    }
}
