import XCTest
@testable import FinletTV

// The billboard picker, hero copy, shelf captions, the
// card menu rules and the Remove from Continue Watching write.

private func movie(
    _ id: String,
    rating: String? = "TV-Y",
    backdrop: Bool = true,
    played: Bool = false,
    position: Int64 = 0
) -> MediaItem {
    var item = finletTVMovie(id, name: "Movie \(id)", rating: rating)
    if backdrop { item.backdropImageTags = ["bd-\(id)"] }
    if played || position > 0 {
        item.userData = UserItemData(playbackPositionTicks: position, played: played)
    }
    return item
}

private func episode(
    _ id: String,
    series: String? = "Peppa Pig",
    season: Int? = 1,
    number: Int? = 6,
    name: String = "Muddy Puddles"
) -> MediaItem {
    var item = MediaItem(id: id, name: name, type: .episode)
    item.seriesName = series
    item.seriesId = series == nil ? nil : "series-\(id)"
    item.parentIndexNumber = season
    item.indexNumber = number
    item.officialRating = "TV-Y"
    return item
}

private let everything: ([MediaItem]) -> [MediaItem] = { $0 }
private let unstarted: (MediaItem) -> Bool = { item in
    item.userData?.played != true && (item.userData?.playbackPositionTicks ?? 0) <= 0
}

// MARK: - Featured titles

final class FinletTVHomeFeaturedTests: XCTestCase {

    func testNeverFeaturesContinueWatchingOrNextUp() {
        let rows = [
            HomeRow(title: "Keep", kind: .keepWatching, items: [movie("kw")]),
            HomeRow(title: "Next", kind: .nextUp, items: [movie("nu")]),
            HomeRow(title: "Recent", kind: .recentlyAdded, items: [movie("r1"), movie("r2")]),
        ]
        let ids = FinletTVHomeFeatured.titles(rows: rows, visible: everything, isUnstarted: unstarted, seed: "s").map(\.id)
        XCTAssertFalse(ids.contains("kw"))
        XCTAssertFalse(ids.contains("nu"))
        XCTAssertEqual(Set(ids), ["r1", "r2"])
    }

    func testKidFilterRunsFirst() {
        let rows = [
            HomeRow(title: "Recent", kind: .recentlyAdded, items: [movie("r", rating: "R"), movie("y")]),
            HomeRow(title: "Movies", kind: .library(collectionType: "movies"), items: [movie("pg13", rating: "PG-13")]),
        ]
        let kidVisible: ([MediaItem]) -> [MediaItem] = { items in
            items.filter { !ParentalRating.isBlocked(itemRating: $0.officialRating, limit: .tvY) }
        }
        let ids = FinletTVHomeFeatured.titles(rows: rows, visible: kidVisible, isUnstarted: unstarted, seed: "s").map(\.id)
        XCTAssertEqual(ids, ["y"])
    }

    func testKidFallbackNeverUsesABlockedTitle() {
        // Every candidate watched: the fallback still goes through `visible`.
        let rows = [
            HomeRow(title: "Recent", kind: .recentlyAdded, items: [movie("r", rating: "R", played: true), movie("y", played: true)]),
        ]
        let kidVisible: ([MediaItem]) -> [MediaItem] = { items in
            items.filter { !ParentalRating.isBlocked(itemRating: $0.officialRating, limit: .tvY) }
        }
        let ids = FinletTVHomeFeatured.titles(rows: rows, visible: kidVisible, isUnstarted: unstarted, seed: "s").map(\.id)
        XCTAssertEqual(ids, ["y"])
    }

    func testSkipsWatchedStartedAndArtlessTitles() {
        let rows = [
            HomeRow(title: "Recent", kind: .recentlyAdded, items: [
                movie("watched", played: true),
                movie("started", position: 5_000_000_000),
                movie("noart", backdrop: false),
                movie("ok"),
            ]),
        ]
        let ids = FinletTVHomeFeatured.titles(rows: rows, visible: everything, isUnstarted: unstarted, seed: "s").map(\.id)
        XCTAssertEqual(ids, ["ok"])
    }

    func testEpisodesUseTheirSeriesBackdropButAreNotFeatured() {
        var ep = episode("e1")
        ep.parentBackdropItemId = "series-e1"
        ep.parentBackdropImageTags = ["bd"]
        XCTAssertNotNil(ep.backdropImageSource)
        XCTAssertFalse(FinletTVHomeFeatured.isCandidate(ep), "an episode belongs to Next Up, not the billboard")
    }

