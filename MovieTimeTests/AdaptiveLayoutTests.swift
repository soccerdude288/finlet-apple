import XCTest
@testable import MovieTime

// MARK: - Adaptive layout unit coverage: size-class shell
// routing, season grouping, poster-grid column math, and the synopsis
// toggle heuristic — the pure decisions behind the adaptive UI.

final class AdaptiveLayoutTests: XCTestCase {

    // MARK: Shell routing (phone idiom → phone always; iPad → size class)

    func testPhoneIdiomAlwaysRoutesToPhoneShell() {
        // iPhone NEVER swaps shells: Plus/Max phones report regular width in
        // landscape (which the orientation gate permits during playback) —
        // size-class routing would flip to the iPad rail mid-playback.
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: true, idiom: .phone), .phone)
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: false, idiom: .phone), .phone)
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: nil, idiom: .phone), .phone)
    }

    func testPadIdiomRoutesBySizeClass() {
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: false, idiom: .pad), .pad)
        // The day multitasking lands: a narrow iPad window gets the phone shell.
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: true, idiom: .pad), .phone)
    }

    func testUnresolvedSizeClassFallsBackToDeviceIdiom() {
        // Size class is briefly nil at launch — the idiom fallback keeps the
        // first frame on the right shell (never flash the wrong one).
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: nil, idiom: .phone), .phone)
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: nil, idiom: .pad), .pad)
        XCTAssertEqual(ShellLayout.resolve(isCompactWidth: nil, idiom: .tv), .pad)
    }

    // MARK: Season grouping

    private func episode(_ id: String, season: Int?, index: Int? = nil) -> MediaItem {
        MediaItem(id: id, name: "Ep \(id)", type: .episode, indexNumber: index, parentIndexNumber: season)
    }

    func testGroupSplitsBySeasonAndSortsAscending() {
        let episodes = [
            episode("b1", season: 2, index: 1),
            episode("b2", season: 2, index: 2),
            episode("a1", season: 1, index: 1),
            episode("a2", season: 1, index: 2),
        ]
        let groups = SeasonGroup.group(episodes)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].season, 1)
        XCTAssertEqual(groups[0].episodes.map(\.id), ["a1", "a2"])
        XCTAssertEqual(groups[1].season, 2)
        XCTAssertEqual(groups[1].episodes.map(\.id), ["b1", "b2"])
        XCTAssertEqual(groups[0].label, "Season 1")
    }

    func testGroupPreservesServerOrderWithinASeason() {
        let episodes = [
            episode("e3", season: 1, index: 3),
            episode("e1", season: 1, index: 1),
            episode("e2", season: 1, index: 2),
        ]
        // Grouping never re-sorts inside a season — the server's order is
        // the play order.
        XCTAssertEqual(SeasonGroup.group(episodes).first?.episodes.map(\.id), ["e3", "e1", "e2"])
    }

    func testSingleSeasonYieldsOneGroup() {
        let episodes = [episode("e1", season: 1), episode("e2", season: 1)]
        let groups = SeasonGroup.group(episodes)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].episodes.count, 2)
    }

    func testFlatLibraryWithNoSeasonDataYieldsOneNilGroup() {
        let episodes = [episode("e1", season: nil), episode("e2", season: nil)]
        let groups = SeasonGroup.group(episodes)
        XCTAssertEqual(groups.count, 1)
        XCTAssertNil(groups[0].season)
        XCTAssertEqual(groups[0].label, "Other")
        XCTAssertEqual(groups[0].episodes.map(\.id), ["e1", "e2"])
    }

    func testSpecialsAndUnknownSortAfterNumberedSeasons() {
        let episodes = [
            episode("special", season: 0),
            episode("stray", season: nil),
            episode("s2", season: 2),
            episode("s1", season: 1),
        ]
        let groups = SeasonGroup.group(episodes)
        XCTAssertEqual(groups.map(\.season), [1, 2, 0, nil])
        XCTAssertEqual(groups[2].label, "Specials")
        XCTAssertEqual(groups[3].label, "Other")
    }

    func testMixedNilAndNumberedPreservesServerOrderInsideUnknownBucket() {
        // Season-less episodes interleaved with numbered ones: the unknown
        // bucket collects them in the SERVER's order (the play order),
        // never re-sorted, while the numbered seasons still sort first.
        let episodes = [
            episode("x2", season: nil),
            episode("s1e1", season: 1),
            episode("x1", season: nil),
            episode("s2e1", season: 2),
            episode("x3", season: nil),
        ]
        let groups = SeasonGroup.group(episodes)
        XCTAssertEqual(groups.map(\.season), [1, 2, nil])
        XCTAssertEqual(groups.last?.episodes.map(\.id), ["x2", "x1", "x3"])
    }

    func testGroupOfEmptyListIsEmpty() {
        XCTAssertTrue(SeasonGroup.group([]).isEmpty)
    }

    func testSelectedFallsBackToFirstGroup() {
        let groups = SeasonGroup.group([episode("e1", season: 1), episode("e2", season: 2)])
        // nil selection and a vanished selection both resolve to the first.
        XCTAssertEqual(SeasonGroup.selected(in: groups, id: nil)?.season, 1)
        XCTAssertEqual(SeasonGroup.selected(in: groups, id: "s9")?.season, 1)
        XCTAssertEqual(SeasonGroup.selected(in: groups, id: "s2")?.season, 2)
        XCTAssertNil(SeasonGroup.selected(in: [], id: nil))
    }

    func testSeasonGroupIDsAreStable() {
        XCTAssertEqual(SeasonGroup(season: 3, episodes: []).id, "s3")
        XCTAssertEqual(SeasonGroup(season: nil, episodes: []).id, "none")
    }

    // MARK: Poster grid column math

    func testColumnsFillAvailableWidthExactly() {
        // iPad 11" landscape content area-ish: 1114pt, kid poster 172.
        let layout = PosterGridLayout.columns(availableWidth: 1114, minCardWidth: 172, gap: 22)
        XCTAssertEqual(layout.count, 5)
        // 5 cells + 4 gaps never exceed the available width, and cells are
        // at least the token width (no shrunken posters).
        let total = CGFloat(layout.count) * layout.cellWidth + 4 * 22
        XCTAssertLessThanOrEqual(total, 1114)
        XCTAssertGreaterThanOrEqual(layout.cellWidth, 172)
    }

    func testNarrowWidthStillYieldsOneFullWidthColumn() {
        let layout = PosterGridLayout.columns(availableWidth: 150, minCardWidth: 172, gap: 22)
        XCTAssertEqual(layout.count, 1)
        XCTAssertEqual(layout.cellWidth, 150)
    }

    func testZeroWidthFallsBackSafely() {
        let layout = PosterGridLayout.columns(availableWidth: 0, minCardWidth: 172, gap: 22)
        XCTAssertEqual(layout.count, 1)
        XCTAssertEqual(layout.cellWidth, 172)
    }

    func testExactFitProducesNoLeftover() {
        // 3 × 172 + 2 × 22 = 560 — a perfect fit stays 3-up at 172.
        let layout = PosterGridLayout.columns(availableWidth: 560, minCardWidth: 172, gap: 22)
        XCTAssertEqual(layout.count, 3)
        XCTAssertEqual(layout.cellWidth, 172)
    }

    // MARK: Synopsis toggle heuristic

    func testShortSynopsisGetsNoToggle() {
        XCTAssertFalse(synopsisWantsToggle("A short blurb."))
    }

    func testLongSynopsisGetsToggle() {
        XCTAssertTrue(synopsisWantsToggle(String(repeating: "A whale of a tale. ", count: 20)))
    }

    func testToggleBoundaryAtExactlyTheDefaultThreshold() {
        // The rule is STRICTLY greater-than: exactly 140 characters (the
        // iPad default) gets no toggle; one more does.
        XCTAssertFalse(synopsisWantsToggle(String(repeating: "a", count: 140)))
        XCTAssertTrue(synopsisWantsToggle(String(repeating: "a", count: 141)))
    }

    func testToggleBoundaryAtExactlyThePhoneThreshold() {
        XCTAssertFalse(synopsisWantsToggle(String(repeating: "a", count: 120), threshold: 120))
        XCTAssertTrue(synopsisWantsToggle(String(repeating: "a", count: 121), threshold: 120))
    }

    // MARK: Synopsis line limit (clamped-without-toggle must be impossible)

    func testExpandedSynopsisIsNeverClamped() {
        XCTAssertNil(synopsisLineLimit(expanded: true, wantsToggle: true, isAccessibilitySize: false))
        XCTAssertNil(synopsisLineLimit(expanded: true, wantsToggle: false, isAccessibilitySize: true))
    }

    func testStandardSizesClampCollapsedSynopses() {
        // At 1.0×-ish sizes the character heuristic holds: clamp whether or
        // not the toggle shows (a toggle-less text fits inside the clamp).
        XCTAssertEqual(synopsisLineLimit(expanded: false, wantsToggle: true, isAccessibilitySize: false), 3)
        XCTAssertEqual(synopsisLineLimit(expanded: false, wantsToggle: false, isAccessibilitySize: false), 3)
    }

    func testAccessibilitySizesNeverClampWithoutAToggle() {
        // At AX type sizes a "short" synopsis can exceed 3 rendered lines —
        // with no toggle to expand it, the clamp would hide unreachable
        // text. Either the toggle shows (clamp stays) or nothing clamps.
        XCTAssertNil(synopsisLineLimit(expanded: false, wantsToggle: false, isAccessibilitySize: true))
        XCTAssertEqual(synopsisLineLimit(expanded: false, wantsToggle: true, isAccessibilitySize: true), 3)
    }

    // MARK: Artwork decode size

    func testArtworkDecodeMatchingAspectUsesFrameSize() {
        // 2:3 poster into a 2:3 frame: decode exactly the frame.
        let size = ImageLoader.decodeMaxPixelSize(source: CGSize(width: 512, height: 768),
                                                  filling: CGSize(width: 256, height: 384))
        XCTAssertEqual(size, 384)
    }

    func testArtworkDecodePortraitIntoLandscapeFrameCoversTheFill() {
        // Portrait Primary fallback in a 16:9 thumb: width must reach the
        // frame width, so the long side is 1.5× it — not capped at 480.
        let size = ImageLoader.decodeMaxPixelSize(source: CGSize(width: 512, height: 768),
                                                  filling: CGSize(width: 480, height: 270))
        XCTAssertEqual(size, 720)
    }

    func testArtworkDecodeNeverUpsamplesSmallSources() {
        let size = ImageLoader.decodeMaxPixelSize(source: CGSize(width: 320, height: 180),
                                                  filling: CGSize(width: 344, height: 516))
        XCTAssertEqual(size, 320)
    }
}
