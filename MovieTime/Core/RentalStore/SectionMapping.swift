import Foundation

// MARK: - Section mapping
// CatalogEntry → StoreSection decision table plus the sparse-section fold.
// Pure and deterministic: entries are
// id-sorted before any iteration, every output array carries a total order,
// and no Dictionary/Set iteration order can reach the result — identical
// inputs give identical SectionedCatalogs.

public enum SectionMapping {

    /// A section keeps its own aisle only at this many boxes or more;
    /// anything smaller folds along `mergeChain`. Kids and catalog are exempt.
    public static let mergeThreshold = 8

    // MARK: Feature shelves

    /// The Returns cart holds this many boxes — matches the cart fixture's
    /// two shelves of four in StoreLayoutSolver.
    public static let returnsCap = 8
    /// The Staff Picks shelf (favorites) caps at one bay's worth.
    public static let staffPicksCap = 8
    /// New Releases wall size scales with the library — a fixed fraction,
    /// clamped so small stores still get a wall and big ones don't drown it.
    public static func newReleasesCap(catalogSize: Int) -> Int {
        min(24, max(4, catalogSize / 6))
    }

    /// Default `ratingRank` ceiling for the Kids Corner — intended as the
    /// G/PG band. Integrator must confirm against the app's ParentalRating
    /// ranks and pass the real ceiling if the server's bands differ.
    /// Placement is curation, STRICTER than access control: unrated (nil)
    /// never qualifies regardless of this value.
    public static let defaultKidsMaxRank = 2

    // MARK: Decision table inputs

    /// The one genre-name → section table. Keys are lowercase; lookups fold
    /// case and trim whitespace so common Jellyfin spellings all land.
    /// Kid-genre rows only PROPOSE kids — the rating gate in `section(for:)`
    /// decides.
    private static let genreSections: [String: StoreSection] = [
        "animation": .kids,
        "family": .kids,
        "children": .kids,
        "children's": .kids,
        "kids": .kids,
        "horror": .horror,
        "science fiction": .sciFiFantasy,
        "science-fiction": .sciFiFantasy,
        "sci-fi": .sciFiFantasy,
        "sci fi": .sciFiFantasy,
        "scifi": .sciFiFantasy,
        "sci-fi & fantasy": .sciFiFantasy,
        "fantasy": .sciFiFantasy,
        "action": .action,
        "adventure": .action,
        "action & adventure": .action,
        "comedy": .comedy,
        "thriller": .thriller,
        "suspense": .thriller,
        "crime": .thriller,
        "mystery": .thriller,
        "romance": .romance,
        "romantic": .romance,
        "documentary": .documentary,
        "documentaries": .documentary,
        "drama": .drama,
    ]

    /// Canonical-slot decision order for multi-genre titles (first match
    /// wins). Deliberately NOT the walk order: scarcer, identity-bearing
    /// genres outrank broad ones, so a horror-comedy shelves in Horror.
    /// Classics sits above drama — a pre-1980 drama is a classic first.
    private static let priority: [StoreSection] = [
        .kids, .horror, .sciFiFantasy, .action, .comedy, .thriller,
        .romance, .documentary, .classics, .drama,
    ]

    /// Sparse-section fold targets. Acyclic and catalog-terminated, so the
    /// fixpoint in `assign` cannot oscillate; kids and catalog are absent
    /// because they never fold.
    private static let mergeChain: [StoreSection: StoreSection] = [
        .horror: .thriller,
        .thriller: .catalog,
        .sciFiFantasy: .action,
        .action: .catalog,
        .romance: .drama,
        .comedy: .drama,
        .documentary: .drama,
        .classics: .drama,
        .drama: .catalog,
        .tvShows: .catalog,
    ]

    /// Feature shelves. Absent from `mergeChain` (they never fold —
    /// their fixtures exist regardless) and exempt from the alphabetical
    /// shelf sort: their arrays stay in selection order (recency for the
    /// cart and the wall, title order for Staff Picks).
    public static let featureSections: Set<StoreSection> = [
        .newReleases, .returns, .staffPicks,
    ]

    // MARK: Assignment

