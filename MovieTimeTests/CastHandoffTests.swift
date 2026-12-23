import XCTest
@testable import MovieTime

// MARK: - Cast handoff decisions
// Pure rules: when a lost session offers "Continue on this device?", what
// resume state the handoff seeds, and when the remote screen surfaces the
// Up Next offer. (The end-to-end cast paths need a physical Chromecast.)

final class CastHandoffTests: XCTestCase {

    // MARK: Continue-locally decision

    func testNoOfferInTheFirstFewSeconds() {
        XCTAssertFalse(CastHandoff.shouldOfferContinueLocally(position: 0, duration: 3600))
        XCTAssertFalse(CastHandoff.shouldOfferContinueLocally(position: 5, duration: 3600))
    }

    func testOffersMidPlayback() {
        XCTAssertTrue(CastHandoff.shouldOfferContinueLocally(position: 6, duration: 3600))
        XCTAssertTrue(CastHandoff.shouldOfferContinueLocally(position: 1800, duration: 3600))
    }

    func testNoOfferWhenEffectivelyFinished() {
        // ≥95% is the same "finished" bar the stop-report uses.
        XCTAssertFalse(CastHandoff.shouldOfferContinueLocally(position: 3420, duration: 3600))
        XCTAssertFalse(CastHandoff.shouldOfferContinueLocally(position: 3600, duration: 3600))
    }

    func testJustUnderFinishedStillOffers() {
        XCTAssertTrue(CastHandoff.shouldOfferContinueLocally(position: 3419, duration: 3600))
    }

    func testUnknownDurationOffersWhenMeaningfullyIn() {
        XCTAssertTrue(CastHandoff.shouldOfferContinueLocally(position: 120, duration: 0))
        XCTAssertFalse(CastHandoff.shouldOfferContinueLocally(position: 2, duration: 0))
    }

    // MARK: Resume seeding

    func testSeededResumeCarriesPositionAndDuration() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let seeded = CastHandoff.seededResume(position: 1234, duration: 3600, now: now)
        XCTAssertEqual(seeded?.positionSeconds, 1234)
        XCTAssertEqual(seeded?.durationSeconds, 3600)
        XCTAssertEqual(seeded?.updatedAt, now)
        // The local player's resume gate (>5s, <95%) accepts this seed.
        XCTAssertEqual(seeded.map { $0.positionSeconds > 5 }, true)
        XCTAssertEqual(seeded.map { $0.positionSeconds < $0.durationSeconds * 0.95 }, true)
    }

    func testNoSeedWhenNotWorthOffering() {
        XCTAssertNil(CastHandoff.seededResume(position: 3, duration: 3600))
        XCTAssertNil(CastHandoff.seededResume(position: 3599, duration: 3600))
        // Unknown duration can't produce a usable fraction — no seed.
        XCTAssertNil(CastHandoff.seededResume(position: 120, duration: 0))
    }

    // MARK: Up Next offer window

    func testUpNextOfferOnlyNearTheEnd() {
        XCTAssertFalse(CastHandoff.shouldOfferUpNext(position: 100, duration: 1800))
        XCTAssertFalse(CastHandoff.shouldOfferUpNext(position: 1754, duration: 1800))
        XCTAssertTrue(CastHandoff.shouldOfferUpNext(position: 1755, duration: 1800))
        XCTAssertTrue(CastHandoff.shouldOfferUpNext(position: 1799, duration: 1800))
    }

    func testUpNextNeedsKnownDurationAndRealPlayback() {
        XCTAssertFalse(CastHandoff.shouldOfferUpNext(position: 100, duration: 0))
        XCTAssertFalse(CastHandoff.shouldOfferUpNext(position: 0, duration: 30))
    }
}

// MARK: - Stale interruption clearing (CastManager state, SDK-free paths)
// A "continue on this device?" offer left behind after the player target
// moved on must NOT mount the cast remote screen over the next LOCAL
// playback — RootView reports every target change so the manager can drop
// a stale offer.

@MainActor
final class CastInterruptionStateTests: XCTestCase {

    private let episode = MediaItem(id: "ep1", name: "Ep 1", type: .episode)

    private func raiseInterruption(on cast: CastManager) {
        cast.interrupted = CastManager.InterruptedSession(
            item: episode, positionSeconds: 600, durationSeconds: 1800
        )
    }

    func testOfferSurvivesWhileItsOwnTargetIsMounted() {
        let cast = CastManager()
        raiseInterruption(on: cast)
        cast.notePlayerTargetChanged(PlayerTarget(item: episode))
        XCTAssertNotNil(cast.interrupted)
    }

    func testOfferClearsWhenThePlayerClosesElsewhere() {
        let cast = CastManager()
        raiseInterruption(on: cast)
        cast.notePlayerTargetChanged(nil)
        XCTAssertNil(cast.interrupted)
    }

    func testOfferClearsWhenADifferentItemStartsPlaying() {
        let cast = CastManager()
        raiseInterruption(on: cast)
        let other = MediaItem(id: "movie9", name: "Some Movie", type: .movie)
        cast.notePlayerTargetChanged(PlayerTarget(item: other))
        // The stale offer is gone — RootView mounts the LOCAL player for
        // the new item, not the cast remote screen.
        XCTAssertNil(cast.interrupted)
    }

    func testNoOpWithNothingPending() {
        let cast = CastManager()
        cast.notePlayerTargetChanged(nil)
        XCTAssertNil(cast.interrupted)
    }
}
