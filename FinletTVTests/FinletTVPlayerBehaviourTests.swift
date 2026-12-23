import XCTest
@testable import FinletTV

// MARK: - Player behaviour
//
// The pure rules behind the player's Menu routing, the early Up Next and
// the Episodes tab. The remote-driven half lives in FinletTVPlayerUITests.

final class FinletTVPlayerBehaviourTests: XCTestCase {

    // MARK: Menu

    private func resolve(
        panel: Bool = false, bar: Bool, playing: Bool, launchFlash: Bool = false
    ) -> FinletTVMenuPress {
        FinletTVMenuPress.resolve(
            panelUp: panel, transportBarVisible: bar, isPlaying: playing, barIsLaunchFlash: launchFlash
        )
    }

    func testMenuClosesAPanelFirst() {
        XCTAssertEqual(resolve(panel: true, bar: true, playing: true), .closePanel)
        XCTAssertEqual(resolve(panel: true, bar: false, playing: false), .closePanel)
    }

    /// Paused with the bar showing must hide the bar, not leave.
    func testMenuHidesAVisibleBarWhilePaused() {
        XCTAssertEqual(resolve(bar: true, playing: false), .hideTransportBar)
        XCTAssertEqual(resolve(bar: true, playing: false, launchFlash: true), .hideTransportBar)
    }

    /// A bar the viewer raised while playing hides too.
    func testMenuHidesAViewerRaisedBarWhilePlaying() {
        XCTAssertEqual(resolve(bar: true, playing: true), .hideTransportBar)
    }

    /// The bar AVKit flashes as playback starts is not the viewer's: the
    /// first Menu after Play leaves, so focus returns to where Play was.
    func testMenuDuringTheLaunchFlashLeaves() {
        XCTAssertEqual(resolve(bar: true, playing: true, launchFlash: true), .leave)
    }

    func testMenuWithNothingUpLeaves() {
        XCTAssertEqual(resolve(bar: false, playing: true), .leave)
        XCTAssertEqual(resolve(bar: false, playing: false), .leave)
    }

    // MARK: Up Next trigger

    private func segment(_ type: MediaSegment.SegmentType, _ start: Double, _ end: Double) -> MediaSegment {
        MediaSegment(
            id: "\(type.rawValue)-\(start)",
            type: type,
            startTicks: Int64(start * 10_000_000),
            endTicks: Int64(end * 10_000_000)
        )
    }

    func testOutroSegmentWins() {
        let trigger = UpNextTrigger.trigger(
            duration: 1320,
            segments: [segment(.intro, 30, 90), segment(.outro, 1270, 1318)],
            chapters: [ChapterMarker(index: 0, name: "End Credits", startSeconds: 1250)]
        )
        XCTAssertEqual(trigger, .init(seconds: 1270, source: .outroSegment))
    }

    func testCreditsChapterWhenNoOutro() {
        let trigger = UpNextTrigger.trigger(
            duration: 1320,
            segments: [segment(.intro, 30, 90)],
            chapters: [
                ChapterMarker(index: 0, name: "Chapter 1", startSeconds: 0),
                ChapterMarker(index: 1, name: "End Credits", startSeconds: 1265),
            ]
        )
        XCTAssertEqual(trigger, .init(seconds: 1265, source: .creditsChapter))
    }

    /// Generic chapter names say nothing about credits.
    func testGenericChaptersFallBackToTime() {
        let trigger = UpNextTrigger.trigger(
            duration: 1320,
            segments: [],
            chapters: [ChapterMarker(index: 0, name: "Chapter 12", startSeconds: 1200)]
        )
        XCTAssertEqual(trigger, .init(seconds: 1290, source: .timeBeforeEnd))
    }

    /// A marker in the first half is not the credits.
    func testEarlyMarkersAreIgnored() {
        let trigger = UpNextTrigger.trigger(
            duration: 1320,
            segments: [segment(.outro, 100, 160)],
            chapters: [ChapterMarker(index: 0, name: "Credits", startSeconds: 200)]
        )
        XCTAssertEqual(trigger?.source, .timeBeforeEnd)
    }

    func testFallbackLeadGrowsWithRuntimeAndIsCapped() {
        // 45 min: 2% = 54 s.
        XCTAssertEqual(UpNextTrigger.trigger(duration: 2700, segments: [], chapters: [])?.seconds, 2646)
        // Two hours: capped at 90 s.
        XCTAssertEqual(UpNextTrigger.trigger(duration: 7200, segments: [], chapters: [])?.seconds, 7110)
    }

    func testShortOrUnknownDurationHasNoTrigger() {
        XCTAssertNil(UpNextTrigger.trigger(duration: 0, segments: [], chapters: []))
        XCTAssertNil(UpNextTrigger.trigger(duration: 45, segments: [], chapters: []))
        XCTAssertNil(UpNextTrigger.trigger(duration: .nan, segments: [], chapters: []))
    }

    func testCreditsChapterNames() {
        for name in ["Credits", "End Credits", "closing credits", "Outro", "End Titles"] {
            XCTAssertTrue(UpNextTrigger.isCreditsChapter(name), name)
        }
        for name in ["Chapter 3", "Intro", "Finale", "Opening"] {
            XCTAssertFalse(UpNextTrigger.isCreditsChapter(name), name)
        }
    }

    // MARK: Episodes tab

    private func episode(_ id: String, season: Int?, number: Int?) -> MediaItem {
        var item = MediaItem(id: id, name: id, type: .episode)
        item.parentIndexNumber = season
        item.indexNumber = number
        return item
    }

    func testEpisodesOrderBySeasonThenNumberWithSpecialsLast() {
        let ordered = FinletTVPlayerEpisodes.ordered([
            episode("s2e1", season: 2, number: 1),
            episode("sp1", season: 0, number: 1),
            episode("s1e2", season: 1, number: 2),
            episode("s1e1", season: 1, number: 1),
            episode("unnumbered", season: 1, number: nil),
            MediaItem(id: "movie", name: "movie", type: .movie),
        ])
        XCTAssertEqual(ordered.map(\.id), ["s1e1", "s1e2", "s2e1", "sp1"])
    }

    func testEpisodeCardLine() {
        XCTAssertEqual(FinletTVPlayerEpisodes.cardLine(for: episode("a", season: 2, number: 5)), "S2 · E5")
        XCTAssertEqual(FinletTVPlayerEpisodes.cardLine(for: episode("b", season: 0, number: 1)), "Specials · E1")
    }
}