    func testStablePerSeedAndDifferentAcrossDays() {
        let items = (0..<20).map { movie("m\($0)") }
        let rows = [HomeRow(title: "Recent", kind: .recentlyAdded, items: items)]
        let monday = FinletTVHomeFeatured.titles(rows: rows, visible: everything, isUnstarted: unstarted, seed: "p|2026-11-08")
        let again = FinletTVHomeFeatured.titles(rows: rows, visible: everything, isUnstarted: unstarted, seed: "p|2026-11-08")
        let tuesday = FinletTVHomeFeatured.titles(rows: rows, visible: everything, isUnstarted: unstarted, seed: "p|2026-11-09")
        XCTAssertEqual(monday.map(\.id), again.map(\.id))
        XCTAssertNotEqual(monday.map(\.id), tuesday.map(\.id))
        XCTAssertEqual(monday.count, FinletTVHomeFeatured.maxCount)
    }

    func testLeadComesFromRecentlyAddedAndIsNotCardOne() {
        let recent = (0..<6).map { movie("r\($0)") }
        let library = (0..<6).map { movie("l\($0)") }
        let rows = [
            HomeRow(title: "Recent", kind: .recentlyAdded, items: recent),
            HomeRow(title: "Movies", kind: .library(collectionType: "movies"), items: library),
        ]
        for day in 1...30 {
            let titles = FinletTVHomeFeatured.titles(
                rows: rows, visible: everything, isUnstarted: unstarted, seed: "p|2026-11-\(day)"
            )
            guard let lead = titles.first else { return XCTFail("no lead") }
            XCTAssertTrue(lead.id.hasPrefix("r"), "lead should be recently added (day \(day))")
            XCTAssertNotEqual(lead.id, "r0", "lead must not copy card one (day \(day))")
            XCTAssertEqual(Set(titles.map(\.id)).count, titles.count, "no repeats")
        }
    }

    func testDaySeedIsPerProfileAndDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 23, minute: 59))!
        XCTAssertEqual(FinletTVHomeFeatured.daySeed(profileID: "nina", now: date, calendar: calendar), "nina|2026-10-25")
        XCTAssertNotEqual(
            FinletTVHomeFeatured.daySeed(profileID: "nina", now: date, calendar: calendar),
            FinletTVHomeFeatured.daySeed(profileID: "ivy", now: date, calendar: calendar)
        )
    }

    func testRotationWraps() {
        XCTAssertEqual(FinletTVHomeFeatured.next(after: 0, count: 3), 1)
        XCTAssertEqual(FinletTVHomeFeatured.next(after: 2, count: 3), 0)
        XCTAssertEqual(FinletTVHomeFeatured.next(after: 0, count: 0), 0)
    }
}

// MARK: - Hero copy and captions

