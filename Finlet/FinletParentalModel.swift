import Foundation

// MARK: - Parental rows: the pure half
// The per-kid parental rows on the fork's Parental Controls screen are five
// controls over five `AppStore` policies that already exist (`kidRatings`,
// `kidCurfews`, `rowCurations`, `lockedProfileIDs`, the viewing ledgers).
// Everything in this file is the arithmetic BETWEEN those policies and the
// native controls that edit them — the minute↔`Date` bridge a `DatePicker`
// needs, the summary a curfew row shows when collapsed, the seed and the
// edit operations behind the row-curation `List` — kept off the views so it
// can be pinned by FinletTests without a store. No policy lives here: a
// value that leaves these helpers is written to `AppStore` exactly as the
// 16 app writes it.

// MARK: - FinletCurfewClock (minutes-since-midnight ↔ Date, plus the summary)

enum FinletCurfewClock {
    /// A `Date` on `day` whose wall-clock time is `minute` minutes past
    /// midnight — what a `DatePicker(.hourAndMinute)` binds to. Built from
    /// calendar components rather than `startOfDay + minutes * 60`, which
    /// drifts an hour on a DST day (the same rule `CurfewWindow` follows).
    static func date(fromMinute minute: Int, on day: Date = Date(), calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: day)
        let clamped = CurfewWindow.stepped(minute: minute, by: 0)
        return calendar.date(
            bySettingHour: clamped / 60, minute: clamped % 60, second: 0, of: start
        ) ?? start
    }

    /// The inverse: the wall-clock minute of `date`, which is all the
    /// `CurfewWindow` stores. The calendar day the picker used is discarded.
    static func minute(from date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// One line for the row when the window is collapsed: "Off", "Any time"
    /// for the degenerate start == end window `CurfewWindow.allows` treats as
    /// always allowed, and otherwise "7:00 AM – 7:30 PM" — with "overnight"
    /// appended when start > end, since a window that reads as backwards
    /// needs to say it spans midnight on purpose.
    static func summary(_ window: CurfewWindow, calendar: Calendar = .current) -> String {
        guard window.enabled else { return "Off" }
        if window.startMinute == window.endMinute { return "Any time" }
        let from = CurfewWindow.timeLabel(minute: window.startMinute, calendar: calendar)
        let until = CurfewWindow.timeLabel(minute: window.endMinute, calendar: calendar)
        let range = "\(from) – \(until)"
        return window.startMinute > window.endMinute ? "\(range), overnight" : range
    }
}

// MARK: - FinletKidParentalRow (what one kid's section reads)

/// The read side of one kid's section, derived from plain values so the
/// defaults live in one place: no stored rating means `.pg` (the same
/// fallback `visibleItems` applies), no stored curfew means the off-by-
/// default `CurfewWindow()`, and a profile is locked only when its id is
/// in the set. The writes go to the store directly — this is a snapshot,
/// not a model object.
struct FinletKidParentalRow: Equatable, Identifiable {
    let user: JellyfinUser
    let rating: KidRating
    let curfew: CurfewWindow
    let locked: Bool

    var id: String { user.id }

    /// Kid profiles only, in the store's order. A grown-up never gets a
    /// section: their profile is always locked, their rating is never
    /// capped, and their Home is never curated.
    static func rows(
        users: [JellyfinUser],
        ratings: [String: KidRating],
        curfews: [String: CurfewWindow],
        lockedIDs: Set<String>
    ) -> [FinletKidParentalRow] {
        users.filter { !$0.isGrownUp }.map { user in
            FinletKidParentalRow(
                user: user,
                rating: ratings[user.id] ?? .pg,
                curfew: curfews[user.id] ?? CurfewWindow(),
                locked: lockedIDs.contains(user.id)
            )
        }
    }
}

// MARK: - FinletRowCurationDraft (the editor's working state)

