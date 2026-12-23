import XCTest
@testable import FinletTV

// MARK: - Recording stub

/// Answers `items` from a fixed library (honouring searchTerm, type and
/// person/studio ids loosely) and records favorite / played writes, so the
/// card actions can be checked without a server.
final class FinletTVRecordingAPI: JellyfinAPI {
    var baseURL: URL?
    var accessToken: String?
    var userID: String?
    var maxStreamingBitrate = StreamQuality.auto.maxBitrate

    var library: [MediaItem] = []
    var people: [MediaItem] = []
    /// Search fans out concurrent `items` calls, so recording is locked.
    private let queryLock = NSLock()
    private var recordedQueries: [ItemQuery] = []
    var queries: [ItemQuery] { queryLock.withLock { recordedQueries } }
    var favoriteWrites: [(String, Bool)] = []
    var playedWrites: [(String, Bool)] = []
    var failItems = false

    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo { throw FinletTVStubError() }
    func publicUsers() async throws -> [JellyfinUser] { [] }
    func allUsers() async throws -> [JellyfinUser] { [] }
    func authenticate(username: String, password: String) async throws -> AuthenticationResult { throw FinletTVStubError() }
    func views() async throws -> [MediaItem] { [] }
    func items(_ query: ItemQuery) async throws -> [MediaItem] {
        queryLock.withLock { recordedQueries.append(query) }
        if failItems { throw FinletTVStubError() }
        if query.includeItemTypes == [.person] {
            let term = (query.searchTerm ?? "").lowercased()
            return people.filter { term.isEmpty || $0.name.lowercased().contains(term) }
        }
        var pool = library
        if !query.includeItemTypes.isEmpty {
            pool = pool.filter { query.includeItemTypes.contains($0.type) }
        }
        if let term = query.searchTerm?.lowercased(), !term.isEmpty {
            pool = pool.filter { $0.name.lowercased().contains(term) }
        }
        if !query.ids.isEmpty {
            pool = pool.filter { query.ids.contains($0.id) }
        }
        return pool
    }
    func filters() async throws -> QueryFilters { QueryFilters() }
    func item(id: String) async throws -> MediaItem {
        guard let item = library.first(where: { $0.id == id }) else { throw FinletTVStubError() }
        return item
    }
    func resumeItems() async throws -> [MediaItem] { [] }
    func nextUp(seriesID: String?) async throws -> [MediaItem] { [] }
    func episodes(seriesID: String) async throws -> [MediaItem] { [] }
    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? { nil }
    func playbackInfo(itemID: String, audioStreamIndex: Int?, subtitleStreamIndex: Int?) async throws -> PlaybackInfoResponse {
        PlaybackInfoResponse(mediaSources: [])
    }
    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? { nil }
    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? { nil }
    func mediaSegments(itemID: String) async throws -> [MediaSegment] { [] }
    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan { throw FinletTVStubError() }
    func reportPlaybackStart(itemID: String, positionSeconds: Double) async {}
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {}
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {}
    func setFavorite(itemID: String, isFavorite: Bool) async throws { favoriteWrites.append((itemID, isFavorite)) }
    func markPlayed(itemID: String, played: Bool) async throws { playedWrites.append((itemID, played)) }
}

@MainActor
final class FinletTVRecordingHarness {
    let api = FinletTVRecordingAPI()
    let persistenceDir: URL
    let keychainSuite: String
    let store: AppStore

    init() {
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinletTVSearchTests-\(UUID().uuidString)", isDirectory: true)
        keychainSuite = "FinletTVSearchTests.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: keychainSuite)!
        store = AppStore(
            api: api,
            downloads: FinletTVStubDownloads(),
            discovery: FinletTVStubDiscovery(),
            prober: FinletTVStubProber(),
            persistence: PersistenceStore(directory: persistenceDir),
            keychain: KeychainStore(useUserDefaults: true, userDefaults: defaults)
        )
        store.networkAvailable = true
        store.effectiveAddress = ServerAddress(label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan)
    }

