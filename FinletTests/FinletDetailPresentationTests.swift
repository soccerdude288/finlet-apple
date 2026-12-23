import XCTest
import SwiftUI
@testable import Finlet

// MARK: - Detail presentation rules
//
// Pure helpers behind the iOS detail screen — Specials labeling, resume
// copy, genre pills, and the server-ranked "More like this" order. Kept off
// the view so a wrong answer fails here instead of only in a screenshot.

final class FinletDetailPresentationTests: XCTestCase {

    func testSpecialsNeverPrintS0() {
        XCTAssertEqual(
            FinletDetailPresentation.episodeIndexLine(season: 0, index: 1),
            "Specials · Episode 1"
        )
        XCTAssertEqual(
            FinletDetailPresentation.episodeIndexLine(season: 2, index: 4),
            "S2 E4"
        )
        XCTAssertEqual(
            FinletDetailPresentation.episodeIndexLine(season: nil, index: 3),
            "Episode 3"
        )
        XCTAssertNil(FinletDetailPresentation.episodeIndexLine(season: 1, index: nil))
    }

    func testSeriesResumeKeepsEpisodeNumber() {
        XCTAssertEqual(
            FinletDetailPresentation.seriesPlayLabel(episodeIndex: 4, isResume: true),
            "Resume Episode 4"
        )
        XCTAssertEqual(
            FinletDetailPresentation.seriesPlayLabel(episodeIndex: 4, isResume: false),
            "Play Episode 4"
        )
        XCTAssertEqual(
            FinletDetailPresentation.seriesPlayLabel(episodeIndex: nil, isResume: true),
            "Resume"
        )
    }

    func testGenrePillsOmitKeywordTags() {
        XCTAssertEqual(
            FinletDetailPresentation.genrePills(genres: ["Animation", "Kids", "Animation"]),
            ["Animation", "Kids"]
        )
        XCTAssertEqual(FinletDetailPresentation.genrePills(genres: nil), [])
    }

    func testSimilarOrderPreservesServerRank() {
        let first = MediaItem(id: "rank-1", name: "Zebra", type: .movie)
        let second = MediaItem(id: "rank-2", name: "apple", type: .movie)
        let third = MediaItem(id: "rank-3", name: "Apple", type: .movie)

        let similar = FinletDetailPresentation.serverRankedSimilar([first, second, third])

        XCTAssertEqual(similar.map(\.id), ["rank-1", "rank-2", "rank-3"])
    }

    func testEpisodeCardCaptionKeepsSeriesContext() {
        let episode = MediaItem(
            id: "e1",
            name: "Muddy Puddles",
            type: .episode,
            runTimeTicks: 5 * 60 * JellyfinTicks.perSecond,
            seriesName: "Peppa Pig",
            indexNumber: 1
        )

        XCTAssertEqual(cardEpisodeTitle(for: episode), "Peppa Pig")
        XCTAssertEqual(cardEpisodeSubText(for: episode), "1. Muddy Puddles · 5 min")
    }

    func testKidUsefulGridOrderLiftsShowsAndMoviesAboveHomeVideos() {
        let homeVideo = MediaItem(id: "v1", name: "Ivy Birthday", type: .video)
        let movie = MediaItem(id: "m1", name: "Cars", type: .movie)
        let series = MediaItem(id: "s1", name: "Bluey", type: .series)
        let arrangement = FinletGridArrangement(sort: .kidUseful)

        XCTAssertEqual(
            arrangement.apply(to: [homeVideo, movie, series]).map(\.id),
            ["s1", "m1", "v1"]
        )
    }

    func testRemovalCopyStillBundledForDetailActions() {
        // Sanity: FinletDetailActions still compiles its removal value for
        // the grown-up download path the kid profile no longer reaches.
        let movie = MediaItem(id: "m1", name: "Paddington", type: .movie)
        let removal = FinletDetailRemoval.make(target: movie, savedChildren: 0, isSaved: true)
        XCTAssertEqual(removal.confirmLabel, "Remove")
    }
}

// MARK: - Episode row at accessibility type sizes

/// Three episode-row problems at the largest type sizes (title beside the
/// watched glyph, the two-line overview, the download control stealing
/// width) have one layout answer; these pin the decision, not the pixels.
final class FinletEpisodeRowLayoutTests: XCTestCase {