final class FinletTVHomeCopyTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")

    func testMovieMetaLineHasYearRatingRuntimeAndEndsAt() {
        var item = finletTVMovie("m", rating: "PG", year: 2006)
        item.runTimeTicks = 90 * 60 * 10_000_000
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 20, minute: 0))!
        let line = FinletTVHeroCopy.metaLine(for: item, now: now, locale: locale)
        XCTAssertTrue(line.hasPrefix("2006 · PG · 1 hr 30 min · Ends at "), line)
        XCTAssertTrue(line.contains("9:30"), line)
    }

    func testSeriesMetaLineHasSeasonsAndNoEndsAt() {
        var show = MediaItem(id: "s", name: "Bluey", type: .series)
        show.productionYear = 2018
        show.officialRating = "TV-Y"
        show.childCount = 3
        show.runTimeTicks = 7 * 60 * 10_000_000
        XCTAssertEqual(FinletTVHeroCopy.metaLine(for: show), "2018 · TV-Y · 3 Seasons")
    }

    func testEpisodeMetaLineLeadsWithTheCode() {
        var ep = episode("e")
        ep.runTimeTicks = 5 * 60 * 10_000_000
        let line = FinletTVHeroCopy.metaLine(for: ep)
        XCTAssertTrue(line.hasPrefix("S1 · E6 · TV-Y · 5 min"), line)
    }

    func testRuntimeText() {
        var item = finletTVMovie("m")
        item.runTimeTicks = 48 * 60 * 10_000_000
        XCTAssertEqual(FinletTVHeroCopy.runtimeText(for: item), "48 min")
        item.runTimeTicks = 120 * 60 * 10_000_000
        XCTAssertEqual(FinletTVHeroCopy.runtimeText(for: item), "2 hr")
    }

    func testBlurbPrefersTaglineThenFirstSentence() {
        var item = finletTVMovie("m")
        item.overview = "A mammoth, a sloth and a tiger walk into a thaw. Then more happens."
        XCTAssertEqual(FinletTVHeroCopy.blurb(for: item), "A mammoth, a sloth and a tiger walk into a thaw.")
        item.taglines = ["  ", "Kiss your nuts goodbye."]
        XCTAssertEqual(FinletTVHeroCopy.blurb(for: item), "Kiss your nuts goodbye.")
    }

    func testEpisodeDisplayTitleIsTheShow() {
        XCTAssertEqual(FinletTVHeroCopy.displayTitle(for: episode("e")), "Peppa Pig")
        XCTAssertEqual(FinletTVHeroCopy.displayTitle(for: finletTVMovie("m", name: "Cars")), "Cars")
    }

    func testEpisodeCardNamesTheShowThenCodeAndTitle() {
        let ep = episode("e")
        XCTAssertEqual(FinletTVShelfCaption.title(for: ep), "Peppa Pig")
        XCTAssertEqual(FinletTVShelfCaption.subtitle(for: ep, resumeFraction: nil), "S1 · E6 · Muddy Puddles")
        XCTAssertEqual(
            FinletTVShelfCaption.spokenLabel(for: ep),
            "Peppa Pig, Season 1, Episode 6, Muddy Puddles"
        )
    }

    func testEpisodeWithoutASeriesNameKeepsItsOwnName() {
        let ep = episode("e", series: nil, season: nil, number: 3, name: "Pilot")
        XCTAssertEqual(FinletTVShelfCaption.title(for: ep), "Pilot")
        XCTAssertEqual(FinletTVShelfCaption.subtitle(for: ep, resumeFraction: nil), "E3")
        XCTAssertEqual(FinletTVShelfCaption.spokenLabel(for: ep), "Episode 3, Pilot")
    }

    func testTimeLeftReplacesRuntimeWhilePartway() {
        var item = finletTVMovie("m", name: "Cars")
        item.runTimeTicks = 100 * 60 * 10_000_000
        XCTAssertEqual(FinletTVShelfCaption.subtitle(for: item, resumeFraction: nil), "1 hr 40 min")
        XCTAssertEqual(FinletTVShelfCaption.subtitle(for: item, resumeFraction: 0.25), "1 hr 15 min left")
        XCTAssertEqual(FinletTVShelfCaption.subtitle(for: item, resumeFraction: 0.9), "10 min left")
        XCTAssertEqual(FinletTVShelfCaption.timeLeft(for: item, resumeFraction: 0.995), nil)
    }

    func testUnreachableCopyNamesTheServerAndAddress() {
        XCTAssertEqual(FinletTVUnreachableCopy.title(serverName: "media-server"), "Can't reach media-server")
        XCTAssertEqual(FinletTVUnreachableCopy.title(serverName: " "), "Can't reach your server")
        let address = ServerAddress(label: "LAN", url: URL(string: "http://media-server.local:8096")!, type: .lan)
        let server = ServerRecord(id: "s", name: "media-server", addresses: [address], activeAddressID: address.id)
        XCTAssertEqual(FinletTVUnreachableCopy.addressText(server), "media-server.local:8096")
        let hint = FinletTVUnreachableCopy.hint(address: "media-server.local:8096", hasDownloads: true)
        XCTAssertTrue(hint.hasPrefix("Finlet couldn't connect to media-server.local:8096."), hint)
        XCTAssertTrue(hint.hasSuffix("Saved titles still play."), hint)
    }
}

// MARK: - Card menu rules

final class FinletTVHomeCardActionTests: XCTestCase {

    func testGrownUpContinueWatchingEpisodeGetsEveryAction() {
        let actions = FinletTVHomeCardActions.resolve(
            item: episode("e"), rowKind: .keepWatching, isPlayed: false,
            resumeFraction: 0.4, canEditWatchState: true, offline: false
        )
        XCTAssertEqual(actions, FinletTVHomeCardActions(
            goToShow: true, playFromBeginning: true, markWatched: true,
            markUnwatched: false, removeFromContinueWatching: true
        ))
    }

