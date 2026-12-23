import XCTest
@testable import Finlet

// MARK: - The parental rows' pure half
// The five per-kid controls write to store policies the 16 app's tests
// already cover. What is new in the fork is the arithmetic between those
// policies and native controls: a DatePicker binds to a Date, the store
// keeps a minute; a List edits in place, the store takes a whole curation.
// Those bridges are where a wrong answer is silent — a curfew that lands an
// hour off on a DST day still reads as a curfew — so they are pinned here.

final class FinletCurfewClockTests: XCTestCase {

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    // MARK: Minute ↔ Date

    func testMinuteRoundTripsThroughADate() {
        for minute in [0, 1, 7 * 60, 12 * 60, 19 * 60 + 30, 23 * 60 + 59] {
            let date = FinletCurfewClock.date(fromMinute: minute, calendar: calendar)
            XCTAssertEqual(FinletCurfewClock.minute(from: date, calendar: calendar), minute)
        }
    }

    /// The bridge is built from calendar components, so on a 23-hour day
    /// 7:30 PM is still 7:30 PM on the wall clock. A seconds-based bridge
    /// (`startOfDay + 1170 * 60`) would land at 8:30 PM here.
    func testSpringForwardDayKeepsTheWallClockTime() {
        let dstDay = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))!
        let evening = FinletCurfewClock.date(fromMinute: 19 * 60 + 30, on: dstDay, calendar: calendar)
        let parts = calendar.dateComponents([.hour, .minute], from: evening)
        XCTAssertEqual(parts.hour, 19)
        XCTAssertEqual(parts.minute, 30)
        XCTAssertEqual(FinletCurfewClock.minute(from: evening, calendar: calendar), 19 * 60 + 30)
    }

    func testDateKeepsTheDayItWasAskedFor() {
        let day = calendar.date(from: DateComponents(year: 2026, month: 9, day: 17))!
        let date = FinletCurfewClock.date(fromMinute: 7 * 60, on: day, calendar: calendar)
        XCTAssertTrue(calendar.isDate(date, inSameDayAs: day))
    }

    func testMinuteDropsSeconds() {
        let day = calendar.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 7, minute: 5, second: 59))!
        XCTAssertEqual(FinletCurfewClock.minute(from: day, calendar: calendar), 7 * 60 + 5)
    }

    // MARK: Summary

    func testDisabledWindowReadsOff() {
        XCTAssertEqual(FinletCurfewClock.summary(CurfewWindow(enabled: false), calendar: calendar), "Off")
    }

    /// Compared against the Core label rather than a literal, so the test
    /// holds in whatever locale the simulator runs.
    func testDaytimeWindowReadsFromUntil() {
        let window = CurfewWindow(enabled: true, startMinute: 7 * 60, endMinute: 19 * 60 + 30)
        let from = CurfewWindow.timeLabel(minute: 7 * 60, calendar: calendar)
        let until = CurfewWindow.timeLabel(minute: 19 * 60 + 30, calendar: calendar)
        XCTAssertEqual(FinletCurfewClock.summary(window, calendar: calendar), "\(from) – \(until)")
    }

    /// start > end is a window spanning midnight (`CurfewWindow.allows`);
    /// a summary that just printed it backwards would read as a mistake.
    func testOvernightWindowSaysSo() {
        let window = CurfewWindow(enabled: true, startMinute: 20 * 60, endMinute: 6 * 60)
        XCTAssertTrue(FinletCurfewClock.summary(window, calendar: calendar).hasSuffix(", overnight"))
    }

    /// start == end is the degenerate window Core treats as always allowed.
    func testZeroWidthWindowReadsAnyTime() {
        let window = CurfewWindow(enabled: true, startMinute: 600, endMinute: 600)
        XCTAssertEqual(FinletCurfewClock.summary(window, calendar: calendar), "Any time")
    }
}

// MARK: - Per-kid row model

final class FinletKidParentalRowTests: XCTestCase {

    private let nina = JellyfinUser(id: "nina", name: "Nina")
    private let ivy = JellyfinUser(id: "ivy", name: "Ivy")
    private let parent = JellyfinUser(id: "parent", name: "Alex", hasPassword: true)
    private let admin = JellyfinUser(id: "admin", name: "Admin", policy: .init(isAdministrator: true))

    func testGrownUpsGetNoSection() {
        let rows = FinletKidParentalRow.rows(
            users: [parent, nina, admin, ivy], ratings: [:], curfews: [:], lockedIDs: []
        )
        XCTAssertEqual(rows.map(\.id), ["nina", "ivy"], "kids only, in store order")
    }

