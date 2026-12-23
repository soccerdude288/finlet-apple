import XCTest
@testable import Finlet

// MARK: - Kid Browse facets
// Genres/tags on Browse must come from visible titles for a kid — raw
// libraryFilters include adult dead ends (Crime, centuries) whose grids then
// empty out behind the parental filter.

final class FinletBrowseFacetsTests: XCTestCase {

    func testHomeOfflineEmptyExplainsConnectionWithoutRetry() {
        let copy = FinletCopy()
        for serverAnswered in [false, true] {
            let presentation = FinletHomeEmptyPresentation.resolve(
                offline: true, serverAnswered: serverAnswered
            )
            XCTAssertEqual(presentation.title(copy), copy.emptyHomeTitle)
            XCTAssertTrue(presentation.hint(copy).contains("offline"))
            XCTAssertEqual(presentation.systemImage, "wifi.slash")
            XCTAssertFalse(presentation.offersRetry)
        }
    }

    func testHomeOnlineFailedRefreshOffersRetry() {
        let presentation = FinletHomeEmptyPresentation.resolve(offline: false, serverAnswered: false)
        let copy = FinletCopy()

        XCTAssertEqual(presentation.title(copy), copy.loadFailedTitle)
        XCTAssertEqual(presentation.hint(copy), copy.loadFailedHint)
        XCTAssertEqual(presentation.systemImage, "wifi.exclamationmark")
        XCTAssertTrue(presentation.offersRetry)
    }

    func testHomeServerAnsweredEmptyHasEmptyCopy() {
        let presentation = FinletHomeEmptyPresentation.resolve(offline: false, serverAnswered: true)
        let copy = FinletCopy()

        XCTAssertEqual(presentation.title(copy), copy.emptyHomeTitle)
        XCTAssertEqual(presentation.hint(copy), copy.emptyHomeHint)
        XCTAssertEqual(presentation.systemImage, "popcorn")
        XCTAssertFalse(presentation.offersRetry)
    }

    func testBareBrowseOnlineFailureOffersRetry() {
        let presentation = FinletBrowseBarePresentation.resolve(offline: false, serverAnswered: false)
        let copy = FinletCopy()

        XCTAssertEqual(presentation.title(copy), copy.loadFailedTitle)
        XCTAssertEqual(presentation.hint(copy), copy.loadFailedHint)
        XCTAssertEqual(presentation.systemImage, "wifi.exclamationmark")
        XCTAssertTrue(presentation.offersRetry)
    }

    func testBareBrowseServerAnsweredEmptyHasEmptyCopy() {
        let presentation = FinletBrowseBarePresentation.resolve(offline: false, serverAnswered: true)
        let copy = FinletCopy()

        XCTAssertEqual(presentation.title(copy), copy.emptyBrowseTitle)
        XCTAssertEqual(presentation.hint(copy), copy.emptyBrowseHint)
        XCTAssertEqual(presentation.systemImage, "square.grid.2x2")
        XCTAssertFalse(presentation.offersRetry)
    }

    func testBareBrowseOfflineHasOfflineCopyEvenAfterFailedRefresh() {
        let copy = FinletCopy()
        for serverAnswered in [false, true] {
            let presentation = FinletBrowseBarePresentation.resolve(
                offline: true, serverAnswered: serverAnswered
            )
            XCTAssertEqual(presentation.title(copy), copy.emptyBrowseTitle)
            XCTAssertEqual(presentation.hint(copy), copy.emptyBrowseOfflineHint)
            XCTAssertEqual(presentation.systemImage, "wifi.slash")
            XCTAssertFalse(presentation.offersRetry)
        }
    }

    func testSearchRequeriesSameTermForNewProfileAndRejectsOldCompletion() {
        let adult = FinletSearchIdentity(term: "star", profileID: "grown-up")
        let kid = FinletSearchIdentity(term: "star", profileID: "kid")
        let adultHit = MediaItem(id: "adult-hit", name: "Adult Star", type: .movie)
        let kidHit = MediaItem(id: "kid-hit", name: "Kid Star", type: .movie)
        var state = FinletSearchState()

        let adultRequest = state.begin(for: adult)
        state.complete(.success([adultHit]), for: adult, requestID: adultRequest)
        XCTAssertEqual(state.results(for: adult).map(\.id), ["adult-hit"])

        // A profile change hides the previous account's hits before its task runs.
        XCTAssertTrue(state.results(for: kid).isEmpty)
        XCTAssertEqual(state.phase(for: kid), .loading)
        let kidRequest = state.begin(for: kid)
        XCTAssertTrue(state.results(for: kid).isEmpty)

        // The previous request finishes after the new one has started.
        state.complete(.success([adultHit]), for: adult, requestID: adultRequest)
        XCTAssertTrue(state.results(for: kid).isEmpty)
        state.complete(.success([kidHit]), for: kid, requestID: kidRequest)
        XCTAssertEqual(state.results(for: kid).map(\.id), ["kid-hit"])
        XCTAssertEqual(state.phase(for: kid), .loaded)

        // An even later old completion cannot replace the new account's hits.
        state.complete(.success([adultHit]), for: adult, requestID: adultRequest)
        XCTAssertEqual(state.results(for: kid).map(\.id), ["kid-hit"])
    }

