import XCTest
@testable import MovieTime

// MARK: - CurfewWindow (pure window math)

final class BedtimeCurfewTests: XCTestCase {
    // MARK: Daytime windows (start < end)

    func testDaytimeWindowAllowsInsideOnly() {
        let start = 7 * 60          // 07:00
        let end = 19 * 60 + 30      // 19:30
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 12 * 60, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: 6 * 60, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: 21 * 60, startMinute: start, endMinute: end))
    }

    func testDaytimeWindowBoundaryMinutes() {
        let start = 7 * 60
        let end = 19 * 60 + 30
        // The start minute itself is inside; the end minute is already out.
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: start, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: end, startMinute: start, endMinute: end))
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: end - 1, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: start - 1, startMinute: start, endMinute: end))
    }

    // MARK: Overnight windows (start > end — spans midnight)

    func testOvernightWindowSpansMidnight() {
        let start = 20 * 60         // allowed from 20:00…
        let end = 6 * 60            // …until 06:00 next morning
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 22 * 60, startMinute: start, endMinute: end))
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 0, startMinute: start, endMinute: end))
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 5 * 60 + 59, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: 6 * 60, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: 12 * 60, startMinute: start, endMinute: end))
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: start, startMinute: start, endMinute: end))
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: start - 1, startMinute: start, endMinute: end))
    }

    func testDegenerateEqualWindowAlwaysAllows() {
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 0, startMinute: 600, endMinute: 600))
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 600, startMinute: 600, endMinute: 600))
        // Negative control: widen the window by ONE minute and blocking
        // resumes — the degenerate case passes by design, not because
        // `allows` is vacuous.
        XCTAssertFalse(CurfewWindow.allows(minuteOfDay: 0, startMinute: 600, endMinute: 601))
        XCTAssertTrue(CurfewWindow.allows(minuteOfDay: 600, startMinute: 600, endMinute: 601))
    }

    // MARK: Date-level checks

    private func date(hour: Int, minute: Int) -> Date {
        Calendar.current.date(from: DateComponents(
            year: 2026, month: 8, day: 3, hour: hour, minute: minute
        ))!
    }

    func testAllowsWatchingReadsWallClock() {
        let window = CurfewWindow(enabled: true, startMinute: 7 * 60, endMinute: 19 * 60 + 30)
        XCTAssertTrue(window.allowsWatching(at: date(hour: 8, minute: 0)))
        XCTAssertFalse(window.allowsWatching(at: date(hour: 20, minute: 0)))
        XCTAssertFalse(window.allowsWatching(at: date(hour: 19, minute: 30)))
        XCTAssertTrue(window.allowsWatching(at: date(hour: 19, minute: 29)))
    }

    func testDisabledWindowAlwaysAllows() {
        let window = CurfewWindow(enabled: false, startMinute: 7 * 60, endMinute: 8 * 60)
        XCTAssertTrue(window.allowsWatching(at: date(hour: 23, minute: 0)))
    }

    // MARK: Stepper math

    func testSteppedWrapsAroundTheDay() {
        XCTAssertEqual(CurfewWindow.stepped(minute: 23 * 60 + 45, by: 30), 15)
        XCTAssertEqual(CurfewWindow.stepped(minute: 0, by: -30), 23 * 60 + 30)
        XCTAssertEqual(CurfewWindow.stepped(minute: 600, by: 30), 630)
    }
}