    func testKidGetsNoWrites() {
        let actions = FinletTVHomeCardActions.resolve(
            item: episode("e"), rowKind: .keepWatching, isPlayed: false,
            resumeFraction: 0.4, canEditWatchState: false, offline: false
        )
        XCTAssertTrue(actions.goToShow)
        XCTAssertTrue(actions.playFromBeginning)
        XCTAssertFalse(actions.markWatched)
        XCTAssertFalse(actions.markUnwatched)
        XCTAssertFalse(actions.removeFromContinueWatching)
    }

    func testRemoveOnlyInContinueWatchingAndNoWritesOffline() {
        let nextUp = FinletTVHomeCardActions.resolve(
            item: episode("e"), rowKind: .nextUp, isPlayed: false,
            resumeFraction: nil, canEditWatchState: true, offline: false
        )
        XCTAssertFalse(nextUp.removeFromContinueWatching)
        XCTAssertFalse(nextUp.playFromBeginning, "not started: Play already starts at 0:00")
        let offline = FinletTVHomeCardActions.resolve(
            item: episode("e"), rowKind: .keepWatching, isPlayed: false,
            resumeFraction: 0.4, canEditWatchState: true, offline: true
        )
        XCTAssertFalse(offline.markWatched || offline.removeFromContinueWatching)
    }

    func testWatchedPosterOffersUnwatched() {
        let actions = FinletTVHomeCardActions.resolve(
            item: finletTVMovie("m"), rowKind: .recentlyAdded, isPlayed: true,
            resumeFraction: nil, canEditWatchState: true, offline: false
        )
        XCTAssertEqual(actions, FinletTVHomeCardActions(
            goToShow: false, playFromBeginning: false, markWatched: false,
            markUnwatched: true, removeFromContinueWatching: false
        ))
    }

    func testSeriesNeverOffersPlayFromBeginning() {
        let show = MediaItem(id: "s", name: "Bluey", type: .series)
        let actions = FinletTVHomeCardActions.resolve(
            item: show, rowKind: .recentlyAdded, isPlayed: false,
            resumeFraction: 0.5, canEditWatchState: false, offline: false
        )
        XCTAssertTrue(actions.isEmpty)
    }
}

// MARK: - Store actions

/// Records the writes the stub "server" received.
@MainActor
enum HomeShelfStubLog {
    static var cleared: [String] = []
    static var fail = false
}

extension FinletTVStubAPI: HomeShelfUserDataWriting {
    func clearResumePosition(itemID: String) async throws {
        await MainActor.run { HomeShelfStubLog.cleared.append(itemID) }
        if await MainActor.run(body: { HomeShelfStubLog.fail }) { throw FinletTVStubError() }
    }
}

@MainActor
final class FinletTVHomeShelfStoreTests: XCTestCase {
    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
        HomeShelfStubLog.cleared = []
        HomeShelfStubLog.fail = false
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testRowsDropTheItemAndAnEmptiedKeepWatching() {
        let rows = [
            HomeRow(title: "Keep", kind: .keepWatching, items: [movie("a"), movie("b")]),
            HomeRow(title: "Recent", kind: .recentlyAdded, items: [movie("a")]),
        ]
        let once = AppStore.homeRows(rows, removingFromKeepWatching: "a")
        XCTAssertEqual(once[0].items.map(\.id), ["b"])
        XCTAssertEqual(once[1].items.map(\.id), ["a"], "other rows are untouched")
        let twice = AppStore.homeRows(once, removingFromKeepWatching: "b")
        XCTAssertEqual(twice.map(\.kind), [.recentlyAdded])
    }

    func testGrownUpRemoveClearsLocalResumeAndWritesToTheServer() async {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterGrownUp()
        let item = movie("a")
        harness.store.continueStates["a"] = ResumeState(positionSeconds: 600, durationSeconds: 5400, updatedAt: Date())
        harness.store.homeRows = [HomeRow(title: "Keep", kind: .keepWatching, items: [item, movie("b")])]

        let ok = await harness.store.removeFromContinueWatching(item)

        XCTAssertTrue(ok)
        XCTAssertEqual(HomeShelfStubLog.cleared, ["a"])
        XCTAssertNil(harness.store.continueStates["a"])
    }

    func testKidCannotRemove() async {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterKid()
        let item = movie("a")
        harness.store.homeRows = [HomeRow(title: "Keep", kind: .keepWatching, items: [item])]

        let ok = await harness.store.removeFromContinueWatching(item)

        XCTAssertFalse(ok)
        XCTAssertTrue(HomeShelfStubLog.cleared.isEmpty)
        XCTAssertEqual(harness.store.homeRows.first?.items.map(\.id), ["a"])
    }

