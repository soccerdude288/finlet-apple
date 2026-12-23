import XCTest
@testable import FinletTV

private func movie(_ id: String, _ name: String, type: JellyfinItemType = .movie, year: Int? = nil, played: Bool = false) -> MediaItem {
    var item = MediaItem(id: id, name: name, type: type, officialRating: "G", productionYear: year)
    if played { item.userData = UserItemData(played: true) }
    return item
}

// MARK: - Grid arrangement

final class FinletTVGridArrangementTests: XCTestCase {
    private let items = [
        movie("a", "Aladdin", year: 1992),
        movie("b", "Bluey", type: .series, year: 2018, played: true),
        movie("c", "Cars", year: 2006),
        movie("v", "Birthday", type: .video, year: 2020),
    ]

    func testDirectionReversesNameOrder() {
        var arrangement = FinletTVGridArrangement()
        arrangement.reversed = true
        XCTAssertEqual(arrangement.apply(to: items).map(\.id), ["v", "c", "b", "a"])
    }

    func testDirectionOnYearIsOldestFirst() {
        var arrangement = FinletTVGridArrangement(sort: .releaseYear)
        XCTAssertEqual(arrangement.apply(to: items).map(\.id), ["v", "b", "c", "a"])
        arrangement.reversed = true
        XCTAssertEqual(arrangement.apply(to: items).map(\.id), ["a", "c", "b", "v"])
    }

    func testTypeFilter() {
        XCTAssertEqual(FinletTVGridArrangement(type: .movies).apply(to: items).map(\.id), ["a", "c", "v"])
        XCTAssertEqual(FinletTVGridArrangement(type: .shows).apply(to: items).map(\.id), ["b"])
    }

    func testUnwatchedUsesTheStoreRule() {
        let arrangement = FinletTVGridArrangement(unwatchedOnly: true)
        XCTAssertEqual(arrangement.apply(to: items).map(\.id), ["a", "c", "v"])
        XCTAssertEqual(arrangement.apply(to: items, isPlayed: { $0.id == "a" }).map(\.id), ["b", "c", "v"])
    }

    func testSummaryNamesWhatIsActive() {
        XCTAssertEqual(FinletTVGridArrangement().summary(for: .everything), ["A to Z"])
        let busy = FinletTVGridArrangement(sort: .recentlyAdded, reversed: true, genre: "Comedy", type: .shows, unwatchedOnly: true)
        XCTAssertEqual(busy.summary(for: .everything), ["Recently Added, Oldest First", "Shows", "Unwatched", "Comedy"])
        XCTAssertEqual(FinletTVGridArrangement().summary(for: .playlist(id: "p")), ["Playlist Order"])
        XCTAssertTrue(busy.isFiltered)
    }

    func testLetterRailOnlyInNameOrder() {
        XCTAssertTrue(FinletTVGridArrangement().showsLetterIndex(for: .everything))
        XCTAssertFalse(FinletTVGridArrangement(sort: .releaseYear).showsLetterIndex(for: .everything))
        XCTAssertFalse(FinletTVGridArrangement().showsLetterIndex(for: .playlist(id: "p")))
    }

    func testLetterIndexFilesLikeSortName() {
        XCTAssertEqual(FinletTVGridLetterIndex.letter(for: "The Aristocats"), "A")
        XCTAssertEqual(FinletTVGridLetterIndex.letter(for: "A Bug's Life"), "B")
        XCTAssertEqual(FinletTVGridLetterIndex.letter(for: "Émile"), "E")
        XCTAssertEqual(FinletTVGridLetterIndex.letter(for: "101 Dalmatians"), "#")
        XCTAssertEqual(FinletTVGridLetterIndex.letter(for: "A"), "A", "a one-word title keeps its article")
        let entries = FinletTVGridLetterIndex.entries(for: [
            movie("1", "101 Dalmatians"), movie("2", "The Aristocats"), movie("3", "Aladdin"), movie("4", "Bambi"),
        ])
        XCTAssertEqual(entries.map(\.letter), ["#", "A", "B"])
        XCTAssertEqual(entries.map(\.itemID), ["1", "2", "4"])

        // A server that files "The …" under T: the rail still reads A–Z.
        let unsorted = FinletTVGridLetterIndex.entries(for: [
            movie("b", "Bambi"), movie("t", "Toy Story"), movie("c", "The Clockmaker"),
        ])
        XCTAssertEqual(unsorted.map(\.letter), ["B", "C", "T"])
        XCTAssertEqual(unsorted.map(\.itemID), ["b", "c", "t"])

        // Z to A runs the rail backwards.
        let reversed = FinletTVGridLetterIndex.entries(for: [movie("z", "Zoo"), movie("m", "Moana"), movie("1", "101")])
        XCTAssertEqual(reversed.map(\.letter), ["Z", "M", "#"])
    }