    func enterKid(rating: KidRating = .pg) {
        store.profile = JellyfinUser(id: "kid-1", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = ["kid-1": rating]
    }

    func enterGrownUp() {
        store.profile = JellyfinUser(id: "parent-1", name: "Alex", hasPassword: true)
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: persistenceDir)
        UserDefaults(suiteName: keychainSuite)?.removePersistentDomain(forName: keychainSuite)
    }
}

private func item(
    _ id: String,
    _ name: String,
    type: JellyfinItemType = .movie,
    rating: String? = "G",
    genres: [String]? = nil,
    seriesID: String? = nil
) -> MediaItem {
    var item = MediaItem(id: id, name: name, type: type, genres: genres, officialRating: rating)
    item.seriesId = seriesID
    return item
}

// MARK: - Matcher

final class FinletTVSearchMatcherTests: XCTestCase {
    private let library = [
        item("sb", "SpongeBob SquarePants", type: .series, rating: "TV-Y7"),
        item("fz", "Frozen"),
        item("fz2", "Frozen II"),
        item("olaf", "Olaf's Frozen Adventure"),
        item("ts", "Toy Story"),
        item("ts3", "Toy Story 3"),
        item("pp", "Peppa Pig", type: .series, rating: "TV-Y"),
        item("cars", "Cars"),
        item("dino", "The Good Dinosaur", genres: ["Adventure"]),
        item("pets", "The Secret Life of Pets"),
    ]

    private func names(_ query: String) -> [String] {
        FinletTVSearchMatcher.search(query, in: FinletTVSearchMatcher.index(library)).map(\.name)
    }

    func testMisspellingsFindTheShow() {
        XCTAssertEqual(names("spongbob").first, "SpongeBob SquarePants")
        XCTAssertEqual(names("sponge bob").first, "SpongeBob SquarePants")
        XCTAssertEqual(names("spogebob").first, "SpongeBob SquarePants")
        XCTAssertEqual(names("frozn").first, "Frozen")
        XCTAssertEqual(names("forzen").first, "Frozen", "an adjacent swap is one slip")
        XCTAssertEqual(names("pepa pig").first, "Peppa Pig")
    }

    func testPartialWordsMatchByPrefix() {
        XCTAssertEqual(names("froz").prefix(2).sorted(), ["Frozen", "Frozen II"])
        XCTAssertTrue(names("froz").contains("Olaf's Frozen Adventure"))
        XCTAssertEqual(names("spong").first, "SpongeBob SquarePants")
    }

    func testWordOrderDoesNotMatter() {
        XCTAssertEqual(names("story toy").first, "Toy Story")
        XCTAssertEqual(names("squarepants spongebob").first, "SpongeBob SquarePants")
        XCTAssertEqual(names("pets secret").first, "The Secret Life of Pets")
    }

    func testExactTitleRanksFirst() {
        XCTAssertEqual(names("frozen").first, "Frozen")
        XCTAssertEqual(names("toy story 3").first, "Toy Story 3")
    }

    func testFillerWordsAreIgnored() {
        XCTAssertEqual(names("the frozen movie").first, "Frozen")
    }

    func testShortTyposDoNotMatchEverything() {
        XCTAssertEqual(names("cqr"), [], "three letters allow no typos")
        XCTAssertEqual(names("zzzzzz"), [])
    }

    func testGenresMatchButRankBelowTitles() {
        XCTAssertEqual(names("adventure").first, "Olaf's Frozen Adventure", "a title word beats a genre")
        XCTAssertTrue(names("adventure").contains("The Good Dinosaur"))
    }

    func testAccentsAndApostrophesFold() {
        XCTAssertEqual(FinletTVSearchMatcher.normalize("Olaf’s Frózen-Adventure!"), "olafs frozen adventure")
        XCTAssertEqual(names("olafs").first, "Olaf's Frozen Adventure")
    }

    func testEmptyQueryFindsNothing() {
        XCTAssertEqual(names("   "), [])
        XCTAssertEqual(names("!!"), [])
    }

    func testDistanceHelpers() {
        XCTAssertEqual(FinletTVSearchMatcher.osaDistance(Array("frozn"), Array("frozen"), limit: 2), 1)
        XCTAssertEqual(FinletTVSearchMatcher.osaDistance(Array("ab"), Array("ba"), limit: 2), 1)
        XCTAssertEqual(FinletTVSearchMatcher.prefixDistance("spongbo", "spongebob", limit: 2), 1)
        XCTAssertEqual(FinletTVSearchMatcher.prefixDistance("abcdefgh", "ab", limit: 1), 2, "out of budget, no crash")
    }

