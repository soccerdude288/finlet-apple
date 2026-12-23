import Foundation

// MARK: - Stall watchdog (player resilience)
// A pure, deterministic state machine that watches a stream of PlaybackSamples
// from the player and decides when — and how hard — to intervene in a stalled
// session. Time is INJECTED via sample.wallClock (never Date()), so the whole
// machine is unit-testable with synthetic streams.
//
// Stall classes it must catch:
//   1. FROZEN     — timeControl claims .playing but mediaTime is pinned.
//   2. FLAPPING   — timeControl flaps playing/waiting so no single continuous
//                   timer ever fires, yet total progress over a rolling window
//                   is negligible (also catches slow-crawl playback).
//   3. WAITING    — accumulated .waiting time; blip-tolerant, because a
//                   sub-second .playing flicker must not reset the budget.
//   4. INITIAL LOAD — the item never reaches readyToPlay at all.
//
// Escalation ladder: nudge → flushSeek → freshResolve → surfacePanel, one
// rung per detection, with a cooldown after each EXECUTED intervention before
// the next rung may fire. Sustained genuine progress is the sole recovery
// signal: it resets the ladder to the bottom and wipes accumulated evidence.
// surfacePanel is terminal until reset() or recovery.

public enum WatchdogTimeControl {
    case playing, paused, waiting
}

/// One observation of the player, taken by the host on its own cadence
/// (typically the periodic time observer, ~0.5–1s). All decisions are made
/// from these samples alone.
public struct PlaybackSample: Equatable {
    public var wallClock: Double            // seconds, monotonic, injected
    public var mediaTime: Double            // player currentTime seconds
    public var timeControl: WatchdogTimeControl
    public var itemReady: Bool              // AVPlayerItem.status == .readyToPlay
    public var bufferAheadSeconds: Double?  // loadedTimeRanges ahead of playhead; nil unknown
    public var wantsPlay: Bool              // user intent: not user-paused
    public var inSeek: Bool                 // seek/scrub/stream-switch in flight

    public init(
        wallClock: Double,
        mediaTime: Double,
        timeControl: WatchdogTimeControl,
        itemReady: Bool,
        bufferAheadSeconds: Double? = nil,
        wantsPlay: Bool = true,
        inSeek: Bool = false
    ) {
        self.wallClock = wallClock
        self.mediaTime = mediaTime
        self.timeControl = timeControl
        self.itemReady = itemReady
        self.bufferAheadSeconds = bufferAheadSeconds
        self.wantsPlay = wantsPlay
        self.inSeek = inSeek
    }
}

public enum WatchdogAction: Equatable {
    case none, nudge, flushSeek, freshResolve, surfacePanel
}

public struct PlaybackWatchdog {

    // MARK: Config

    /// All tunables, injectable so tests can isolate one stall class by
    /// pushing the others out of reach.
    public struct Config {
        /// Media progress below this across `frozenSeconds` of .playing wall
        /// time counts as frozen (class 1).
        public var frozenEpsilon: Double
        /// How long mediaTime must be pinned while .playing before escalating.
        public var frozenSeconds: Double
        /// Span of the rolling evidence window (classes 2 and 3), measured in
        /// ELIGIBLE seconds — see the pruning comment in `accumulate`.
        public var windowSeconds: Double
        /// Total media progress below this over a full window escalates
        /// (class 2), even when timeControl flaps playing/waiting.
        public var progressFloorSeconds: Double
        /// Continuous genuine (≥ real-rate × `progressRateFloor`) playback
        /// required before the ladder resets and evidence is wiped. Momentary
        /// .playing blips never reach this, so they cannot drain the budget.
        public var sustainedProgressSeconds: Double
        /// Accumulated .waiting time in the window that escalates (class 3).
        public var waitingSeconds: Double
        /// Deadline armed by noteItemCreated: no itemReady sample before it
        /// jumps the ladder straight to .freshResolve (class 4).
        public var loadTimeoutSeconds: Double
        /// Quiet period after each executed intervention before the next rung
        /// may fire — gives the intervention a chance to take effect.
        public var interRungCooldownSeconds: Double
        /// Hard wall-clock bound on window history. Suppressed spans (seeks,
        /// user pauses) cost no eligible time, so evidence survives a short
        /// pause — but a pause longer than this ages everything out and
        /// evidence restarts from scratch.
        public var windowWallCapSeconds: Double
        /// Fraction of real-time rate that still counts as "genuine
        /// progress" for the recovery run (0.5 = half speed).
        public var progressRateFloor: Double

