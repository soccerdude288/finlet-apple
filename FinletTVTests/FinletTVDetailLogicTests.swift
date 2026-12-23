import XCTest
@testable import FinletTV

/// Detail depth, the series page, trailers and the Download-all guard.
final class FinletTVDetailLogicTests: XCTestCase {
    private func episode(
        _ id: String,
        season: Int?,
        index: Int?,
        name: String = "Stumpfest",
        played: Bool = false
    ) -> MediaItem {
        MediaItem(
            id: id,
            name: name,
            type: .episode,
            officialRating: "TV-Y",
            runTimeTicks: 22 * 60 * 10_000_000,
            userData: UserItemData(played: played),
            seriesId: "series",
            seriesName: "Gravity Falls",
            indexNumber: index,
            parentIndexNumber: season
        )
    }

    private func resume(_ position: Double, of duration: Double) -> ResumeState {
        ResumeState(positionSeconds: position, durationSeconds: duration)
    }

    // MARK: Resume / Start Over

    func testMovieWithProgressReadsResumeWithTimeAndOffersStartOver() {
        let movie = finletTVMovie("m")
        let states = ["m": resume(34 * 60 + 12, of: 7200)]
        XCTAssertEqual(
            FinletTVDetailLogic.playLabel(for: movie, seriesTarget: nil, resume: { states[$0] }),
            "Resume 34:12"
        )
        XCTAssertEqual(
            FinletTVDetailLogic.startOverTarget(for: movie, seriesTarget: nil, resume: { states[$0] })?.id,
            "m"
        )
    }

    func testPositionThePlayerWouldIgnoreReadsPlayWithoutStartOver() {
        let movie = finletTVMovie("m")
        // Under the player's 5 s floor, and past its 95 % ceiling.
        for state in [resume(3, of: 7200), resume(7000, of: 7200)] {
            XCTAssertEqual(FinletTVDetailLogic.playLabel(for: movie, seriesTarget: nil, resume: { _ in state }), "Play")
            XCTAssertNil(FinletTVDetailLogic.startOverTarget(for: movie, seriesTarget: nil, resume: { _ in state }))
        }
    }

    func testClockFormatsHours() {
        XCTAssertEqual(FinletTVDetailLogic.clock(3852), "1:04:12")
        XCTAssertEqual(FinletTVDetailLogic.clock(65), "1:05")
    }

    func testSeriesLabelNamesTheEpisode() {
        let series = MediaItem(id: "series", name: "Gravity Falls", type: .series)
        let target = episode("e", season: 2, index: 5)
        XCTAssertEqual(
            FinletTVDetailLogic.playLabel(for: series, seriesTarget: target, resume: { _ in self.resume(600, of: 1320) }),
            "Resume S2 E5"
        )
        XCTAssertEqual(FinletTVDetailLogic.playLabel(for: series, seriesTarget: target, resume: { _ in nil }), "Play S2 E5")
        XCTAssertEqual(FinletTVDetailLogic.playLabel(for: series, seriesTarget: nil, resume: { _ in nil }), "Play")
    }

    func testFromBeginningDropsTheServerPosition() {
        var movie = finletTVMovie("m")
        movie.userData = UserItemData(playbackPositionTicks: 600 * 10_000_000)
        XCTAssertNil(FinletTVDetailLogic.fromBeginning(movie).userData?.playbackPositionTicks)
    }

    @MainActor
    func testStartOverPathLeavesNoResumeForThePlayer() {
        let harness = FinletTVStoreHarness()
        defer { harness.tearDown() }
        var movie = finletTVMovie("m")
        movie.runTimeTicks = 7200 * 10_000_000
        movie.userData = UserItemData(playbackPositionTicks: 600 * 10_000_000, lastPlayedDate: "2026-11-08T10:00:00Z")
        harness.store.mergeServerResume([movie])
        XCTAssertNotNil(harness.store.continueStates["m"])
        // What Start Over does before `store.play` (which merges again).
        harness.store.clearResume(itemID: "m")
        harness.store.mergeServerResume([FinletTVDetailLogic.fromBeginning(movie)])
        XCTAssertNil(harness.store.continueStates["m"])
    }