    func testSearchRefreshFailureKeepsHitsAndRetryClearsWarning() {
        let identity = FinletSearchIdentity(term: "star", profileID: "kid")
        let otherProfile = FinletSearchIdentity(term: "star", profileID: "grown-up")
        let hit = MediaItem(id: "hit", name: "Star", type: .movie)
        var state = FinletSearchState()

        let firstRequest = state.begin(for: identity)
        state.complete(.failure(QueryError()), for: identity, requestID: firstRequest)
        XCTAssertEqual(state.phase(for: identity), .failed)
        XCTAssertFalse(state.refreshFailed(for: identity))

        let loadedRequest = state.begin(for: identity)
        state.complete(.success([hit]), for: identity, requestID: loadedRequest)
        let failedRefresh = state.begin(for: identity)
        state.complete(.failure(QueryError()), for: identity, requestID: failedRefresh)
        XCTAssertEqual(state.results(for: identity).map(\.id), ["hit"])
        XCTAssertEqual(state.phase(for: identity), .loaded)
        XCTAssertTrue(state.refreshFailed(for: identity))
        XCTAssertFalse(state.refreshFailed(for: otherProfile))

        let retry = state.begin(for: identity)
        state.complete(.success([hit]), for: identity, requestID: retry)
        XCTAssertFalse(state.refreshFailed(for: identity))
    }

    func testDelayedPlaylistResponseCannotCrossProfileSwitch() {
        let grownUp = MediaItem(id: "adult-list", name: "Date Night", type: .playlist)
        let kid = MediaItem(id: "kid-list", name: "Cartoons", type: .playlist)
        var state = FinletBrowsePlaylistState()

        let grownUpRequest = state.begin(for: "grown-up")
        state.complete([grownUp], for: "grown-up", requestID: grownUpRequest)
        XCTAssertEqual(state.visible(for: "grown-up").map(\.name), ["Date Night"])

        // The profile changes before the new task has even started.
        XCTAssertTrue(state.visible(for: "kid").isEmpty)
        let kidRequest = state.begin(for: "kid")
        XCTAssertTrue(state.visible(for: "kid").isEmpty)

        state.complete([grownUp], for: "grown-up", requestID: grownUpRequest)
        XCTAssertTrue(state.visible(for: "kid").isEmpty)

        state.complete([kid], for: "kid", requestID: kidRequest)
        XCTAssertEqual(state.visible(for: "kid").map(\.name), ["Cartoons"])
    }

    func testGrownUpKeepsTheServerList() {
        let server = ["Crime", "Comedy", "Kids"]
        let items = [MediaItem(id: "1", name: "Peppa", type: .series, genres: ["Kids"])]
        XCTAssertEqual(
            FinletBrowseFacets.facets(server: server, from: items, keyPath: \.genres, grownUp: true),
            server
        )
    }

    func testKidOnlyKeepsFacetsPresentOnVisibleItems() {
        let server = ["Crime", "Comedy", "Kids", "Action"]
        let items = [
            MediaItem(id: "1", name: "Peppa", type: .series, genres: ["Kids"]),
            MediaItem(id: "2", name: "Paddington", type: .movie, genres: ["Comedy", "Kids"]),
        ]
        XCTAssertEqual(
            FinletBrowseFacets.facets(server: server, from: items, keyPath: \.genres, grownUp: false),
            ["Comedy", "Kids"]
        )
    }

    func testKidSeesFewerNeverMore() {
        let server = ["Drama", "History"]
        let items = [MediaItem(id: "1", name: "Peppa", type: .series, genres: ["Kids"])]
        XCTAssertEqual(
            FinletBrowseFacets.facets(server: server, from: items, keyPath: \.genres, grownUp: false),
            []
        )
    }

    func testKidTagsIntersectTheSameWay() {
        let server = ["1900s", "Animals", "Bedtime"]
        let items = [MediaItem(id: "1", name: "Peppa", type: .series, tags: ["Animals", "Bedtime"])]
        XCTAssertEqual(
            FinletBrowseFacets.facets(server: server, from: items, keyPath: \.tags, grownUp: false),
            ["Animals", "Bedtime"]
        )
    }