        public init(
            frozenEpsilon: Double = 0.1,
            frozenSeconds: Double = 6,
            windowSeconds: Double = 60,
            progressFloorSeconds: Double = 5,
            sustainedProgressSeconds: Double = 10,
            waitingSeconds: Double = 12,
            loadTimeoutSeconds: Double = 18,
            interRungCooldownSeconds: Double = 6,
            windowWallCapSeconds: Double = 180,
            progressRateFloor: Double = 0.5
        ) {
            self.frozenEpsilon = frozenEpsilon
            self.frozenSeconds = frozenSeconds
            self.windowSeconds = windowSeconds
            self.progressFloorSeconds = progressFloorSeconds
            self.sustainedProgressSeconds = sustainedProgressSeconds
            self.waitingSeconds = waitingSeconds
            self.loadTimeoutSeconds = loadTimeoutSeconds
            self.interRungCooldownSeconds = interRungCooldownSeconds
            self.windowWallCapSeconds = windowWallCapSeconds
            self.progressRateFloor = progressRateFloor
        }
    }

    // MARK: State

    private let config: Config
    private var previous: PlaybackSample?

    /// Rolling evidence: one entry per ingested interval. `eligible` is the
    /// wall time that counts toward the window span (zero while suppressed or
    /// pre-ready), `waiting` the portion of it spent starved, `progress` the
    /// media advance across it (zero across seeks).
    private struct WindowEntry {
        var wall: Double
        var eligible: Double
        var waiting: Double
        var progress: Double
    }
    private var window: [WindowEntry] = []
    private var eligibleSum = 0.0
    private var progressSum = 0.0

    /// Frozen-class anchor: where mediaTime last made ≥ epsilon of progress
    /// while .playing. nil while the class is inapplicable (not playing,
    /// suppressed, or just after an intervention).
    private var frozenAnchor: (wall: Double, media: Double)?

    /// Length of the current run of continuous genuine progress.
    private var progressRunSeconds = 0.0

    private static let ladder: [WatchdogAction] = [.nudge, .flushSeek, .freshResolve, .surfacePanel]
    private static let freshResolveRung = 2
    private var rung = 0
    /// An emitted-but-not-yet-executed action blocks all further emissions —
    /// the host owns execution timing and reports back via
    /// noteInterventionExecuted (or recovery clears it).
    private var pending: WatchdogAction?
    private var lastExecutedWall: Double?
    private var surfaced = false

    /// Initial-load deadline; nil when disarmed (item went ready, timeout
    /// already fired, or never armed).
    private var loadDeadline: Double?

    public init(config: Config = Config()) {
        self.config = config
    }

    // MARK: Ingest