    // MARK: Ends at

    func testEndsAtCountsFromTheResumePoint() {
        var movie = finletTVMovie("m")
        movie.runTimeTicks = 7200 * 10_000_000
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(FinletTVDetailLogic.endsAt(for: movie, resume: nil, now: now), now.addingTimeInterval(7200))
        XCTAssertEqual(
            FinletTVDetailLogic.endsAt(for: movie, resume: resume(1200, of: 7200), now: now),
            now.addingTimeInterval(6000)
        )
        XCTAssertNil(FinletTVDetailLogic.endsAt(
            for: MediaItem(id: "s", name: "S", type: .series, runTimeTicks: 1), resume: nil, now: now
        ))
        let text = FinletTVDetailLogic.endsAtText(
            Date(timeIntervalSince1970: 21 * 3600 + 42 * 60),
            locale: Locale(identifier: "en_US"),
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(text.replacingOccurrences(of: "\u{202F}", with: " "), "Ends at 9:42 PM")
    }

    // MARK: Scores and collection title

    func testScores() {
        var movie = finletTVMovie("m")
        XCTAssertNil(FinletTVDetailLogic.communityScore(movie))
        movie.communityRating = 7.43
        movie.criticRating = 86.6
        XCTAssertEqual(FinletTVDetailLogic.communityScore(movie), "7.4")
        XCTAssertEqual(FinletTVDetailLogic.criticScore(movie), "87%")
    }

    func testCollectionRowTitle() {
        XCTAssertEqual(FinletTVDetailLogic.collectionRowTitle("Aladdin Collection"), "Part of the Aladdin Collection")
        XCTAssertEqual(FinletTVDetailLogic.collectionRowTitle("Grown-Ups"), "Part of Grown-Ups")
    }

    // MARK: Series page

    func testRailOpensOnTheTargetWhenItIsInTheSeasonShown() {
        let shown = (1...10).map { episode("e" + String($0), season: 2, index: $0) }
        XCTAssertEqual(FinletTVDetailLogic.railAnchor(displayed: shown, seriesTarget: shown[5])?.id, "e6")
        let elsewhere = episode("x", season: 3, index: 1)
        XCTAssertEqual(FinletTVDetailLogic.railAnchor(displayed: shown, seriesTarget: elsewhere)?.id, "e1")
    }

    @MainActor
    func testSeriesResumeTargetPicksTheResumedEpisodeInALaterSeason() {
        let list = [
            episode("a", season: 1, index: 1, played: true),
            episode("b", season: 2, index: 6),
            episode("c", season: 2, index: 7)
        ]
        let target = AppStore.seriesPlayTarget(in: list) { $0 == "b" ? 0.4 : nil }
        XCTAssertEqual(target?.id, "b")
        XCTAssertEqual(SeasonGroup(season: target?.parentIndexNumber, episodes: []).id, "s2")
    }

    /// The most recently played episode (E38) beats an older one (E2).
    @MainActor
    func testSeriesTargetIsTheLatestInProgressEpisode() {
        let list = [episode("e2", season: 1, index: 2), episode("e38", season: 1, index: 38), episode("e40", season: 1, index: 40)]
        let states = [
            "e2": ResumeState(positionSeconds: 156, durationSeconds: 215, updatedAt: Date(timeIntervalSince1970: 1_000)),
            "e38": ResumeState(positionSeconds: 572, durationSeconds: 664, updatedAt: Date(timeIntervalSince1970: 9_000))
        ]
        XCTAssertEqual(FinletTVDetailLogic.seriesTarget(in: list) { states[$0] }?.id, "e38")
        XCTAssertEqual(FinletTVDetailLogic.seriesTarget(in: list) { _ in nil }?.id, "e2", "no progress: first unplayed")
    }

    /// Next up is S2 E4, not S5 E2.
    @MainActor
    func testSeriesTargetOrdersBySeasonThenEpisode() {
        let list = [
            episode("s2e3", season: 2, index: 3, played: true),
            episode("s2e4", season: 2, index: 4),
            episode("s5e2", season: 5, index: 2),
            episode("sp1", season: 0, index: 1)
        ]
        XCTAssertEqual(AppStore.seriesPlayTarget(in: list) { _ in nil }?.id, "s2e4")
    }

    func testEpisodeCardLeadsWithTheEpisode() {
        let item = episode("e", season: 1, index: 6)
        XCTAssertEqual(cardEpisodeOwnTitle(for: item), "6. Stumpfest")
        XCTAssertEqual(cardEpisodeOwnSubText(for: item), "22 min")
        XCTAssertEqual(FinletTVDetailLogic.episodeCardTitle(item), "6. Stumpfest")
        // Continue Watching (the default) still names the show.
        XCTAssertEqual(cardEpisodeTitle(for: item), "Gravity Falls")
    }

    // MARK: Download all

    func testSaveAllConfirmationNamesTheCount() {
        let series = MediaItem(id: "s", name: "Modern Family", type: .series)
        XCTAssertEqual(FinletTVDetailLogic.saveAllConfirmation(for: series, count: 130).title, "Save all 130 episodes?")
        let box = MediaItem(id: "b", name: "Toy Story", type: .boxSet)
        XCTAssertEqual(FinletTVDetailLogic.saveAllConfirmation(for: box, count: 1).title, "Save all 1 title?")
        XCTAssertEqual(FinletTVDetailLogic.saveAllConfirmation(for: series, count: nil).title, "Save every episode of Modern Family?")
    }

    // MARK: Trailers

    func testYouTubeIDsFromEveryLinkShape() {
        let cases = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ": "dQw4w9WgXcQ",
            "http://youtube.com/watch?feature=x&v=abc-_123": "abc-_123",
            "https://youtu.be/dQw4w9WgXcQ": "dQw4w9WgXcQ",
            "https://m.youtube.com/shorts/ABCDEF": "ABCDEF",
            "https://www.youtube.com/embed/xyz": "xyz"
        ]
        for (link, id) in cases {
            XCTAssertEqual(FinletTVYouTube.videoID(from: URL(string: link)!), id, link)
        }
        XCTAssertNil(FinletTVYouTube.videoID(from: URL(string: "https://vimeo.com/123")!))
        XCTAssertNil(FinletTVYouTube.videoID(from: URL(string: "https://www.youtube.com/watch?v=a%2Fb")!))
        XCTAssertEqual(FinletTVYouTube.appURL(videoID: "dQw4w9WgXcQ")?.absoluteString, "youtube://watch/dQw4w9WgXcQ")
    }

