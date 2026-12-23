import Foundation

// MARK: - Spotlight indexing (iOS device search)
// The library's visible titles are indexed into the device's Spotlight so a
// kid (or parent) can find "Bluey" from the Home Screen search. Everything
// here is split along a seam:
// - `SpotlightIndexPlan` + `SpotlightEntry` are PURE (platform-neutral,
//   unit-tested): what gets indexed, capped, and under which domain.
// - `SpotlightIndexing` is the protocol AppStore talks to; tests inject a
//   stub, tvOS injects nothing (CoreSpotlight doesn't exist there), and the
//   iOS composition root injects `CoreSpotlightIndexer` below.
//
// Kid-safety: device search is a SHARED family surface, so AppStore hands
// this the same fail-closed item set as the Top Shelf (`topShelfItems`) — a
// kid session's own visible items, a grown-up session clamped to the
// strictest kid rating cap (default PG). Every replace first deletes the
// whole server domain — Spotlight never holds more than one profile's view
// of the library, so a kid's device search can't surface a title the rating
// limit hides (nor a sibling grown-up's leftovers).

/// One item to index: `uniqueID` doubles as the deep link the app replays
/// when the result is tapped (`finlet://item/<id>` → the detail route,
/// through the full stash/replay + rating guards).
public struct SpotlightEntry: Equatable {
    public var uniqueID: String
    public var title: String
    public var contentDescription: String
    public var thumbnailData: Data?

    public init(uniqueID: String, title: String, contentDescription: String, thumbnailData: Data? = nil) {
        self.uniqueID = uniqueID
        self.title = title
        self.contentDescription = contentDescription
        self.thumbnailData = thumbnailData
    }
}

/// The seam AppStore drives. Implementations must be safe to call from the
/// main actor and do their I/O off it (CSSearchableIndex already is async).
public protocol SpotlightIndexing: AnyObject {
    /// Replaces the index for one server: deletes everything under
    /// `serverDomain` (all profiles — hierarchical domains), then indexes
    /// `entries` under `profileDomain`.
    func replaceIndex(entries: [SpotlightEntry], serverDomain: String, profileDomain: String)
    /// Sign-out: drop every indexed item of this server (all profiles).
    func deleteAll(serverDomain: String)
}

/// Pure rules: domains, caps, and entry building.
public enum SpotlightIndexPlan {
    /// Domain identifiers are hierarchical (dot-separated): deleting
    /// `finlet.<serverID>` also deletes every `finlet.<serverID>.<profile>`.
    public static func serverDomain(serverID: String) -> String {
        "finlet.\(serverID)"
    }

    public static func profileDomain(serverID: String, profileID: String) -> String {
        "\(serverDomain(serverID: serverID)).\(profileID)"
    }

    /// The deep link a tapped result replays (the app's normal `finlet://`
    /// routing — profile selection and rating checks always re-run there).
    public static func deepLink(itemID: String) -> String {
        "finlet://item/\(itemID)"
    }

    /// Builds the capped entry list. `items` must ALREADY be the active
    /// profile's visible (rating-filtered) items — this function does not
    /// re-filter; keeping it pure lets tests pin the cap/shape while the
    /// store owns visibility.
    public static func entries(
        from items: [MediaItem],
        cap: Int,
        thumbnailData: (MediaItem) -> Data? = { _ in nil }
    ) -> [SpotlightEntry] {
        items.prefix(max(0, cap)).map { item in
            SpotlightEntry(
                uniqueID: deepLink(itemID: item.id),
                title: item.name,
                contentDescription: description(for: item),
                thumbnailData: thumbnailData(item)
            )
        }
    }

    /// Overview when the item has one, else a type word so the result row
    /// never renders an empty description.
    static func description(for item: MediaItem) -> String {
        if let overview = item.overview, !overview.isEmpty { return overview }
        switch item.type {
        case .series: return "Show"
        case .episode: return "Episode"
        case .boxSet: return "Collection"
        default: return "Movie"
        }
    }
}

// MARK: - CoreSpotlight-backed implementation (iOS only)

#if os(iOS) && canImport(CoreSpotlight)
import CoreSpotlight
import UniformTypeIdentifiers

/// The real device index. Injected by the iOS composition root only — the
/// tvOS target never constructs one (no CoreSpotlight there), and unit
/// tests use a stub so nothing touches the simulator's real index.
public final class CoreSpotlightIndexer: SpotlightIndexing {
    public init() {}

    public func replaceIndex(entries: [SpotlightEntry], serverDomain: String, profileDomain: String) {
        let index = CSSearchableIndex.default()
        let items = entries.map { entry -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: UTType.movie)
            attributes.title = entry.title
            attributes.contentDescription = entry.contentDescription
            attributes.thumbnailData = entry.thumbnailData
            return CSSearchableItem(
                uniqueIdentifier: entry.uniqueID,
                domainIdentifier: profileDomain,
                attributeSet: attributes
            )
        }
        // Delete-then-index: the whole server domain goes first so a
        // profile switch never leaves the previous profile's titles in
        // device search (fail closed), then the active profile's entries
        // land. Both calls are best-effort — Spotlight is an accelerator,
        // never a source of truth.
        index.deleteSearchableItems(withDomainIdentifiers: [serverDomain]) { _ in
            guard !items.isEmpty else { return }
            index.indexSearchableItems(items, completionHandler: nil)
        }
    }

    public func deleteAll(serverDomain: String) {
        CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [serverDomain],
            completionHandler: nil
        )
    }
}
#endif
