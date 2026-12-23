import XCTest
@testable import MovieTime

// MARK: - Stall watchdog (player resilience)
// Deterministic: every test feeds a synthetic sample stream with injected
// wall clocks — no Date(), no timers, no player. Cadence is 1s unless a test
// needs sub-second blips.

final class PlaybackWatchdogTests: XCTestCase {

    private func sample(
        _ wall: Double,
        media: Double,
        tc: WatchdogTimeControl = .playing,
        ready: Bool = true,
        wantsPlay: Bool = true,
        inSeek: Bool = false
    ) -> PlaybackSample {
        PlaybackSample(
            wallClock: wall, mediaTime: media, timeControl: tc,
            itemReady: ready, bufferAheadSeconds: nil,
            wantsPlay: wantsPlay, inSeek: inSeek)
    }

    // MARK: Class 1 — frozen while playing

    func testFrozenTriggersAtThresholdNotBefore() {
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...5 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(6, media: 100)), .nudge)
    }

    func testFrozenClimbsLadderInOrderWithCooldownSpacing() {
        var dog = PlaybackWatchdog(config: .init())
        var fired: [(t: Double, action: WatchdogAction)] = []
        for t in 0...30 {
            let action = dog.ingest(sample(Double(t), media: 100))
            if action != .none {
                fired.append((Double(t), action))
                dog.noteInterventionExecuted(action, at: Double(t))
            }
        }
        XCTAssertEqual(fired.map(\.action), [.nudge, .flushSeek, .freshResolve, .surfacePanel])
        XCTAssertEqual(fired.map(\.t), [6, 13, 20, 27])
        for (earlier, later) in zip(fired, fired.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later.t - earlier.t, 6, "cooldown spacing")
        }
    }

    func testEmittedActionBlocksFurtherFiringUntilExecuted() {
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...5 { _ = dog.ingest(sample(Double(t), media: 100)) }
        XCTAssertEqual(dog.ingest(sample(6, media: 100)), .nudge)
        // The host hasn't executed it yet — the watchdog must hold fire, not
        // spam the same (or the next) rung.
        for t in 7...30 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100)), .none, "t=\(t)")
        }
        dog.noteInterventionExecuted(.nudge, at: 31)
        // Fresh evidence + cooldown: re-anchors at 32, next rung at 38.
        for t in 32...37 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(38, media: 100)), .flushSeek)
    }

    // MARK: Class 3 — waiting

    func testWaitingTriggersAtAccumulatedThresholdNotBefore() {
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...11 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 50, tc: .waiting)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(12, media: 50, tc: .waiting)), .nudge)
    }

    func testPlayingBlipDoesNotResetWaitingBudget() {
        var dog = PlaybackWatchdog(config: .init())
        var media = 50.0
        XCTAssertEqual(dog.ingest(sample(0, media: media, tc: .waiting)), .none)
        for t in stride(from: 1.0, through: 5, by: 1) {
            XCTAssertEqual(dog.ingest(sample(t, media: media, tc: .waiting)), .none)
        }
        // A half-second genuine .playing blip — the old flat timer would have
        // started over from zero here.
        media += 0.5
        XCTAssertEqual(dog.ingest(sample(5.5, media: media, tc: .playing)), .none)
        var firedAt: Double?
        for t in stride(from: 6.5, through: 24, by: 1) {
            if dog.ingest(sample(t, media: media, tc: .waiting)) != .none { firedAt = t; break }
        }
        // 5s before the blip + 7s after = 12s budget. A full reset would have
        // pushed the trigger out to 17.5.
        XCTAssertEqual(firedAt, 12.5)
    }

    func testSilentPauseWithPlayIntentCountsAsStarvation() {
        // AVPlayer dropped to .paused without the user asking — evades the
        // frozen and waiting states literally, but is starvation all the same.
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...11 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 50, tc: .paused, wantsPlay: true)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(12, media: 50, tc: .paused, wantsPlay: true)), .nudge)
    }

    func testSustainedProgressResetsWaitingBudget() {
        var dog = PlaybackWatchdog(config: .init())
        var media = 50.0
        for t in 0...8 { XCTAssertEqual(dog.ingest(sample(Double(t), media: media, tc: .waiting)), .none) }
        // 12s of genuine real-rate playback (> sustainedProgressSeconds).
        for t in 9...20 {
            media += 1
            XCTAssertEqual(dog.ingest(sample(Double(t), media: media, tc: .playing)), .none)
        }
        // Budget was wiped — the new stall needs the full 12s again.
        var firedAt: Double?
        for t in 21...40 {
            if dog.ingest(sample(Double(t), media: media, tc: .waiting)) != .none { firedAt = Double(t); break }
        }
        XCTAssertEqual(firedAt, 32) // 12 fresh seconds after t=20, not 8+4
    }

    // MARK: Class 2 — flapping / slow crawl

    func testFlappingEscalatesWithinTwoWindows() {
        // 1s play / 15s wait cycles — the class the old flat 20s timer never
        // caught. Waiting is pushed out of reach to isolate the window class.
        var config = PlaybackWatchdog.Config()
        config.waitingSeconds = .infinity
        var dog = PlaybackWatchdog(config: config)
        var media = 0.0
        var fired: [(t: Double, action: WatchdogAction)] = []
        for t in 0...120 {
            let playing = t % 16 == 0
            if playing { media += 1 }
            let action = dog.ingest(sample(Double(t), media: media, tc: playing ? .playing : .waiting))
            if action != .none {
                fired.append((Double(t), action))
                dog.noteInterventionExecuted(action, at: Double(t))
            }
        }
        XCTAssertEqual(fired.first?.t, 60, "needs one full window of evidence, no sooner")
        XCTAssertEqual(fired.map(\.action), [.nudge, .flushSeek, .freshResolve, .surfacePanel])
        XCTAssertLessThanOrEqual(fired.last?.t ?? .infinity, 120, "full ladder within ~2 windows")
    }

    func testFlappingWithDefaultsIsCaughtEarlyByWaitingBudget() {
        // Same flap pattern under the default config: the waiting budget
        // (which the flapping never drains) catches it long before the window.
        var dog = PlaybackWatchdog(config: .init())
        var media = 0.0
        var firedAt: Double?
        for t in 0...30 {
            let playing = t % 16 == 0
            if playing { media += 1 }
            if dog.ingest(sample(Double(t), media: media, tc: playing ? .playing : .waiting)) != .none {
                firedAt = Double(t); break
            }
        }
        XCTAssertEqual(firedAt, 12)
    }

    func testSlowCrawlEvadesFrozenButNotFlapping() {
        // Media advancing at 0.05× real time: too fast for the frozen class
        // (≥ epsilon per couple of seconds), never .waiting — only the
        // rolling-window progress floor sees it.
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...59 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: Double(t) * 0.05)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(60, media: 3.0)), .nudge)
    }

    // MARK: Suppression — seeks and user pauses

    func testInSeekHoldsFireAndAccruesNoEvidence() {
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...20 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100, inSeek: true)), .none, "t=\(t)")
        }
        // Seek ends; the frozen timer starts fresh from here (media positions
        // spanning a seek are not comparable evidence).
        for t in 21...26 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(27, media: 100)), .nudge)
    }

    func testStallEvidenceSurvivesAUserPause() {
        var dog = PlaybackWatchdog(config: .init())
        // 8s of starvation…
        for t in 0...8 { XCTAssertEqual(dog.ingest(sample(Double(t), media: 50, tc: .waiting)), .none) }
        // …then the user pauses for 30s: hold fire, accumulate nothing.
        for t in 9...38 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 50, tc: .paused, wantsPlay: false)), .none, "t=\(t)")
        }
        // On resume the stall continues: only ~4 more seconds needed, because
        // the pre-pause evidence was kept (window prunes by eligible time).
        for t in 39...41 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 50, tc: .waiting)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(42, media: 50, tc: .waiting)), .nudge)
    }

    // MARK: Class 4 — initial load

    func testInitialLoadTimeoutEmitsFreshResolveDirectly() {
        var dog = PlaybackWatchdog(config: .init())
        dog.noteItemCreated(at: 0)
        for t in 0...17 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 0, tc: .waiting, ready: false)), .none, "t=\(t)")
        }
        // Straight to freshResolve — a nudge cannot help an item that never
        // became ready.
        XCTAssertEqual(dog.ingest(sample(18, media: 0, tc: .waiting, ready: false)), .freshResolve)
        dog.noteInterventionExecuted(.freshResolve, at: 18)
        // The fresh resolve creates a new item; if that one times out too,
        // the ladder has climbed past freshResolve — surface the panel.
        dog.noteItemCreated(at: 18)
        for t in 19...35 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 0, tc: .waiting, ready: false)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(36, media: 0, tc: .waiting, ready: false)), .surfacePanel)
    }

    func testInitialLoadDisarmsWhenItemBecomesReady() {
        var dog = PlaybackWatchdog(config: .init())
        dog.noteItemCreated(at: 0)
        var media = 0.0
        for t in 0...10 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 0, tc: .waiting, ready: false)), .none)
        }
        for t in 11...40 {
            media += 1
            XCTAssertEqual(dog.ingest(sample(Double(t), media: media, tc: .playing, ready: true)), .none, "t=\(t)")
        }
    }

    func testDisplayModeSwitchDuringLoadReArmsTheLoadDeadline() {
        // Match Content blanks the TV for ~20s right as the item loads. The
        // host flags the switch as inSeek; when it ends, the load deadline
        // must restart instead of firing freshResolve on the next sample.
        var dog = PlaybackWatchdog(config: .init())
        dog.noteItemCreated(at: 0)
        for t in 0...24 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 0, tc: .waiting, ready: false, inSeek: true)), .none, "t=\(t)")
        }
        dog.noteDisplayModeSwitchEnded(at: 25)
        for t in 25...42 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 0, tc: .waiting, ready: false)), .none, "t=\(t)")
        }
        // A genuinely stuck load still escalates, one full timeout later.
        XCTAssertEqual(dog.ingest(sample(43, media: 0, tc: .waiting, ready: false)), .freshResolve)
    }

    func testDisplayModeSwitchEndIsIgnoredOnceTheItemIsReady() {
        var dog = PlaybackWatchdog(config: .init())
        dog.noteItemCreated(at: 0)
        XCTAssertEqual(dog.ingest(sample(0, media: 0, ready: true)), .none)
        dog.noteDisplayModeSwitchEnded(at: 1)
        // A disarmed deadline stays disarmed: if the switch re-armed it,
        // not-ready samples would fire freshResolve at t=19.
        for t in 1...30 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 0, tc: .waiting, ready: false)), .none, "t=\(t)")
        }
    }

    // MARK: Recovery and terminal states

    func testRecoveryResetsLadderToBottom() {
        var dog = PlaybackWatchdog(config: .init())
        var media = 100.0
        var fired: [WatchdogAction] = []
        // Climb two rungs on a frozen stall…
        for t in 0...13 {
            let action = dog.ingest(sample(Double(t), media: media))
            if action != .none {
                fired.append(action)
                dog.noteInterventionExecuted(action, at: Double(t))
            }
        }
        XCTAssertEqual(fired, [.nudge, .flushSeek])
        // …then recover with 12s of genuine playback…
        for t in 14...25 {
            media += 1
            XCTAssertEqual(dog.ingest(sample(Double(t), media: media)), .none)
        }
        // …and a new stall starts back at the bottom rung.
        for t in 26...30 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: media)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(31, media: media)), .nudge)
    }

    func testSurfacePanelIsTerminalUntilReset() {
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...27 {
            let action = dog.ingest(sample(Double(t), media: 100))
            if action != .none { dog.noteInterventionExecuted(action, at: Double(t)) }
        }
        // The panel is up (executed at t=27). The stall persists — silence.
        for t in 28...60 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100)), .none, "t=\(t)")
        }
        dog.reset()
        // A fresh item stalls again: back to the bottom of the ladder.
        for t in 61...66 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 100)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(67, media: 100)), .nudge)
    }

    func testResetClearsAccumulatedEvidence() {
        var dog = PlaybackWatchdog(config: .init())
        for t in 0...11 { _ = dog.ingest(sample(Double(t), media: 50, tc: .waiting)) }
        dog.reset()
        // The 11s of pre-reset starvation are gone: full budget required.
        for t in 12...23 {
            XCTAssertEqual(dog.ingest(sample(Double(t), media: 50, tc: .waiting)), .none, "t=\(t)")
        }
        XCTAssertEqual(dog.ingest(sample(24, media: 50, tc: .waiting)), .nudge)
    }
}