    func testMergeKeepsLocalFirstAndDedupes() {
        let a = item("a", "A"), b = item("b", "B"), c = item("c", "C")
        XCTAssertEqual(FinletTVSearchMatcher.merge(local: [b, a], server: [a, c]).map(\.id), ["b", "a", "c"])
    }
}

// MARK: - Grouping, suggestions, recent searches

final class FinletTVSearchGroupingTests: XCTestCase {
    func testGrownUpGroupsInOrder() {
        let results = [
            item("e1", "Pilot", type: .episode),
            item("p1", "Tom Hanks", type: .person, rating: nil),
            item("m1", "Big"),
            item("s1", "Bluey", type: .series),
            item("c1", "Toy Story Collection", type: .boxSet),
            item("v1", "Birthday", type: .video),
        ]
        let groups = FinletTVSearchGroup.grouped(results, kid: false)
        XCTAssertEqual(groups.map(\.group), [.movies, .shows, .episodes, .people, .collections])
        XCTAssertEqual(groups[0].items.map(\.id), ["m1", "v1"], "home videos sit with movies")
    }

    func testKidGroupsAreShowsThenMoviesOnly() {
        let results = [
            item("m1", "Big"),
            item("p1", "Tom Hanks", type: .person, rating: nil),
            item("e1", "Pilot", type: .episode),
            item("c1", "Collection", type: .boxSet),
            item("s1", "Bluey", type: .series),
        ]
        let groups = FinletTVSearchGroup.grouped(results, kid: true)
        XCTAssertEqual(groups.map(\.group), [.shows, .movies])
        XCTAssertEqual(groups.flatMap(\.items).map(\.id), ["s1", "m1"], "no people, episodes or collections for a kid")
    }

    func testSuggestionsStayInsideTheLibrary() {
        let show = item("bluey", "Bluey", type: .series, rating: "TV-Y")
        let library = [show, item("fz", "Frozen"), item("fz2", "Frozen II"), item("ts", "Toy Story", genres: ["Family"]), item("ts2", "Toy Story 2", genres: ["Family"])]
        let recent = [
            item("ep1", "Episode", type: .episode, rating: nil, seriesID: "bluey"),
            item("outside", "Not In Library"),
            item("ep2", "Other show episode", type: .episode, rating: nil, seriesID: "hidden-series"),
        ]
        let picks = FinletTVKidSuggestions.build(library: library, recent: recent, favoriteIDs: ["fz", "elsewhere"])
        XCTAssertEqual(picks.recentlyWatched.map(\.id), ["bluey"], "an episode stands for its show; unknown items drop")
        XCTAssertEqual(picks.yourShows.map(\.id), ["bluey"])
        XCTAssertEqual(picks.favorites.map(\.id), ["fz"])
        XCTAssertEqual(Set(picks.franchises.map(\.name)), ["Frozen", "Toy Story"])
        let libraryIDs = Set(library.map(\.id))
        let everything = picks.recentlyWatched + picks.yourShows + picks.favorites
            + picks.franchises.flatMap(\.items) + picks.genres.map(\.artwork)
        XCTAssertTrue(everything.allSatisfy { libraryIDs.contains($0.id) })
    }

    func testFranchiseKeys() {
        XCTAssertEqual(FinletTVKidSuggestions.franchiseKey(for: "Toy Story 3").name, "Toy Story")
        XCTAssertEqual(FinletTVKidSuggestions.franchiseKey(for: "Frozen II").name, "Frozen")
        XCTAssertEqual(FinletTVKidSuggestions.franchiseKey(for: "Cars 3: Driven to Win").name, "Cars")
        XCTAssertEqual(FinletTVKidSuggestions.franchiseKey(for: "The Lego Movie").name, "Lego")
    }