    func testRowStacksOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletEpisodeRowLayout.stacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletEpisodeRowLayout.stacks(isAccessibilitySize: true))
    }

    func testTitleReadsInFullAtAccessibilitySizes() {
        XCTAssertEqual(FinletEpisodeRowLayout.titleLineLimit(isAccessibilitySize: false), 2)
        XCTAssertNil(FinletEpisodeRowLayout.titleLineLimit(isAccessibilitySize: true))
    }

    /// Still a preview, just a longer one — the full overview is one tap
    /// away on the episode's own detail.
    func testOverviewStaysAPreviewButGrowsAtAccessibilitySizes() {
        XCTAssertEqual(FinletEpisodeRowLayout.overviewLineLimit(isAccessibilitySize: false), 2)
        XCTAssertEqual(FinletEpisodeRowLayout.overviewLineLimit(isAccessibilitySize: true), 4)
    }
}

// MARK: - Card width at accessibility type sizes

/// `CardDynamicTypeWidth` lives in shared Cards.swift; this is the fork's
/// half of the contract (the 16 app's half — no change below the
/// accessibility boundary — is pinned in MovieTimeTests).
final class FinletCardDynamicTypeWidthTests: XCTestCase {

    func testCardsWidenAtEveryAccessibilitySizeAndNowhereElse() {
        for size in DynamicTypeSize.allCases {
            let scale = CardDynamicTypeWidth.scale(for: size)
            if size.isAccessibilitySize {
                XCTAssertEqual(scale, CardDynamicTypeWidth.accessibilityScale, "\(size)")
                XCTAssertGreaterThan(scale, 1, "\(size)")
            } else {
                XCTAssertEqual(scale, 1, "\(size)")
            }
        }
    }

    /// The grown-up phone thumb (208pt) widened must still fit the narrowest
    /// supported phone (375pt) inside the row's 16pt content margins, or the
    /// first card in every thumb row would be cut off at AX sizes.
    func testWidenedPhoneThumbFitsTheNarrowestPhone() {
        let thumb = ShapeTokens.resolve(mode: .grownup, idiom: .phone).thumbWidth
        let widened = CardDynamicTypeWidth.width(token: thumb, for: .accessibility5)
        XCTAssertGreaterThan(widened, thumb)
        XCTAssertLessThanOrEqual(widened, 375 - 16 * 2)
    }

    func testResolvedWidthIsTheTokenTimesTheScale() {
        XCTAssertEqual(CardDynamicTypeWidth.width(token: 100, for: .large), 100)
        XCTAssertEqual(
            CardDynamicTypeWidth.width(token: 100, for: .accessibility1),
            100 * CardDynamicTypeWidth.accessibilityScale
        )
    }
}

// MARK: - Other layout helpers for accessibility type sizes

/// Pins the stack and line-limit decisions for the refresh bar, the cast
/// track menus and the connections list. Same shape
/// as `FinletEpisodeRowLayoutTests` / the downloads AX tests.
final class FinletAX5RestLayoutTests: XCTestCase {

    func testGridRefreshBarStacksOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletGridRefreshBar.stacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletGridRefreshBar.stacks(isAccessibilitySize: true))
    }

    func testCastTrackPickersStackOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletCastRemoteLayout.stacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletCastRemoteLayout.stacks(isAccessibilitySize: true))
    }

    func testConnectionRowStacksOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletConnectionRowLayout.stacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletConnectionRowLayout.stacks(isAccessibilitySize: true))
    }
}

// MARK: - Grid request order

final class FinletGridRequestStateTests: XCTestCase {

    func testOlderSuccessCannotReplaceNewerRefreshFailureOrCache() {
        var requests = FinletGridRequestState()
        let existing = MediaItem(id: "existing", name: "Existing", type: .movie)
        let stale = MediaItem(id: "stale", name: "Stale", type: .movie)
        var items = [existing]
        var phase: LoadState = .loaded
        var refreshFailed = false

        let first = requests.begin(items: items, phase: &phase, refreshFailed: &refreshFailed)
        let second = requests.begin(items: items, phase: &phase, refreshFailed: &refreshFailed)
        let latestCacheWrite = requests.finish(
            second, result: .failure(QueryError()), items: &items,
            phase: &phase, refreshFailed: &refreshFailed
        )
        let staleCacheWrite = requests.finish(
            first, result: .success([stale]), items: &items,
            phase: &phase, refreshFailed: &refreshFailed
        )

        XCTAssertNil(latestCacheWrite)
        XCTAssertNil(staleCacheWrite)
        XCTAssertEqual(items.map(\.id), ["existing"])
        XCTAssertEqual(phase, .loaded)
        XCTAssertTrue(refreshFailed)
    }

