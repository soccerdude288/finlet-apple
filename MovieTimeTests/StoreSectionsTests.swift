import XCTest
@testable import MovieTime

// MARK: - Section mapping
// Decision table for CatalogEntry → StoreSection plus the sparse-fold
// fixpoint. Everything under test is pure; the only randomness is the
// explicitly seeded shuffle in the determinism case.

final class StoreSectionsTests: XCTestCase {

    // MARK: Fixtures

    private func entry(
        _ id: String,
        genres: [String] = [],
        rank: Int? = nil,
        year: Int? = 2000,
        title: String? = nil,
        kind: CatalogKind = .movie,
        favorite: Bool = false,
        addedAt: Double? = nil,
        lastPlayedAt: Double? = nil
    ) -> CatalogEntry {
        let t = title ?? id
        return CatalogEntry(
            id: id, title: t, sortTitle: t.uppercased(), genres: genres,
            ratingRank: rank, premiereYear: year, isFavorite: favorite,
            blurHash: nil, primaryImageTag: nil,
            kind: kind, addedAt: addedAt, lastPlayedAt: lastPlayedAt
        )
    }

    private func bulk(
        _ n: Int,
        genres: [String],
        prefix: String,
        rank: Int? = nil,
        year: Int? = 2000
    ) -> [CatalogEntry] {
        (0..<n).map { entry("\(prefix)\($0)", genres: genres, rank: rank, year: year) }
    }

    /// Exercises kids, a healthy section, sparse sections on both fold
    /// chains, classics, and unknown genres in one corpus.
    private func mixedCorpus() -> [CatalogEntry] {
        bulk(9, genres: ["Horror"], prefix: "h")
            + bulk(3, genres: ["Romance"], prefix: "r")
            + bulk(10, genres: ["Drama"], prefix: "d")
            + bulk(8, genres: ["Comedy"], prefix: "c")
            + bulk(4, genres: ["Science Fiction"], prefix: "s")
            + bulk(2, genres: ["Documentary"], prefix: "doc")
            + bulk(5, genres: ["Animation"], prefix: "k", rank: 1)
            + bulk(6, genres: ["Western"], prefix: "w")
            + bulk(3, genres: [], prefix: "cl", year: 1965)
    }

    // MARK: Decision table — priority order

    func testPriorityOrderFirstMatchWins() {
        // Pairwise down the ladder: each genre beats the one after it.
        XCTAssertEqual(SectionMapping.section(for: entry("a", genres: ["Horror", "Science Fiction", "Action"])), .horror)
        XCTAssertEqual(SectionMapping.section(for: entry("b", genres: ["Science Fiction", "Action"])), .sciFiFantasy)
        XCTAssertEqual(SectionMapping.section(for: entry("c", genres: ["Action", "Comedy"])), .action)
        XCTAssertEqual(SectionMapping.section(for: entry("d", genres: ["Comedy", "Thriller"])), .comedy)
        XCTAssertEqual(SectionMapping.section(for: entry("e", genres: ["Thriller", "Romance"])), .thriller)
        XCTAssertEqual(SectionMapping.section(for: entry("f", genres: ["Romance", "Documentary"])), .romance)
        XCTAssertEqual(SectionMapping.section(for: entry("g", genres: ["Documentary", "Drama"])), .documentary)
        XCTAssertEqual(SectionMapping.section(for: entry("h", genres: ["Drama"])), .drama)
        // Genre ORDER on the entry is irrelevant — priority decides.
        XCTAssertEqual(SectionMapping.section(for: entry("i", genres: ["Comedy", "Horror"])), .horror)
    }

    func testKidsOutranksEverything() {
        let e = entry("k", genres: ["Animation", "Horror", "Action"], rank: 2)
        XCTAssertEqual(SectionMapping.section(for: e), .kids)
    }

    // MARK: Decision table — kids gate