    public mutating func ingest(_ sample: PlaybackSample) -> WatchdogAction {
        defer { previous = sample }

        // The initial-load watchdog disarms the moment the item is ready,
        // regardless of any other gating.
        if sample.itemReady { loadDeadline = nil }

        let suppressed = sample.inSeek || !sample.wantsPlay

        if let prev = previous {
            // A non-advancing wall clock carries no new information.
            guard sample.wallClock > prev.wallClock else { return .none }
            accumulate(sample: sample, prev: prev, suppressed: suppressed)
        }

        // Sustained genuine progress is the one recovery signal: it resets
        // the ladder, un-terminals surfacePanel, and wipes stall evidence.
        // Checked BEFORE the frozen anchor updates so the current (still
        // progressing) sample becomes the fresh post-recovery baseline.
        if progressRunSeconds >= config.sustainedProgressSeconds {
            recover()
        }
        updateFrozenAnchor(sample, suppressed: suppressed)

        // Hold-fire gates.
        if surfaced { return .none }        // terminal until reset()/recovery
        if pending != nil { return .none }  // an intervention is in flight
        if suppressed { return .none }      // seeks and user pauses
        if let last = lastExecutedWall,
           sample.wallClock - last < config.interRungCooldownSeconds {
            return .none
        }

        // Class 4 — initial load. Skips the lower rungs: a nudge cannot help
        // an item that never became ready, so jump straight to freshResolve
        // (or surfacePanel, if a fresh resolve already failed once).
        if let deadline = loadDeadline, !sample.itemReady, sample.wallClock >= deadline {
            rung = max(rung, Self.freshResolveRung)
            loadDeadline = nil   // re-armed by the next noteItemCreated
            return emitCurrentRung()
        }

        // Classes 1–3.
        if frozenDetected(at: sample) || waitingDetected() || flappingDetected(sample) {
            return emitCurrentRung()
        }
        return .none
    }

    // MARK: Host callbacks

    /// The host reports here AFTER actually performing an intervention; the
    /// cooldown runs from this wall clock, and the ladder advances one rung.
    public mutating func noteInterventionExecuted(_ action: WatchdogAction, at wallClock: Double) {
        guard action != .none else { return }
        pending = nil
        lastExecutedWall = wallClock
        if let index = Self.ladder.firstIndex(of: action) {
            rung = min(Self.ladder.count - 1, max(rung, index + 1))
        }
        if action == .surfacePanel { surfaced = true }
        // Give the intervention a clean slate on the continuous frozen timer.
        // The rolling window keeps its history — but waiting evidence only
        // counts entries recorded after this instant (see waitingDetected),
        // so a fixed stall cannot re-trigger from pre-intervention starvation.
        frozenAnchor = nil
    }

    /// Arms the initial-load watchdog for a freshly created AVPlayerItem.
    /// Deliberately does NOT touch the ladder: a fresh item created by our
    /// own freshResolve intervention must keep its escalation history.
    public mutating func noteItemCreated(at wallClock: Double) {
        loadDeadline = wallClock + config.loadTimeoutSeconds
    }

    /// The host reports here when a TV display-mode switch (Match Content's
    /// HDR / frame-rate change) ends. The switch blanks the screen for
    /// seconds and its samples arrive suppressed, but an armed initial-load
    /// deadline keeps running through it — re-arm it so the first sample
    /// after the switch doesn't fire freshResolve, which would rebuild the
    /// item and trigger another switch.
    public mutating func noteDisplayModeSwitchEnded(at wallClock: Double) {
        guard let deadline = loadDeadline else { return }
        loadDeadline = max(deadline, wallClock + config.loadTimeoutSeconds)
    }

    /// New item/episode: forget everything.
    public mutating func reset() {
        recover()
        previous = nil
        progressRunSeconds = 0
        loadDeadline = nil
    }

    // MARK: Evidence accumulation

