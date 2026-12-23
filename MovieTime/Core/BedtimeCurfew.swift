import Foundation

// MARK: - CurfewWindow (bedtime curfew)
// A per-kid-profile ALLOWED watch window (e.g. 07:00–19:30), parent-
// configured and off by default. Enforced only at the `play()` choke point:
// an episode started inside the window always finishes — the curfew stops
// the NEXT play (including Up Next chaining, which routes through play()).
// Pure window math lives here; AppStore owns storage and the session-scoped
// parent override.

public struct CurfewWindow: Codable, Equatable {
    public var enabled: Bool
    /// Allowed-from, minutes since midnight (e.g. 07:00 → 420).
    public var startMinute: Int
    /// Allowed-until, minutes since midnight (e.g. 19:30 → 1170). A start
    /// AFTER the end describes an overnight window spanning midnight.
    public var endMinute: Int

    public init(enabled: Bool = false, startMinute: Int = 7 * 60, endMinute: Int = 19 * 60 + 30) {
        self.enabled = enabled
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    /// How long a parent-proofed "Let them watch anyway" override lasts.
    public static let exemptionSeconds: TimeInterval = 3600

    /// Pure window rule (unit-tested):
    /// - start < end: the ordinary daytime window — allowed in
    ///   [start, end) (the end minute itself is already outside).
    /// - start > end: an overnight window spanning midnight — allowed at or
    ///   after start OR before end.
    /// - start == end: a degenerate window; treated as always allowed
    ///   (turning the curfew ON with a zero-width window must not brick
    ///   playback entirely).
    public static func allows(minuteOfDay minute: Int, startMinute: Int, endMinute: Int) -> Bool {
        if startMinute == endMinute { return true }
        if startMinute < endMinute {
            return minute >= startMinute && minute < endMinute
        }
        return minute >= startMinute || minute < endMinute
    }

    /// Whether `date`'s wall-clock time falls inside the allowed window.
    /// Calendar components (never seconds math), so DST days behave.
    public func allowsWatching(at date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return true }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return Self.allows(minuteOfDay: minute, startMinute: startMinute, endMinute: endMinute)
    }

    /// "7:30 PM"-style label for a minutes-since-midnight value, in the
    /// user's locale.
    public static func timeLabel(minute: Int, calendar: Calendar = .current) -> String {
        let base = calendar.startOfDay(for: Date())
        let date = calendar.date(byAdding: .minute, value: minute, to: base) ?? base
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Steps a minutes-since-midnight value by `step` (wrapping at 24h) —
    /// the tvOS Select-to-cycle control and the +/- steppers share this.
    public static func stepped(minute: Int, by step: Int) -> Int {
        let day = 24 * 60
        return ((minute + step) % day + day) % day
    }
}
