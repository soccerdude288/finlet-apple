import SwiftUI

// MARK: - BrowseScreen
// Large library cards (Movies / TV Shows / Home Videos) plus colorful
// tag/genre chips, all routing into GridScreen.

struct BrowseScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    /// Read-only server playlists ("Saturday morning" curated once on the
    /// server web UI). Empty (offline / none / fetch failed) hides the
    /// section — a quiet extra, never an error surface.
    @State private var playlists: [MediaItem] = []

    private var kidTiles: Bool { theme.mode == .kid && !store.profileIsGrownUp }

    var body: some View {
        let representatives = kidTiles ? store.browseRepresentatives(for: facetKinds) : [:]
        let genres = Array(store.libraryFilters.genres.prefix(16)).filter {
            !kidTiles || representatives[GridKind.genre($0).keyToken] != nil
        }
        let tags = Array(store.libraryFilters.tags.prefix(12)).filter {
            !kidTiles || representatives[GridKind.tag($0).keyToken] != nil
        }
        let shownPlaylists = playlists.filter {
            store.profileIsGrownUp || representatives[GridKind.playlist(id: $0.id).keyToken] != nil
        }
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Browse")
                    .font(theme.display(46, weight: .semibold))
                    .foregroundColor(theme.text)
                    .padding(.bottom, 24)

                everythingCard
                    .padding(.bottom, !store.favorites.isEmpty ? 14 : (showsLibraryCards ? 18 : 34))

                if !store.favorites.isEmpty {
                    favoritesCard
                        .padding(.bottom, showsLibraryCards ? 18 : 34)
                }

                if showsLibraryCards {
                    // Horizontal scroll with fixed-width cards: an equal-split
                    // HStack squeezed 6 libraries down to "…" names and
                    // one-character-per-line counts.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(store.views) { view in
                                libraryCard(view)
                                    .frame(width: 310)
                            }
                        }
                        .padding(.horizontal, Metrics.contentPadding)
                    }
                    .padding(.horizontal, -Metrics.contentPadding)
                    .padding(.bottom, 34)
                }

                if !genres.isEmpty {
                    Text("By category")
                        .font(theme.display(27, weight: .semibold))
                        .foregroundColor(theme.text)
                        .padding(.bottom, 18)

                    categoryLayout(genres.map { ($0, GridKind.genre($0)) }, representatives: representatives)
                    .padding(.bottom, 30)
                }

                if !tags.isEmpty {
                    Text("Topics")
                        .font(theme.display(27, weight: .semibold))
                        .foregroundColor(theme.text)
                        .padding(.bottom, 18)

                    categoryLayout(tags.map { ($0, GridKind.tag($0)) }, representatives: representatives)
                    .padding(.bottom, 30)
                }

                if !shownPlaylists.isEmpty {
                    Text(theme.copy.playlistsSection)
                        .font(theme.display(27, weight: .semibold))
                        .foregroundColor(theme.text)
                        .padding(.bottom, 18)

                    categoryLayout(shownPlaylists.map { ($0.name, GridKind.playlist(id: $0.id)) }, representatives: representatives)
                }

                Spacer(minLength: 40)
            }
            .padding(.horizontal, Metrics.contentPadding)
            .padding(.top, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.bg)
        .refreshable {
            // Re-pull libraries + facets (the cards and chips on this screen).
            await store.refreshContent()
            await loadPlaylists()
            await sampleKidFacets()
        }
        .task(id: facetSignature) {
            await loadPlaylists()
            await sampleKidFacets()
        }
    }

    private func loadPlaylists() async {
        if !store.profileIsGrownUp {
            let candidates = await store.browsePlaylistCandidates()
            if !Task.isCancelled { playlists = candidates }
        } else if case .success(let lists) = await store.fetchPlaylists() {
            if !Task.isCancelled { playlists = lists }
        }
    }

    private var facetSignature: String {
        [store.activeServerID ?? "", store.profile?.id ?? "",
         store.libraryFilters.genres.joined(separator: "|"),
         store.libraryFilters.tags.joined(separator: "|"),
         String(store.offline), String(store.settings.ratingLimitOn),
         store.kidRatings[store.profile?.id ?? ""]?.rawValue ?? KidRating.pg.rawValue,
         String(store.profileIsGrownUp), String(kidTiles)].joined(separator: "#")
    }

    private var facetKinds: [GridKind] {
        store.libraryFilters.genres.prefix(16).map { .genre($0) }
            + store.libraryFilters.tags.prefix(12).map { .tag($0) }
            + playlists.map { .playlist(id: $0.id) }
    }

    private func sampleKidFacets() async {
        guard kidTiles else { return }
        await store.sampleBrowseFacets(facetKinds)
    }

    @ViewBuilder private func categoryLayout(
        _ entries: [(String, GridKind)], representatives: [String: MediaItem]
    ) -> some View {
        if kidTiles {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 240), spacing: 18)], spacing: 18) {
                ForEach(entries.indices, id: \.self) { index in
                    let (name, kind) = entries[index]
                    if let item = representatives[kind.keyToken] {
                        categoryTile(name: name, kind: kind, item: item)
                    }
                }
            }
        } else {
            TagWrapLayout(spacing: theme.mode == .kid ? 16 : 14) {
                ForEach(entries.indices, id: \.self) { index in
                    let (name, kind) = entries[index]
                    TagChip(name: name) { openCategory(name, kind: kind) }
                }
            }
        }
    }

    private func categoryTile(name: String, kind: GridKind, item: MediaItem) -> some View {
        Button { openCategory(name, kind: kind) } label: {
            GeometryReader { geometry in
                ItemImageView(
                    remoteURL: store.imageURL(for: item),
                    localURL: store.localImageURL(for: item),
                    seedText: item.name,
                    aspect: geometry.size.width / max(geometry.size.height, 1),
                    blurHash: item.primaryBlurHash
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 142)
            .clipped()
            .overlay(alignment: .bottom) {
                Text(name)
                    .font(theme.display(21, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(name)
    }

    private func openCategory(_ name: String, kind: GridKind) {
        speak(name)
        store.go(.grid(GridSpec(title: name, kind: kind)))
    }

    // MARK: Everything card

    /// One tap to all shows and movies across every library — kids don't
    /// have to understand the library concept to find something.
    private var everythingCard: some View {
        Button {
            speak("All my shows and movies")
            store.go(.grid(GridSpec(title: "All shows & movies", kind: .everything)))
        } label: {
            HStack(spacing: 18) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accent, theme.accent2],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 60, height: 60)
                    .overlay(
                        Image(systemName: "sparkles.tv.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(.white)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text("All my shows & movies")
                        .font(theme.display(23, weight: .semibold))
                        .foregroundColor(theme.text)
                    Text("Everything in one place")
                        .font(theme.body(15, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(theme.card)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("All my shows and movies")
        .accessibilityIdentifier("browse-everything")
    }

    // MARK: Favorites card

    /// Straight to the hearted items — hidden until something is hearted so
    /// it never leads a kid to an empty shelf.
    private var favoritesCard: some View {
        Button {
            speak(theme.copy.favoritesRow)
            store.go(.grid(GridSpec(title: theme.copy.favoritesRow, kind: .favorites)))
        } label: {
            HStack(spacing: 18) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(theme.railActive)
                    .frame(width: 60, height: 60)
                    .overlay(
                        Image(systemName: "heart.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(theme.accent2)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(theme.copy.favoritesRow)
                        .font(theme.display(23, weight: .semibold))
                        .foregroundColor(theme.text)
                    Text(theme.copy.favoritesCount(store.favorites.count))
                        .font(theme.body(15, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(theme.card)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(theme.copy.favoritesRow)
        .accessibilityIdentifier("browse-favorites")
    }

    // MARK: Library cards

    /// Library cards are a grown-up concept — kid mode browses with the
    /// everything card and category chips instead. Mode (not the raw profile
    /// flag) decides, so the appearance override applies here too.
    private var showsLibraryCards: Bool {
        !store.views.isEmpty && store.uiMode == .grownup
    }

    private func libraryIcon(for collectionType: String?) -> String {
        switch collectionType {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "homevideos": return "video"
        case "boxsets": return "square.stack"
        default: return "square.grid.2x2"
        }
    }

    private func libraryCount(for view: MediaItem) -> String? {
        guard let count = view.childCount ?? view.recursiveItemCount else { return nil }
        return "\(count) title\(count == 1 ? "" : "s")"
    }

    private func libraryCard(_ view: MediaItem) -> some View {
        Button {
            speak(view.name)
            store.go(.grid(GridSpec(
                title: view.name,
                kind: .library(viewID: view.id, collectionType: view.collectionType)
            )))
        } label: {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(theme.railActive)
                    .frame(width: 60, height: 60)
                    .overlay(
                        Image(systemName: libraryIcon(for: view.collectionType))
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundColor(theme.accent)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(view.name)
                        .font(theme.display(23, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let count = libraryCount(for: view) {
                        Text(count)
                            .font(theme.body(15, weight: .semibold))
                            .foregroundColor(theme.dim)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(theme.card)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(view.name)
    }

    // MARK: Category chips
    // Server facet names are candidates; kid mode verifies each with a
    // visible representative before rendering it.

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}

// MARK: - TagWrapLayout
// A simple left-aligned flow layout for wrapping chips (iOS 16 Layout).

struct TagWrapLayout: Layout {
    var spacing: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        return arrange(subviews: subviews, maxWidth: maxWidth).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(subviews: subviews, maxWidth: bounds.width)
        for (index, origin) in arrangement.origins.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            totalWidth = max(totalWidth, x - spacing)
        }

        return (origins, CGSize(width: totalWidth, height: y + rowHeight))
    }
}
