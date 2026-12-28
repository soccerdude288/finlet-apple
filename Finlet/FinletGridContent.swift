import SwiftUI

// MARK: - FinletGridContent
// The poster grid, and the ordering rules that sit in front of it. Shared by
// FinletGridScreen (a library, a genre, a tag, a playlist, the favourites
// set) and by Browse's search results, because in the 16 app those two are
// the same code written twice: GridScreen and SearchScreen carry identical
// column maths, an identical width cache and an identical PosterCard call —
// and the second copy is where the mark-watched menu got left off. One type
// cannot drift from itself.

// MARK: - Sorting

/// How a grid is ordered. PRESENTATION only: nothing here decides what a
/// profile may see.
///
/// There is no server-side sort to drive. `ItemQuery` has a `sortBy`, but
/// `AppStore.fetchItems(for:)` takes a `GridSpec` and nothing else, so a sort
/// that re-queried the server would need a change in shared Core code that
/// the frozen 16 app also compiles. The server's own order therefore stays
/// the default and the alternatives re-order the fetched page in memory,
/// which is honest about the fact that the page is already whole.
enum FinletGridSort: String, CaseIterable, Identifiable, Hashable {
    /// As the server returned it, which is the right default twice over.
    /// `ItemQuery.sortBy` defaults to `SortName`, so for every kind but one
    /// this is by name WITH the server's article handling — "The Matrix"
    /// filed under M, which a local sort on `name` gets wrong. The exception
    /// is a playlist, fetched with `sortBy: nil` precisely so the order a
    /// grown-up curated on the server survives; re-sorting it by default
    /// would throw away the only thing a playlist is.
    case serverOrder
    case kidUseful
    case releaseYear
    case recentlyAdded

    var id: String { rawValue }

    /// The default's name depends on what the server actually sorted by, so
    /// the menu never claims an order the grid is not in.
    func title(for kind: GridKind) -> String {
        switch self {
        case .serverOrder:
            if case .playlist = kind { return "Playlist Order" }
            return "Name"
        case .kidUseful: return "Shows & Movies"
        case .releaseYear: return "Release Year"
        case .recentlyAdded: return "Recently Added"
        }
    }

    var symbol: String {
        switch self {
        case .serverOrder: return "textformat.abc"
        case .kidUseful: return "play.rectangle.on.rectangle"
        case .releaseYear: return "calendar"
        case .recentlyAdded: return "clock.arrow.circlepath"
        }
    }
}

/// The sort + genre facet a grid is currently showing. A plain value, kept
/// separate from the view so the ordering is testable without a renderer and
/// so the two screens cannot implement it differently.
///
/// It takes items that have ALREADY been through `store.visibleItems` and it
/// only ever removes or re-orders them, so no arrangement can widen what a
/// profile sees.
struct FinletGridArrangement: Equatable {
    var sort: FinletGridSort = .serverOrder
    /// nil = every genre. Faceting a grid the user is already inside (a
    /// genre grid) is pointless, so the menu offers this only where the pool
    /// actually spans more than one.
    var genre: String?

    var isFiltered: Bool { genre != nil }

    /// What the menu reads aloud, so the active choice is not only an icon.
    func summary(for kind: GridKind) -> String {
        [sort.title(for: kind), genre].compactMap { $0 }.joined(separator: ", ")
    }

    func apply(to items: [MediaItem]) -> [MediaItem] {
        var out = items
        if let genre {
            out = out.filter { ($0.genres ?? []).contains(genre) }
        }
        switch sort {
        case .serverOrder:
            return out
        case .kidUseful:
            return Self.kidUseful(out)
        case .releaseYear:
            return Self.ordered(out, descendingBy: { $0.productionYear })
        case .recentlyAdded:
            return Self.ordered(out, descendingBy: { $0.created })
        }
    }

