import XCTest
@testable import MovieTime

// MARK: - MemoCache
//
// The rules that decide whether a screen shows a stored answer or goes back
// to the server. Both wrong answers are quiet: too eager and a parent sees an
// episode list that no longer matches the library, too shy and every visit is
// a spinner again, which is the thing this was added to stop.

final class MemoCacheTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: Hits and misses

    func testStoredValueIsReturnedWithinTTL() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["a", "b"], for: "series-1", now: t0)
        XCTAssertEqual(cache.value(for: "series-1", now: t0.addingTimeInterval(299)), ["a", "b"])
    }

    func testUnknownKeyMisses() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["a"], for: "series-1", now: t0)
        XCTAssertNil(cache.value(for: "series-2", now: t0))
    }

    // MARK: The TTL boundary

    /// Exactly at the TTL is EXPIRED, not fresh. An off-by-one the other way
    /// would be invisible in every test that used a round number.
    func testValueAtExactlyTheTTLIsExpired() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["a"], for: "k", now: t0)
        XCTAssertNil(cache.value(for: "k", now: t0.addingTimeInterval(300)))
    }

    func testValuePastTheTTLIsExpired() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["a"], for: "k", now: t0)
        XCTAssertNil(cache.value(for: "k", now: t0.addingTimeInterval(301)))
    }

    /// Re-storing restarts the clock — a reload must not inherit the age of
    /// the entry it replaced.
    func testStoringAgainRefreshesTheAge() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["old"], for: "k", now: t0)
        cache.store(["new"], for: "k", now: t0.addingTimeInterval(299))
        let later = t0.addingTimeInterval(400)
        XCTAssertEqual(cache.value(for: "k", now: later), ["new"])
    }

    // MARK: Invalidation

    func testRemoveDropsOnlyThatKey() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["a"], for: "keep", now: t0)
        cache.store(["b"], for: "drop", now: t0)
        cache.remove("drop")
        XCTAssertEqual(cache.value(for: "keep", now: t0), ["a"])
        XCTAssertNil(cache.value(for: "drop", now: t0))
    }

    func testRemoveAllEmptiesTheCache() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store(["a"], for: "one", now: t0)
        cache.store(["b"], for: "two", now: t0)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertNil(cache.value(for: "one", now: t0))
    }

    /// An empty answer is a real answer and must cache, or a library that
    /// genuinely has no extras re-asks the server on every single visit.
    func testAnEmptyResultIsCachedRatherThanTreatedAsAbsent() {
        var cache = MemoCache<[String]>(ttl: 300)
        cache.store([], for: "k", now: t0)
        XCTAssertEqual(cache.value(for: "k", now: t0), [])
    }
}

// MARK: - Grid cache keys

// `gridCacheKey` is a static on the @MainActor AppStore, so the tests are
// too. It touches no state.
@MainActor
final class GridCacheKeyTests: XCTestCase {

    /// Keyed on the KIND. The same library reached from two places carries
    /// two display titles and is one query — keying on `GridSpec` would cache
    /// it twice and miss on a title change.
    func testTheSameLibraryKeysTheSameRegardlessOfTitle() {
        let a = AppStore.gridCacheKey(.library(viewID: "lib-1", collectionType: "movies"))
        let b = AppStore.gridCacheKey(.library(viewID: "lib-1", collectionType: "movies"))
        XCTAssertEqual(a, b)
    }

    func testDifferentLibrariesKeyDifferently() {
        XCTAssertNotEqual(
            AppStore.gridCacheKey(.library(viewID: "lib-1", collectionType: "movies")),
            AppStore.gridCacheKey(.library(viewID: "lib-2", collectionType: "movies"))
        )
    }

    /// A genre and a tag of the same name are different queries and must not
    /// collide — the prefix is what stops that.
    func testAGenreAndATagOfTheSameNameDoNotCollide() {
        XCTAssertNotEqual(
            AppStore.gridCacheKey(.genre("Family")),
            AppStore.gridCacheKey(.tag("Family"))
        )
    }

    func testTheSingletonKindsAreDistinct() {
        let keys = Set([
            AppStore.gridCacheKey(.favorites),
            AppStore.gridCacheKey(.everything),
            AppStore.gridCacheKey(.playlist(id: "p1"))
        ])
        XCTAssertEqual(keys.count, 3)
    }
}

// MARK: - Download size estimates
//
// Pinned against a real file from the library, because that is what exposed
// the bug: Anchorman, 109 minutes, 1.61 GB, 1.97 Mbps H.264. The menu offered
// "High · ~9.84 GB" next to "Original · 1.61 GB" — six times the bitrate the
// file actually has, describing a download that cannot happen.

@MainActor
final class DownloadEstimateTests: XCTestCase {

    /// 109 minutes in ticks.
    private let anchormanTicks: Int64 = 109 * 60 * 10_000_000
    private let anchormanBytes: Int64 = 1_610_000_000
    private var anchormanSeconds: Double { Double(anchormanTicks) / 10_000_000 }

