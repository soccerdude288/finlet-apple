import simd

// Contract: catalog → sections → solved store. Pure value types only
// (same engine-free rule as the rest of Core/RentalStore). The solver's
// output WRAPS StoreLayout, so the walk,
// picking, and render layers need no changes.

/// The fixed section taxonomy, in canonical WALK ORDER around the store:
/// stable order = stable aisle identity =
/// "the Horror aisle is back-left, twice in a row."
///
/// Feature sections lead the order: New Releases fills the front wall
/// (the first thing you face walking in the door) and Returns fills the
/// cart by checkout, so their slots sort ahead of the aisles for spawn
/// anchoring and nearest-first poster streaming. Staff Picks is an ordinary
/// general-chain section placed near the serpentine's end (beside the Wall,
/// by checkout — where a real store kept the employee shelf).
public enum StoreSection: String, CaseIterable, Codable, Equatable {
    case newReleases
    case returns
    case kids
    case action
    case comedy
    case horror
    case sciFiFantasy
    case thriller
    case romance
    case drama
    case documentary
    case classics
    case tvShows
    case staffPicks
    case catalog

    /// Store signage text.
    public var displayName: String {
        switch self {
        case .newReleases: return "New Releases"
        case .returns: return "Returns"
        case .kids: return "Kids Corner"
        case .action: return "Action"
        case .comedy: return "Comedy"
        case .horror: return "Horror"
        case .sciFiFantasy: return "Sci-Fi & Fantasy"
        case .thriller: return "Thriller"
        case .romance: return "Romance"
        case .drama: return "Drama"
        case .documentary: return "Documentary"
        case .classics: return "Classics"
        case .tvShows: return "TV Shows"
        case .staffPicks: return "Staff Picks"
        case .catalog: return "The Wall"
        }
    }
}

/// Coarse library-item kind, pre-digested so the pure pipeline never sees a
/// MediaItem. Series get their own TV Shows wall (kid shows still make the
/// Kids Corner); `.other` (home videos etc.) flows through the genre table.
public enum CatalogKind: String, Codable, Equatable {
    case movie
    case series
    case other
}

/// One movie, pre-digested for the pure pipeline. The fetch composer
/// (AppStore) builds these AFTER visibleItems filtering — the pipeline never
/// sees a blocked item (gate on identity, Invariant K) — and precomputes
/// rating rank so the kids rule needs no model lookups.
public struct CatalogEntry: Equatable, Codable {
    public var id: String
    public var title: String
    /// Article-stripped uppercase sort key ("The Iron Giant" → "IRON GIANT").
    public var sortTitle: String
    public var genres: [String]
    /// ParentalRating.rank-style ordering; nil = unrated. The kids rule is
    /// STRICTER than access control: unrated never auto-places in Kids.
    public var ratingRank: Int?
    public var premiereYear: Int?
    public var isFavorite: Bool
    public var blurHash: String?
    public var primaryImageTag: String?
    public var kind: CatalogKind
    /// When the server added the title (seconds since 1970) — feeds the New
    /// Releases wall. nil = server didn't say; never a new release.
    public var addedAt: Double?
    /// The profile's last playback (seconds since 1970) — feeds the Returns
    /// cart ("your tape from last night is on the cart, not the shelf").
    public var lastPlayedAt: Double?

    public init(
        id: String, title: String, sortTitle: String, genres: [String],
        ratingRank: Int?, premiereYear: Int?, isFavorite: Bool,
        blurHash: String?, primaryImageTag: String?,
        kind: CatalogKind = .movie, addedAt: Double? = nil, lastPlayedAt: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.sortTitle = sortTitle
        self.genres = genres
        self.ratingRank = ratingRank
        self.premiereYear = premiereYear
        self.isFavorite = isFavorite
        self.blurHash = blurHash
        self.primaryImageTag = primaryImageTag
        self.kind = kind
        self.addedAt = addedAt
        self.lastPlayedAt = lastPlayedAt
    }
}

/// Section assignment result. `placements` arrays are in final shelf order
/// (alphabetical by sortTitle); every input entry appears in EXACTLY ONE
/// section (canonical slot rule); `merged` records sparse sections folded
/// into a host (for combo signage like "Romance & Drama").
public struct SectionedCatalog: Equatable, Codable {
    public var placements: [StoreSection: [CatalogEntry]]
    public var merged: [StoreSection: StoreSection]

    public init(placements: [StoreSection: [CatalogEntry]], merged: [StoreSection: StoreSection]) {
        self.placements = placements
        self.merged = merged
    }
}

/// Walkable-route graph over the solved floor plan: aisle waypoints the
/// tvOS discrete walker, texture prefetcher, and Store Directory all share.
public struct WalkGraph: Equatable, Codable {
    public var nodes: [SIMD3<Float>]
    /// Undirected edges as node-index pairs.
    public var edges: [WalkEdge]

    public init(nodes: [SIMD3<Float>], edges: [WalkEdge]) {
        self.nodes = nodes
        self.edges = edges
    }
}

public struct WalkEdge: Equatable, Codable {
    public var a: Int
    public var b: Int
    public init(a: Int, b: Int) {
        self.a = a
        self.b = b
    }
}

/// A section's realized real estate in the solved store (used by the
/// signs, the Store Directory and prefetch priorities).
public struct PlacedSection: Equatable, Codable {
    public var section: StoreSection
    /// Indices into StoreLayout.colliders for this section's bays.
    public var bayIndices: [Int]
    /// Where the section sign hangs (top-center of the first bay).
    public var signPosition: SIMD3<Float>

    public init(section: StoreSection, bayIndices: [Int], signPosition: SIMD3<Float>) {
        self.section = section
        self.bayIndices = bayIndices
        self.signPosition = signPosition
    }
}

/// Non-shelf store furniture the renderer dresses specially. The
/// doorway is a marker on the front wall (no collider — the wall itself
/// blocks); checkout and cart own real colliders so the walker bumps them.
public enum FixtureKind: String, Codable, Equatable {
    case doorway
    case checkoutCounter
    case returnsCart
}

public struct PlacedFixture: Equatable, Codable {
    public var kind: FixtureKind
    /// The fixture's volume (for the doorway: the opening's rect on the
    /// front wall plane).
    public var box: StoreBox3
    /// Unit normal the fixture faces (into the room).
    public var facing: SIMD3<Float>
    /// Index into StoreLayout.colliders, when the fixture is solid.
    public var colliderIndex: Int?

    public init(kind: FixtureKind, box: StoreBox3, facing: SIMD3<Float>, colliderIndex: Int?) {
        self.kind = kind
        self.box = box
        self.facing = facing
        self.colliderIndex = colliderIndex
    }
}

/// The full solved store: the layout (walk/pick/render consume it
/// unchanged) plus the section map, fixtures, and route graph.
public struct StoreBlueprint: Equatable, Codable {
    public var layout: StoreLayout
    public var sections: [PlacedSection]
    public var fixtures: [PlacedFixture]
    public var walkGraph: WalkGraph
    /// Stable content hash of the inputs that produced this blueprint —
    /// rebuild-avoidance and determinism assertions key on it.
    public var contentHash: UInt64

    public init(
        layout: StoreLayout, sections: [PlacedSection],
        fixtures: [PlacedFixture] = [], walkGraph: WalkGraph, contentHash: UInt64
    ) {
        self.layout = layout
        self.sections = sections
        self.fixtures = fixtures
        self.walkGraph = walkGraph
        self.contentHash = contentHash
    }
}