    private let youTube = [RemoteTrailer(url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")]

    func testGrownUpGetsTheYouTubeHandoffWhenTheAppIsInstalled() {
        let route = FinletTVTrailerRoute.resolve(
            localTrailers: [], remoteTrailers: youTube, isGrownUp: true, canOpen: { _ in true }
        )
        XCTAssertEqual(route, .youTube(URL(string: "youtube://watch/dQw4w9WgXcQ")!))
    }

    func testNoButtonWhenYouTubeIsNotInstalled() {
        XCTAssertNil(FinletTVTrailerRoute.resolve(
            localTrailers: [], remoteTrailers: youTube, isGrownUp: true, canOpen: { _ in false }
        ))
    }

    /// The YouTube route leaves the app for an unfiltered service: a kid
    /// never gets it, whether or not the app is installed.
    func testKidNeverGetsTheYouTubeRoute() {
        var asked = false
        let route = FinletTVTrailerRoute.resolve(
            localTrailers: [], remoteTrailers: youTube, isGrownUp: false,
            canOpen: { _ in asked = true; return true }
        )
        XCTAssertNil(route)
        XCTAssertFalse(asked, "a kid profile should not even probe for the YouTube app")
    }

    func testLocalTrailerWinsAndKidsMayHaveIt() {
        let local = MediaItem(id: "t", name: "Trailer", type: .video)
        for grownUp in [true, false] {
            XCTAssertEqual(FinletTVTrailerRoute.resolve(
                localTrailers: [local], remoteTrailers: youTube, isGrownUp: grownUp, canOpen: { _ in true }
            ), .local(local))
        }
    }

    /// `localTrailers(for:)` admits an unrated trailer on its title's rating;
    /// it must play under that rating, not be refused as unrated.
    @MainActor
    func testUnratedLocalTrailerPlaysUnderItsTitlesRatingForAKid() {
        let harness = FinletTVStoreHarness()
        defer { harness.tearDown() }
        harness.enterKid()
        let parent = finletTVMovie("m", rating: "TV-Y")
        let trailer = MediaItem(id: "t", name: "Trailer", type: .video)
        XCTAssertTrue(harness.store.isBlocked(trailer))
        let playable = FinletTVTrailerButton.playable(trailer, parent: parent, seriesRating: nil)
        XCTAssertFalse(harness.store.isBlocked(playable))
        // A trailer of a title the kid can't see stays blocked.
        let blocked = FinletTVTrailerButton.playable(trailer, parent: finletTVMovie("r", rating: "R"), seriesRating: nil)
        XCTAssertTrue(harness.store.isBlocked(blocked))
    }

    // MARK: Collection index

    @MainActor
    func testMembershipAndRowsFilterForKids() {
        let boxSet = MediaItem(id: "bs", name: "Aladdin Collection", type: .boxSet)
        let aladdin = finletTVMovie("a", rating: "G")
        let sequel = finletTVMovie("b", rating: "G")
        let grown = finletTVMovie("c", rating: "R")
        let map = FinletTVCollectionIndex.membership([(boxSet, [aladdin, sequel, grown])])
        XCTAssertEqual(map["a"]?.map(\.id), ["bs"])

        let members = ["bs": [aladdin, sequel, grown]]
        let kidVisible: ([MediaItem]) -> [MediaItem] = { $0.filter { $0.officialRating != "R" } }
        let rows = FinletTVCollectionIndex.rows(
            for: "a", membership: map, members: members, isBlocked: { _ in false }, visible: kidVisible
        )
        XCTAssertEqual(rows.first?.members.map(\.id), ["b"], "the title itself and the R member are left out")

        // Only member left is the title itself → no row.
        XCTAssertTrue(FinletTVCollectionIndex.rows(
            for: "a", membership: map, members: ["bs": [aladdin, grown]], isBlocked: { _ in false }, visible: kidVisible
        ).isEmpty)
        // A catch-all shelf with series in it is not a franchise row.
        let shelf = MediaItem(id: "kids", name: "Kids", type: .boxSet)
        let show = MediaItem(id: "sh", name: "Show", type: .series, officialRating: "G")
        let shelfMap = FinletTVCollectionIndex.membership([(boxSet, [aladdin, sequel]), (shelf, [aladdin, sequel, show])])
        let shelfRows = FinletTVCollectionIndex.rows(
            for: "a", membership: shelfMap, members: ["bs": [aladdin, sequel], "kids": [aladdin, sequel, show]],
            isBlocked: { _ in false }, visible: { $0 }
        )
        XCTAssertEqual(shelfRows.map(\.boxSet.id), ["bs"])

        // A blocked box set → no row.
        XCTAssertTrue(FinletTVCollectionIndex.rows(
            for: "a", membership: map, members: members, isBlocked: { _ in true }, visible: { $0 }
        ).isEmpty)
    }
}
