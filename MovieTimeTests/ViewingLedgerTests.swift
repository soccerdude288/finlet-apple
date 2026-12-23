import XCTest
@testable import MovieTime

// MARK: - ViewingLedger (parent viewing report bookkeeping)

final class ViewingLedgerTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    private func date(
        _ year: Int, _ month: Int, _ day: Int,
        hour: Int = 12, minute: Int = 0,
        timeZone: TimeZone? = nil
    ) -> Date {
        var cal = calendar
        if let timeZone { cal.timeZone = timeZone }
        return cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        ))!
    }

    // MARK: Day keys

    func testDayKeyIsZeroPaddedCalendarDay() {
        XCTAssertEqual(ViewingLedger.dayKey(for: date(2026, 8, 3), calendar: calendar), "2026-08-03")
        XCTAssertEqual(ViewingLedger.dayKey(for: date(2026, 12, 31), calendar: calendar), "2026-12-31")
    }

    func testDayKeyBucketsLateEveningIntoSameCalendarDay() {
        let lateNight = date(2026, 8, 3, hour: 23, minute: 59)
        XCTAssertEqual(ViewingLedger.dayKey(for: lateNight, calendar: calendar), "2026-08-03")
        let justAfterMidnight = date(2026, 8, 4, hour: 0, minute: 1)
        XCTAssertEqual(ViewingLedger.dayKey(for: justAfterMidnight, calendar: calendar), "2026-08-04")
    }

    /// DST-safety: the US spring-forward day (23 wall-clock hours) must
    /// bucket by calendar day, which epoch-division by 86 400 gets wrong
    /// around the transition.
    func testDayKeyIsDSTSafeAcrossSpringForward() {
        var cal = calendar
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        // 2026-03-08 is the US spring-forward date.
        let beforeJump = date(2026, 3, 8, hour: 1, minute: 30, timeZone: cal.timeZone)
        let afterJump = date(2026, 3, 8, hour: 23, minute: 30, timeZone: cal.timeZone)
        XCTAssertEqual(ViewingLedger.dayKey(for: beforeJump, calendar: cal), "2026-03-08")
        XCTAssertEqual(ViewingLedger.dayKey(for: afterJump, calendar: cal), "2026-03-08")
        let nextDay = date(2026, 3, 9, hour: 0, minute: 30, timeZone: cal.timeZone)
        XCTAssertEqual(ViewingLedger.dayKey(for: nextDay, calendar: cal), "2026-03-09")
    }

    // MARK: Tick admission

    func testTickSecondsAdmitsSmallForwardDeltas() {
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 110, wallSeconds: 10),
            10
        )
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 0, currentPosition: 30, wallSeconds: 30),
            30
        )
    }

    func testTickSecondsRejectsSeeksAndBackwardJumps() {
        // A forward seek looks like a huge delta — not watch time.
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 500, wallSeconds: 10),
            0
        )
        // Backward (rewind/seek) is never negative watch time.
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 50, wallSeconds: 10),
            0
        )
        // No movement (paused-adjacent) adds nothing.
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 100, wallSeconds: 10),
            0
        )
    }

    /// Pins the WALL-CLOCK semantic: the ledger books real time in front of
    /// the screen. At 2× a 10s wall gap advances the position 20s — 10s is
    /// booked, never 20. Kids at 1× are unchanged (delta == wall).
    func testTickSecondsBooksWallClockNotContentClockAtDoubleSpeed() {
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 120, wallSeconds: 10),
            10
        )
        // 1×: delta and wall agree.
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 110, wallSeconds: 10),
            10
        )
        // Degenerate wall intervals (clock skew) book nothing.
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 110, wallSeconds: 0),
            0
        )
        XCTAssertEqual(
            ViewingLedger.tickSeconds(previousPosition: 100, currentPosition: 110, wallSeconds: -5),
            0
        )
    }

    // MARK: Recording

    func testRecordAccumulatesPerDayAndPerTitle() {
        var ledger = ViewingLedger()
        let day = date(2026, 8, 3)
        ledger.record(seconds: 10, itemID: "m1", title: "Ocean", on: day, calendar: calendar)
        ledger.record(seconds: 20, itemID: "m1", title: "Ocean", on: day, calendar: calendar)
        ledger.record(seconds: 5, itemID: "m2", title: "Space", on: day, calendar: calendar)

        XCTAssertEqual(ledger.seconds(onDayKey: "2026-08-03"), 35)
        XCTAssertEqual(ledger.days["2026-08-03"]?["m1"]?.seconds, 30)
        XCTAssertEqual(ledger.days["2026-08-03"]?["m2"]?.title, "Space")
    }

    func testRecordSplitsAcrossCalendarDays() {
        var ledger = ViewingLedger()
        ledger.record(seconds: 10, itemID: "m1", title: "Ocean",
                      on: date(2026, 8, 3, hour: 23, minute: 58), calendar: calendar)
        ledger.record(seconds: 10, itemID: "m1", title: "Ocean",
                      on: date(2026, 8, 4, hour: 0, minute: 2), calendar: calendar)

        XCTAssertEqual(ledger.seconds(onDayKey: "2026-08-03"), 10)
        XCTAssertEqual(ledger.seconds(onDayKey: "2026-08-04"), 10)
    }

    func testRecordIgnoresNonPositiveSeconds() {
        var ledger = ViewingLedger()
        ledger.record(seconds: 0, itemID: "m1", title: "Ocean", on: date(2026, 8, 3), calendar: calendar)
        ledger.record(seconds: -5, itemID: "m1", title: "Ocean", on: date(2026, 8, 3), calendar: calendar)
        XCTAssertTrue(ledger.isEmpty)
    }

    // MARK: Retention pruning

    func testPruneKeepsExactlyTheRollingEightWeeks() {
        var ledger = ViewingLedger()
        let now = date(2026, 8, 3)
        // Oldest retained day: 55 days back (8×7 − 1).
        let oldestKept = calendar.date(byAdding: .day, value: -55, to: now)!
        let justDropped = calendar.date(byAdding: .day, value: -56, to: now)!
        ledger.record(seconds: 10, itemID: "a", title: "A", on: oldestKept, calendar: calendar)
        ledger.record(seconds: 10, itemID: "b", title: "B", on: justDropped, calendar: calendar)
        ledger.record(seconds: 10, itemID: "c", title: "C", on: now, calendar: calendar)

        ledger.prune(now: now, calendar: calendar)

        XCTAssertEqual(ledger.days.count, 2)
        XCTAssertNotNil(ledger.days[ViewingLedger.dayKey(for: oldestKept, calendar: calendar)])
        XCTAssertNil(ledger.days[ViewingLedger.dayKey(for: justDropped, calendar: calendar)])
    }

    // MARK: Report queries

    func testDailyTotalsZeroFillsAndOrdersOldestFirst() {
        var ledger = ViewingLedger()
        let now = date(2026, 8, 3)
        ledger.record(seconds: 120, itemID: "m1", title: "Ocean", on: now, calendar: calendar)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        ledger.record(seconds: 60, itemID: "m1", title: "Ocean", on: yesterday, calendar: calendar)

        let week = ledger.dailyTotals(lastDays: 7, endingOn: now, calendar: calendar)

        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.last?.seconds, 120)          // today last
        XCTAssertEqual(week[5].seconds, 60)              // yesterday
        XCTAssertEqual(week.prefix(5).map(\.seconds), [0, 0, 0, 0, 0])
    }

    func testTopTitlesMergesAcrossDaysAndCaps() {
        var ledger = ViewingLedger()
        let now = date(2026, 8, 3)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        ledger.record(seconds: 100, itemID: "m1", title: "Ocean", on: now, calendar: calendar)
        ledger.record(seconds: 50, itemID: "m1", title: "Ocean", on: yesterday, calendar: calendar)
        ledger.record(seconds: 120, itemID: "m2", title: "Space", on: now, calendar: calendar)
        for index in 0..<12 {
            ledger.record(seconds: Double(index + 1), itemID: "x\(index)", title: "T\(index)",
                          on: now, calendar: calendar)
        }

        let top = ledger.topTitles(limit: 10)

        XCTAssertEqual(top.count, 10)
        XCTAssertEqual(top.first?.title, "Ocean")
        XCTAssertEqual(top.first?.seconds, 150)
        XCTAssertEqual(top[1].title, "Space")
    }
}
