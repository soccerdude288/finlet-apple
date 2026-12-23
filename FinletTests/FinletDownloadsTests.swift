import XCTest
@testable import Finlet

// MARK: - The Downloads screen's phase rules
//
// Everything asserted here is a rule the fork INHERITED from the 16 app's
// DownloadsScreen rather than chose, which is exactly why it is worth
// pinning: a wrong answer in this file is silent in the app. A pause button
// missing from a live download reads as a stall; a resume button on a record
// with no blob does nothing visible; a determinate bar drawn for a
// transcoding save sits at 0% and looks broken; and a delete that skips its
// confirmation destroys saved bytes with one stray swipe.
//
// The gate rules themselves (proof for clear-all, none for a single delete)
// live on AppStore and are covered by MovieTimeTests. What the fork adds is
// the mapping from a record's phase to the controls a row offers, so that is
// what these cover.

final class FinletDownloadsLogicTests: XCTestCase {

    // MARK: Helpers

    private func record(
        id: String = "item",
        phase: DownloadPhase,
        progress: Double = 0,
        totalBytes: Int64? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 0),
        item: MediaItem? = nil
    ) -> DownloadRecord {
        DownloadRecord(
            itemID: id,
            phase: phase,
            progress: progress,
            totalBytes: totalBytes,
            item: item ?? MediaItem(id: id, name: id, type: .movie),
            createdAt: createdAt
        )
    }

    // MARK: Slicing

    /// The four in-flight phases belong to "Saving Now" and only `.done`
    /// belongs below it. A phase landing in neither section would vanish from
    /// the screen while still occupying disk.
    func testEveryPhaseLandsInExactlyOneSection() {
        for phase in [DownloadPhase.queued, .downloading, .paused, .done, .failed] {
            let slices = FinletDownloadsLogic.slice([record(phase: phase)])
            XCTAssertEqual(
                slices.active.count + slices.done.count, 1,
                "\(phase) landed in \(slices.active.count) active + \(slices.done.count) done"
            )
        }
    }

    func testFailedRecordsStayVisibleInSavingNow() {
        let slices = FinletDownloadsLogic.slice([record(phase: .failed)])
        XCTAssertEqual(slices.active.count, 1)
        XCTAssertTrue(slices.done.isEmpty)
    }

    /// Active is oldest-first — the order things will finish in. Done is
    /// newest-first, so the thing just saved is at the top.
    func testActiveIsOldestFirstAndDoneIsNewestFirst() {
        let old = record(id: "old", phase: .downloading, createdAt: Date(timeIntervalSince1970: 100))
        let new = record(id: "new", phase: .downloading, createdAt: Date(timeIntervalSince1970: 900))
        let oldDone = record(id: "old-done", phase: .done, createdAt: Date(timeIntervalSince1970: 100))
        let newDone = record(id: "new-done", phase: .done, createdAt: Date(timeIntervalSince1970: 900))

        let slices = FinletDownloadsLogic.slice([new, old, oldDone, newDone])
        XCTAssertEqual(slices.active.map(\.itemID), ["old", "new"])
        XCTAssertEqual(slices.done.map(\.itemID), ["new-done", "old-done"])
    }

    /// A dictionary's iteration order is not stable across launches, so
    /// records sharing a timestamp must still come out in a fixed order —
    /// otherwise the list reshuffles itself between visits for no reason.
    func testEqualTimestampsStillSortDeterministically() {
        let stamp = Date(timeIntervalSince1970: 500)
        let a = record(id: "aaa", phase: .paused, createdAt: stamp)
        let b = record(id: "bbb", phase: .paused, createdAt: stamp)
        XCTAssertEqual(
            FinletDownloadsLogic.slice([a, b]).active.map(\.itemID),
            FinletDownloadsLogic.slice([b, a]).active.map(\.itemID)
        )
    }

    func testEmptyOnlyWhenBothSectionsAreEmpty() {
        XCTAssertTrue(FinletDownloadsLogic.slice([DownloadRecord]()).isEmpty)
        XCTAssertFalse(FinletDownloadsLogic.slice([record(phase: .failed)]).isEmpty)
        XCTAssertFalse(FinletDownloadsLogic.slice([record(phase: .done)]).isEmpty)
    }

    // MARK: Controls

    func testPauseIsOfferedOnlyForSomethingActuallyInFlight() {
        XCTAssertTrue(FinletDownloadsLogic.canPause(record(phase: .downloading)))
        XCTAssertTrue(FinletDownloadsLogic.canPause(record(phase: .queued)))
        XCTAssertFalse(FinletDownloadsLogic.canPause(record(phase: .paused)))
        XCTAssertFalse(FinletDownloadsLogic.canPause(record(phase: .failed)))
        XCTAssertFalse(FinletDownloadsLogic.canPause(record(phase: .done)))
    }

    func testResumeIsOfferedOnlyWhenPaused() {
        XCTAssertTrue(FinletDownloadsLogic.canResume(record(phase: .paused)))
        for phase in [DownloadPhase.queued, .downloading, .done, .failed] {
            XCTAssertFalse(FinletDownloadsLogic.canResume(record(phase: phase)), "\(phase)")
        }
    }

    func testRetryIsOfferedOnlyWhenFailed() {
        XCTAssertTrue(FinletDownloadsLogic.canRetry(record(phase: .failed)))
        for phase in [DownloadPhase.queued, .downloading, .paused, .done] {
            XCTAssertFalse(FinletDownloadsLogic.canRetry(record(phase: phase)), "\(phase)")
        }
    }

    /// Exactly one trailing control per row: a row offering both pause and
    /// resume, or none while something is plainly in flight, is the visible
    /// symptom of these three predicates overlapping.
    func testTheThreeControlsAreMutuallyExclusive() {
        for phase in [DownloadPhase.queued, .downloading, .paused, .failed] {
            let subject = record(phase: phase)
            let offered = [
                FinletDownloadsLogic.canPause(subject),
                FinletDownloadsLogic.canResume(subject),
                FinletDownloadsLogic.canRetry(subject)
            ].filter { $0 }
            XCTAssertEqual(offered.count, 1, "\(phase) offered \(offered.count) controls")
        }
    }

    // MARK: Destruction

    /// The one place the fork skips a confirmation, and it matches the 16
    /// app: a failed record holds no saved bytes, so removing it costs
    /// nothing. Everything else discards progress and must ask first.
    func testOnlyFailedRecordsAreRemovedWithoutAsking() {
        XCTAssertTrue(FinletDownloadsLogic.deletesWithoutConfirmation(record(phase: .failed)))
        for phase in [DownloadPhase.queued, .downloading, .paused, .done] {
            XCTAssertFalse(
                FinletDownloadsLogic.deletesWithoutConfirmation(record(phase: phase)), "\(phase)"
            )
        }
    }

    // MARK: Progress presentation

    /// A server-transcoded save reports no byte progress at all. Drawing a
    /// determinate bar for it pins the UI at 0% and reads as a stall, which
    /// is the bug the 16 app's own comment calls out.
    func testDownloadingWithNoByteProgressIsIndeterminate() {
        XCTAssertTrue(FinletDownloadsLogic.isIndeterminate(record(phase: .downloading, progress: 0)))
        XCTAssertFalse(FinletDownloadsLogic.isIndeterminate(record(phase: .downloading, progress: 0.01)))
        // Only a LIVE download can be indeterminate — a queued record has not
        // started and a paused one has a fraction worth showing.
        XCTAssertFalse(FinletDownloadsLogic.isIndeterminate(record(phase: .queued, progress: 0)))
        XCTAssertFalse(FinletDownloadsLogic.isIndeterminate(record(phase: .paused, progress: 0)))
    }

    func testProgressBarIsDrawnOnlyWhenThereIsAFractionToDraw() {
        XCTAssertTrue(FinletDownloadsLogic.showsProgressBar(record(phase: .downloading, progress: 0.5)))
        XCTAssertTrue(FinletDownloadsLogic.showsProgressBar(record(phase: .paused, progress: 0.5)))
        XCTAssertFalse(FinletDownloadsLogic.showsProgressBar(record(phase: .downloading, progress: 0)))
        XCTAssertFalse(FinletDownloadsLogic.showsProgressBar(record(phase: .queued)))
        XCTAssertFalse(FinletDownloadsLogic.showsProgressBar(record(phase: .failed, progress: 0.4)))
        XCTAssertFalse(FinletDownloadsLogic.showsProgressBar(record(phase: .done, progress: 1)))
    }

    /// A bar and a spinner in the same row would be two answers to one
    /// question.
    func testABarAndASpinnerAreNeverShownTogether() {
        for phase in [DownloadPhase.queued, .downloading, .paused, .done, .failed] {
            for progress in [0.0, 0.5, 1.0] {
                let subject = record(phase: phase, progress: progress)
                XCTAssertFalse(
                    FinletDownloadsLogic.showsProgressBar(subject)
                        && FinletDownloadsLogic.isIndeterminate(subject),
                    "\(phase) at \(progress)"
                )
            }
        }
    }

    // MARK: Captions

    func testStatusCaptionPerPhase() {
        XCTAssertEqual(FinletDownloadsLogic.statusCaption(for: record(phase: .queued)), "Waiting")
        XCTAssertEqual(
            FinletDownloadsLogic.statusCaption(for: record(phase: .downloading, progress: 0.42)),
            "42%"
        )
        XCTAssertEqual(
            FinletDownloadsLogic.statusCaption(for: record(phase: .paused, progress: 0.63)),
            "Paused · 63%"
        )
        XCTAssertEqual(FinletDownloadsLogic.statusCaption(for: record(phase: .failed)), "Couldn't save")
        XCTAssertEqual(FinletDownloadsLogic.statusCaption(for: record(phase: .done, progress: 1)), "")
    }

    /// No percentage while the fraction is unknown — the row shows the
    /// spinner instead, and "0%" next to a spinner would contradict it.
    func testNoPercentageWhileProgressIsUnknown() {
        XCTAssertEqual(
            FinletDownloadsLogic.statusCaption(for: record(phase: .downloading, progress: 0)),
            "Saving…"
        )
        XCTAssertEqual(
            FinletDownloadsLogic.statusCaption(for: record(phase: .paused, progress: 0)),
            "Paused"
        )
    }

    /// Rounding DOWN, so a download that is 99.7% along never claims 100%
    /// while it is still running. Out-of-range values clamp rather than
    /// producing "-4%" or "137%".
    func testPercentRoundsDownAndClamps() {
        XCTAssertEqual(FinletDownloadsLogic.percent(0), 0)
        XCTAssertEqual(FinletDownloadsLogic.percent(0.999), 99)
        XCTAssertEqual(FinletDownloadsLogic.percent(1), 100)
        XCTAssertEqual(FinletDownloadsLogic.percent(-0.4), 0)
        XCTAssertEqual(FinletDownloadsLogic.percent(1.37), 100)
    }

    // MARK: Titles

    /// An episode without its series is unidentifiable in a flat list —
    /// "The Heron" could be from anything.
    func testEpisodesAreTitledWithTheirSeries() {
        let episode = MediaItem(id: "e", name: "The Heron", type: .episode, seriesName: "Field Notes")
        XCTAssertEqual(FinletDownloadsLogic.title(for: episode), "Field Notes · The Heron")
    }

    func testEpisodeWithNoSeriesNameFallsBackToItsOwn() {
        let orphan = MediaItem(id: "e", name: "The Heron", type: .episode)
        XCTAssertEqual(FinletDownloadsLogic.title(for: orphan), "The Heron")
        let blank = MediaItem(id: "e", name: "The Heron", type: .episode, seriesName: "")
        XCTAssertEqual(FinletDownloadsLogic.title(for: blank), "The Heron")
    }

    func testMoviesKeepTheirOwnNameEvenIfTheServerSentASeriesName() {
        let movie = MediaItem(id: "m", name: "Nightjar", type: .movie, seriesName: "Nightjar Collection")
        XCTAssertEqual(FinletDownloadsLogic.title(for: movie), "Nightjar")
    }

    // MARK: Size caption

    func testSizeCaptionIsOmittedWhenTheManifestNeverLearnedOne() {
        XCTAssertNil(FinletDownloadsLogic.sizeCaption(for: record(phase: .done, totalBytes: nil)))
        XCTAssertNil(FinletDownloadsLogic.sizeCaption(for: record(phase: .done, totalBytes: 0)))
        XCTAssertNotNil(FinletDownloadsLogic.sizeCaption(for: record(phase: .done, totalBytes: 1_000_000)))
    }

    // MARK: Accessibility type sizes

    /// Side by side at the default sizes; one column once the reader is at
    /// an accessibility size, so the title is not the leftover between a
    /// thumb and a "Try Again".
    func testRowsStackOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletDownloadsLogic.rowStacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletDownloadsLogic.rowStacks(isAccessibilitySize: true))
    }

    func testTitleClampLiftsAtAccessibilitySizes() {
        XCTAssertEqual(FinletDownloadsLogic.titleLineLimit(isAccessibilitySize: false), 2)
        XCTAssertNil(FinletDownloadsLogic.titleLineLimit(isAccessibilitySize: true))
    }
}

