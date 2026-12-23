import SwiftUI

enum FinletTVBrowsePresentation: Equatable {
    case failed
    case empty
    case content

    static func resolve(isBare: Bool, offline: Bool, serverAnswered: Bool) -> Self {
        guard isBare else { return .content }
        return !offline && !serverAnswered ? .failed : .empty
    }

    var preferredFocus: FinletTVBrowseFocus? {
        switch self {
        case .failed: return .tryAgain
        case .empty: return nil
        case .content: return .allShows
        }
    }
}

struct FinletTVBrowsePlaylistState {
    private(set) var profileID: String?
    private(set) var playlists: [MediaItem] = []
    private var requestID: UUID?

    mutating func activate(profileID: String?) {
        self.profileID = profileID
        playlists = []
        requestID = nil
    }

    mutating func begin(profileID: String?) -> UUID? {
        guard let profileID else {
            activate(profileID: nil)
            return nil
        }
        if self.profileID != profileID {
            activate(profileID: profileID)
        }
        let id = UUID()
        requestID = id
        return id
    }

    mutating func finish(_ lists: [MediaItem], profileID: String, requestID: UUID, currentProfileID: String?) {
        guard self.profileID == profileID,
              currentProfileID == profileID,
              self.requestID == requestID else { return }
        playlists = lists
    }

    func visiblePlaylists(for currentProfileID: String?) -> [MediaItem] {
        profileID == currentProfileID ? playlists : []
    }
}

struct FinletTVBrowseScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @FocusState private var browseFocus: FinletTVBrowseFocus?
    @State private var playlistState = FinletTVBrowsePlaylistState()
    @State private var lastRefreshServerAnswered: Bool?

    private var playlists: [MediaItem] {
        playlistState.visiblePlaylists(for: store.profile?.id)
    }

    private var libraries: [MediaItem] {
        let known = store.views.filter {
            ["movies", "tvshows", "homevideos", "boxsets"].contains($0.collectionType ?? "")
        }
        return known.isEmpty ? store.views : known
    }

    private var isBare: Bool {
        store.views.isEmpty
            && genres.isEmpty
            && tags.isEmpty
            && playlists.isEmpty
            && store.favorites.isEmpty
    }

    /// The iOS rule from `FinletBrowseFacets` (9f8edc6): grown-ups get the
    /// server's genre list; a kid only gets genres found on titles
    /// `visibleItems` already allows, so no chip opens an emptied grid.
    private var genres: [String] {
        FinletTVBrowseFacets.facets(
            server: store.libraryFilters.genres,
            from: store.visibleItems(store.homeRows.flatMap(\.items)),
            keyPath: \.genres,
            grownUp: store.profileIsGrownUp
        )
    }

    /// Topics are the server's raw keyword tags ("15th century", "1600s"):
    /// noise on a kid's Browse, so grown-ups only, as on iOS.
    private var tags: [String] {
        store.profileIsGrownUp ? store.libraryFilters.tags : []
    }

    private var presentation: FinletTVBrowsePresentation {
        .resolve(
            isBare: isBare,
            offline: store.offline,
            serverAnswered: lastRefreshServerAnswered ?? store.lastRefreshServerAnswered
        )
    }

    var body: some View {
        Group {
            switch presentation {
            case .failed:
                ContentUnavailableView {
                    Label(theme.copy.loadFailedTitle, systemImage: "wifi.exclamationmark")
                } description: {
                    Text(theme.copy.loadFailedHint)
                } actions: {
                    Button(theme.copy.tryAgain) { Task { await refresh() } }
                        .buttonStyle(.borderedProminent)
                        .focused($browseFocus, equals: .tryAgain)
                }
                .focusSection()
                .defaultFocus($browseFocus, .tryAgain, priority: .userInitiated)
            case .empty:
                ContentUnavailableView(
                    "Nothing to Browse Yet",
                    systemImage: store.offline ? "wifi.slash" : "square.grid.2x2",
                    description: Text(
                        store.offline
                            ? "Reconnect to see your libraries and categories."
                            : "Your libraries and categories appear here once the server answers."
                    )
                )
            case .content:
                browseList
            }
        }
        .refreshable {
            await refresh()
        }
        .task(id: store.profile?.id) { await loadPlaylists() }
        .onChange(of: store.lastRefreshServerAnswered) { _, answered in
            lastRefreshServerAnswered = answered
        }
        .onChange(of: store.profile?.id) { _, profileID in
            if playlistState.profileID != profileID {
                playlistState.activate(profileID: profileID)
            }
        }
        .onChange(of: isBare) { _, bare in
            if !bare { FinletTVPerf.mark("browse.firstPaint") }
        }
        .onAppear {
            lastRefreshServerAnswered = store.lastRefreshServerAnswered
            if !isBare { FinletTVPerf.mark("browse.firstPaint") }
        }
        .background(theme.bg.ignoresSafeArea())
    }

    private var browseList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 36) {
                libraryTiles
                    .focusSection()

                facetSection("Genres", values: genres) { .genre($0) }
                facetSection("Topics", values: tags) { .tag($0) }

                if !playlists.isEmpty {
                    playlistSection
                        .focusSection()
                }

                if !store.favorites.isEmpty {
                    favoritesChip
                        .focusSection()
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 60)
            .focusSection()
        }
        // Down from the Browse tab pill should land on All Shows (#38 pattern).
        .defaultFocus($browseFocus, .allShows, priority: .userInitiated)
    }

    /// Libraries as 16:9 tiles; "All Shows & Movies" is the first tile so it
    /// matches the shelf instead of an iPad-style banner under the tab bar.
    private var libraryTiles: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionTitle("Libraries")

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    NavigationLink(value: FinletRoute.grid(title: "All Shows & Movies", kind: .everything)) {
                        FinletTVLibraryTile(
                            title: "All Shows & Movies",
                            symbol: "sparkles.tv",
                            remoteURL: nil,
                            localURL: nil,
                            blurHash: nil
                        )
                    }
                    .buttonStyle(.borderless)
                    .focused($browseFocus, equals: .allShows)

                    ForEach(libraries) { library in
                        NavigationLink(value: FinletRoute.grid(
                            title: library.name,
                            kind: .library(viewID: library.id, collectionType: library.collectionType)
                        )) {
                            FinletTVLibraryTile(
                                title: library.name,
                                symbol: Self.symbol(for: library.collectionType),
                                remoteURL: store.imageURL(for: library, kind: .primary, maxWidth: 800),
                                localURL: store.localImageURL(for: library, kind: .primary),
                                blurHash: library.primaryBlurHash
                            )
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 80)
                // Room for the focus lift without clipping.
                .padding(.vertical, 28)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 80)
            .accessibilityAddTraits(.isHeader)
    }

    /// A system capsule button: grey glass at rest, white when focused. The
    /// hand-drawn grey capsule inside a `.card` platter read as a plate on
    /// a plate.
    private func chip(_ label: some View) -> some View {
        label
            .font(.callout.weight(.medium))
            .padding(.horizontal, 8)
    }

    private var favoritesChip: some View {
        HStack {
            NavigationLink(value: FinletRoute.grid(title: theme.copy.favoritesRow, kind: .favorites)) {
                chip(Label(theme.copy.favoritesRow, systemImage: "heart.fill"))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 80)
    }

    @ViewBuilder
    private func facetSection(
        _ title: String,
        values: [String],
        kind: @escaping (String) -> GridKindKey
    ) -> some View {
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                sectionTitle(title)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 24) {
                        ForEach(values, id: \.self) { value in
                            NavigationLink(value: FinletRoute.grid(title: value, kind: kind(value))) {
                                chip(Text(value))
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                        }
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 16)
                }
            }
            .focusSection()
        }
    }

    private var playlistSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            sectionTitle(theme.copy.playlistsSection)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 24) {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: FinletRoute.grid(
                            title: playlist.name,
                            kind: .playlist(id: playlist.id)
                        )) {
                            chip(Label(playlist.name, systemImage: "music.note.list"))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 16)
            }
        }
    }

    private func loadPlaylists() async {
        let profileID = store.profile?.id
        guard let requestID = playlistState.begin(profileID: profileID),
              let profileID else { return }
        if case .success(let lists) = await store.fetchPlaylists() {
            guard !Task.isCancelled else { return }
            playlistState.finish(lists, profileID: profileID, requestID: requestID, currentProfileID: store.profile?.id)
        }
    }

    private func refresh() async {
        await store.refreshContent()
        lastRefreshServerAnswered = store.lastRefreshServerAnswered
        await loadPlaylists()
    }

    private static func symbol(for collectionType: String?) -> String {
        switch collectionType {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "homevideos": return "video"
        case "boxsets": return "square.stack"
        default: return "square.grid.2x2"
        }
    }
}