    /// The defaults are the ones the policies themselves apply: `.pg` is
    /// what `visibleItems` assumes for an unset kid, and `CurfewWindow()`
    /// is off.
    func testUnsetKidReadsTheStoreDefaults() {
        let row = FinletKidParentalRow.rows(users: [nina], ratings: [:], curfews: [:], lockedIDs: []).first!
        XCTAssertEqual(row.rating, .pg)
        XCTAssertEqual(row.curfew, CurfewWindow())
        XCTAssertFalse(row.curfew.enabled)
        XCTAssertFalse(row.locked)
    }

    func testStoredValuesReadThrough() {
        let curfew = CurfewWindow(enabled: true, startMinute: 8 * 60, endMinute: 18 * 60)
        let rows = FinletKidParentalRow.rows(
            users: [nina, ivy],
            ratings: ["nina": .tvY],
            curfews: ["nina": curfew],
            lockedIDs: ["ivy"]
        )
        XCTAssertEqual(rows[0].rating, .tvY)
        XCTAssertEqual(rows[0].curfew, curfew)
        XCTAssertFalse(rows[0].locked)
        XCTAssertEqual(rows[1].rating, .pg)
        XCTAssertTrue(rows[1].locked)
    }
}

// MARK: - Row-curation draft

final class FinletRowCurationDraftTests: XCTestCase {

    private typealias Entry = HomeRowCuration.Entry

    private let movies = MediaItem(id: "v1", name: "Movies", type: .movie, collectionType: "movies")
    private let shows = MediaItem(id: "v2", name: "Shows", type: .series, collectionType: "tvshows")
    private let music = MediaItem(id: "v3", name: "Music", type: .movie, collectionType: "music")
    private let filters = QueryFilters(
        genres: ["Comedy", "Adventure", "Animation", "Family", "Fantasy", "Mystery"],
        tags: ["dinosaurs"]
    )

    private let libMovies = Entry(kind: .library, value: "movies")
    private let libShows = Entry(kind: .library, value: "tvshows")
    private let comedy = Entry(kind: .genre, value: "Comedy")
    private let dinosaurs = Entry(kind: .tag, value: "dinosaurs")

    private var defaults: [Entry] {
        FinletRowCurationDraft.defaultEntries(views: [movies, shows, music], filters: filters, maxGenreRows: 5)
    }

    private var all: [Entry] {
        HomeRowPlanner.availableEntries(views: [movies, shows, music], filters: filters)
    }

    // MARK: Seeding

    /// Today's plan: the eligible libraries (music is not one), then the
    /// first `maxGenreRows` genres — and no tags, which Home never shows
    /// by default.
    func testDefaultEntriesMirrorTheDefaultHomePlan() {
        XCTAssertEqual(defaults, [
            libMovies, libShows,
            Entry(kind: .genre, value: "Comedy"),
            Entry(kind: .genre, value: "Adventure"),
            Entry(kind: .genre, value: "Animation"),
            Entry(kind: .genre, value: "Family"),
            Entry(kind: .genre, value: "Fantasy"),
        ])
    }

    func testNoStoredCurationSeedsFromTheDefaults() {
        let draft = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        XCTAssertEqual(draft.included, defaults)
        XCTAssertEqual(draft.available, [Entry(kind: .genre, value: "Mystery"), dinosaurs])
    }

    /// An empty stored curation is "reset to defaults" (see `setRowCuration`),
    /// so it seeds like no curation at all rather than as an empty list.
    func testEmptyStoredCurationSeedsFromTheDefaults() {
        let draft = FinletRowCurationDraft(stored: HomeRowCuration(), defaults: defaults, all: all)
        XCTAssertEqual(draft.included, defaults)
    }

    func testStoredCurationSeedsAsStored() {
        let stored = HomeRowCuration(entries: [dinosaurs, libShows])
        let draft = FinletRowCurationDraft(stored: stored, defaults: defaults, all: all)
        XCTAssertEqual(draft.included, [dinosaurs, libShows])
        XCTAssertFalse(draft.available.contains(dinosaurs))
        XCTAssertTrue(draft.available.contains(libMovies))
    }

    // MARK: Edits

    func testAddMovesAnEntryFromAvailableToTheEnd() {
        var draft = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        draft.add(dinosaurs)
        XCTAssertEqual(draft.included.last, dinosaurs)
        XCTAssertFalse(draft.available.contains(dinosaurs))
        draft.add(dinosaurs)
        XCTAssertEqual(draft.included.filter { $0 == dinosaurs }.count, 1, "adding twice is a no-op")
    }

    func testRemoveReturnsAnEntryToAvailable() {
        var draft = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        draft.remove(at: IndexSet(integer: 0))
        XCTAssertFalse(draft.included.contains(libMovies))
        XCTAssertEqual(draft.available.first, libMovies, "available keeps the planner's order")
    }

