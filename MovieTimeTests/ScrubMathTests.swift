import XCTest
@testable import MovieTime

// MARK: - Scrubbing math
// iOS fine-scrub rates + chapter snapping, and the tvOS acceleration ladder
// + long-press chapter jumps. All pure.

final class ScrubMathTests: XCTestCase {

    private let chapters = [
        ChapterMarker(index: 0, name: "Opening", startSeconds: 0),
        ChapterMarker(index: 1, name: "The Cave", startSeconds: 300),
        ChapterMarker(index: 2, name: "The Storm", startSeconds: 900),
        ChapterMarker(index: 3, name: "Home Again", startSeconds: 1500),
    ]

    // MARK: iOS fine-scrub rate

    func testFineScrubRateTable() {
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: -120), 1) // above the track
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: 0), 1)
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: 40), 1) // boundary stays full
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: 41), 0.5)
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: 80), 0.5)
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: 81), 0.25)
        XCTAssertEqual(ScrubMath.fineScrubRate(verticalOffset: 500), 0.25)
    }

    // MARK: iOS fine-scrub mode latch

    func testFineScrubNeverLatchesWhileAboveTheLine() {
        var latched = false
        for offset in [-120.0, 0, 20, 40] {
            let sample = ScrubMath.fineScrubSample(verticalOffset: offset, alreadyLatched: latched)
            latched = sample.latched
            XCTAssertEqual(sample.rate, 1)
        }
        XCTAssertFalse(latched)
    }

    func testFineScrubLatchesOnFirstFineSampleAndStaysLatched() {
        // Dip into fine territory…
        let fine = ScrubMath.fineScrubSample(verticalOffset: 60, alreadyLatched: false)
        XCTAssertEqual(fine.rate, 0.5)
        XCTAssertTrue(fine.latched)
        // …then return above the 40pt line: the LATCH persists (the drag
        // stays relative — no thumb teleport), only the SPEED goes back
        // to full.
        let back = ScrubMath.fineScrubSample(verticalOffset: 0, alreadyLatched: fine.latched)
        XCTAssertEqual(back.rate, 1)
        XCTAssertTrue(back.latched)
    }

    func testFineScrubLatchedRateStillFollowsTheOffsetTable() {
        let quarter = ScrubMath.fineScrubSample(verticalOffset: 90, alreadyLatched: true)
        XCTAssertEqual(quarter.rate, 0.25)
        XCTAssertTrue(quarter.latched)
        let half = ScrubMath.fineScrubSample(verticalOffset: 50, alreadyLatched: true)
        XCTAssertEqual(half.rate, 0.5)
        XCTAssertTrue(half.latched)
    }

    // MARK: Chapter-tick snapping

    func testSnapsWithinTolerance() {
        // 1800s across 600pt → 3 s/pt; 4pt tolerance = 12s.
        let snapped = ScrubMath.snappedSeconds(
            proposed: 310, duration: 1800, trackWidth: 600, chapters: chapters
        )
        XCTAssertEqual(snapped, 300)
    }

    func testDoesNotSnapOutsideTolerance() {
        let snapped = ScrubMath.snappedSeconds(
            proposed: 330, duration: 1800, trackWidth: 600, chapters: chapters
        )
        XCTAssertEqual(snapped, 330)
    }

    func testSnapNoChaptersPassesThrough() {
        XCTAssertEqual(
            ScrubMath.snappedSeconds(proposed: 123, duration: 1800, trackWidth: 600, chapters: []),
            123
        )
    }

    func testSnapDegenerateTrackPassesThrough() {
        XCTAssertEqual(
            ScrubMath.snappedSeconds(proposed: 123, duration: 0, trackWidth: 600, chapters: chapters),
            123
        )
        XCTAssertEqual(
            ScrubMath.snappedSeconds(proposed: 123, duration: 1800, trackWidth: 0, chapters: chapters),
            123
        )
    }

    func testSnapPicksTheNearestTick() {
        // 895 is 5s from 900 and 595s from 300 — snaps to 900 (12s window).
        let snapped = ScrubMath.snappedSeconds(
            proposed: 895, duration: 1800, trackWidth: 600, chapters: chapters
        )
        XCTAssertEqual(snapped, 900)
    }

    // MARK: tvOS acceleration ladder

    func testTvScrubStepLadder() {
        // 6 presses per tier: 10 → 60 → 120 → 300, then holds.
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 0), 10)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 5), 10)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 6), 60)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 11), 60)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 12), 120)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 17), 120)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 18), 300)
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: 500), 300)
        // Defensive: a negative count clamps to the first rung.
        XCTAssertEqual(ScrubMath.tvScrubStep(consecutivePresses: -3), 10)
    }

    func testTvLadderResetRules() {
        // Continues: same direction, rapid.
        XCTAssertTrue(ScrubMath.tvLadderContinues(sameDirection: true, secondsSinceLastPress: 0.3))
        XCTAssertTrue(ScrubMath.tvLadderContinues(sameDirection: true, secondsSinceLastPress: 1.0))
        // Resets: pause > 1s.
        XCTAssertFalse(ScrubMath.tvLadderContinues(sameDirection: true, secondsSinceLastPress: 1.1))
        // Resets: direction change, no matter how fast.
        XCTAssertFalse(ScrubMath.tvLadderContinues(sameDirection: false, secondsSinceLastPress: 0.1))
    }

    // MARK: Long-press chapter jump

    func testJumpForwardLandsOnNextChapter() {
        let target = ScrubMath.chapterJumpTarget(
            from: 350, direction: 1, chapters: chapters, duration: 1800
        )
        XCTAssertEqual(target, 900)
    }

    func testJumpBackLandsOnPreviousChapter() {
        let target = ScrubMath.chapterJumpTarget(
            from: 950, direction: -1, chapters: chapters, duration: 1800
        )
        // 900 is within the 2s grace of nothing here (950 - 2 > 900) → 900.
        XCTAssertEqual(target, 900)
    }

    func testJumpBackJustAfterBoundaryGoesToTheChapterBefore() {
        // 1s past "The Storm": the grace window skips 900 → "The Cave".
        let target = ScrubMath.chapterJumpTarget(
            from: 901, direction: -1, chapters: chapters, duration: 1800
        )
        XCTAssertEqual(target, 300)
    }

    func testJumpWithNoChaptersFallsBackToFiveMinutes() {
        XCTAssertEqual(
            ScrubMath.chapterJumpTarget(from: 600, direction: 1, chapters: [], duration: 1800),
            900
        )
        XCTAssertEqual(
            ScrubMath.chapterJumpTarget(from: 600, direction: -1, chapters: [], duration: 1800),
            300
        )
    }

    func testJumpFallbackClampsToTimeline() {
        // Forward near the end clamps to duration − 1.
        XCTAssertEqual(
            ScrubMath.chapterJumpTarget(from: 1700, direction: 1, chapters: [], duration: 1800),
            1799
        )
        // Backward near the start floors at 0.
        XCTAssertEqual(
            ScrubMath.chapterJumpTarget(from: 100, direction: -1, chapters: [], duration: 1800),
            0
        )
    }

    func testJumpForwardPastLastChapterUsesFallback() {
        let target = ScrubMath.chapterJumpTarget(
            from: 1600, direction: 1, chapters: chapters, duration: 1800
        )
        XCTAssertEqual(target, 1799) // 1600 + 300 clamped to duration − 1
    }
}