    func testPersistenceRoundTripsAndReadsOldEntries() throws {
        let suite = "FinletTVGridArrangement.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = FinletTVGridArrangementStore(defaults: defaults)
        let arrangement = FinletTVGridArrangement(sort: .releaseYear, reversed: true, genre: "Comedy", type: .movies, unwatchedOnly: true)
        store.save(arrangement, profileID: "kid", gridKey: "everything")
        XCTAssertEqual(store.load(profileID: "kid", gridKey: "everything"), arrangement)
        XCTAssertEqual(store.load(profileID: "grown", gridKey: "everything"), FinletTVGridArrangement())

        // An entry saved before direction and the new filters existed.
        let old = try JSONSerialization.data(withJSONObject: ["sort": "recentlyAdded", "genre": "Drama"])
        defaults.set(old, forKey: FinletTVGridArrangementStore.key(profileID: "kid", gridKey: "old"))
        XCTAssertEqual(store.load(profileID: "kid", gridKey: "old"), FinletTVGridArrangement(sort: .recentlyAdded, genre: "Drama"))
    }
}

// MARK: - Card menu writes, against the recording stub

@MainActor
final class FinletTVCardActionTests: XCTestCase {
    private var harness: FinletTVRecordingHarness!
    private let film = movie("m1", "Moana")

    override func setUp() async throws {
        harness = FinletTVRecordingHarness()
        harness.api.library = [film]
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }

    func testGrownUpGetsWatchedAndFavorite() {
        harness.enterGrownUp()
        XCTAssertEqual(harness.store.finletTVCardActions(for: film), [.markWatched, .addFavorite])
    }

    func testKidGetsFavoriteOnly() {
        harness.enterKid()
        XCTAssertEqual(harness.store.finletTVCardActions(for: film), [.addFavorite])
        harness.store.finletTVSetWatched(film, true)
        XCTAssertFalse(harness.store.isPlayed(film), "a kid cannot change watched state")
    }

    func testPeopleHaveNoMenu() {
        harness.enterGrownUp()
        let person = MediaItem(id: "p", name: "Tom Hanks", type: .person)
        XCTAssertEqual(harness.store.finletTVCardActions(for: person), [])
    }

    func testMarkWatchedWritesOnceAndFlipsTheMenu() async {
        harness.enterGrownUp()
        harness.store.finletTVPerform(.markWatched, on: film)
        await harness.store.playedSyncTask?.value
        harness.store.finletTVSetWatched(film, true)
        XCTAssertTrue(harness.store.isPlayed(film))
        XCTAssertEqual(harness.api.playedWrites.map(\.0), ["m1"])
        XCTAssertEqual(harness.api.playedWrites.map(\.1), [true])
        XCTAssertEqual(harness.store.finletTVCardActions(for: film).first, .markUnwatched)

        harness.store.finletTVPerform(.markUnwatched, on: film)
        await harness.store.playedSyncTask?.value
        XCTAssertFalse(harness.store.isPlayed(film))
        XCTAssertEqual(harness.api.playedWrites.map(\.1), [true, false])
    }

    func testFavoriteIsIdempotent() async {
        harness.enterKid()
        harness.store.finletTVPerform(.addFavorite, on: film)
        harness.store.finletTVSetFavorite(film, true)
        await settle()
        XCTAssertTrue(harness.store.isFavorite(film))
        XCTAssertEqual(harness.api.favoriteWrites.map(\.1), [true], "setting the same state again writes nothing")
        XCTAssertEqual(harness.store.finletTVCardActions(for: film), [.removeFavorite])

        harness.store.finletTVPerform(.removeFavorite, on: film)
        await settle()
        XCTAssertFalse(harness.store.isFavorite(film))
        XCTAssertEqual(harness.api.favoriteWrites.map(\.1), [true, false])
    }
}

// MARK: - Routes

final class FinletTVDiscoveryRouteTests: XCTestCase {
    @MainActor
    func testPersonAndStudioRoutesPushOnTheActiveTab() {
        let navigation = FinletTVNavigation()
        navigation.selection = .search
        navigation.openPerson(id: "p1", name: "Ada Reyes")
        navigation.selection = .browse
        navigation.openStudio(id: "s1", name: "Big Pine Pictures")
        XCTAssertEqual(navigation.searchPath, [.person(id: "p1", name: "Ada Reyes")])
        XCTAssertEqual(navigation.browsePath, [.studio(id: "s1", name: "Big Pine Pictures")])
    }

    func testRoutesRoundTripCodable() throws {
        let routes: [FinletRoute] = [.person(id: "p1", name: "Ada"), .studio(id: "s1", name: "Pine")]
        let data = try JSONEncoder().encode(routes)
        XCTAssertEqual(try JSONDecoder().decode([FinletRoute].self, from: data), routes)
    }
}