    func testMoveUsesListSemantics() {
        var draft = FinletRowCurationDraft(stored: HomeRowCuration(entries: [libMovies, libShows, comedy]), defaults: [], all: all)
        // `onMove` hands the destination as an insertion index in the
        // pre-move array: moving row 0 to "after row 2" is `to: 3`.
        draft.move(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(draft.included, [libShows, comedy, libMovies])
    }

    func testCurationCarriesTheIncludedRowsInOrder() {
        var draft = FinletRowCurationDraft(stored: nil, defaults: [comedy], all: all)
        draft.add(dinosaurs)
        XCTAssertEqual(draft.curation.entries, [comedy, dinosaurs])
    }

    func testCurationNeverExceedsTheHomePlanCeiling() {
        let many = (0..<(HomeRowCuration.maxEntries + 5)).map { Entry(kind: .genre, value: "G\($0)") }
        let draft = FinletRowCurationDraft(stored: nil, defaults: many, all: many)
        XCTAssertEqual(draft.curation.entries.count, HomeRowCuration.maxEntries)
    }

    // MARK: Staging (Save / Cancel)

    /// Save is disabled until dirty, so opening the editor and leaving
    /// must never write an explicit curation where there was none.
    func testAFreshDraftIsNotDirty() {
        XCTAssertFalse(FinletRowCurationDraft(stored: nil, defaults: defaults, all: all).isDirty)
        XCTAssertFalse(
            FinletRowCurationDraft(stored: HomeRowCuration(entries: [comedy]), defaults: defaults, all: all).isDirty
        )
    }

    func testEveryEditDirtiesTheDraft() {
        var added = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        added.add(dinosaurs)
        XCTAssertTrue(added.isDirty)

        var removed = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        removed.remove(at: IndexSet(integer: 0))
        XCTAssertTrue(removed.isDirty)

        var moved = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        moved.move(from: IndexSet(integer: 0), to: 2)
        XCTAssertTrue(moved.isDirty, "order is part of the curation")
    }

    /// Undoing an edit by hand is clean again — the dirty check compares
    /// content, so a parent who adds and then removes a row is not asked
    /// to Save nothing.
    func testAnEditUndoneByHandIsCleanAgain() {
        var draft = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        draft.add(dinosaurs)
        draft.remove(at: IndexSet(integer: draft.included.count - 1))
        XCTAssertFalse(draft.isDirty)
    }

    /// A no-op add (already included) or a move that lands where it began
    /// does not count as an edit.
    func testNoOpEditsStayClean() {
        var draft = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        draft.add(libMovies)
        draft.move(from: IndexSet(integer: 1), to: 1)
        XCTAssertFalse(draft.isDirty)
    }

    /// Cancel is "discard the draft": the value handed to Save is the
    /// draft's, so a draft never saved leaves the seed untouched. Pinned
    /// by checking the draft is a value type whose edits stay in the copy.
    func testEditsStayInTheCopyUntilSaved() {
        let original = FinletRowCurationDraft(stored: nil, defaults: defaults, all: all)
        var working = original
        working.add(dinosaurs)
        XCTAssertNotEqual(working, original)
        XCTAssertEqual(original.curation.entries, defaults, "the seed is what Cancel keeps")
        XCTAssertEqual(working.curation.entries, defaults + [dinosaurs], "the draft is what Save writes")
    }

    func testKindLabelsMatchTheKidFacingWords() {
        XCTAssertEqual(FinletRowCurationDraft.kindLabel(.library), "Library")
        XCTAssertEqual(FinletRowCurationDraft.kindLabel(.genre), "Genre")
        XCTAssertEqual(FinletRowCurationDraft.kindLabel(.tag), "Topic")
    }
}

// MARK: - Watch-time labels

final class FinletViewingFormatTests: XCTestCase {

    private let en = Locale(identifier: "en_US")

    func testUnderAMinute() {
        XCTAssertEqual(FinletViewingFormat.duration(0, locale: en), "Under a minute")
        XCTAssertEqual(FinletViewingFormat.duration(59, locale: en), "Under a minute")
    }

    func testMinutesOnly() {
        XCTAssertEqual(FinletViewingFormat.duration(45 * 60, locale: en), "45m")
    }

    func testHoursAndMinutes() {
        XCTAssertEqual(FinletViewingFormat.duration(80 * 60, locale: en), "1h 20m")
    }

    func testWholeHoursDropTheMinutes() {
        XCTAssertEqual(FinletViewingFormat.duration(2 * 3600, locale: en), "2h")
    }

    /// Seconds below the minute are truncated, not rounded up: the 16 app's
    /// `ViewingReportFormat` does the same, and a report that rounds a
    /// 59-second tail up to a minute overstates every row.
    func testPartialMinutesTruncate() {
        XCTAssertEqual(FinletViewingFormat.duration(45 * 60 + 59, locale: en), "45m")
    }
}