// MARK: - PIN setup entry

/// `setParentPIN` refuses anything that is not exactly
/// `AppStore.parentPINLength` digits and returns false, leaving any existing
/// PIN in place. The sheet's Save button must therefore be unreachable until
/// the entry would actually be accepted — a Save that silently fails is how a
/// parent ends up believing the device is protected when it is not.
final class FinletSettingsPINSetupTests: XCTestCase {

    func testOnlyAFullNumericPINCanBeSubmitted() {
        XCTAssertTrue(FinletSettingsPINSetupSheet.isCompleteEntry("1234"))
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry(""))
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry("123"))
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry("12345"))
    }

    func testNonDigitsAreRejectedEvenAtTheRightLength() {
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry("12a4"))
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry("    "))
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry("12 4"))
    }

    /// Read from the store rather than restated, so a change to the required
    /// length cannot leave the button and the validator disagreeing.
    func testTheAcceptedLengthTracksTheStore() {
        let ofRightLength = String(repeating: "7", count: AppStore.parentPINLength)
        XCTAssertTrue(FinletSettingsPINSetupSheet.isCompleteEntry(ofRightLength))
        XCTAssertFalse(FinletSettingsPINSetupSheet.isCompleteEntry(ofRightLength + "7"))
    }
}