/// A 16:9 library tile with one name on it. Jellyfin's library art already
/// carries the library's name, so a tile with art shows the art alone; the
/// caption under it printed the name a second time and made a
/// two-line name's tile taller. A library with no art, and "All Shows &
/// Movies", get a face the app draws, with the name set on it. Borderless,
/// so the system lift sits on the tile itself rather than on a grey platter.
private struct FinletTVLibraryTile: View {
    @Environment(\.theme) private var theme

    let title: String
    let symbol: String
    let remoteURL: URL?
    let localURL: URL?
    let blurHash: String?

    /// Three across the 1760 pt between the TV-safe insets, with a peek of
    /// the fourth: big enough that the art's own lettering reads at 10 ft.
    private var tileWidth: CGFloat { 548 }
    private var tileHeight: CGFloat { tileWidth * 9.0 / 16.0 }

    var body: some View {
        artwork
            .frame(width: tileWidth, height: tileHeight)
            .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))
            .hoverEffect(.highlight)
            // One spoken element per tile: the title, never the art or glyph.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
    }

    @ViewBuilder private var artwork: some View {
        if remoteURL != nil || localURL != nil {
            ItemImageView(
                remoteURL: remoteURL,
                localURL: localURL,
                seedText: title,
                aspect: 16.0 / 9.0,
                blurHash: blurHash
            )
        } else {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    colors: [Color(white: 0.24), Color(white: 0.11)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: symbol)
                    .font(.system(size: 80, weight: .regular))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, 56)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 24)
            }
        }
    }
}

/// Pure half of the Browse facets, a TV copy of `FinletBrowseFacets`
/// (Finlet/ is not compiled into FinletTV). Grown-up gets the server list
/// unchanged; a kid gets the server facets that appear on already-visible
/// items (fewer, never more).
enum FinletTVBrowseFacets {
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

enum FinletTVBrowseFocus: Hashable {
    case allShows
    case tryAgain
}