    /// Crime on a G-rated title still surfaces (not a dead end); adult-only
    /// server genres with no visible carrier disappear.
    func testKidDropsServerGenresWithNoVisibleCarrier() {
        let server = ["Action", "Crime", "Horror", "Family"]
        let items = [
            MediaItem(id: "1", name: "Mouse Detective", type: .movie, genres: ["Crime", "Family"]),
        ]
        XCTAssertEqual(
            FinletBrowseFacets.facets(server: server, from: items, keyPath: \.genres, grownUp: false),
            ["Crime", "Family"]
        )
    }
}

// MARK: - Home feature (hero)
// The hero is the largest thing on Home, so it is the worst place for the
// parental filter to be skipped. It is picked from rows AFTER `visible`
// runs — these pin that, the source order, and the lift out of its row.

final class FinletHomeFeatureTests: XCTestCase {

    private let resumeKid = MediaItem(id: "r1", name: "Sunny Harbor", type: .episode, officialRating: "TV-Y")
    private let resumeAdult = MediaItem(id: "r0", name: "Night Shift", type: .movie, officialRating: "R")
    private let nextUp = MediaItem(id: "n1", name: "Lighthouse Picnic", type: .episode)
    private let recent = MediaItem(id: "a1", name: "Starlight Lullaby", type: .movie, officialRating: "G")

    /// Stands in for `AppStore.visibleItems` on a kid profile: R is out.
    private func kidVisible(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { $0.officialRating != "R" }
    }

    private func rows(keep: [MediaItem] = [], next: [MediaItem] = [], latest: [MediaItem] = []) -> [HomeRow] {
        [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: keep),
            HomeRow(title: "Next Up", kind: .nextUp, items: next),
            HomeRow(title: "Movies", kind: .library(collectionType: "movies"), items: [resumeAdult]),
            HomeRow(title: "Recently Added", kind: .recentlyAdded, items: latest),
        ]
    }

    func testResumeLeadsWhenThereIsOne() {
        let pick = FinletHomeFeature.pick(rows: rows(keep: [resumeKid], next: [nextUp], latest: [recent]), visible: { $0 })
        XCTAssertEqual(pick?.item.id, "r1")
        XCTAssertEqual(pick?.source, .resume)
        XCTAssertEqual(pick?.rowKey, "keepWatching")
    }

    func testFilteredResumeItemIsNeverFeatured() {
        let pick = FinletHomeFeature.pick(
            rows: rows(keep: [resumeAdult, resumeKid], latest: [recent]),
            visible: kidVisible
        )
        XCTAssertEqual(pick?.item.id, "r1", "the R title in front is skipped, not featured")
    }

    func testFallsBackThroughNextUpToRecentlyAdded() {
        XCTAssertEqual(
            FinletHomeFeature.pick(rows: rows(keep: [resumeAdult], next: [nextUp], latest: [recent]), visible: kidVisible)?.source,
            .nextUp
        )
        let latestOnly = FinletHomeFeature.pick(rows: rows(keep: [resumeAdult], latest: [recent]), visible: kidVisible)
        XCTAssertEqual(latestOnly?.item.id, "a1")
        XCTAssertEqual(latestOnly?.source, .recentlyAdded)
    }

    /// Library rows are not a feature source — only an R title is there, and
    /// a filter that hid everything else must leave no hero rather than it.
    func testNothingVisibleMeansNoFeature() {
        XCTAssertNil(FinletHomeFeature.pick(rows: rows(keep: [resumeAdult]), visible: kidVisible))
    }

    func testFeatureIsLiftedOutOfItsOwnRowOnly() {
        let all = rows(keep: [resumeKid, recent], latest: [resumeKid, recent])
        let pick = FinletHomeFeature.pick(rows: all, visible: kidVisible)
        XCTAssertEqual(
            FinletHomeFeature.rowItems(all[0], visible: kidVisible, feature: pick).map(\.id), ["a1"]
        )
        XCTAssertEqual(
            FinletHomeFeature.rowItems(all[3], visible: kidVisible, feature: pick).map(\.id), ["r1", "a1"],
            "another row keeps its copy"
        )
        XCTAssertEqual(
            FinletHomeFeature.rowItems(all[2], visible: kidVisible, feature: pick), [],
            "rows still filter"
        )
    }

    func testRemainingTimeReadsInMinutesAndHours() {
        XCTAssertEqual(FinletHomeHero.remainingText(runtimeMinutes: 100, fraction: 0.5), "50 min left")
        XCTAssertEqual(FinletHomeHero.remainingText(runtimeMinutes: 150, fraction: 0.1), "2 hr 15 min left")
        XCTAssertEqual(FinletHomeHero.remainingText(runtimeMinutes: 120, fraction: 0), "2 hr left")
        XCTAssertNil(FinletHomeHero.remainingText(runtimeMinutes: nil, fraction: 0.5))
        XCTAssertNil(FinletHomeHero.remainingText(runtimeMinutes: 90, fraction: 1))
    }
}
