import XCTest
@testable import FinletTV

// MARK: - visibleItems on every list surface
// Home rows, grid, and search all filter through store.visibleItems before
// drawing. The View helpers are private; the store filter is the contract.

@MainActor
final class FinletTVVisibleItemsTests: XCTestCase {

    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
        harness.goOnline()
        harness.enterKid(rating: .tvY)
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    func testRowModelDropsOverLimitItems() {
        let ok = finletTVMovie("ok", rating: "TV-Y")
        let blocked = finletTVMovie("no", rating: "PG-13")
        XCTAssertEqual(
            harness.store.visibleItems([ok, blocked]).map(\.id),
            ["ok"]
        )
    }

    func testGridArrangementNeverReintroducesFilteredItems() {
        let ok = finletTVMovie("ok", rating: "TV-Y", year: 2020, genres: ["Family"])
        let blocked = finletTVMovie("no", rating: "R", year: 2024, genres: ["Family"])
        let visible = harness.store.visibleItems([ok, blocked])
        var arrangement = FinletTVGridArrangement()
        arrangement.sort = .releaseYear
        XCTAssertEqual(arrangement.apply(to: visible).map(\.id), ["ok"])
        XCTAssertFalse(arrangement.apply(to: visible).contains { $0.id == "no" })
    }

    func testSearchResultModelDropsOverLimitItems() {
        // FinletTVSearchScreen.visibleResults = store.visibleItems(results)
        let hits = [
            finletTVMovie("y", rating: "TV-Y"),
            finletTVMovie("r", rating: "R"),
            finletTVMovie("pg", rating: "PG"),
        ]
        XCTAssertEqual(harness.store.visibleItems(hits).map(\.id), ["y"])
    }

    func testGrownUpSeesEverything() {
        harness.enterGrownUp()
        let items = [
            finletTVMovie("y", rating: "TV-Y"),
            finletTVMovie("r", rating: "R"),
        ]
        XCTAssertEqual(harness.store.visibleItems(items).map(\.id), ["y", "r"])
    }

    func testGridGenreFilterOperatesOnAlreadyVisibleItems() {
        let family = finletTVMovie("f", rating: "TV-Y", genres: ["Family"])
        let comedy = finletTVMovie("c", rating: "TV-Y", genres: ["Comedy"])
        let visible = harness.store.visibleItems([family, comedy])
        var arrangement = FinletTVGridArrangement(sort: .serverOrder, genre: "Family")
        XCTAssertEqual(arrangement.apply(to: visible).map(\.id), ["f"])
    }
}

// MARK: - Launch hooks (DEBUG)
// applyStartSection / applyDemoSession / applyDeepLink read CommandLine
// arguments; XCTest cannot inject argv. Pin the no-arg no-ops and the
// player-hook constants the start=detail path shares.

@MainActor
final class FinletTVLaunchHooksTests: XCTestCase {

    #if DEBUG
    func testResetClearsCacheContentsAndResponsesWithoutRemovingDirectory() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let artwork = directory.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: artwork, withIntermediateDirectories: true)
        try Data("cached image".utf8).write(to: artwork.appendingPathComponent("image.jpg"))

        let cache = URLCache(memoryCapacity: 1024 * 1024, diskCapacity: 0)
        let request = URLRequest(url: URL(string: "https://example.com/artwork.jpg")!)
        let response = URLResponse(url: request.url!, mimeType: "image/jpeg", expectedContentLength: 12, textEncodingName: nil)
        cache.storeCachedResponse(CachedURLResponse(response: response, data: Data("cached image".utf8)), for: request)
        XCTAssertNotNil(cache.cachedResponse(for: request))

        FinletTVLaunchHooks.clearCaches(in: directory, urlCache: cache)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        XCTAssertNil(cache.cachedResponse(for: request))

        FinletTVLaunchHooks.clearCaches(in: directory, urlCache: cache)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }
    #endif

    func testApplyStartSectionWithoutArgsLeavesNavigationAlone() {
        let harness = FinletTVStoreHarness()
        defer { harness.tearDown() }
        let nav = harness.navigation
        nav.selection = .browse
        nav.browsePath = [.detail(itemID: "keep")]
        FinletTVLaunchHooks.applyStartSection(navigation: nav, store: harness.store)
        XCTAssertEqual(nav.selection, .browse)
        XCTAssertEqual(nav.browsePath, [.detail(itemID: "keep")])
    }

    func testDownloadsStartTokenIsRecognizedInSwitch() {
        XCTAssertEqual(FinletTVLaunchHooks.tab(forStartToken: "downloads"), .saved)
        XCTAssertEqual(FinletTVLaunchHooks.tab(forStartToken: "saved"), .saved)
        XCTAssertEqual(FinletTVLaunchHooks.tab(forStartToken: "browse"), .browse)
        XCTAssertNil(FinletTVLaunchHooks.tab(forStartToken: "detail"))
        XCTAssertNil(FinletTVLaunchHooks.tab(forStartToken: "store"))
    }

    func testApplyDemoSessionWithoutArgsWritesNothing() {
        let harness = FinletTVStoreHarness()
        defer { harness.tearDown() }
        FinletTVLaunchHooks.applyDemoSession(store: harness.store)
        XCTAssertTrue(harness.store.servers.isEmpty)
        XCTAssertNil(harness.store.profile)
    }

    func testPlayerHookDefaultIDsMatchTheMockContract() {
        XCTAssertEqual(FinletTVPlayerLaunchHook.movieID, "movie-001")
        XCTAssertEqual(FinletTVPlayerLaunchHook.episodeID, "ep-101")
    }

    func testPINSetupEntryCompletenessMatchesStoreLength() {
        XCTAssertFalse(FinletTVPINSetup.isCompleteEntry(""))
        XCTAssertFalse(FinletTVPINSetup.isCompleteEntry("12"))
        XCTAssertFalse(FinletTVPINSetup.isCompleteEntry("12ab"))
        XCTAssertTrue(FinletTVPINSetup.isCompleteEntry(String(repeating: "1", count: AppStore.parentPINLength)))
    }
}
