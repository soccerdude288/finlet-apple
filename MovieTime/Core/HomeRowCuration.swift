import Foundation

// MARK: - HomeRowCuration (parent-curated Home rows)
// Today the kid Home's content rows are every eligible library plus the
// server's first five genres. A parent can instead pick WHICH rows a kid
// profile sees and in what order — persisted locally per profile and
// mirrored via DisplayPreferences CustomPrefs (the avatar-sync pattern) so
// the pick follows the profile across devices. An empty/absent curation
// falls back to today's behavior exactly.

public struct HomeRowCuration: Codable, Equatable {
    public struct Entry: Codable, Equatable, Hashable, Identifiable {
        public enum Kind: String, Codable {
            /// Value is the library's collectionType ("movies" / "tvshows" /
            /// "homevideos") — stable across profiles, unlike view ids,
            /// which differ between the parent configuring and the kid
            /// watching.
            case library
            /// Value is the genre name.
            case genre
            /// Value is the tag name.
            case tag
        }

        public var kind: Kind
        public var value: String

        public var id: String { "\(kind.rawValue)-\(value)" }

        public init(kind: Kind, value: String) {
            self.kind = kind
            self.value = value
        }
    }

    public var entries: [Entry]

    /// When this curation was last EDITED (stamped by `setRowCuration`).
    /// Conflict resolution is local-newer-wins: a pull adopts the server
    /// copy only when its stamp is newer, and a session entry pushes a
    /// local copy that is newer than the server's (the parent-edit sync
    /// loop). Blobs written before this field existed decode to
    /// `.distantPast`, so they always lose to a stamped edit.
    public var updatedAt: Date

    /// Hard ceiling on entries — a hostile/corrupt server blob must never
    /// balloon the Home plan (decode truncates past this).
    public static let maxEntries = 30

    public init(entries: [Entry] = [], updatedAt: Date = .distantPast) {
        self.entries = entries
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool { entries.isEmpty }

    // MARK: Codable (defensive decode: dedupe + cap; old blobs lack updatedAt)

    private enum CodingKeys: String, CodingKey {
        case entries, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = (try? container.decode([Entry].self, forKey: .entries)) ?? []
        self.entries = Self.sanitized(raw)
        self.updatedAt = (try? container.decode(Date.self, forKey: .updatedAt)) ?? .distantPast
    }

    /// De-dupes on `Entry.id` (first occurrence wins) and truncates to
    /// `maxEntries`.
    public static func sanitized(_ entries: [Entry]) -> [Entry] {
        var seen = Set<String>()
        var result: [Entry] = []
        for entry in entries where seen.insert(entry.id).inserted {
            result.append(entry)
            if result.count >= maxEntries { break }
        }
        return result
    }

    // MARK: Server mirroring (DisplayPreferences CustomPrefs)

    /// CustomPrefs key under which the curation JSON is stored server-side.
    public static let customPrefKey = "homeRowCuration"

    /// Compact JSON for the CustomPrefs string value.
    public func encodedString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public init?(encodedString: String) {
        guard let data = encodedString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(HomeRowCuration.self, from: data)
        else { return nil }
        self = decoded
    }
}

// MARK: - Content row plan

/// One content row Home should build (activity rows — Keep Watching /
/// Next Up / Favorites — are never curated and sit above the plan).
public enum ContentRowSpec: Equatable {
    case library(MediaItem)
    case genre(String)
    case tag(String)
}

public enum HomeRowPlanner {
    /// Library collection types that become Home rows.
    public static let rowCollectionTypes = ["movies", "tvshows", "homevideos"]

    /// The ordered content rows Home should fetch. With a non-empty
    /// curation, exactly the curated rows in the curated order — entries
    /// whose library/genre/tag no longer exists on the server are skipped,
    /// never rendered empty, and duplicates collapse to their first
    /// occurrence. When EVERY curated entry is stale (the plan would be
    /// empty), Home falls back to the default plan rather than rendering a
    /// blank screen. With no curation (or an empty one), today's default:
    /// every eligible library, then the first `maxGenreRows` genres.
    public static func contentRowPlan(
        curation: HomeRowCuration?,
        views: [MediaItem],
        filters: QueryFilters,
        maxGenreRows: Int
    ) -> [ContentRowSpec] {
        if let curation, !curation.isEmpty {
            let curated = HomeRowCuration.sanitized(curation.entries)
                .compactMap { entry -> ContentRowSpec? in
                    switch entry.kind {
                    case .library:
                        return views
                            .first { $0.collectionType == entry.value }
                            .map { .library($0) }
                    case .genre:
                        return filters.genres.contains(entry.value) ? .genre(entry.value) : nil
                    case .tag:
                        return filters.tags.contains(entry.value) ? .tag(entry.value) : nil
                    }
                }
            if !curated.isEmpty { return curated }
            // All-stale curation: fall through to the default plan.
        }
        let libraries = views.filter { rowCollectionTypes.contains($0.collectionType ?? "") }
        return libraries.map { .library($0) }
            + filters.genres.prefix(maxGenreRows).map { .genre($0) }
    }

    /// Every row a parent can include for a kid, in the default order —
    /// what the curation editor lists. Libraries come first (one entry per
    /// distinct collectionType), then genres, then tags.
    public static func availableEntries(
        views: [MediaItem],
        filters: QueryFilters
    ) -> [HomeRowCuration.Entry] {
        var seen = Set<String>()
        var libraries: [HomeRowCuration.Entry] = []
        for view in views {
            guard let type = view.collectionType,
                  rowCollectionTypes.contains(type),
                  seen.insert(type).inserted
            else { continue }
            libraries.append(HomeRowCuration.Entry(kind: .library, value: type))
        }
        return libraries
            + filters.genres.map { HomeRowCuration.Entry(kind: .genre, value: $0) }
            + filters.tags.map { HomeRowCuration.Entry(kind: .tag, value: $0) }
    }

    /// Display label for an editor row ("Movies" for a library entry via
    /// the matching view's name, else the raw genre/tag name).
    public static func label(for entry: HomeRowCuration.Entry, views: [MediaItem]) -> String {
        switch entry.kind {
        case .library:
            return views.first { $0.collectionType == entry.value }?.name
                ?? entry.value.capitalized
        case .genre, .tag:
            return entry.value
        }
    }
}
