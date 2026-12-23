import XCTest
@testable import FinletTV

// MARK: - Hero selection
// Home selects its billboard from the same profile-filtered rows it renders.

@MainActor
final class FinletTVHeroTests: XCTestCase {

    func testHeroIsFirstContinueWatchingItem() {
        let keep = finletTVMovie("kw-1", name: "Keep Me")
        let next = finletTVMovie("nu-1", name: "Next Up")
        let rows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [keep, finletTVMovie("kw-2")]),
            HomeRow(title: "Next up", kind: .nextUp, items: [next]),
        ]
        XCTAssertEqual(AppStore.continueWatchingTarget(in: rows)?.id, "kw-1")
    }

    func testHeroIsNilWhenRowsAreEmpty() {
        XCTAssertNil(AppStore.continueWatchingTarget(in: []))
    }

    func testHeroFallsThroughWhenKeepWatchingIsEmpty() {
        let next = finletTVMovie("nu-1")
        let rows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: []),
            HomeRow(title: "Next up", kind: .nextUp, items: [next]),
        ]
        XCTAssertEqual(AppStore.continueWatchingTarget(in: rows)?.id, "nu-1")
    }

    func testKidFilterSkipsBlockedContinueWatchingItems() {
        let blocked = finletTVMovie("r1", rating: "R")
        let ok = finletTVMovie("y1", rating: "TV-Y")
        let rows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [blocked, ok]),
        ]
        let hero = AppStore.continueWatchingTarget(in: rows, isEligible: { item in
            !ParentalRating.isBlocked(itemRating: item.officialRating, limit: .tvY)
        })
        XCTAssertEqual(hero?.id, "y1")
    }

    func testKidFilterYieldsNothingWhenEverythingIsBlocked() {
        let rows = [
            HomeRow(
                title: "Keep Watching",
                kind: .keepWatching,
                items: [finletTVMovie("r1", rating: "R"), finletTVMovie("pg13", rating: "PG-13")]
            ),
        ]
        let hero = AppStore.continueWatchingTarget(in: rows, isEligible: { item in
            !ParentalRating.isBlocked(itemRating: item.officialRating, limit: .tvY)
        })
        XCTAssertNil(hero)
    }

    func testFeatureFallsBackToRecentlyAddedThenOtherVisibleRows() {
        let recent = finletTVMovie("new")
        let favorite = finletTVMovie("favorite")
        let rows = [
            HomeRow(title: "Favorites", kind: .favorites, items: [favorite]),
            HomeRow(title: "Recently Added", kind: .recentlyAdded, items: [recent]),
        ]
        XCTAssertEqual(FinletTVHomeFeature.pick(rows: rows, visible: { $0 })?.item.id, "new")
        XCTAssertEqual(
            FinletTVHomeFeature.pick(rows: [rows[0]], visible: { $0 })?.item.id,
            "favorite"
        )
    }

    func testFeatureNeverUsesARestrictedTitleEvenAsFallback() {
        let blocked = finletTVMovie("adult", rating: "R")
        let allowed = finletTVMovie("kid", rating: "TV-Y")
        let rows = [
            HomeRow(title: "Recently Added", kind: .recentlyAdded, items: [blocked]),
            HomeRow(title: "Favorites", kind: .favorites, items: [allowed]),
        ]
        let visible: ([MediaItem]) -> [MediaItem] = { items in
            items.filter { !ParentalRating.isBlocked(itemRating: $0.officialRating, limit: .tvY) }
        }
        XCTAssertEqual(FinletTVHomeFeature.pick(rows: rows, visible: visible)?.item.id, "kid")
        XCTAssertNil(FinletTVHomeFeature.pick(rows: [rows[0]], visible: visible))
    }
}

@MainActor
final class FinletTVPosterPrefetchTests: XCTestCase {

    func testPrefetchWindowStartsBoundedAndMovesWithFocus() {
        let items = (0..<100).map { finletTVMovie("poster-\($0)") }

        XCTAssertEqual(
            FinletTVPosterPrefetchPolicy.items(near: nil, in: items).map(\.id),
            Array(items[0..<30]).map(\.id)
        )
        XCTAssertEqual(
            FinletTVPosterPrefetchPolicy.items(near: "poster-50", in: items).map(\.id),
            Array(items[40..<70]).map(\.id)
        )
        XCTAssertEqual(
            FinletTVPosterPrefetchPolicy.items(near: "poster-99", in: items).map(\.id),
            Array(items[70..<100]).map(\.id)
        )
        XCTAssertEqual(
            FinletTVPosterPrefetchPolicy.items(near: "poster-3", in: Array(items.prefix(12))).count,
            12
        )
    }

    func testPrefetchPausesForFocusJumpsButNotGradualSteps() {
        XCTAssertTrue(FinletTVPosterPrefetchPolicy.isJump(from: 0, to: 50))
        XCTAssertTrue(FinletTVPosterPrefetchPolicy.isJump(from: 50, to: 159))
        XCTAssertTrue(FinletTVPosterPrefetchPolicy.isJump(from: 50, to: 29))
        XCTAssertFalse(FinletTVPosterPrefetchPolicy.isJump(from: 50, to: 55))
    }

    func testJumpThresholdBoundary() {
        // windowSize is 30, so the jump threshold is exactly half of that.
        XCTAssertTrue(FinletTVPosterPrefetchPolicy.isJump(from: 50, to: 65))
        XCTAssertFalse(FinletTVPosterPrefetchPolicy.isJump(from: 50, to: 64))
        XCTAssertFalse(FinletTVPosterPrefetchPolicy.isJump(from: 50, to: 50))
    }

    func testJumpFillWindowTargetsWhereFocusLanded() {
        // The deferred post-jump fill re-runs the same window lookup against
        // wherever focus ended up, so the latest jump's landing spot is what
        // gets warmed once the 300 ms pause elapses.
        let items = (0..<100).map { finletTVMovie("poster-\($0)") }
        XCTAssertEqual(
            FinletTVPosterPrefetchPolicy.items(near: "poster-80", in: items).map(\.id),
            Array(items[70..<100]).map(\.id)
        )
    }
}

// MARK: - Regression

final class FinletTVHeroPlayabilityTests: XCTestCase {
    func testOfflineSeriesWithDownloadedEpisodeIsPlayable() {
        XCTAssertTrue(FinletTVHeroView.canPlay(offline: true, hasOfflineContent: true))
    }

    func testOfflineItemWithNothingDownloadedIsNotPlayable() {
        XCTAssertFalse(FinletTVHeroView.canPlay(offline: true, hasOfflineContent: false))
    }

    func testOnlinePlayAlwaysEnabled() {
        XCTAssertTrue(FinletTVHeroView.canPlay(offline: false, hasOfflineContent: false))
    }
}

final class FinletTVHeroDefaultFocusTests: XCTestCase {
    func testDefaultFocusIsPlayWhenPlayable() {
        XCTAssertEqual(FinletTVHeroView.defaultFocusButton(canPlay: true), .play)
    }

    func testDefaultFocusMovesToMoreInfoWhenPlayDisabled() {
        XCTAssertEqual(FinletTVHeroView.defaultFocusButton(canPlay: false), .moreInfo)
    }
}