    func testRecentSearchesPerProfileNewestFirst() {
        let suite = "FinletTVRecentSearches.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let recents = FinletTVRecentSearches(defaults: defaults)
        recents.record("frozen", profileID: "a")
        recents.record("cars", profileID: "a")
        recents.record("Frozen", profileID: "a")
        XCTAssertEqual(recents.load(profileID: "a"), ["Frozen", "cars"])
        XCTAssertEqual(recents.load(profileID: "b"), [], "kept per profile")
        recents.record("x", profileID: nil)
        for n in 0..<20 { recents.record("term \(n)", profileID: "a") }
        XCTAssertEqual(recents.load(profileID: "a").count, FinletTVRecentSearches.limit)
        recents.clear(profileID: "a")
        XCTAssertEqual(recents.load(profileID: "a"), [])
    }
}

// MARK: - Kid filter on the search data

@MainActor
final class FinletTVSearchFilterTests: XCTestCase {
    private var harness: FinletTVRecordingHarness!

    override func setUp() async throws {
        harness = FinletTVRecordingHarness()
        harness.api.library = [
            item("ok", "SpongeBob SquarePants", type: .series, rating: "TV-Y7"),
            item("r", "Sponge Horror", rating: "R"),
            item("nr", "Spongy Unrated", rating: nil),
            item("g", "Frozen", rating: "G"),
            item("ep", "Pilot", type: .episode, rating: nil, seriesID: "ok"),
        ]
        harness.api.people = [item("person", "Spongey McActor", type: .person, rating: nil)]
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    func testKidLibraryIsOnlyVisibleItems() async throws {
        harness.enterKid()
        let library = try await harness.store.finletTVSearchLibrary().get()
        XCTAssertEqual(Set(library.map(\.id)), ["ok", "g"], "R and unrated never reach the index")
    }

    func testKidFuzzyResultsCannotLeaveTheFilteredSet() async throws {
        harness.enterKid()
        let library = try await harness.store.finletTVSearchLibrary().get()
        let local = FinletTVSearchMatcher.search("spong", in: FinletTVSearchMatcher.index(library))
        let server = try await harness.store.fetchSearch("spong").get()
        let merged = harness.store.visibleItems(FinletTVSearchMatcher.merge(local: local, server: server))
        XCTAssertEqual(merged.map(\.id), ["ok"])
        XCTAssertTrue(server.contains { $0.id == "r" }, "the server answers unfiltered; the screen must filter")
    }

    func testGrownUpSearchGroupsEverythingIncludingPeople() async throws {
        harness.enterGrownUp()
        let found = try await harness.store.finletTVSearchEverything("spong").get()
        XCTAssertEqual(Set(found.map(\.id)), ["ok", "r", "nr", "person"])
        XCTAssertTrue(harness.api.queries.contains { $0.includeItemTypes == [.person] }, "people asked for on their own")
        XCTAssertTrue(harness.api.queries.contains { $0.includeItemTypes.contains(.episode) && $0.includeItemTypes.contains(.boxSet) })
    }

    func testEverythingSearchStillFiltersForAKid() async throws {
        harness.enterKid()
        let found = try await harness.store.finletTVSearchEverything("spong").get()
        XCTAssertEqual(found.map(\.id), ["ok"], "no R, unrated or people for a kid")
    }

    func testEverythingSearchFailsWhenTitlesFail() async {
        harness.enterGrownUp()
        harness.api.failItems = true
        let result = await harness.store.finletTVSearchEverything("frozen")
        if case .success = result { XCTFail("a failed title query must surface as a failure") }
    }

    func testSearchStateKeepsAnsweredTerm() {
        var state = FinletTVSearchState()
        let id = state.begin("frozen", profileID: "p")!
        state.finish(.success([item("g", "Frozen")]), visibleResults: [item("g", "Frozen")], profileID: "p", requestID: id, currentProfileID: "p")
        XCTAssertNil(state.answeredTerm, "the local first pass does not count as the answer")
        state.finish(.success([item("g", "Frozen")]), visibleResults: [item("g", "Frozen")], profileID: "p", requestID: id, currentProfileID: "p", term: "frozen")
        XCTAssertEqual(state.answeredTerm, "frozen")
        XCTAssertEqual(state.phase, .loaded)
        _ = state.begin("", profileID: "p")
        XCTAssertNil(state.answeredTerm)
    }
}
