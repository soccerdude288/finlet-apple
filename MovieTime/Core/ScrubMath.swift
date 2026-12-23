import Foundation

// MARK: - Scrubbing math
// Pure helpers behind the improved scrubbers:
// - iOS: vertical-offset fine scrub (drag below the track to slow the rate)
//   and chapter-tick snapping.
// - tvOS: sustained-input step acceleration (10s → 60s → 120s → 300s) and
//   long-press chapter jumps.

public enum ScrubMath {

    // MARK: iOS fine scrub

    /// Drag-rate for a vertical offset below the scrubber track (in points):
    /// >40pt = half speed, >80pt = quarter speed. Dragging on or above the
    /// track scrubs at full speed.
    public static func fineScrubRate(verticalOffset: Double) -> Double {
        if verticalOffset > 80 { return 0.25 }
        if verticalOffset > 40 { return 0.5 }
        return 1
    }

    /// One drag sample of the fine-scrub state machine. A drag LATCHES into
    /// relative mode the first time any sample dips below full speed, and
    /// stays latched for the remainder of the drag: returning above the
    /// 40pt line restores full SPEED (delta × 1.0) but never the absolute
    /// finger→track mapping — which would teleport the thumb away from the
    /// carefully fine-tuned position.
    public static func fineScrubSample(
        verticalOffset: Double,
        alreadyLatched: Bool
    ) -> (rate: Double, latched: Bool) {
        let rate = fineScrubRate(verticalOffset: verticalOffset)
        return (rate, alreadyLatched || rate < 1)
    }

    // MARK: Chapter-tick snapping

    /// Snaps a proposed scrub position onto the nearest chapter tick when the
    /// finger is within `tolerancePoints` of it on screen. No chapters (or a
    /// degenerate track) → the proposal passes through unchanged.
    public static func snappedSeconds(
        proposed: Double,
        duration: Double,
        trackWidth: Double,
        chapters: [ChapterMarker],
        tolerancePoints: Double = 4
    ) -> Double {
        guard duration > 0, trackWidth > 0, !chapters.isEmpty else { return proposed }
        let pointsPerSecond = trackWidth / duration
        guard let nearest = chapters.min(by: {
            abs($0.startSeconds - proposed) < abs($1.startSeconds - proposed)
        }) else { return proposed }
        if abs(nearest.startSeconds - proposed) * pointsPerSecond <= tolerancePoints {
            return nearest.startSeconds
        }
        return proposed
    }

    // MARK: tvOS step acceleration

    /// The acceleration ladder for repeated ←/→ presses.
    public static let tvScrubSteps: [Double] = [10, 60, 120, 300]

    /// How many consecutive same-direction rapid presses climb one rung.
    public static let tvPressesPerTier = 6

    /// The gap (seconds) that resets the ladder — pausing input for longer
    /// than this drops back to the 10s step.
    public static let tvScrubResetInterval: TimeInterval = 1.0

    /// The step for the Nth consecutive same-direction press (0-based).
    /// 0–5 → 10s, 6–11 → 60s, 12–17 → 120s, 18+ → 300s.
    public static func tvScrubStep(consecutivePresses: Int) -> Double {
        let tier = min(tvScrubSteps.count - 1, max(0, consecutivePresses) / tvPressesPerTier)
        return tvScrubSteps[tier]
    }

    /// Whether a new press continues the ladder or resets it: a direction
    /// change or a pause longer than `tvScrubResetInterval` starts over.
    public static func tvLadderContinues(
        sameDirection: Bool,
        secondsSinceLastPress: TimeInterval
    ) -> Bool {
        sameDirection && secondsSinceLastPress <= tvScrubResetInterval
    }

    // MARK: Long-press chapter jump

    /// Fallback jump distance when there is no chapter to land on (±5 min).
    public static let chapterJumpFallbackSeconds: Double = 300

    /// Where a long-press ←/→ lands: the previous/next chapter start when
    /// one exists in that direction, else ±5 minutes (clamped to the
    /// timeline). "Previous" uses a 2s grace so a jump right after a chapter
    /// boundary goes to the chapter BEFORE it, not back to where you are.
    public static func chapterJumpTarget(
        from seconds: Double,
        direction: Int,
        chapters: [ChapterMarker],
        duration: Double
    ) -> Double {
        let upperBound = duration > 0 ? max(0, duration - 1) : Double.greatestFiniteMagnitude
        if direction >= 0 {
            if let next = chapters
                .filter({ $0.startSeconds > seconds + 1 })
                .min(by: { $0.startSeconds < $1.startSeconds }) {
                return min(upperBound, next.startSeconds)
            }
            return min(upperBound, seconds + chapterJumpFallbackSeconds)
        }
        if let previous = chapters
            .filter({ $0.startSeconds < seconds - 2 })
            .max(by: { $0.startSeconds < $1.startSeconds }) {
            return max(0, previous.startSeconds)
        }
        // Before the first chapter (or none behind): the fallback, floored
        // at the start of the video.
        return max(0, seconds - chapterJumpFallbackSeconds)
    }
}
