import Foundation

// MARK: - Sleep timer (bedtime tool)
// Pure state machine for the in-player sleep timer. The AppStore owns the
// active mode (it must survive Up Next chaining — the player engine is torn
// down and rebuilt per episode); the players consult these rules every tick
// and at the episode boundary. Session-scoped by design: nothing persists.

public enum SleepTimer {

    /// What the player menus offer.
    public enum Option: Equatable {
        case off
        case afterThisEpisode
        case minutes(Int)
    }

    /// The options the player menus list, in display order.
    public static let menuOptions: [Option] = [
        .afterThisEpisode, .minutes(30), .minutes(60), .off,
    ]

    /// The active timer. `timed` carries an absolute deadline so the
    /// countdown keeps running across an Up Next chain (a fresh player for
    /// the next episode reads the same wall-clock deadline).
    public enum Mode: Equatable {
        case off
        case afterThisEpisode
        case timed(endsAt: Date)
    }

    /// Mode transition for a menu pick.
    public static func mode(for option: Option, now: Date = Date()) -> Mode {
        switch option {
        case .off:
            return .off
        case .afterThisEpisode:
            return .afterThisEpisode
        case .minutes(let minutes):
            return .timed(endsAt: now.addingTimeInterval(TimeInterval(max(1, minutes)) * 60))
        }
    }

    /// The menu option a mode reads back as (for checkmarks). A timed mode
    /// maps onto the closest listed minute option by its remaining time
    /// being irrelevant — the menus only need "which row is active", so the
    /// original minutes are recovered from `minutesRemaining` rounding up.
    public static func isActive(_ mode: Mode) -> Bool {
        mode != .off
    }

    /// True when a timed deadline has passed — the player pauses and shows
    /// the bedtime panel on its next tick.
    public static func timedFired(_ mode: Mode, now: Date = Date()) -> Bool {
        if case .timed(let endsAt) = mode { return now >= endsAt }
        return false
    }

    /// True when an ending episode must NOT chain into Up Next:
    /// "after this episode" always stops the chain; a timed deadline that
    /// passed during the credits (before a tick could fire it) stops it too.
    public static func suppressesUpNext(_ mode: Mode, now: Date = Date()) -> Bool {
        switch mode {
        case .off:
            return false
        case .afterThisEpisode:
            return true
        case .timed(let endsAt):
            return now >= endsAt
        }
    }

    /// Seconds until a timed deadline (nil for off / after-this-episode).
    public static func secondsRemaining(_ mode: Mode, now: Date = Date()) -> TimeInterval? {
        if case .timed(let endsAt) = mode { return max(0, endsAt.timeIntervalSince(now)) }
        return nil
    }
}