/// The row-curation editor's list, with the operations a `List` needs
/// (`onMove`, `onDelete`, an add button) and the seed rule the 16 app's
/// `RowCurationScreen` uses: the stored curation when there is one, else
/// today's default plan, so a parent starts from what the kid actually
/// sees. `available` is everything the server offers that is not already
/// in the list, in the planner's order.
///
/// STAGED, like the 16 app's editor: nothing reaches the store until Save.
/// `isDirty` is what enables Save and what blocks a swipe-dismiss — an
/// accidental gesture must not change a kid's Home rows, and a parent who
/// opened the editor to look must be able to leave without writing an
/// explicit curation where there was none.
struct FinletRowCurationDraft: Equatable {
    private(set) var included: [HomeRowCuration.Entry]
    let all: [HomeRowCuration.Entry]
    /// What the editor opened with; Save is meaningful only when
    /// `included` has moved away from it.
    private let seeded: [HomeRowCuration.Entry]

    init(stored: HomeRowCuration?, defaults: [HomeRowCuration.Entry], all: [HomeRowCuration.Entry]) {
        if let stored, !stored.isEmpty {
            included = HomeRowCuration.sanitized(stored.entries)
        } else {
            included = HomeRowCuration.sanitized(defaults)
        }
        seeded = included
        self.all = all
    }

    /// True once the list differs from what it opened with — order counts,
    /// and an edit that is then undone by hand is clean again.
    var isDirty: Bool { included != seeded }

    var available: [HomeRowCuration.Entry] {
        all.filter { !included.contains($0) }
    }

    /// What `setRowCuration` receives. Sanitized on the way out for the
    /// same reason the decoder sanitizes on the way in: `maxEntries` is a
    /// ceiling on the Home plan, and the editor must not be the one place
    /// that can exceed it.
    var curation: HomeRowCuration {
        HomeRowCuration(entries: HomeRowCuration.sanitized(included))
    }

    mutating func add(_ entry: HomeRowCuration.Entry) {
        guard !included.contains(entry) else { return }
        included.append(entry)
    }

    mutating func remove(at offsets: IndexSet) {
        included.remove(atOffsets: offsets)
    }

    mutating func move(from source: IndexSet, to destination: Int) {
        included.move(fromOffsets: source, toOffset: destination)
    }

    /// Today's default plan as entries — the seed for a profile with no
    /// curation, and what "Reset to Default Rows" returns the list to.
    /// Mirrors `RowCurationScreen.defaultEntries` in the 16 app.
    static func defaultEntries(
        views: [MediaItem],
        filters: QueryFilters,
        maxGenreRows: Int
    ) -> [HomeRowCuration.Entry] {
        HomeRowPlanner.contentRowPlan(
            curation: nil, views: views, filters: filters, maxGenreRows: maxGenreRows
        ).compactMap { spec in
            switch spec {
            case .library(let view):
                return view.collectionType.map { HomeRowCuration.Entry(kind: .library, value: $0) }
            case .genre(let genre):
                return HomeRowCuration.Entry(kind: .genre, value: genre)
            case .tag(let tag):
                return HomeRowCuration.Entry(kind: .tag, value: tag)
            }
        }
    }

    /// The editor's badge for an entry's kind. "Topic", not "Tag": that is
    /// the 16 app's word for the same thing, and the kid-facing copy uses it.
    static func kindLabel(_ kind: HomeRowCuration.Entry.Kind) -> String {
        switch kind {
        case .library: return "Library"
        case .genre: return "Genre"
        case .tag: return "Topic"
        }
    }
}

// MARK: - FinletViewingFormat (watch-time labels)

enum FinletViewingFormat {
    /// "1h 20m" / "45m" / "Under a minute". The 16 app's
    /// `ViewingReportFormat` is not compiled into the fork (it sits in
    /// `MovieTime/UI/Screens`), so the same rule is restated here on the
    /// system `Duration` formatter rather than by hand.
    static func duration(_ seconds: Double, locale: Locale = .current) -> String {
        let minutes = Int(seconds / 60)
        guard minutes > 0 else { return "Under a minute" }
        return Duration.seconds(minutes * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .narrow).locale(locale)
        )
    }
}
