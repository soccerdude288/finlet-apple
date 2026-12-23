import XCTest
@testable import FinletTV

// Kid gate: box sets, offline shows, extras, Detail and Go to Show, and
// rollback after a failed write.

@MainActor
final class FinletTVReviewFixTests: XCTestCase {
    private var harness: FinletTVStoreHarness!
    private var store: AppStore { harness.store }

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
        HomeShelfStubLog.cleared = []
        HomeShelfStubLog.fail = false
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func boxSet(_ id: String, rating: String? = nil) -> MediaItem {
        var item = MediaItem(id: id, name: "Box \(id)", type: .boxSet, officialRating: rating)
        item.backdropImageTags = ["b"]
        return item
    }

    private func series(_ id: String, rating: String?) -> MediaItem {
        MediaItem(id: id, name: "Show \(id)", type: .series, officialRating: rating)
    }

    // MARK: H1

    func testKidBillboardAndRowsSkipAnUnratedBoxSetUntilAMemberIsVisible() {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterKid()
        let grownUps = boxSet("grown"), kids = boxSet("kids")
        let rows = [HomeRow(title: "Favorites", kind: .favorites, items: [grownUps, kids])]
        let pick = {
            FinletTVHomeFeatured.titles(rows: rows, visible: self.store.visibleItems,
                                        isUnstarted: { _ in true }, seed: "s")
        }
        XCTAssertTrue(pick().isEmpty, "members unknown: no box set is a kid's billboard")

        store.noteBoxSetMembers(grownUps, members: [finletTVMovie("r", rating: "R")])
        store.noteBoxSetMembers(kids, members: [finletTVMovie("y", rating: "TV-Y")])
        XCTAssertEqual(pick().map(\.id), ["kids"])
        XCTAssertEqual(store.visibleItems(rows[0].items).map(\.id), ["kids"])
    }

    func testKidBoxSetDetailNeverRendersASetWithNoVisibleMembers() async {
        harness.api.itemsByParent = ["grown": [finletTVMovie("r", rating: "R")]]
        harness.installActiveServer()
        harness.goOnline()
        harness.enterKid()
        let grownUps = boxSet("grown")
        await store.resolveSeriesRatings(for: [grownUps])
        XCTAssertNil(FinletTVDetailLogic.gated(local: grownUps, fetched: nil, isBlocked: store.isBlocked))
        harness.enterGrownUp()
        XCTAssertEqual(FinletTVDetailLogic.gated(local: grownUps, fetched: nil, isBlocked: store.isBlocked)?.id, "grown")
    }

    // MARK: M1

    func testDetailGatesALocalMatchLikeAFetchedOne() {
        harness.enterKid()
        store.noteSeriesRatings(from: [series("teen", rating: "TV-14"), series("bluey", rating: "TV-Y")])
        let blocked = series("teen", rating: "TV-14")
        XCTAssertNil(FinletTVDetailLogic.gated(local: blocked, fetched: nil, isBlocked: store.isBlocked))
        XCTAssertNil(FinletTVDetailLogic.gated(local: nil, fetched: blocked, isBlocked: store.isBlocked))
        XCTAssertEqual(
            FinletTVDetailLogic.gated(local: series("bluey", rating: "TV-Y"), fetched: nil, isBlocked: store.isBlocked)?.id,
            "bluey"
        )
    }

    func testGoToShowIsOfferedOnlyForAShowTheKidMaySee() {
        harness.enterKid()
        XCTAssertTrue(store.finletTVIsShowBlocked("s1"), "rating unknown: fail closed")
        store.noteSeriesRatings(from: [series("s1", rating: "TV-Y"), series("s2", rating: "TV-14"), series("s3", rating: nil)])
        XCTAssertFalse(store.finletTVIsShowBlocked("s1"))
        XCTAssertTrue(store.finletTVIsShowBlocked("s2"))
        XCTAssertTrue(store.finletTVIsShowBlocked("s3"), "an unrated show")

        let episode = MediaItem(id: "e", name: "Ep", type: .episode, officialRating: "TV-Y", seriesId: "s2")
        let actions = FinletTVHomeCardActions.resolve(
            item: episode, rowKind: .nextUp, isPlayed: false, resumeFraction: nil,
            canEditWatchState: false, offline: false, showBlocked: store.finletTVIsShowBlocked("s2")
        )
        XCTAssertFalse(actions.goToShow)

        harness.enterGrownUp()
        XCTAssertFalse(store.finletTVIsShowBlocked("s2"))
    }

    // MARK: H2

    func testOfflineKidSearchAndDetailKeepADownloadedShow() async {
        XCTAssertTrue(store.offline)
        harness.enterKid()
        var episode = MediaItem(id: "e1", name: "Ep 1", type: .episode, seriesId: "bluey")
        episode.seriesName = "Bluey"
        var record = DownloadRecord(itemID: "e1", phase: .done, progress: 1, item: episode, seriesID: "bluey")
        record.seriesRating = "TV-Y"
        harness.downloads.records = ["e1": record]

        guard case .success(let library) = await store.finletTVSearchLibrary() else {
            return XCTFail("offline search is a success")
        }
        XCTAssertEqual(library.map(\.id), ["bluey"])

        let tile = FinletDownloadsLogic.offlineSeriesItem(id: "bluey", records: harness.downloads.records.values)
        XCTAssertEqual(tile?.officialRating, "TV-Y")
        XCTAssertNotNil(FinletTVDetailLogic.gated(local: tile, fetched: nil, isBlocked: store.isBlocked))
    }

    // MARK: H3

    func testKidSeesTheExtrasOfATitleTheyMayWatch() async {
        harness.api.specialFeaturesResult = [MediaItem(id: "x", name: "Sing-Along", type: .video)]
        harness.installActiveServer()
        harness.goOnline()
        harness.enterKid()

        let extras = await store.specialFeatures(for: finletTVMovie("m", rating: "TV-Y"))
        XCTAssertEqual(store.visibleItems(extras).map(\.id), ["x"], "Detail's Extras row renders")
        let blocked = await store.specialFeatures(for: finletTVMovie("r", rating: "R"))
        XCTAssertTrue(blocked.isEmpty)
    }

    // MARK: L2

    func testFailedRemoveFromContinueWatchingPutsTheCardAndPositionBack() async {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterGrownUp()
        HomeShelfStubLog.fail = true
        let item = finletTVMovie("a")
        let resume = ResumeState(positionSeconds: 600, durationSeconds: 5400, updatedAt: Date())
        store.continueStates["a"] = resume
        let rows = [HomeRow(title: "Keep", kind: .keepWatching, items: [item, finletTVMovie("b")])]
        store.homeRows = rows

        let ok = await store.removeFromContinueWatching(item)

        XCTAssertFalse(ok)
        XCTAssertEqual(store.homeRows, rows)
        XCTAssertEqual(store.continueStates["a"], resume)
        XCTAssertNotNil(store.downloadError)
    }
}
