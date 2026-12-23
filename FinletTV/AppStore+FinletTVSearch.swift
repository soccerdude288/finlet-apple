import Foundation

// MARK: - Search data for FinletTV (kid search and grouped search)
//
// FinletTV-only store helpers, kept out of the shared AppStore file. Every
// list returned here is already passed through `visibleItems`; the screen
// filters again before it draws (`FinletTVSearchScreen.visibleResults`).

extension AppStore {
    /// The kid's whole visible library (movies, shows, videos), the index
    /// the forgiving matcher and the empty-query suggestions run over. One
    /// cached request (the same query and cache as Browse's "All Shows &
    /// Movies" grid), so a second visit to Search costs nothing.
    func finletTVSearchLibrary(policy: CachePolicy = .useCache) async -> Result<[MediaItem], QueryError> {
        let result = await fetchItems(for: GridSpec(title: "All Shows & Movies", kind: .everything), policy: policy)
        switch result {
        case .success(let items):
            await resolveSeriesRatings(for: items)
            return .success(visibleItems(items))
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Recently watched, newest first, as the store already holds them
    /// (Keep Watching, then Next Up). Filtered.
    var finletTVRecentActivity: [MediaItem] {
        let rows = homeRows.filter { row in
            switch row.kind {
            case .keepWatching, .nextUp: return true
            default: return false
            }
        }
        return visibleItems(rows.flatMap(\.items))
    }

    /// Grown-up Search: titles, episodes, collections and people, asked for
    /// concurrently. The people query failing does not fail the search.
    /// Offline it falls back to the downloads search.
    func finletTVSearchEverything(_ term: String) async -> Result<[MediaItem], QueryError> {
        let needle = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return .success([]) }
        guard !offline else { return await fetchSearch(needle) }
        let api = self.api
        async let titlesTask = Self.finletTVQuery(api, ItemQuery(
            includeItemTypes: [.movie, .series, .video, .episode, .boxSet],
            searchTerm: needle,
            limit: 120
        ))
        async let peopleTask = Self.finletTVQuery(api, ItemQuery(
            includeItemTypes: [.person],
            searchTerm: needle,
            limit: 24
        ))
        let (titles, people) = await (titlesTask, peopleTask)
        guard case .success(let found) = titles else { return .failure(QueryError()) }
        await resolveSeriesRatings(for: found)
        let persons = (try? people.get()) ?? []
        return .success(visibleItems(found + persons))
    }

    private nonisolated static func finletTVQuery(
        _ api: JellyfinAPI,
        _ query: ItemQuery
    ) async -> Result<[MediaItem], QueryError> {
        do {
            return .success(try await api.items(query))
        } catch {
            return .failure(QueryError())
        }
    }
}

// MARK: - Grown-up result groups

enum FinletTVSearchGroup: String, CaseIterable, Identifiable {
    case movies, shows, episodes, people, collections

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movies: return "Movies"
        case .shows: return "Shows"
        case .episodes: return "Episodes"
        case .people: return "People"
        case .collections: return "Collections"
        }
    }

    static func group(for item: MediaItem) -> FinletTVSearchGroup? {
        switch item.type {
        case .movie, .video: return .movies
        case .series: return .shows
        case .episode: return .episodes
        case .person: return .people
        case .boxSet: return .collections
        default: return nil
        }
    }

    /// Non-empty groups in display order, each keeping the input order.
    /// `kid` keeps only Shows and Movies, shows first: no people, no
    /// episodes, no collections.
    static func grouped(_ items: [MediaItem], kid: Bool) -> [FinletTVSearchSection] {
        let order: [FinletTVSearchGroup] = kid ? [.shows, .movies] : [.movies, .shows, .episodes, .people, .collections]
        var buckets: [FinletTVSearchGroup: [MediaItem]] = [:]
        for item in items {
            guard let group = group(for: item), order.contains(group) else { continue }
            buckets[group, default: []].append(item)
        }
        return order.compactMap { group in
            guard let items = buckets[group], !items.isEmpty else { return nil }
            return FinletTVSearchSection(group: group, items: items)
        }
    }
}

struct FinletTVSearchSection: Identifiable, Equatable {
    var id: FinletTVSearchGroup { group }
    let group: FinletTVSearchGroup
    let items: [MediaItem]
}

// MARK: - Recent searches (grown-up only)

/// The last few searches that led somewhere (a result was opened), per
/// profile. Kids get picture suggestions instead, so nothing is stored for
/// them. Holds only the typed text.
struct FinletTVRecentSearches {
    var defaults: UserDefaults = .standard
    static let limit = 8

    static func key(profileID: String) -> String {
        "finlet.tv.search.recent.\(profileID)"
    }

    func load(profileID: String?) -> [String] {
        guard let profileID else { return [] }
        return defaults.stringArray(forKey: Self.key(profileID: profileID)) ?? []
    }

    /// Most recent first; a repeat moves to the front (case-insensitive).
    @discardableResult
    func record(_ term: String, profileID: String?) -> [String] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let profileID, !trimmed.isEmpty else { return load(profileID: profileID) }
        var list = load(profileID: profileID).filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        list = Array(list.prefix(Self.limit))
        defaults.set(list, forKey: Self.key(profileID: profileID))
        return list
    }

    func clear(profileID: String?) {
        guard let profileID else { return }
        defaults.removeObject(forKey: Self.key(profileID: profileID))
    }
}

