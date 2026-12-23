import SwiftUI

// MARK: - FinletBrowseScreen
// Library entry points as artwork tiles and rating-aware chips.
//
// Search lives on its own `Tab(role: .search)` (see FinletSearchScreen below
// and FinletShell) — HIG Tab bars / Search: a dedicated search tab, not an
// inline field bolted onto Browse. Browse is shelves and categories only.

struct FinletBrowseScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Read-only server playlists ("Saturday morning", curated once on the
    /// server's web UI). Empty — offline, none, or a failed fetch — hides the
    /// section: a quiet extra, never an error surface. `fetchPlaylists` also
    /// carries the kid rule (a playlist whose members a kid cannot see stays
    /// hidden, because the NAME leaks too), so this must not be replaced with
    /// a raw items query.
    @State private var playlistState = FinletBrowsePlaylistState()

    private var playlists: [MediaItem] {
        playlistState.visible(for: store.profile?.id)
    }

    private var isCompact: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    private var sidePadding: CGFloat { isCompact ? 16 : Metrics.contentPadding }
    private var gap: CGFloat { isCompact ? 12 : Metrics.rowGap }

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: gap),
            GridItem(.flexible(), spacing: gap),
        ]
    }

    var body: some View {
        Group {
            if isBare {
                bareState
            } else {
                entryContent
            }
        }
        // Keyed on the profile so a switch re-fetches under the new user,
        // whose visible playlists differ.
        .task(id: store.profile?.id) { await loadPlaylists() }
        .task { tempVerifyHook() }
    }

    // TEMP-VERIFY: remove before commit.
    @EnvironmentObject private var tempNav: FinletNavigation
    private func tempVerifyHook() {
        #if DEBUG
        for arg in CommandLine.arguments {
            if arg.hasPrefix("--tv-genre=") {
                let g = String(arg.dropFirst("--tv-genre=".count))
                tempNav.selection = .browse
                tempNav.browsePath = [.grid(title: g, kind: .genre(g))]
            }
            if arg == "--tv-everything" {
                tempNav.selection = .browse
                tempNav.browsePath = [.grid(title: "All Shows & Movies", kind: .everything)]
            }
        }
        #endif
    }

    // MARK: - Entry points

    private var entryContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: isCompact ? 24 : 32) {
                librarySection
                facetChipSection(FinletCopy().genresSection, values: genres) { .genre($0) }
                facetChipSection(FinletCopy().topicsSection, values: tags) { .tag($0) }
                if !playlists.isEmpty {
                    playlistChips
                }
            }
            .padding(.horizontal, sidePadding)
            .padding(.vertical, 12)
        }
        .refreshable {
            await store.refreshFromUser()
            await loadPlaylists()
        }
    }

    private var bareState: some View {
        let presentation = FinletBrowseBarePresentation.resolve(
            offline: store.offline,
            serverAnswered: store.lastRefreshServerAnswered
        )
        let copy = FinletCopy()
        return FinletEmptyState {
            ContentUnavailableView {
                Label(presentation.title(copy), systemImage: presentation.systemImage)
            } description: {
                Text(presentation.hint(copy))
            } actions: {
                if presentation.offersRetry {
                    Button(copy.tryAgain) { Task { await store.refreshContent() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    /// Libraries as a two-column artwork grid. "All Shows & Movies" leads so
    /// a pre-reader still has a clear first tap; favourites join only when
    /// something is hearted.
    private var librarySection: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
            Text(FinletCopy().librariesSection)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: columns, spacing: gap) {
                NavigationLink(value: FinletRoute.grid(
                    title: "All Shows & Movies", kind: .everything
                )) {
                    FinletLibraryTile(
                        title: "All Shows & Movies",
                        symbol: "sparkles.tv",
                        remoteURL: nil,
                        localURL: nil,
                        blurHash: nil
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("browse-everything")

                if !store.favorites.isEmpty {
                    NavigationLink(value: FinletRoute.grid(
                        title: FinletCopy().favoritesRow, kind: .favorites
                    )) {
                        FinletLibraryTile(
                            title: FinletCopy().favoritesRow,
                            symbol: "heart",
                            remoteURL: nil,
                            localURL: nil,
                            blurHash: nil
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("browse-favorites")
                }

                ForEach(libraries) { view in
                    NavigationLink(value: FinletRoute.grid(
                        title: view.name,
                        kind: .library(viewID: view.id, collectionType: view.collectionType)
                    )) {
                        FinletLibraryTile(
                            title: view.name,
                            symbol: Self.librarySymbol(for: view.collectionType),
                            remoteURL: store.imageURL(for: view, kind: .primary, maxWidth: 800),
                            localURL: store.localImageURL(for: view, kind: .primary),
                            blurHash: view.primaryBlurHash
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var playlistChips: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
            Text(FinletCopy().playlistsSection)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: isCompact ? 8 : 10) {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: FinletRoute.grid(
                            title: playlist.name, kind: .playlist(id: playlist.id)
                        )) {
                            FinletChipLabel(title: playlist.name, systemImage: "music.note.list")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func facetChipSection(
        _ title: String,
        values: [String],
        kind: @escaping (String) -> GridKindKey
    ) -> some View {
        if !values.isEmpty {
            FinletChipRow(title: title, values: values) { value in
                NavigationLink(value: FinletRoute.grid(title: value, kind: kind(value))) {
                    FinletChipLabel(title: value)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Known collection types only — Live TV / Playlists share a fallback
    /// glyph and lead nowhere useful for a kid, so they stay out of the grid.
    private var libraries: [MediaItem] {
        let known = store.views.filter {
            ["movies", "tvshows", "homevideos", "boxsets"].contains($0.collectionType ?? "")
        }
        return known.isEmpty ? store.views : known
    }

    /// Nothing to offer at all — no libraries, no facets, no favourites.
    private var isBare: Bool {
        store.views.isEmpty && genres.isEmpty && tags.isEmpty
            && playlists.isEmpty && store.favorites.isEmpty
    }

    /// Grown-up profiles keep the server facet list. Kid profiles only see
    /// genres that appear on titles `visibleItems` already allows — never
    /// raw `libraryFilters`, which include adult dead ends whose grids then
    /// empty out. Topics (TMDB keywords / centuries) stay grown-up-only:
    /// they are noise on a kid Browse even when a G-rated title carries them.
    private var genres: [String] {
        FinletBrowseFacets.facets(
            server: store.libraryFilters.genres,
            from: facetSourceItems,
            keyPath: \.genres,
            grownUp: store.profileIsGrownUp
        )
    }

    private var tags: [String] {
        guard store.profileIsGrownUp else { return [] }
        return store.libraryFilters.tags
    }

    /// Home-row titles after the parental filter. Not a full library scan —
    /// AppStore does not cache every title — but enough that a kid never
    /// sees more facets than titles they can open. (Favourites are IDs only.)
    private var facetSourceItems: [MediaItem] {
        store.visibleItems(store.homeRows.flatMap(\.items))
    }

    private static func librarySymbol(for collectionType: String?) -> String {
        switch collectionType {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "homevideos": return "video"
        case "boxsets": return "square.stack"
        default: return "square.grid.2x2"
        }
    }

    private func loadPlaylists() async {
        let profileID = store.profile?.id
        let requestID = playlistState.begin(for: profileID)
        if case .success(let lists) = await store.fetchPlaylists() {
            guard !Task.isCancelled, store.profile?.id == profileID else { return }
            playlistState.complete(lists, for: profileID, requestID: requestID)
        }
    }
}

/// What a bare Browse can truthfully say about its last refresh.
enum FinletBrowseBarePresentation: Equatable {
    case failed, empty, offline

    static func resolve(offline: Bool, serverAnswered: Bool) -> Self {
        if offline { return .offline }
        return serverAnswered ? .empty : .failed
    }

    var offersRetry: Bool { self == .failed }

    var systemImage: String {
        switch self {
        case .failed: return "wifi.exclamationmark"
        case .empty: return "square.grid.2x2"
        case .offline: return "wifi.slash"
        }
    }

    func title(_ copy: FinletCopy) -> String {
        self == .failed ? copy.loadFailedTitle : copy.emptyBrowseTitle
    }

    func hint(_ copy: FinletCopy) -> String {
        switch self {
        case .failed: return copy.loadFailedHint
        case .empty: return copy.emptyBrowseHint
        case .offline: return copy.emptyBrowseOfflineHint
        }
    }
}

/// Owns Browse playlist names until the profile or request changes. A profile
/// switch hides old names during the view update, before its new task starts.
struct FinletBrowsePlaylistState {
    private var profileID: String?
    private var requestID: UUID?
    private var playlists: [MediaItem] = []

    func visible(for currentProfileID: String?) -> [MediaItem] {
        guard profileID == currentProfileID else { return [] }
        return playlists
    }

    mutating func begin(for profileID: String?) -> UUID {
        let requestID = UUID()
        self.profileID = profileID
        self.requestID = requestID
        playlists = []
        return requestID
    }

    mutating func complete(_ lists: [MediaItem], for profileID: String?, requestID: UUID) {
        guard self.profileID == profileID, self.requestID == requestID else { return }
        playlists = lists
    }
}

// MARK: - Facet derivation (kid-safe)

/// Pure half of Browse facets so the kid rule is pinned by tests without a
/// store. Grown-up → server list unchanged; kid → intersection of server
/// facets with genres/tags present on already-visible items (fewer, never more).
enum FinletBrowseFacets {
    static func facets(
        server: [String],
        from items: [MediaItem],
        keyPath: KeyPath<MediaItem, [String]?>,
        grownUp: Bool
    ) -> [String] {
        guard !grownUp else { return server }
        let present = Set(items.flatMap { $0[keyPath: keyPath] ?? [] })
        return server.filter { present.contains($0) }
    }
}

// MARK: - Library tile

/// 16:9 artwork tile with a caption scrim we own, so Jellyfin's baked-in
/// library-title collage never becomes the only readable name.
struct FinletLibraryTile: View {
    @Environment(\.theme) private var theme

    let title: String
    let symbol: String
    let remoteURL: URL?
    let localURL: URL?
    let blurHash: String?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if remoteURL != nil || localURL != nil {
                    ItemImageView(
                        remoteURL: remoteURL,
                        localURL: localURL,
                        seedText: title,
                        aspect: 16.0 / 9.0,
                        blurHash: blurHash
                    )
                    .scaledToFill()
                    .overlay(Color.black.opacity(0.28))
                } else {
                    Rectangle()
                        .fill(theme.card)
                        .overlay {
                            Image(systemName: symbol)
                                .font(.title)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.55), .black.opacity(0.88)],
                startPoint: .center,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .padding(.trailing, 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - FinletSearchScreen
// Dedicated search tab content. `.searchable` lives HERE — not on the
// TabView — so the field does not leak onto Home/Browse/Downloads (iOS 26).

struct FinletSearchScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @EnvironmentObject private var nav: FinletNavigation
    @State private var searchState = FinletSearchState()

    private var query: Binding<String> { $nav.searchQuery }
    private var scope: Binding<FinletSearchScope> { $nav.searchScope }

    private var trimmedQuery: String {
        nav.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchIdentity: FinletSearchIdentity {
        FinletSearchIdentity(term: trimmedQuery, profileID: store.profile?.id)
    }

    private var results: [MediaItem] { searchState.results(for: searchIdentity) }
    private var searchPhase: LoadState { searchState.phase(for: searchIdentity) }
    private var refreshFailed: Bool { searchState.refreshFailed(for: searchIdentity) }

    var body: some View {
        Group {
            if trimmedQuery.isEmpty {
                emptyPrompt
            } else {
                searchResults
            }
        }
        .searchable(text: query, prompt: FinletCopy().searchPlaceholder)
        .searchScopes(scope) {
            ForEach(FinletSearchScope.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .searchSuggestions { suggestions }
        .autocorrectionDisabled()
        .task(id: searchIdentity) { await runSearch(searchIdentity) }
        .task { tempVerifyHook() }
    }

    // TEMP-VERIFY: remove before commit.
    private func tempVerifyHook() {
        #if DEBUG
        for arg in CommandLine.arguments {
            if arg.hasPrefix("--tv-search=") {
                nav.searchQuery = String(arg.dropFirst("--tv-search=".count))
            }
        }
        #endif
    }

    private var emptyPrompt: some View {
        FinletEmptyState {
            ContentUnavailableView(
                FinletCopy().searchTitle,
                systemImage: "magnifyingglass",
                description: Text(FinletCopy().searchPlaceholder)
            )
        }
    }

    /// Genre shortcuts while the field is empty. Completing the field with
    /// "Comedy" would run a NAME search; pushing the genre grid is the tap.
    @ViewBuilder private var suggestions: some View {
        if trimmedQuery.isEmpty {
            ForEach(suggestionGenres.prefix(8), id: \.self) { genre in
                NavigationLink(value: FinletRoute.grid(title: genre, kind: .genre(genre))) {
                    Label(genre, systemImage: "theatermasks")
                }
            }
        }
    }

    private var suggestionGenres: [String] {
        FinletBrowseFacets.facets(
            server: store.libraryFilters.genres,
            from: store.visibleItems(store.homeRows.flatMap(\.items)),
            keyPath: \.genres,
            grownUp: store.profileIsGrownUp
        )
    }

    @ViewBuilder private var searchResults: some View {
        switch searchPhase {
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
                    Button(theme.copy.tryAgain) {
                        Task { await runSearch(searchIdentity) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        case .loaded, .empty:
            if scoped.isEmpty {
                FinletEmptyState { ContentUnavailableView.search(text: trimmedQuery) }
            } else {
                FinletPosterGrid(items: scoped, widthKind: .search, zoomKey: "search")
                    .safeAreaInset(edge: .top) {
                        if refreshFailed { refreshFailedBar }
                    }
            }
        }
    }

    private var refreshFailedBar: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    refreshFailedLabel
                    refreshRetryButton
                }
            } else {
                HStack {
                    refreshFailedLabel
                    Spacer(minLength: 12)
                    refreshRetryButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private var refreshFailedLabel: some View {
        Label(theme.copy.loadFailedTitle, systemImage: "arrow.clockwise")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var refreshRetryButton: some View {
        Button(theme.copy.tryAgain) { Task { await runSearch(searchIdentity) } }
            .buttonStyle(.bordered)
            .controlSize(.small)
    }

    /// The rating filter first, then the scope. Scope only ever narrows what
    /// `visibleItems` already allowed.
    private var scoped: [MediaItem] {
        nav.searchScope.filter(store.visibleItems(results))
    }

    private func runSearch(_ identity: FinletSearchIdentity) async {
        guard !Task.isCancelled, searchIdentity == identity else { return }
        let requestID = searchState.begin(for: identity)
        guard !identity.term.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, searchIdentity == identity else { return }
        let result = await store.fetchSearch(identity.term)
        guard !Task.isCancelled, searchIdentity == identity else { return }
        searchState.complete(result, for: identity, requestID: requestID)
    }
}

/// A query belongs to the account that fetched it. The view reads through
/// `visible` before its replacement task starts, so a profile switch hides
/// old results on the first render.
struct FinletSearchIdentity: Hashable {
    let term: String
    let profileID: String?
}

struct FinletSearchState {
    private var identity: FinletSearchIdentity?
    private var requestID: UUID?
    private var items: [MediaItem] = []
    private var loadPhase: LoadState = .empty
    private var didFailRefresh = false

    func results(for current: FinletSearchIdentity) -> [MediaItem] {
        identity == current ? items : []
    }

    func phase(for current: FinletSearchIdentity) -> LoadState {
        guard identity == current else { return current.term.isEmpty ? .empty : .loading }
        return loadPhase
    }

    func refreshFailed(for current: FinletSearchIdentity) -> Bool {
        identity == current && didFailRefresh
    }

    mutating func begin(for current: FinletSearchIdentity) -> UUID {
        if identity != current {
            items = []
        }
        identity = current
        let newRequestID = UUID()
        requestID = newRequestID
        loadPhase = current.term.isEmpty ? .empty : (items.isEmpty ? .loading : .loaded)
        didFailRefresh = false
        return newRequestID
    }

    mutating func complete(
        _ result: Result<[MediaItem], QueryError>,
        for current: FinletSearchIdentity,
        requestID: UUID
    ) {
        guard identity == current, self.requestID == requestID else { return }
        switch result {
        case .success(let found):
            items = found
            loadPhase = LoadState(result: result)
            didFailRefresh = false
        case .failure:
            loadPhase = items.isEmpty ? .failed : .loaded
            didFailRefresh = !items.isEmpty
        }
    }
}

// MARK: - Search scope

/// The scope bar under the search field. Presentation only — it narrows what
/// `store.visibleItems` already allowed and can never widen it.
enum FinletSearchScope: String, CaseIterable, Identifiable, Hashable {
    case all
    case movies
    case shows

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .movies: return "Movies"
        case .shows: return "Shows"
        }
    }

    func filter(_ items: [MediaItem]) -> [MediaItem] {
        switch self {
        case .all: return items
        case .movies: return items.filter { $0.type == .movie || $0.type == .video }
        case .shows: return items.filter { $0.type == .series || $0.type == .episode }
        }
    }
}
