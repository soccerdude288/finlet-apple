import Foundation

// MARK: - Cast handoff decisions
// Pure rules for the cast session's edges, kept SDK-free (like CastLoadPlan)
// so they compile everywhere and unit-test without GoogleCast:
// - when a dying cast session should offer "Continue on this device?"
// - what resume state that handoff seeds for the local player
// - when the remote screen should surface the Up Next offer.

public enum CastHandoff {

    /// Positions inside the first few seconds aren't worth a handoff prompt
    /// (the viewer barely started — just closing is less friction).
    public static let minimumHandoffSeconds: Double = 5

    /// At/past this fraction the item counts as finished — no handoff.
    public static let finishedFraction: Double = 0.95

    /// Whether a lost cast session (TV powered off, network drop) should
    /// offer to continue locally: only with a meaningful live position —
    /// more than a few seconds in, and not effectively finished.
    public static func shouldOfferContinueLocally(position: Double, duration: Double) -> Bool {
        guard position > minimumHandoffSeconds else { return false }
        guard duration > 0 else { return true } // unknown duration: mid-play
        return position < duration * finishedFraction
    }

    /// The resume state a handoff seeds so the local play path picks up at
    /// the cast position. Nil when the position isn't worth seeding (the
    /// normal play path would ignore it anyway).
    public static func seededResume(
        position: Double,
        duration: Double,
        now: Date = Date()
    ) -> ResumeState? {
        guard shouldOfferContinueLocally(position: position, duration: duration),
              duration > 0
        else { return nil }
        return ResumeState(positionSeconds: position, durationSeconds: duration, updatedAt: now)
    }

    /// How close to the end (seconds) the Up Next offer appears on the
    /// remote screen.
    public static let upNextWindowSeconds: Double = 45

    /// Whether the remote screen should look up (and show) the next episode:
    /// inside the final window of a known-duration item that actually played.
    public static func shouldOfferUpNext(position: Double, duration: Double) -> Bool {
        guard duration > 0, position > 0 else { return false }
        return duration - position <= upNextWindowSeconds
    }
}