    /// The bug, stated as a test: 12 Mbps × 109 min is 9.8 GB, and the source
    /// is 1.61 GB. A transcode cannot be larger than what it transcodes.
    func testEstimateIsCappedAtTheSourceSize() {
        let estimate = AppStore.transcodeEstimate(
            maxBitrate: 12_000_000,
            seconds: anchormanSeconds,
            sourceSize: anchormanBytes
        )
        XCTAssertEqual(estimate, anchormanBytes)
    }

    /// A genuinely high-bitrate source still gets a real projection — the cap
    /// must not flatten every tier to the source size.
    func testAHigherBitrateSourceStillProjectsBelowItself() {
        // 2 hours at 25 Mbps ≈ 22.5 GB.
        let seconds: Double = 7200
        let source: Int64 = 22_500_000_000
        let estimate = AppStore.transcodeEstimate(
            maxBitrate: 4_000_000, seconds: seconds, sourceSize: source
        )
        XCTAssertEqual(estimate, 3_600_000_000)
    }

    /// Nothing to compare against: keep the old projection rather than
    /// inventing a cap.
    func testWithoutASourceSizeTheProjectionStands() {
        XCTAssertEqual(
            AppStore.transcodeEstimate(maxBitrate: 4_000_000, seconds: 100, sourceSize: nil),
            50_000_000
        )
    }

    /// The Greatest Showman, measured on my server: 104 min at Low came out at
    /// 998 kbps video + 272 kbps audio. Video alone would quote ~780 MB; the
    /// file is ~1.0 GB. With the audio allowance the quote lands within 5%.
    func testLowEstimateIncludesAudio() {
        let seconds = 6289.3
        let estimate = AppStore.transcodeEstimate(
            maxBitrate: DownloadQuality.low.estimatedBitrate,
            seconds: seconds,
            sourceSize: 2_704_471_888
        )
        let actual = Double(998_000 + 272_000) / 8 * seconds
        XCTAssertEqual(Double(estimate ?? 0), actual, accuracy: actual * 0.05)
    }

    // MARK: Which tiers are offered at all

    /// High and Standard are above this file's 1.97 Mbps, so they ARE
    /// Original. Offering three names for one download is the part that reads
    /// wrong; only Low (1 Mbps) still makes a smaller file.
    func testALowBitrateSourceOffersOnlyOriginalAndLow() {
        let offered = AppStore.offeredDownloadQualities(
            runtimeTicks: anchormanTicks,
            sourceSize: anchormanBytes
        )
        XCTAssertEqual(offered, [.original, .low])
    }

    /// A big source keeps the real choices.
    func testAHighBitrateSourceOffersEveryTier() {
        let offered = AppStore.offeredDownloadQualities(
            runtimeTicks: 7200 * 10_000_000,
            sourceSize: 22_500_000_000
        )
        XCTAssertEqual(offered, [.original, .high, .standard, .low])
    }

    /// Between the two: 2 hours at 6 Mbps ≈ 5.4 GB. Standard (4 Mbps ≈ 3.6 GB)
    /// and Low still save space; High (12 Mbps) cannot.
    func testAMidBitrateSourceDropsOnlyTheTiersThatCannotShrinkIt() {
        let offered = AppStore.offeredDownloadQualities(
            runtimeTicks: 7200 * 10_000_000,
            sourceSize: 5_400_000_000
        )
        XCTAssertEqual(offered, [.original, .standard, .low])
    }

    /// The kids' library: 2 hours at 1.8 Mbps ≈ 1.6 GB. Low (1 Mbps) is the
    /// only tier that still shrinks it; the caption explains a lone Original.
    func testASmallFileKeepsOnlyLow() {
        let offered = AppStore.offeredDownloadQualities(
            runtimeTicks: 7200 * 10_000_000,
            sourceSize: 1_620_000_000
        )
        XCTAssertEqual(offered, [.original, .low])
        XCTAssertNil(AppStore.onlyOriginalNote(offered: offered))
    }

    func testAFileUnderOneMbpsOffersOnlyOriginalAndSaysWhy() {
        let offered = AppStore.offeredDownloadQualities(
            runtimeTicks: 7200 * 10_000_000,
            sourceSize: 450_000_000
        )
        XCTAssertEqual(offered, [.original])
        XCTAssertNotNil(AppStore.onlyOriginalNote(offered: offered))
    }

    /// Unknown runtime or size: cannot tell, so offer everything — the
    /// behaviour before any of this existed.
    func testUnknownSourceOffersEverything() {
        XCTAssertEqual(
            AppStore.offeredDownloadQualities(runtimeTicks: nil, sourceSize: 1),
            DownloadQuality.allCases
        )
        XCTAssertEqual(
            AppStore.offeredDownloadQualities(runtimeTicks: 1, sourceSize: nil),
            DownloadQuality.allCases
        )
    }
}