    func testFailedWriteSaysSo() async {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterGrownUp()
        HomeShelfStubLog.fail = true
        let item = movie("a")
        harness.store.homeRows = [HomeRow(title: "Keep", kind: .keepWatching, items: [item])]

        let ok = await harness.store.removeFromContinueWatching(item)

        XCTAssertFalse(ok)
        XCTAssertNotNil(harness.store.downloadError)
    }

    func testPlayFromBeginningStripsEveryResumePosition() {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterGrownUp()
        let item = movie("a", position: 6_000_000_000)
        harness.store.continueStates["a"] = ResumeState(positionSeconds: 600, durationSeconds: 5400, updatedAt: Date())

        harness.store.playFromBeginning(item)

        XCTAssertNil(harness.store.continueStates["a"], "the player must not find a position to seek to")
        XCTAssertEqual(harness.store.playerTarget?.item.id, "a")
        XCTAssertEqual(harness.store.playerTarget?.item.userData?.playbackPositionTicks, 0)
    }

    func testPlayFromBeginningRespectsTheKidGate() {
        harness.installActiveServer()
        harness.goOnline()
        harness.enterKid()
        harness.store.playFromBeginning(movie("r", rating: "R"))
        XCTAssertNil(harness.store.playerTarget)
    }

    func testClearResumeRequestShape() throws {
        let request = try XCTUnwrap(HomeShelfUserDataRequest.clearResume(
            base: URL(string: "http://host:8096/jf")!, userID: "u1", itemID: "item 1"
        ))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://host:8096/jf/UserItems/item%201/UserData?userId=u1")
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any]
        XCTAssertEqual(body?.count, 1, "only the position changes; Played is left alone")
        XCTAssertEqual(body?["PlaybackPositionTicks"] as? Int, 0)
    }
}

// MARK: - Against the mock server

/// Runs only with `TEST_RUNNER_MT_MOCK_URL` set (scripts/mock_jellyfin.py).
/// Never pointed at my server: these are writes.
final class FinletTVHomeShelfMockTests: XCTestCase {

    func testClearResumeTakesTheItemOutOfResumeAndLeavesPlayedAlone() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MT_MOCK_URL"], let base = URL(string: raw) else {
            throw XCTSkip("Set TEST_RUNNER_MT_MOCK_URL to the mock server URL")
        }
        XCTAssertFalse(raw.contains("media-server"), "this test writes; mock only")
        let client = JellyfinClient(defaults: UserDefaults(suiteName: "HomeShelfMock-\(UUID().uuidString)")!)
        client.baseURL = base
        let auth = try await client.authenticate(username: "alex", password: "x")
        client.accessToken = auth.accessToken
        client.userID = auth.user.id

        let itemID = "movie-003"
        let before = try await userData(base: base, client: client, itemID: itemID)
        let ticks = try XCTUnwrap(before["PlaybackPositionTicks"] as? Int)
        XCTAssertGreaterThan(ticks, 0, "fixture: the mock seeds a resume position for \(itemID)")
        try await client.clearResumePosition(itemID: itemID)

        let after = try await userData(base: base, client: client, itemID: itemID)
        XCTAssertEqual(after["PlaybackPositionTicks"] as? Int, 0)
        XCTAssertEqual(after["Played"] as? Bool, before["Played"] as? Bool)
        let resume = try await client.resumeItems().map(\.id)
        XCTAssertFalse(resume.contains(itemID))

        try await restore(base: base, client: client, itemID: itemID, ticks: ticks, lastPlayed: before["LastPlayedDate"] as? String)
        let restored = try await client.resumeItems().map(\.id)
        XCTAssertTrue(restored.contains(itemID))
    }

    private func userData(base: URL, client: JellyfinClient, itemID: String) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent("UserItems/\(itemID)/UserData"))
        request.setValue(client.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func restore(base: URL, client: JellyfinClient, itemID: String, ticks: Int, lastPlayed: String?) async throws {
        var request = URLRequest(url: base.appendingPathComponent("UserItems/\(itemID)/UserData"))
        request.httpMethod = "POST"
        request.setValue(client.authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["PlaybackPositionTicks": ticks]
        if let lastPlayed { body["LastPlayedDate"] = lastPlayed }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        _ = try await URLSession.shared.data(for: request)
    }
}