// MARK: - Kid suggestions before typing

/// Picture-first things to pick before a kid types anything. Built only
/// from `library` (the kid's visible items) and `recent` (filtered recent
/// activity), so nothing here can be wider than what the kid already sees.
struct FinletTVKidSuggestions: Equatable {
    struct Franchise: Equatable, Identifiable {
        var id: String { key }
        let key: String
        let name: String
        let items: [MediaItem]
    }

    struct GenreTile: Equatable, Identifiable {
        var id: String { name }
        let name: String
        let artwork: MediaItem
    }

    var recentlyWatched: [MediaItem] = []
    var yourShows: [MediaItem] = []
    var favorites: [MediaItem] = []
    var franchises: [Franchise] = []
    var genres: [GenreTile] = []

    var isEmpty: Bool {
        recentlyWatched.isEmpty && yourShows.isEmpty && favorites.isEmpty && franchises.isEmpty && genres.isEmpty
    }

    static func build(
        library: [MediaItem],
        recent: [MediaItem],
        favoriteIDs: Set<String>
    ) -> FinletTVKidSuggestions {
        let byID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out = FinletTVKidSuggestions()

        // Recently watched: an episode stands for its show. Only items that
        // are in the visible library survive, so the row cannot leak.
        var seen = Set<String>()
        for item in recent {
            let target = item.type == .episode ? item.seriesId.flatMap { byID[$0] } : byID[item.id]
            if let target, seen.insert(target.id).inserted {
                out.recentlyWatched.append(target)
            }
        }
        out.recentlyWatched = Array(out.recentlyWatched.prefix(10))

        // Your shows: shows they have started first, then the rest A–Z.
        let shows = library.filter { $0.type == .series }
        let started = shows.filter { ($0.userData?.playedPercentage ?? 0) > 0 || $0.userData?.played == true || seen.contains($0.id) }
        let startedIDs = Set(started.map(\.id))
        out.yourShows = Array((started + shows.filter { !startedIDs.contains($0.id) }).prefix(16))

        out.favorites = Array(library.filter { favoriteIDs.contains($0.id) }.prefix(16))
        out.franchises = franchises(in: library)
        out.genres = genreTiles(in: library)
        return out
    }

    /// Titles that share a name once sequel numbers and subtitles are
    /// dropped ("Toy Story", "Toy Story 2", "Toy Story 3: …"), two or more
    /// to a group, biggest first.
    static func franchises(in library: [MediaItem], limit: Int = 12) -> [Franchise] {
        var groups: [String: (name: String, items: [MediaItem])] = [:]
        var order: [String] = []
        for item in library where item.type == .movie || item.type == .series {
            let (key, name) = franchiseKey(for: item.name)
            guard !key.isEmpty else { continue }
            if groups[key] == nil {
                groups[key] = (name, [])
                order.append(key)
            }
            groups[key]?.items.append(item)
            // The shortest member name reads best ("Frozen", not "Frozen II").
            if let current = groups[key], name.count < current.name.count {
                groups[key]?.name = name
            }
        }
        return order
            .compactMap { key -> Franchise? in
                guard let group = groups[key], group.items.count >= 2 else { return nil }
                return Franchise(key: key, name: group.name, items: group.items)
            }
            .sorted { $0.items.count == $1.items.count ? $0.name < $1.name : $0.items.count > $1.items.count }
            .prefix(limit)
            .map { $0 }
    }

    private static let sequelWords: Set<String> = ["ii", "iii", "iv", "v", "vi", "part", "chapter", "the movie", "movie"]

    /// ("toy story", "Toy Story") for "Toy Story 3: The Great Escape".
    static func franchiseKey(for title: String) -> (key: String, name: String) {
        var base = title
        for separator in [":", " - ", " – ", " — "] {
            if let range = base.range(of: separator) {
                base = String(base[..<range.lowerBound])
            }
        }
        var words = base.split(separator: " ").map(String.init)
        while let last = words.last,
              last.allSatisfy(\.isNumber) || sequelWords.contains(last.lowercased()) {
            words.removeLast()
        }
        if words.first?.lowercased() == "the", words.count > 1 { words.removeFirst() }
        let name = words.joined(separator: " ")
        return (FinletTVSearchMatcher.normalize(name), name)
    }

    /// The library's biggest genres, each fronted by a title that has art.
    static func genreTiles(in library: [MediaItem], limit: Int = 8) -> [GenreTile] {
        var counts: [String: Int] = [:]
        var artwork: [String: MediaItem] = [:]
        for item in library {
            for genre in item.genres ?? [] {
                counts[genre, default: 0] += 1
                if artwork[genre] == nil, item.backdropImageTags?.isEmpty == false || item.imageTags?["Primary"] != nil {
                    artwork[genre] = item
                }
            }
        }
        return counts
            .filter { $0.value >= 2 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit)
            .compactMap { name, _ in artwork[name].map { GenreTile(name: name, artwork: $0) } }
    }
}
