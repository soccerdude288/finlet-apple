import Foundation

// MARK: - MemoCache
// One in-memory, TTL'd answer per key, for the item reads that used to hit
// the server on every single visit.
//
// The problem this solves is navigation, not launch. Home rows, views and
// filters have always been persisted and restored in `loadUserState()`, so a
// warm launch paints instantly. But episodes, collection members, similar,
// cast and grid results were fetched fresh EVERY time the screen appeared —
// and the screens hold them in `@State`, which dies on pop. Opening a series,
// stepping into an episode and coming back re-fetched the whole episode list
// and showed a spinner over it. That is the part that does not feel like a
// shipped app.
//
// It cannot be solved at the HTTP layer: Jellyfin sends no `Cache-Control`,
// no `ETag` and no `Last-Modified` on its JSON, so `URLCache` has nothing to
// work with. (Its IMAGES are a different story — those come back with
// `max-age=31536000`, which is why artwork already caches well.)
//
// Plain TTL, deliberately NOT stale-while-revalidate. SWR only pays off if
// the screen can observe a late update, and these screens copy into `@State`
// the moment they are handed a value — a background revalidation would
// refresh a cache nobody re-reads until the next visit, which is exactly what
// the TTL already does. Making it observable is a much larger refactor than
// the win justifies.
//
// SAFE AGAINST STALE WATCHED/RESUME STATE, which is the thing that would
// otherwise make this a bad idea. Neither badge is read off the cached DTO:
// `isPlayed` resolves `playedOverrides[id] ?? userData.played`, so a flip made
// this session wins over whatever the cached copy says, and `resumeFraction`
// reads `continueStates` and never looks at the DTO at all.
struct MemoCache<Value> {
    /// Long enough that moving around the app is free, short enough that a
    /// change made on the server or another device shows up without a
    /// relaunch. Every entry is also dropped outright on the events in
    /// `AppStore.invalidateContentCaches()`.
    static var defaultTTL: TimeInterval { 300 }

    private struct Entry {
        let value: Value
        let storedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval

    init(ttl: TimeInterval = MemoCache.defaultTTL) {
        self.ttl = ttl
    }

    /// The cached value, or nil when absent or past its TTL.
    func value(for key: String, now: Date = Date()) -> Value? {
        guard let entry = entries[key] else { return nil }
        guard now.timeIntervalSince(entry.storedAt) < ttl else { return nil }
        return entry.value
    }

    mutating func store(_ value: Value, for key: String, now: Date = Date()) {
        entries[key] = Entry(value: value, storedAt: now)
    }

    mutating func remove(_ key: String) {
        entries[key] = nil
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    /// Present but expired counts as absent — callers only ever ask through
    /// `value(for:)`, so this exists for the tests that pin the boundary.
    var count: Int { entries.count }
}

// MARK: - CachePolicy

/// Whether a read may be answered from `MemoCache`.
///
/// A parameter rather than an invalidate-then-fetch pair: clearing the entry
/// first leaves a window where another read can refill it from the very
/// request the refresh was about to make, and the refreshing screen then
/// shows the answer it was trying to replace.
public enum CachePolicy {
    /// Serve a fresh cached answer when there is one. The default everywhere,
    /// so existing callers — including the iOS 16 app's — are unchanged.
    case useCache
    /// Go to the server and replace whatever is cached. Pull-to-refresh.
    case reload
}
