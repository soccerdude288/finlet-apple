import Foundation

// MARK: - Routes
// Navigation is a simple stack owned by AppStore (`routeStack` + go/back/
// switchSection). The Player, profile picker, and server setup are full-screen
// overlays modeled as separate published state on AppStore, not routes.

/// What a grid screen shows — one uniform poster grid backed by different queries.
public enum GridKind: Equatable {
    /// Items of one library view (`/Items?ParentId={viewID}`).
    case library(viewID: String, collectionType: String?)
    /// Items carrying a metadata tag (category chips).
    case tag(String)
    /// Items of a genre.
    case genre(String)
    /// The user's favorited items.
    case favorites
    /// Everything watchable across all libraries — the kid-friendly
    /// "all in one place" view that skips the library concept.
    case everything
    /// A server playlist's members (read-only; `/Items?ParentId={id}`).
    case playlist(id: String)
}

public struct GridSpec: Equatable {
    public var title: String
    public var kind: GridKind

    public init(title: String, kind: GridKind) {
        self.title = title
        self.kind = kind
    }
}

public enum Route: Equatable {
    case home
    case browse
    case search
    case downloads
    case grid(GridSpec)
    case detail(MediaItem)
    case settings
}

public extension GridKind {
    /// Stable identity token for view keys. Two grids can share a display
    /// title (a genre and a tag both named "Space") — keying on the kind
    /// keeps their view identity distinct so navigation animates and state
    /// never bleeds between them.
    var keyToken: String {
        switch self {
        case .library(let viewID, _): return "library-\(viewID)"
        case .tag(let tag): return "tag-\(tag)"
        case .genre(let genre): return "genre-\(genre)"
        case .favorites: return "favorites"
        case .everything: return "everything"
        case .playlist(let id): return "playlist-\(id)"
        }
    }
}

public extension Route {
    /// Stable identity for the shells' stacked-screen keys and transitions.
    /// Grids key on kind+title (see `GridKind.keyToken`); details on item id.
    var stackKey: String {
        switch self {
        case .home: return "home"
        case .browse: return "browse"
        case .search: return "search"
        case .downloads: return "downloads"
        case .grid(let spec): return "grid-\(spec.kind.keyToken)-\(spec.title)"
        case .detail(let item): return "detail-\(item.id)"
        case .settings: return "settings"
        }
    }
}

// MARK: - Stack layers (shell mounting identity)

/// One mounted layer of the shells' route stack, with an identity derived
/// from the ROUTE alone — never the array index. The depth cap trims
/// `remove(at: 1)`, which shifts every index; index-based keys would remount
/// (and blank) every surviving layer on that trim.
public struct RouteLayer: Identifiable, Equatable {
    public let id: String
    public let route: Route
    /// Position in the stack (bottom = 0) — for zIndex ordering only, never
    /// identity.
    public let index: Int
}

public extension Array where Element == Route {
    /// Layers keyed on `stackKey` plus an occurrence counter for legal
    /// duplicates (the de-dupe guard only blocks identical TOP pushes, so
    /// A→B→A is a valid trail and both A layers need distinct identities).
    var routeLayers: [RouteLayer] {
        var counts: [String: Int] = [:]
        return enumerated().map { index, route in
            let base = route.stackKey
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            return RouteLayer(
                id: occurrence == 0 ? base : "\(base)#\(occurrence)",
                route: route,
                index: index
            )
        }
    }
}

/// How the route stack last changed. The shells pick the matching motion:
/// drill-down pushes/pops slide horizontally from the trailing edge, section
/// (tab/rail) switches swap instantly.
public enum NavMotion: Equatable {
    case push
    case pop
    case section
}

// MARK: - Player target

/// What the full-screen player should play. Kept deliberately small: the
/// Player screen resolves the final asset (preferring `localURL` when present,
/// otherwise `streamURL`, otherwise calling PlaybackInfo itself).
public struct PlayerTarget: Equatable {
    public var item: MediaItem
    public var localURL: URL?
    public var streamURL: URL?

    public init(item: MediaItem, localURL: URL? = nil, streamURL: URL? = nil) {
        self.item = item
        self.localURL = localURL
        self.streamURL = streamURL
    }
}