    func testKidsGating() {
        // PG animated in; the boundary rank == kidsMaxRank counts.
        XCTAssertEqual(SectionMapping.section(for: entry("a", genres: ["Animation"], rank: 2)), .kids)
        // Rated-R animated refuses kids and falls through to its other genre.
        XCTAssertEqual(SectionMapping.section(for: entry("b", genres: ["Animation", "Horror"], rank: 9)), .horror)
        // One past the band is out.
        XCTAssertEqual(SectionMapping.section(for: entry("c", genres: ["Animation"], rank: 3)), .catalog)
        // Unrated kid-genre NEVER auto-places in kids.
        XCTAssertEqual(SectionMapping.section(for: entry("d", genres: ["Family"], rank: nil)), .catalog)
        // Kid-safe rank without a kid genre isn't kids either.
        XCTAssertEqual(SectionMapping.section(for: entry("e", genres: ["Comedy"], rank: 1)), .comedy)
        // The threshold is a parameter, not a constant.
        XCTAssertEqual(SectionMapping.section(for: entry("f", genres: ["Children"], rank: 4), kidsMaxRank: 4), .kids)
        XCTAssertEqual(SectionMapping.section(for: entry("g", genres: ["Children"], rank: 4), kidsMaxRank: 3), .catalog)
    }

    // MARK: Decision table — genre spelling tolerance

    func testGenreVariantsAndCaseInsensitivity() {
        XCTAssertEqual(SectionMapping.section(for: entry("a", genres: ["SCIENCE FICTION"])), .sciFiFantasy)
        XCTAssertEqual(SectionMapping.section(for: entry("b", genres: ["sci-fi"])), .sciFiFantasy)
        XCTAssertEqual(SectionMapping.section(for: entry("c", genres: ["Fantasy"])), .sciFiFantasy)
        XCTAssertEqual(SectionMapping.section(for: entry("d", genres: ["Suspense"])), .thriller)
        XCTAssertEqual(SectionMapping.section(for: entry("e", genres: [" Romance "])), .romance)
        XCTAssertEqual(SectionMapping.section(for: entry("f", genres: ["Adventure"])), .action)
        // Unknown genre → catalog, not a crash and not a fuzzy match.
        XCTAssertEqual(SectionMapping.section(for: entry("g", genres: ["Biography"])), .catalog)
    }

    // MARK: Decision table — classics and catalog

    func testClassicsByYear() {
        XCTAssertEqual(SectionMapping.section(for: entry("a", genres: [], year: 1979)), .classics)
        // 1980 is NOT a classic (strict <).
        XCTAssertEqual(SectionMapping.section(for: entry("b", genres: [], year: 1980)), .catalog)
        // Any earlier-priority genre beats classics…
        XCTAssertEqual(SectionMapping.section(for: entry("c", genres: ["Horror"], year: 1960)), .horror)
        // …but classics beats drama.
        XCTAssertEqual(SectionMapping.section(for: entry("d", genres: ["Drama"], year: 1975)), .classics)
        XCTAssertEqual(SectionMapping.section(for: entry("e", genres: [], year: nil)), .catalog)
    }

    // MARK: Decision table — TV shows

    func testSeriesShelveOnTheTVWall() {
        // Genres that would scatter a movie land a series on the TV wall.
        XCTAssertEqual(SectionMapping.section(for: entry("a", genres: ["Drama"], kind: .series)), .tvShows)
        XCTAssertEqual(SectionMapping.section(for: entry("b", genres: ["Horror"], kind: .series)), .tvShows)
        XCTAssertEqual(SectionMapping.section(for: entry("c", genres: [], kind: .series)), .tvShows)
        // Old series are TV, not Classics.
        XCTAssertEqual(SectionMapping.section(for: entry("d", genres: [], year: 1965, kind: .series)), .tvShows)
        // Kid shows still make the Kids Corner — same gate as movies.
        XCTAssertEqual(SectionMapping.section(for: entry("e", genres: ["Animation"], rank: 1, kind: .series)), .kids)
        XCTAssertEqual(SectionMapping.section(for: entry("f", genres: ["Animation"], rank: 9, kind: .series)), .tvShows)
        XCTAssertEqual(SectionMapping.section(for: entry("g", genres: ["Family"], rank: nil, kind: .series)), .tvShows)
    }

    func testSparseTVWallFoldsToCatalog() {
        let out = SectionMapping.assign(bulk(3, genres: ["Drama"], prefix: "s").map {
            entry($0.id, genres: ["Drama"], kind: .series)
        })
        XCTAssertNil(out.placements[.tvShows])
        XCTAssertEqual(out.merged[.tvShows], .catalog)
        XCTAssertEqual(out.placements[.catalog]?.count, 3)
    }

    // MARK: Feature shelves

