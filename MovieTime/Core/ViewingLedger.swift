import Foundation

// MARK: - ViewingLedger (parent viewing report)
// Local, per-profile watch-time bookkeeping. Fed by the player's ~10s
// progress tick (a cheap increment), day-bucketed with Calendar so DST
// days bucket correctly (never manual 86 400s math), pruned to a rolling
// 8-week window. Pure logic — persistence and profile scoping live in
// AppStore, which keys one ledger per `server|profile` so a parent can
// read every profile's ledger from this device.

public struct ViewingLedger: Codable, Equatable {
    /// One title's accumulated seconds within a day bucket.
    public struct TitleSeconds: Codable, Equatable {
        public var title: String
        public var seconds: Double

        public init(title: String, seconds: Double) {
            self.title = title
            self.seconds = seconds
        }
    }

    /// Day key ("2026-08-03") → item id → title + seconds.
    public var days: [String: [String: TitleSeconds]]

    public init(days: [String: [String: TitleSeconds]] = [:]) {
        self.days = days
    }

    // MARK: Day bucketing (DST-safe)

    /// Zero-padded "yyyy-MM-dd" for the CALENDAR day containing `date` —
    /// derived from date components, so a 23- or 25-hour DST day buckets by
    /// what the wall clock says, never by seconds-since-epoch division.
    /// Zero-padding keeps the keys lexicographically ordered, which is what
    /// `prune` compares against.
    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // MARK: Recording

    /// How many watch-seconds one progress tick is worth. The position
    /// delta since the previous tick gates ADMISSION — it must look like
    /// real continuous playback (positive, and no bigger than `cap`; a
    /// seek's implausible delta counts as zero and the next tick
    /// re-baselines). What gets BOOKED is wall-clock time: the lesser of
    /// the position delta and the wall interval since the last tick, so a
    /// kid at 1× is unchanged while a grown-up at 2× books 10s per 10s of
    /// real time, never 20.
    public static func tickSeconds(
        previousPosition: Double,
        currentPosition: Double,
        wallSeconds: Double,
        cap: Double = 30
    ) -> Double {
        let delta = currentPosition - previousPosition
        guard delta > 0, delta <= cap, wallSeconds > 0 else { return 0 }
        return min(delta, wallSeconds)
    }

    /// Adds `seconds` for one title into the day bucket containing `date`.
    public mutating func record(
        seconds: Double,
        itemID: String,
        title: String,
        on date: Date,
        calendar: Calendar = .current
    ) {
        guard seconds > 0 else { return }
        let key = Self.dayKey(for: date, calendar: calendar)
        var day = days[key] ?? [:]
        var entry = day[itemID] ?? TitleSeconds(title: title, seconds: 0)
        entry.seconds += seconds
        entry.title = title
        day[itemID] = entry
        days[key] = day
    }

    // MARK: Retention

    /// Rolling retention window (8 weeks including today's bucket).
    public static let retentionDays = 8 * 7

    /// Drops day buckets older than the rolling window ending on `now`'s
    /// day. Calendar day-stepping (never 86 400 × n) so DST transitions
    /// inside the window can't shift the cutoff.
    public mutating func prune(now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        guard let cutoff = calendar.date(byAdding: .day, value: -(Self.retentionDays - 1), to: today) else {
            return
        }
        let cutoffKey = Self.dayKey(for: cutoff, calendar: calendar)
        days = days.filter { $0.key >= cutoffKey }
    }

    // MARK: Report queries

    /// Total watch-seconds in one day bucket.
    public func seconds(onDayKey key: String) -> Double {
        (days[key] ?? [:]).values.reduce(0) { $0 + $1.seconds }
    }

    /// The last `count` calendar days ending on `now`'s day, oldest first —
    /// one (date, seconds) pair per day, zero-filled so the report's bar
    /// chart always has a full week of columns.
    public func dailyTotals(
        lastDays count: Int,
        endingOn now: Date,
        calendar: Calendar = .current
    ) -> [(date: Date, seconds: Double)] {
        let today = calendar.startOfDay(for: now)
        return (0..<count).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return (day, seconds(onDayKey: Self.dayKey(for: day, calendar: calendar)))
        }
    }

    /// The most-watched titles across every retained day, most seconds
    /// first, capped at `limit`.
    public func topTitles(limit: Int = 10) -> [(title: String, seconds: Double)] {
        var byItem: [String: TitleSeconds] = [:]
        for day in days.values {
            for (itemID, entry) in day {
                var merged = byItem[itemID] ?? TitleSeconds(title: entry.title, seconds: 0)
                merged.seconds += entry.seconds
                merged.title = entry.title
                byItem[itemID] = merged
            }
        }
        return byItem.values
            .sorted { $0.seconds > $1.seconds }
            .prefix(limit)
            .map { ($0.title, $0.seconds) }
    }

    /// True when nothing has ever been recorded (or everything was pruned).
    public var isEmpty: Bool {
        days.values.allSatisfy(\.isEmpty)
    }
}