    /// Descending, missing values last, ties broken by the incoming order.
    ///
    /// `sorted(by:)` is not documented as stable, and an unstable sort here
    /// would reshuffle the whole grid every time SwiftUI re-evaluated the
    /// body — items sharing a year are the common case, not the edge one.
    /// Carrying the offset makes the result a function of the input.
    private static func ordered<Value: Comparable>(
        _ items: [MediaItem],
        descendingBy key: (MediaItem) -> Value?
    ) -> [MediaItem] {
        items.enumerated()
            .sorted { lhs, rhs in
                switch (key(lhs.element), key(rhs.element)) {
                case let (left?, right?):
                    return left == right ? lhs.offset < rhs.offset : left > right
                case (nil, .some):
                    return false
                case (.some, nil):
                    return true
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    private static func kidUseful(_ items: [MediaItem]) -> [MediaItem] {
        items.enumerated()
            .sorted { lhs, rhs in
                let leftRank = typeRank(lhs.element)
                let rightRank = typeRank(rhs.element)
                if leftRank != rightRank { return leftRank < rightRank }
                let nameOrder = lhs.element.name.localizedCaseInsensitiveCompare(rhs.element.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func typeRank(_ item: MediaItem) -> Int {
        switch item.type {
        case .series: return 0
        case .movie: return 1
        case .episode: return 2
        case .video: return 3
        default: return 4
        }
    }
}

// MARK: - Persistence

/// Where a grid's sort + genre choice lives between visits. Keyed by profile
/// AND library, so a kid never inherits a grown-up's genre filter (or the
/// reverse) and "Movies" does not share a sort with "Shows". A nil profile
/// persists nothing: there is no one to own the choice.
///
/// Only the arrangement is stored, never items, so restoring it cannot widen
/// what a profile sees: `FinletGridArrangement` runs after `visibleItems`.
struct FinletGridArrangementStore {
    var defaults: UserDefaults = .standard

    static func key(profileID: String, gridKey: String) -> String {
        "finlet.grid.arrangement.\(profileID).\(gridKey)"
    }

    private struct Stored: Codable {
        var sort: String
        var genre: String?
    }

    func load(
        profileID: String?, gridKey: String, default fallback: FinletGridArrangement
    ) -> FinletGridArrangement {
        guard let profileID,
              let data = defaults.data(forKey: Self.key(profileID: profileID, gridKey: gridKey)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let sort = FinletGridSort(rawValue: stored.sort)
        else { return fallback }
        return FinletGridArrangement(sort: sort, genre: stored.genre)
    }

    /// Saving the default removes the entry, so the store never accumulates a
    /// row per library a profile merely opened.
    func save(
        _ arrangement: FinletGridArrangement, profileID: String?, gridKey: String,
        default fallback: FinletGridArrangement
    ) {
        guard let profileID else { return }
        let key = Self.key(profileID: profileID, gridKey: gridKey)
        if arrangement == fallback {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(
            Stored(sort: arrangement.sort.rawValue, genre: arrangement.genre)
        ) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - The grid

struct FinletPosterGrid: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var nav: FinletNavigation
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let items: [MediaItem]
    /// Which screen's measured width to seed from — the cache is per screen
    /// kind so returning to a grid mounts at the exact columns it left at.
    let widthKind: GridWidthCache.ScreenKind
    /// Names THIS grid's cards in the zoom namespace, which is one namespace
    /// for every tab (FinletShell). It must be unique per grid, not per
    /// width kind: every library, genre and tag grid shares `widthKind ==
    /// .grid`, so keying on that let two open grids holding the same title
    /// register the same source id and zoom from the wrong card.
    let zoomKey: String

    /// The SCROLL VIEW's own width, not the content's.
    ///
    /// The 16 app measures a zero-height probe inside the scroll content, and
    /// that only works while the content fits. It does not fit here: the
    /// probe stretches to the widest sibling, so a grid that overflows by one
    /// column reports a width wider than the screen, which computes a column
    /// MORE, which overflows further — a feedback loop that settles on a
    /// stable wrong answer. It rendered as posters sliced off both edges.
    /// A ScrollView's own frame is the viewport whatever its content does, so
    /// measuring that and subtracting the padding cannot run away.
    @State private var containerWidth: CGFloat

    init(items: [MediaItem], widthKind: GridWidthCache.ScreenKind, zoomKey: String) {
        self.items = items
        self.widthKind = widthKind
        self.zoomKey = zoomKey
        _containerWidth = State(initialValue: GridWidthCache.width(for: widthKind))
    }

    /// THE rating filter, applied where no caller can forget it.
    ///
    /// Every screen that renders items is supposed to call
    /// `store.visibleItems` first, and the callers here do. Applying it again
    /// inside the one component that draws posters costs nothing (it is
    /// idempotent — a filter over an already-filtered array) and means a
    /// future screen that reaches for this grid with a raw array is still
    /// correct. The failure this guards is silent and lands on a child: a
    /// grid drawn from `items` shows a kid exactly what a parent excluded.
    private var visible: [MediaItem] { store.visibleItems(items) }

    /// Same size-class routing as FinletMediaRow and FinletHomeScreen: the
    /// fork merges the phone and iPad screens into one view, so it carries
    /// the spacing difference the 16 app got from having two of each.
    private var isCompact: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    private var sidePadding: CGFloat { isCompact ? 16 : Metrics.contentPadding }
    private var gap: CGFloat { isCompact ? 14 : Metrics.gridGap }

    /// Poster token widened at accessibility type sizes so the grid lays
    /// fewer, wider cells — the same `CardDynamicTypeWidth` step the shelf
    /// and opt-in cards use. A caller-passed `width:` wins inside
    /// `PosterCard`, so the grid must grow the cell itself or the caption
    /// stays capped inside a default-size poster.
    private var minCardWidth: CGFloat {
        CardDynamicTypeWidth.width(token: theme.posterWidth, for: dynamicTypeSize)
    }

    /// Exact columns for the measured width. `.adaptive` with a fixed poster
    /// width leaves ragged gutters on an iPad, so the real cell width is
    /// computed once the probe reports; until then `.adaptive` stands in so
    /// nothing renders at a wrong size.
    private var layout: (columns: [GridItem], cellWidth: CGFloat?) {
        let contentWidth = containerWidth - sidePadding * 2
        guard contentWidth > 0 else {
            return ([GridItem(.adaptive(minimum: minCardWidth), spacing: gap)], nil)
        }
        let resolved = PosterGridLayout.columns(
            availableWidth: contentWidth, minCardWidth: minCardWidth, gap: gap
        )
        return (
            Array(
                repeating: GridItem(.fixed(resolved.cellWidth), spacing: gap, alignment: .top),
                count: resolved.count
            ),
            resolved.cellWidth
        )
    }

    var body: some View {
        #if DEBUG
        if FinletLaunchHooks.gridPerfEnabled, zoomKey == "grid.everything" {
            ScrollViewReader { proxy in
                scrollContent
                    .task { await traverseGrid(proxy: proxy) }
            }
        } else {
            scrollContent
        }
        #else
        scrollContent
        #endif
    }

    private var scrollContent: some View {
        ScrollView {
            // LazyVGrid IS the lazy loading: cells, and the image fetches
            // inside them, are created as they approach the viewport. There
            // is no page window on top of it because there would be nothing
            // for one to defer — `fetchItems` returns the whole result set
            // in one call, so a window would bound the view's work over an
            // array already in memory and fetch nothing later. Real paging
            // needs `StartIndex` on ItemQuery, which is shared Core.
            LazyVGrid(columns: layout.columns, spacing: gap) {
                ForEach(visible) { item in
                    PosterCard(
                        item: item,
                        imageURL: store.imageURL(for: item),
                        localImageURL: store.localImageURL(for: item),
                        resumeFraction: store.resumeFraction(for: item.id),
                        downloadPhase: store.downloadState(for: item)?.phase,
                        downloadProgress: store.downloadState(for: item)?.progress ?? 0,
                        isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                        isWatched: store.isPlayed(item),
                        isNew: store.showsNewBadge(item),
                        width: layout.cellWidth,
                        usesDynamicTypeCaption: true,
                        usesGlassChrome: false,
                        onTap: { open(item) },
                        // Watched lives in finletCardContextMenu below; nil here so
                        // Cards.swift's single-verb menu does not stack with it.
                        onToggleWatched: nil
                    )
                    .finletCardContextMenu(item: item, isDimmed: store.offline && store.downloadState(for: item)?.phase != .done)
                    .finletZoomSource(
                        id: FinletRoute.zoomSourceID(itemID: item.id, rowKey: zoomKey),
                        cornerRadius: theme.posterRadius
                    )
                    #if DEBUG
                    .id(item.id)
                    #endif
                }
            }
            .padding(.horizontal, sidePadding)
            .padding(.vertical, 12)
        }
        .finletSteadyHeader()
        .measureWidth($containerWidth)
        // Remember the measured width so the NEXT grid mounts at the exact
        // columns from its first frame instead of popping off `.adaptive`.
        .onChange(of: containerWidth) { _, width in GridWidthCache.note(width, for: widthKind) }
        // The one remove-download dialog for every card menu in the grid.
        .finletCardRemovalHost()
    }

    #if DEBUG
    /// The same real scroll view used by ordinary grid browsing. Each
    /// checkpoint has two seconds to mount and fetch its visible posters.
    @MainActor
    private func traverseGrid(proxy: ScrollViewProxy) async {
        let itemIDs = visible.map(\.id)
        let count = itemIDs.count
        let smooth = CommandLine.arguments.contains("--mt-grid-perf-smooth")
        FinletLaunchHooks.gridPerfLog("item count=\(count) mode=\(smooth ? "smooth" : "jump") time=\(ProcessInfo.processInfo.systemUptime)")
        guard count > 50 else {
            FinletLaunchHooks.gridPerfLog("time=\(ProcessInfo.processInfo.systemUptime) error=need at least 51 items")
            return
        }

        do {
            let checkpoints = smooth ? Array(stride(from: 0, through: min(count - 1, 100), by: 5)) : [0, 50, count - 1]
            for index in checkpoints {
                try await Task.sleep(for: smooth ? .milliseconds(600) : .seconds(2))
                try Task.checkCancellation()
                if smooth {
                    withAnimation(.linear(duration: 0.45)) { proxy.scrollTo(itemIDs[index], anchor: .top) }
                } else {
                    proxy.scrollTo(itemIDs[index], anchor: .top)
                }
                FinletLaunchHooks.gridPerfLog("checkpoint index=\(index) time=\(ProcessInfo.processInfo.systemUptime)")
            }
            try await Task.sleep(for: smooth ? .seconds(1) : .seconds(2))
            FinletLaunchHooks.gridPerfLog("time=\(ProcessInfo.processInfo.systemUptime) completion")
        } catch {
            FinletLaunchHooks.gridPerfLog("time=\(ProcessInfo.processInfo.systemUptime) error=\(error)")
        }
    }
    #endif

    /// The cards call back rather than wrapping a NavigationLink, so the push
    /// is explicit and read-aloud can speak the name first — the same tap
    /// the 16 app's grid handles in `open`.
    private func open(_ item: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(item.name) }
        nav.push(.detail(itemID: item.id, rowKey: zoomKey))
    }
}