    func testReturnsCartTakesMostRecentlyWatched() throws {
        let entries = (0..<12).map {
            entry("m\($0)", genres: ["Drama"], lastPlayedAt: Double(100 + $0))
        } + bulk(8, genres: ["Drama"], prefix: "d")
        let out = SectionMapping.assign(entries)
        let returns = try XCTUnwrap(out.placements[.returns])
        // Capped at the cart's capacity, most recent first — NOT alphabetized.
        XCTAssertEqual(returns.count, SectionMapping.returnsCap)
        XCTAssertEqual(returns.map(\.id), (4..<12).reversed().map { "m\($0)" })
        // The tape on the cart is NOT also in its aisle.
        XCTAssertEqual(out.placements[.drama]?.count, 8 + 4)
    }

    func testStaffPicksTakesFavoritesAfterReturns() throws {
        let entries = [
            entry("f1", genres: ["Drama"], title: "Zebra", favorite: true),
            entry("f2", genres: ["Drama"], title: "Apple", favorite: true),
            // A favorite you just watched belongs on the Returns cart.
            entry("f3", genres: ["Drama"], favorite: true, lastPlayedAt: 50),
        ] + bulk(8, genres: ["Drama"], prefix: "d")
        let out = SectionMapping.assign(entries)
        XCTAssertEqual(out.placements[.staffPicks]?.map(\.id), ["f2", "f1"])
        XCTAssertEqual(out.placements[.returns]?.map(\.id), ["f3"])
    }

    func testNewReleasesTakesNewestAddedAfterOtherFeatures() throws {
        var entries: [CatalogEntry] = []
        for i in 0..<30 {
            let watched: Double? = i == 28 ? 5 : nil  // second-newest was watched
            entries.append(entry(
                String(format: "m%02d", i), genres: ["Drama"],
                favorite: i == 29,                    // newest is also a favorite
                addedAt: Double(1000 + i),
                lastPlayedAt: watched))
        }
        let out = SectionMapping.assign(entries)
        // Cap for 30 entries = max(4, 30/6) = 5. m29 → staff picks, m28 →
        // returns; the wall takes the newest remaining, newest first.
        XCTAssertEqual(out.placements[.newReleases]?.map(\.id), ["m27", "m26", "m25", "m24", "m23"])
        XCTAssertEqual(out.placements[.staffPicks]?.map(\.id), ["m29"])
        XCTAssertEqual(out.placements[.returns]?.map(\.id), ["m28"])
    }

    func testFeatureShelvesNeverFoldAndStayExclusive() {
        // One entry per feature — all below mergeThreshold, none fold.
        let entries = [
            entry("r", genres: ["Drama"], lastPlayedAt: 1),
            entry("p", genres: ["Drama"], favorite: true),
            entry("n", genres: ["Drama"], addedAt: 1),
        ] + bulk(8, genres: ["Drama"], prefix: "d")
        let out = SectionMapping.assign(entries)
        XCTAssertEqual(out.placements[.returns]?.map(\.id), ["r"])
        XCTAssertEqual(out.placements[.staffPicks]?.map(\.id), ["p"])
        XCTAssertEqual(out.placements[.newReleases]?.map(\.id), ["n"])
        XCTAssertNil(out.merged[.returns])
        XCTAssertNil(out.merged[.staffPicks])
        XCTAssertNil(out.merged[.newReleases])
        // Exactly-once still holds across feature + aisle placements.
        let ids = out.placements.values.flatMap { $0.map(\.id) }
        XCTAssertEqual(ids.count, entries.count)
        XCTAssertEqual(Set(ids).count, entries.count)
    }

    func testFeatureSelectionIsOrderIndependent() {
        var corpus: [CatalogEntry] = []
        for i in 0..<20 {
            let watched: Double? = i % 3 == 0 ? Double(500 - i) : nil
            corpus.append(entry(
                "m\(i)", genres: ["Comedy"],
                favorite: i % 5 == 0,
                addedAt: Double(i),
                lastPlayedAt: watched))
        }
        let baseline = SectionMapping.assign(corpus)
        var rng = SplitMix64(state: 0xFEED)
        for _ in 0..<5 {
            corpus.shuffle(using: &rng)
            XCTAssertEqual(SectionMapping.assign(corpus), baseline)
        }
    }

    // MARK: Merge fixpoint

