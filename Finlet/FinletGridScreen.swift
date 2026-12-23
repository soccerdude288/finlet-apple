import SwiftUI

// MARK: - FinletGridScreen
// Everything Browse routes into: a library, a genre, a tag, a playlist, the
// favourites set, or the whole catalogue. One screen, because the only thing
// that differs between them is the query — which is exactly what `GridKind`
// already models on the store.
//
// The chrome is the navigation stack's: a title, a back button, and one
// toolbar menu. The 16 app's version paints its own 46pt heading and pins a
// BackPill over the scroll view; both are deletions here.

struct FinletGridScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let kind: GridKindKey

    @State private var items: [MediaItem] = []
    @State private var phase: LoadState = .loading
    /// A REFRESH failed while items are still on screen. Distinct from
    /// `.failed`, which means nothing ever arrived — keeping the grid and
    /// adding a retry beats replacing a working screen with an error.
    @State private var refreshFailed = false
    @State private var requests = FinletGridRequestState()
    @State private var arrangement: FinletGridArrangement
    /// The storage key `arrangement` was last loaded for. Saves are only
    /// accepted while it matches the live profile + library, so a profile
    /// switch can never write one profile's choice under another's key.
    @State private var arrangementKey: String?
    @State private var prefetchIndex = 0
    @State private var prefetchedItemIDs = Set<String>()
    @State private var suppressPrefetchUntil: TimeInterval = 0

    init(title: String, kind: GridKindKey) {
        self.title = title
        self.kind = kind
        _arrangement = State(initialValue: Self.defaultArrangement(for: kind))
    }

    private static func defaultArrangement(for kind: GridKindKey) -> FinletGridArrangement {
        FinletGridArrangement(sort: kind == .everything ? .kidUseful : .serverOrder)
    }

    private var defaultArrangement: FinletGridArrangement { Self.defaultArrangement(for: kind) }
    private var arrangementStorage: FinletGridArrangementStore { FinletGridArrangementStore() }
    private var arrangementStorageKey: String { "\(store.profile?.id ?? "")|\(kind.zoomKey)" }

    /// Pulls this profile's saved choice for this library, or the default.
    private func restoreArrangement() {
        arrangement = arrangementStorage.load(
            profileID: store.profile?.id, gridKey: kind.zoomKey, default: defaultArrangement
        )
        arrangementKey = arrangementStorageKey
    }

    private func persistArrangement() {
        guard arrangementKey == arrangementStorageKey else { return }
        arrangementStorage.save(
            arrangement, profileID: store.profile?.id, gridKey: kind.zoomKey,
            default: defaultArrangement
        )
    }

    /// The rating filter, once, before anything else looks at the items.
    /// Ordering and faceting run on the OUTPUT of this, never beside it, so
    /// no menu choice can widen what a profile sees.
    private var visible: [MediaItem] { store.visibleItems(items) }
    private var arranged: [MediaItem] { arrangement.apply(to: visible) }

    /// Genres present in what this profile can actually see. Derived from
    /// `visible` rather than `items` so a genre carried only by blocked
    /// titles never appears in a kid's menu.
    private var genreFacets: [String] {
        Array(Set(visible.flatMap { $0.genres ?? [] })).sorted()
    }

    var body: some View {
        content
            .navigationTitle(title)
            .toolbar {
                if !visible.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { arrangeMenu }
                }
            }
            .refreshable {
                // Offline, a reload can only return the downloaded subset;
                // ask whether the server is back first.
                if store.offline { await store.recheckConnection() }
                await load(policy: .reload)
            }
            // Keyed on the active profile so a grid left open across a
            // profile switch re-fetches under the new user — whose Jellyfin
            // policy may show a different set of titles — instead of showing
            // the previous profile's.
            .onAppear {
                restoreArrangement()
                seedFromViewCache()
            }
            .onChange(of: store.profile?.id) { _, _ in restoreArrangement() }
            .onChange(of: arrangement) { _, _ in persistArrangement() }
            .task(id: loadKey) { await load() }
            .task(id: prefetchKey) {
                prefetchIndex = 0
                prefetchedItemIDs.removeAll()
                suppressPrefetchUntil = 0
                prefetchArtwork()
            }
            .onAppear {
                // The 16 app speaks the category name on the chip that opens
                // this screen. The fork's Browse rows are NavigationLinks, so
                // there is no tap handler to hang it on; saying it on arrival
                // keeps the affordance for a pre-reader at the moment it is
                // useful, and read-aloud stays opt-in as before.
                if store.readAloudActive { ReadAloud.shared.speak(title) }
            }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            FinletEmptyState {
                ContentUnavailableView {
                    Label(theme.copy.loadFailedTitle, systemImage: "wifi.exclamationmark")
                } description: {
                    Text(theme.copy.loadFailedHint)
                } actions: {
                    Button(theme.copy.tryAgain) { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .loaded, .empty:
            if visible.isEmpty {
                emptyState
            } else if arranged.isEmpty {
                // A filter emptied a grid that has content. Saying "nothing
                // here" would read as a broken library; the way out is the
                // filter, so the state offers it.
                FinletEmptyState {
                    ContentUnavailableView {
                        Label("No Matches", systemImage: "line.3.horizontal.decrease")
                    } description: {
                        Text("Nothing in \(title) is filed under \(arrangement.genre ?? "that genre").")
                    } actions: {
                        Button("Clear Filters") { arrangement = defaultArrangement }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                FinletPosterGrid(items: arranged, widthKind: .grid, zoomKey: kind.zoomKey)
                    .id("\(arrangement.sort.rawValue)|\(arrangement.genre ?? "")")
                    .onScrollGeometryChange(for: Int.self) { geometry in
                        FinletGridPosterPrefetchPolicy.index(
                            offset: geometry.contentOffset.y,
                            contentHeight: geometry.contentSize.height,
                            viewportHeight: geometry.containerSize.height,
                            itemCount: arranged.count
                        )
                    } action: { oldIndex, index in
                        let now = ProcessInfo.processInfo.systemUptime
                        #if DEBUG
                        if FinletLaunchHooks.gridPerfEnabled {
                            FinletLaunchHooks.gridPerfLog("scroll index old=\(oldIndex) new=\(index) time=\(now)")
                        }
                        #endif
                        prefetchIndex = index
                        // A large programmatic jump needs only the newly visible
                        // cells. Geometry reports a brief bounce after the jump,
                        // so suppress that as well as the initial large delta.
                        if abs(index - oldIndex) >= FinletGridPosterPrefetchPolicy.windowSize {
                            suppressPrefetchUntil = now + 0.3
                        }
                        if now >= suppressPrefetchUntil {
                            prefetchArtwork()
                        }
                    }
                    .safeAreaInset(edge: .top) {
                        if refreshFailed { refreshFailedBar }
                    }
            }
        }
    }

    /// Empty and failed are different facts. This one is "the server
    /// answered, and there is nothing to show" — and offline, "nothing that
    /// is downloaded", which is a working state rather than an error.
    private var emptyState: some View {
        FinletEmptyState {
            ContentUnavailableView(
                theme.copy.emptyGridTitle,
                systemImage: store.offline ? "wifi.slash" : "sparkles",
                description: Text(
                    store.offline ? theme.copy.emptyGridOfflineHint : theme.copy.emptyGridHint
                )
            )
        }
    }

    /// Additive, never a replacement: the grid below it is still real, the
    /// re-fetch simply never reached the server.
    ///
    /// Side by side at the default sizes; one column once the footnote and
    /// Try Again outgrow a phone row at accessibility type sizes.
    private var refreshFailedBar: some View {
        let stacks = FinletGridRefreshBar.stacks(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        return Group {
            if stacks {
                VStack(alignment: .leading, spacing: 8) {
                    Label(theme.copy.loadFailedTitle, systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(theme.copy.tryAgain) { Task { await load() } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            } else {
                HStack {
                    Label(theme.copy.loadFailedTitle, systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Button(theme.copy.tryAgain) { Task { await load() } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    // MARK: Sort and filter

    /// One menu, not two controls. Sort is always meaningful; the genre
    /// facet only appears when the pool spans more than one genre, which
    /// keeps it off the genre grids where it would be a no-op.
    private var arrangeMenu: some View {
        Menu {
            Picker("Sort By", selection: $arrangement.sort) {
                ForEach(FinletGridSort.allCases) { option in
                    Label(option.title(for: kind.gridKind), systemImage: option.symbol)
                        .tag(option)
                }
            }
            .pickerStyle(.inline)

            if genreFacets.count > 1 {
                Picker("Genre", selection: $arrangement.genre) {
                    Text("All Genres").tag(String?.none)
                    ForEach(genreFacets, id: \.self) { genre in
                        Text(genre).tag(String?.some(genre))
                    }
                }
                .pickerStyle(.inline)
            }

            if arrangement != defaultArrangement {
                Button("Clear Filters", systemImage: "xmark.circle") {
                    arrangement = defaultArrangement
                }
            }
        } label: {
            Label(
                "Sort and Filter",
                systemImage: arrangement.isFiltered
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .accessibilityValue(arrangement.summary(for: kind.gridKind))
    }

    // MARK: Loading

    private var prefetchKey: String {
        "\(arrangement.sort.rawValue)|\(arrangement.genre ?? "")|"
            + arranged.map(\.id).joined(separator: "|")
    }

    /// Keep a bounded window warm around the current scroll position.
    private func prefetchArtwork() {
        guard !store.offline else { return }
        let nearby = FinletGridPosterPrefetchPolicy.items(near: prefetchIndex, in: arranged)
        let urls = nearby.compactMap { item -> URL? in
            guard !prefetchedItemIDs.contains(item.id),
                  store.localImageURL(for: item) == nil,
                  let url = store.imageURL(for: item) else { return nil }
            prefetchedItemIDs.insert(item.id)
            return url
        }
        #if DEBUG
        if FinletLaunchHooks.gridPerfEnabled {
            FinletLaunchHooks.gridPerfLog("prefetch index=\(prefetchIndex) count=\(urls.count) time=\(ProcessInfo.processInfo.systemUptime)")
        }
        #endif
        ImageLoader.shared.prefetch(urls)
    }

    private func load(policy: CachePolicy = .useCache) async {
        if items.isEmpty {
            seedFromViewCache()
        }
        let request = requests.begin(items: items, phase: &phase, refreshFailed: &refreshFailed)
        let requestCacheKey = cacheKey
        let result = await store.fetchItems(
            for: GridSpec(title: title, kind: kind.gridKind),
            policy: policy
        )
        guard !Task.isCancelled, requestCacheKey == cacheKey else { return }
        if let fetched = requests.finish(
            request, result: result, items: &items,
            phase: &phase, refreshFailed: &refreshFailed
        ) {
            FinletGridViewCache.store(fetched, for: requestCacheKey)
        }
        #if DEBUG
        if kind == .everything, FinletLaunchHooks.gridPerfEnabled {
            switch result {
            case .success where visible.isEmpty:
                FinletLaunchHooks.gridPerfLog("item count=0 time=\(ProcessInfo.processInfo.systemUptime) error=empty grid")
            case .failure(let error) where items.isEmpty:
                FinletLaunchHooks.gridPerfLog("item count=0 time=\(ProcessInfo.processInfo.systemUptime) error=\(error)")
            default: break
            }
        }
        #endif
    }

    private var cacheKey: String {
        [
            store.activeServerID ?? "no-server",
            store.profile?.id ?? "no-profile",
            AppStore.gridCacheKey(kind.gridKind),
        ].joined(separator: "|")
    }

    private var loadKey: String {
        "\(store.profile?.id ?? "no-profile")|\(kind.gridKind.keyToken)"
    }

    private func seedFromViewCache() {
        guard items.isEmpty,
              let cached = FinletGridViewCache.items(for: cacheKey)
        else { return }
        items = cached
        phase = cached.isEmpty ? .empty : .loaded
    }
}

enum FinletGridPosterPrefetchPolicy {
    static let windowSize = 30
    private static let lookbehind = 10

    static func items(near index: Int, in items: [MediaItem]) -> [MediaItem] {
        guard !items.isEmpty else { return [] }
        let start = min(max(index - lookbehind, 0), max(items.count - windowSize, 0))
        return Array(items[start..<min(start + windowSize, items.count)])
    }

    static func index(
        offset: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat, itemCount: Int
    ) -> Int {
        guard itemCount > 0 else { return 0 }
        let scrollableHeight = max(contentHeight - viewportHeight, 1)
        let progress = min(max(offset / scrollableHeight, 0), 1)
        return Int(progress * CGFloat(itemCount - 1))
    }
}

/// Owns the request order for every grid load path, including the retry Tasks.
/// A rejected completion cannot change the screen or return a cache write.
struct FinletGridRequestState {
    private var latestRequest = 0

    mutating func begin(
        items: [MediaItem], phase: inout LoadState, refreshFailed: inout Bool
    ) -> Int {
        latestRequest += 1
        if items.isEmpty { phase = .loading }
        refreshFailed = false
        return latestRequest
    }

    mutating func finish(
        _ request: Int, result: Result<[MediaItem], QueryError>,
        items: inout [MediaItem], phase: inout LoadState,
        refreshFailed: inout Bool
    ) -> [MediaItem]? {
        guard request == latestRequest else { return nil }
        switch result {
        case .success(let fetched):
            items = fetched
            phase = LoadState(result: result)
            return fetched
        case .failure:
            // Keep a working grid on screen when only its refresh failed.
            phase = items.isEmpty ? .failed : .loaded
            refreshFailed = !items.isEmpty
            return nil
        }
    }
}

@MainActor
private enum FinletGridViewCache {
    private static var cachedItems: [String: [MediaItem]] = [:]

    static func items(for key: String) -> [MediaItem]? {
        cachedItems[key]
    }

    static func store(_ items: [MediaItem], for key: String) {
        cachedItems[key] = items
    }
}

// MARK: - Zoom key

extension GridKindKey {
    /// The zoom-source prefix for a grid opened on this key — the query's
    /// identity, so two grids that show different things never share a card
    /// id in the app-wide namespace. Same fields as the store's grid cache
    /// key (`AppStore.gridCacheKey`): `collectionType` picks the item
    /// types fetched, so it is part of what the grid shows. Two grids opened
    /// on the SAME key from different tabs (a genre tag from a Home detail
    /// and the same genre from Browse) still share it; that needs a tab
    /// discriminator and is accepted.
    var zoomKey: String {
        switch self {
        case let .library(viewID, collectionType):
            return "grid.library.\(viewID).\(collectionType ?? "")"
        case let .tag(value): return "grid.tag.\(value)"
        case let .genre(value): return "grid.genre.\(value)"
        case .favorites: return "grid.favorites"
        case .everything: return "grid.everything"
        case let .playlist(id): return "grid.playlist.\(id)"
        }
    }
}

// MARK: - Refresh bar at accessibility type sizes

/// Whether the refresh-failed strip stacks its label and Try Again into one
/// column. Off the view so the AX5 decision is pin-able the same way as
/// `FinletEpisodeRowLayout` / `FinletDownloadsLogic.rowStacks`.
enum FinletGridRefreshBar {
    static func stacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }
}