    /// The per-title decision table: kids gate → genre priority →
    /// classics-by-year → catalog. Kids requires BOTH a kid genre and a
    /// non-nil rank within `kidsMaxRank`; a title that fails the gate falls
    /// through to its remaining genres, never straight to catalog.
    ///
    /// Series get the TV Shows wall instead of the genre aisles (the 90s
    /// store shelved box sets together, not scattered through Drama) —
    /// except kid shows, which still make the Kids Corner.
    public static func section(
        for entry: CatalogEntry,
        kidsMaxRank: Int = defaultKidsMaxRank
    ) -> StoreSection {
        var hits = Set<StoreSection>() // membership checks only — never iterated
        for genre in entry.genres {
            let key = genre.trimmingCharacters(in: .whitespaces).lowercased()
            if let section = genreSections[key] { hits.insert(section) }
        }
        if entry.kind == .series {
            if hits.contains(.kids), let rank = entry.ratingRank, rank <= kidsMaxRank {
                return .kids
            }
            return .tvShows
        }
        for candidate in priority {
            switch candidate {
            case .kids:
                if hits.contains(.kids), let rank = entry.ratingRank, rank <= kidsMaxRank {
                    return .kids
                }
            case .classics:
                if let year = entry.premiereYear, year < 1980 { return .classics }
            default:
                if hits.contains(candidate) { return candidate }
            }
        }
        return .catalog
    }

    /// Full section assignment: feature shelves first (exclusive — the tape
    /// on the Returns cart is NOT also in its aisle, exactly like the real
    /// thing), then canonical slot per remaining entry, sparse fold to
    /// fixpoint, alphabetical shelf order. Catalog is always present in the
    /// result (empty library → an empty Wall), so downstream always has a
    /// floor plan anchor.
    ///
    /// Feature priority: Returns (you just watched it) beats Staff Picks
    /// (hand-curated favorites) beats New Releases (automatic). All
    /// selections are total-ordered with id tiebreaks, so shuffled input
    /// yields identical output.
    public static func assign(
        _ entries: [CatalogEntry],
        kidsMaxRank: Int = defaultKidsMaxRank
    ) -> SectionedCatalog {
        var placements: [StoreSection: [CatalogEntry]] = [:]
        var taken = Set<String>()

        let returns = entries
            .filter { $0.lastPlayedAt != nil }
            .sorted { ($0.lastPlayedAt!, $1.id) > ($1.lastPlayedAt!, $0.id) }
            .prefix(returnsCap)
        for entry in returns { taken.insert(entry.id) }

        let staffPicks = entries
            .filter { $0.isFavorite && !taken.contains($0.id) }
            .sorted { ($0.sortTitle, $0.id) < ($1.sortTitle, $1.id) }
            .prefix(staffPicksCap)
        for entry in staffPicks { taken.insert(entry.id) }

        let newReleases = entries
            .filter { $0.addedAt != nil && !taken.contains($0.id) }
            .sorted { ($0.addedAt!, $1.id) > ($1.addedAt!, $0.id) }
            .prefix(newReleasesCap(catalogSize: entries.count))
        for entry in newReleases { taken.insert(entry.id) }

        if !returns.isEmpty { placements[.returns] = Array(returns) }
        if !staffPicks.isEmpty { placements[.staffPicks] = Array(staffPicks) }
        if !newReleases.isEmpty { placements[.newReleases] = Array(newReleases) }

        for entry in entries.sorted(by: { $0.id < $1.id }) where !taken.contains(entry.id) {
            placements[section(for: entry, kidsMaxRank: kidsMaxRank), default: []]
                .append(entry)
        }

        // Fold to fixpoint: scan in taxonomy order, fold the first sparse
        // section, rescan. Each fold empties its source and moves entries
        // strictly down the acyclic chain toward catalog, so this terminates;
        // rescanning realizes "above threshold AFTER absorption" — a host
        // that stays sparse after absorbing folds onward on a later scan.
        var merged: [StoreSection: StoreSection] = [:]
        var folded = true
        while folded {
            folded = false
            for section in StoreSection.allCases {
                guard let target = mergeChain[section],
                      let sparse = placements[section],
                      sparse.count < mergeThreshold
                else { continue }
                placements[section] = nil
                placements[target, default: []].append(contentsOf: sparse)
                merged[section] = target
                folded = true
                break
            }
        }

        // Shelf order: sortTitle then id — a total order, so entries a fold
        // brought in interleave deterministically with the host's own.
        // Feature shelves keep their selection order.
        for section in StoreSection.allCases where !featureSections.contains(section) {
            placements[section]?.sort { ($0.sortTitle, $0.id) < ($1.sortTitle, $1.id) }
        }
        if placements[.catalog] == nil { placements[.catalog] = [] }
        return SectionedCatalog(placements: placements, merged: merged)
    }
}