    func testOlderFailureCannotReplaceNewerSuccess() {
        var requests = FinletGridRequestState()
        let fresh = MediaItem(id: "fresh", name: "Fresh", type: .movie)
        var items: [MediaItem] = []
        var phase: LoadState = .loading
        var refreshFailed = false

        let first = requests.begin(items: items, phase: &phase, refreshFailed: &refreshFailed)
        let second = requests.begin(items: items, phase: &phase, refreshFailed: &refreshFailed)
        let latestCacheWrite = requests.finish(
            second, result: .success([fresh]), items: &items,
            phase: &phase, refreshFailed: &refreshFailed
        )
        let staleCacheWrite = requests.finish(
            first, result: .failure(QueryError()), items: &items,
            phase: &phase, refreshFailed: &refreshFailed
        )

        XCTAssertEqual(latestCacheWrite?.map(\.id), ["fresh"])
        XCTAssertNil(staleCacheWrite)
        XCTAssertEqual(items.map(\.id), ["fresh"])
        XCTAssertEqual(phase, .loaded)
        XCTAssertFalse(refreshFailed)
    }
}

// MARK: - Grid poster prefetch window

final class FinletGridPosterPrefetchPolicyTests: XCTestCase {

    func testWindowStaysBoundedAtStartMiddleAndEnd() {
        let items = (0..<100).map {
            MediaItem(id: "item-\($0)", name: "Item \($0)", type: .movie)
        }

        XCTAssertEqual(FinletGridPosterPrefetchPolicy.items(near: 0, in: items).map(\.id),
                       (0..<30).map { "item-\($0)" })
        XCTAssertEqual(FinletGridPosterPrefetchPolicy.items(near: 50, in: items).map(\.id),
                       (40..<70).map { "item-\($0)" })
        XCTAssertEqual(FinletGridPosterPrefetchPolicy.items(near: 99, in: items).map(\.id),
                       (70..<100).map { "item-\($0)" })
        XCTAssertEqual(FinletGridPosterPrefetchPolicy.items(near: 10, in: Array(items.prefix(5))).count, 5)
        XCTAssertTrue(FinletGridPosterPrefetchPolicy.items(near: 0, in: []).isEmpty)
    }
}

// MARK: - Grid arrangement persistence

final class FinletGridArrangementStoreTests: XCTestCase {
    private var suite: String!
    private var store: FinletGridArrangementStore!
    private let plain = FinletGridArrangement()

    override func setUp() {
        suite = "FinletGridArrangementStoreTests.\(UUID().uuidString)"
        store = FinletGridArrangementStore(defaults: UserDefaults(suiteName: suite)!)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testRoundTripsSortAndGenre() {
        let chosen = FinletGridArrangement(sort: .releaseYear, genre: "Family")
        store.save(chosen, profileID: "nina", gridKey: "lib", default: plain)
        XCTAssertEqual(store.load(profileID: "nina", gridKey: "lib", default: plain), chosen)
    }

    func testKidNeverInheritsGrownUpsChoice() {
        store.save(FinletGridArrangement(sort: .recentlyAdded, genre: "Horror"),
                   profileID: "grownup", gridKey: "lib", default: plain)
        XCTAssertEqual(store.load(profileID: "kid", gridKey: "lib", default: plain), plain)
        XCTAssertEqual(store.load(profileID: nil, gridKey: "lib", default: plain), plain)
    }

    func testChoicesAreSeparatePerLibrary() {
        store.save(FinletGridArrangement(sort: .releaseYear), profileID: "p", gridKey: "movies", default: plain)
        XCTAssertEqual(store.load(profileID: "p", gridKey: "shows", default: plain), plain)
    }

    func testClearingToDefaultRemovesTheEntry() {
        store.save(FinletGridArrangement(genre: "Family"), profileID: "p", gridKey: "lib", default: plain)
        store.save(plain, profileID: "p", gridKey: "lib", default: plain)
        XCTAssertNil(store.defaults.data(forKey: FinletGridArrangementStore.key(profileID: "p", gridKey: "lib")))
        XCTAssertEqual(store.load(profileID: "p", gridKey: "lib", default: plain), plain)
    }

    func testNilProfileSavesNothingAndUnknownSortFallsBack() {
        store.save(FinletGridArrangement(genre: "Family"), profileID: nil, gridKey: "lib", default: plain)
        XCTAssertTrue(store.defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("finlet.grid") }.isEmpty)
        store.defaults.set(Data(#"{"sort":"bogus"}"#.utf8),
                           forKey: FinletGridArrangementStore.key(profileID: "p", gridKey: "lib"))
        XCTAssertEqual(store.load(profileID: "p", gridKey: "lib", default: plain), plain)
    }

    func testRestoredArrangementStillOnlyNarrowsVisibleItems() {
        let ok = MediaItem(id: "ok", name: "Ok", type: .movie, genres: ["Family"])
        let restored = FinletGridArrangement(sort: .kidUseful, genre: "Horror")
        XCTAssertTrue(restored.apply(to: [ok]).isEmpty)
    }
}