    func testThresholdBoundary() {
        // 8 keeps the aisle.
        let keep = SectionMapping.assign(bulk(8, genres: ["Horror"], prefix: "h"))
        XCTAssertEqual(keep.placements[.horror]?.count, 8)
        XCTAssertTrue(keep.merged.isEmpty)

        // 7 folds — and the host, still sparse, folds on to catalog.
        let fold = SectionMapping.assign(bulk(7, genres: ["Horror"], prefix: "h"))
        XCTAssertNil(fold.placements[.horror])
        XCTAssertEqual(fold.merged, [.horror: .thriller, .thriller: .catalog])
        XCTAssertEqual(fold.placements[.catalog]?.count, 7)
    }

    func testFoldStopsWhenHostIsAboveThresholdAfterAbsorption() {
        let out = SectionMapping.assign(
            bulk(7, genres: ["Horror"], prefix: "h") + bulk(8, genres: ["Thriller"], prefix: "t")
        )
        XCTAssertEqual(out.merged, [.horror: .thriller])
        XCTAssertNil(out.placements[.horror])
        XCTAssertEqual(out.placements[.thriller]?.count, 15)
    }

    func testTransitiveChainCollapse() {
        // horror(3) → thriller(2+3=5, still sparse) → catalog.
        let out = SectionMapping.assign(
            bulk(3, genres: ["Horror"], prefix: "h") + bulk(2, genres: ["Suspense"], prefix: "t")
        )
        XCTAssertEqual(out.merged, [.horror: .thriller, .thriller: .catalog])
        XCTAssertNil(out.placements[.horror])
        XCTAssertNil(out.placements[.thriller])
        XCTAssertEqual(out.placements[.catalog]?.count, 5)
    }

    func testRomanceFoldsIntoDrama() {
        let out = SectionMapping.assign(
            bulk(2, genres: ["Romance"], prefix: "r") + bulk(8, genres: ["Drama"], prefix: "d")
        )
        XCTAssertEqual(out.merged, [.romance: .drama])
        XCTAssertEqual(out.placements[.drama]?.count, 10)
    }

    func testKidsNeverMergesEvenAtOneEntry() {
        let out = SectionMapping.assign([entry("k", genres: ["Animation"], rank: 1)])
        XCTAssertEqual(out.placements[.kids]?.count, 1)
        XCTAssertNil(out.merged[.kids])
    }

    func testCatalogNeverMergesAndAlwaysExists() {
        let sparse = SectionMapping.assign(bulk(3, genres: ["Western"], prefix: "w"))
        XCTAssertEqual(sparse.placements[.catalog]?.count, 3)
        XCTAssertTrue(sparse.merged.isEmpty)

        // Catalog key exists even when nothing lands there directly.
        let kidsOnly = SectionMapping.assign(bulk(9, genres: ["Animation"], prefix: "k", rank: 1))
        XCTAssertEqual(kidsOnly.placements[.catalog], [])
    }

    func testEmptyInput() {
        let out = SectionMapping.assign([])
        XCTAssertEqual(out.placements, [.catalog: []])
        XCTAssertTrue(out.merged.isEmpty)
    }

    // MARK: Shelf order and canonical slot

    func testShelfOrderAlphabeticalWithIdTieBreak() throws {
        let entries = bulk(8, genres: ["Comedy"], prefix: "c") + [
            entry("2", genres: ["Comedy"], title: "Zebra"),
            entry("3", genres: ["Comedy"], title: "Apple"),
            entry("1", genres: ["Comedy"], title: "Apple"),
        ]
        let ids = try XCTUnwrap(SectionMapping.assign(entries).placements[.comedy]).map(\.id)
        // Equal sortTitles fall back to id order; "ZEBRA" sorts last.
        XCTAssertEqual(Array(ids.prefix(2)), ["1", "3"])
        XCTAssertEqual(ids.last, "2")
    }

    func testEveryEntryLandsExactlyOnce() {
        let corpus = mixedCorpus()
        let out = SectionMapping.assign(corpus)
        let ids = out.placements.values.flatMap { $0.map(\.id) }
        XCTAssertEqual(ids.count, corpus.count)
        XCTAssertEqual(Set(ids).count, corpus.count)
    }

    // MARK: Determinism

    /// SplitMix64 — the shuffle seed is the ONLY randomness in this file.
    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testShuffledInputYieldsIdenticalOutput() {
        var corpus = mixedCorpus()
        let baseline = SectionMapping.assign(corpus)
        var rng = SplitMix64(state: 0x00F1_A51E)
        for _ in 0..<5 {
            corpus.shuffle(using: &rng)
            XCTAssertEqual(SectionMapping.assign(corpus), baseline)
        }
    }
}