    private mutating func accumulate(sample: PlaybackSample, prev: PlaybackSample, suppressed: Bool) {
        let wallDelta = sample.wallClock - prev.wallClock

        // Media deltas spanning a seek are meaningless (the playhead
        // teleports), and backwards motion is a seek by definition — zero.
        let seekTainted = sample.inSeek || prev.inSeek
        let mediaDelta = seekTainted ? 0 : max(0, sample.mediaTime - prev.mediaTime)

        // Each interval is attributed to the CURRENT sample's flags. Eligible
        // evidence time requires intent to play, no seek in flight, and a
        // ready item — pre-ready time belongs to the initial-load watchdog,
        // which would otherwise lose the race to the waiting class.
        let eligible = !suppressed && sample.itemReady
        // .paused while wantsPlay is a stall symptom too: AVPlayer can drop
        // to paused after a failed resume, which would otherwise evade every
        // class. It counts toward the waiting budget.
        let starved = sample.timeControl == .waiting
            || (sample.timeControl == .paused && sample.wantsPlay)
        let entry = WindowEntry(
            wall: sample.wallClock,
            eligible: eligible ? wallDelta : 0,
            waiting: (eligible && starved) ? wallDelta : 0,
            progress: eligible ? mediaDelta : 0
        )
        window.append(entry)
        eligibleSum += entry.eligible
        progressSum += entry.progress

        // Prune by ELIGIBLE time, not wall time: suppressed spans cost
        // nothing, so a stall spanning a short user pause keeps its pre-pause
        // evidence instead of starting from scratch. The wall cap bounds that
        // courtesy — after a pause longer than the cap, history ages out.
        while let first = window.first,
              eligibleSum - first.eligible >= config.windowSeconds
                || first.wall < sample.wallClock - config.windowWallCapSeconds {
            eligibleSum -= first.eligible
            progressSum -= first.progress
            window.removeFirst()
        }

        // The recovery run: continuous playback at (at least) a meaningful
        // fraction of real time. Anything else — waiting, seeking, pausing,
        // sub-rate crawl — snaps the run back to zero, which is exactly why a
        // momentary .playing blip cannot drain the escalation budget.
        let genuine = !seekTainted && !suppressed
            && sample.timeControl == .playing
            && sample.mediaTime - prev.mediaTime >= config.progressRateFloor * wallDelta
        progressRunSeconds = genuine ? progressRunSeconds + wallDelta : 0
    }

    private mutating func updateFrozenAnchor(_ sample: PlaybackSample, suppressed: Bool) {
        // The frozen class only runs while the player CLAIMS to be playing;
        // waiting/paused states are the other classes' business.
        guard sample.timeControl == .playing, !suppressed else {
            frozenAnchor = nil
            return
        }
        guard let anchor = frozenAnchor else {
            frozenAnchor = (sample.wallClock, sample.mediaTime)
            return
        }
        // Real progress re-anchors; so does backwards motion (an unflagged
        // seek). The frozen timer only runs while media is pinned in place.
        if sample.mediaTime - anchor.media >= config.frozenEpsilon
            || sample.mediaTime < anchor.media {
            frozenAnchor = (sample.wallClock, sample.mediaTime)
        }
    }

    // MARK: Detection

    private func frozenDetected(at sample: PlaybackSample) -> Bool {
        guard let anchor = frozenAnchor else { return false }
        return sample.wallClock - anchor.wall >= config.frozenSeconds
    }

    private func waitingDetected() -> Bool {
        // Only starvation observed AFTER the last executed intervention
        // counts — otherwise a stall the intervention just fixed would keep
        // escalating off stale evidence for a full window.
        let floor = lastExecutedWall ?? -.infinity
        var sum = 0.0
        for entry in window where entry.wall > floor { sum += entry.waiting }
        return sum >= config.waitingSeconds
    }

    private func flappingDetected(_ sample: PlaybackSample) -> Bool {
        // Requires a FULL window of eligible time so startup can't trigger it.
        // Unlike waiting, this is not gated on the last intervention: genuine
        // recovery adds progress fast enough to clear the floor within a
        // cooldown, while a persisting flap keeps the ladder climbing.
        sample.itemReady
            && eligibleSum >= config.windowSeconds
            && progressSum < config.progressFloorSeconds
    }

    private mutating func emitCurrentRung() -> WatchdogAction {
        let action = Self.ladder[min(rung, Self.ladder.count - 1)]
        pending = action
        return action
    }

    // MARK: Recovery

    private mutating func recover() {
        rung = 0
        surfaced = false
        pending = nil
        lastExecutedWall = nil
        frozenAnchor = nil
        window.removeAll(keepingCapacity: true)
        eligibleSum = 0
        progressSum = 0
    }
}
