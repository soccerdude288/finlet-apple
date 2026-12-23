import SwiftUI

// MARK: - PhoneBrowseScreen
// Browse: title, search field (pill kid / radius-10 grown), three
// library rows (42 icon tile, name, count, chevron), "By category" chip
// cloud. Typing switches to a 3-column results grid (titles + tags + genres).

struct PhoneBrowseScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    // The text field binds LOCAL state so every keystroke re-renders only
    // this screen; the query mirrors into the store (per-section UI state)
    // on debounce-commit, alongside the results. The store copy is what
    // survives the section's stack being parked — this screen hydrates from
    // it on appear, so a restored Browse → search → detail trail comes back
    // with its query and results intact.
    @State private var query = ""
    @State private var hydrated = false
    @State private var isSearching = false
    @State private var failed = false
    /// A re-run over still-visible stale results failed — inline chip only.
    @State private var refreshFailed = false
    /// Read-only server playlists; empty hides the section.
    @State private var playlists: [MediaItem] = []
    /// Voice search: partial transcripts stream into `query`,
    /// riding the same debounce as typing. Hidden when it can't work.
    @StateObject private var voice = VoiceSearchController()

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: PhoneMetrics.gap, alignment: .top), count: 3)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(theme.copy.browse)
                    .font(theme.display(24, weight: theme.mode == .kid ? .semibold : .medium))
                    .foregroundColor(theme.text)
                    .padding(.horizontal, PhoneMetrics.pad)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                searchField
                    .padding(.horizontal, PhoneMetrics.pad)
                    .padding(.top, 8)
                    .padding(.bottom, 18)

                if !trimmedQuery.isEmpty {
                    searchResults
                } else {
                    if store.offline {
                        PhoneOfflineBanner()
                    }
                    if !store.favorites.isEmpty {
                        favoritesRow
                    }
                    libraryRows
                    categoryCloud
                    playlistsSection
                }

                Spacer(minLength: PhoneMetrics.tabBarClearance)
            }
        }
        .background(theme.bg)
        .refreshable {
            // Re-pull libraries + facets (the rows and chips on this screen).
            await store.refreshContent()
        }
        .onAppear {
            // Hydrate the local field from the committed store query once,
            // so a restored section comes back with its search intact.
            if !hydrated {
                query = store.browseSearchQuery
                hydrated = true
            }
        }
        .task(id: trimmedQuery) {
            // Skip the pre-hydration pass — it would clobber a committed
            // query/results with the field's initial "".
            guard hydrated else { return }
            await runSearch(trimmedQuery)
        }
        // Keyed on the profile so a switch re-fetches under the new user.
        .task(id: store.profile?.id) {
            if case .success(let lists) = await store.fetchPlaylists() {
                playlists = lists
            }
        }
        // Voice results ride the same debounced pipeline as typing.
        .onReceive(voice.$transcript) { text in
            guard voice.isListening, !text.isEmpty else { return }
            query = text
        }
        .onDisappear { voice.stop() }
    }

    // MARK: Playlists (read-only)

    @ViewBuilder
    private var playlistsSection: some View {
        if !playlists.isEmpty {
            Group {
                if theme.mode == .kid {
                    Text(theme.copy.playlistsSection)
                        .font(theme.display(17, weight: .semibold))
                        .foregroundColor(theme.text)
                } else {
                    Text(theme.copy.playlistsSection.uppercased())
                        .font(theme.body(12.5, weight: .semibold))
                        .tracking(1.1)
                        .foregroundColor(theme.dim)
                }
            }
            .padding(.horizontal, PhoneMetrics.pad)
            .padding(.top, 22)
            .padding(.bottom, 8)

            TagWrapLayout(spacing: 9) {
                ForEach(playlists) { playlist in
                    PhoneChip(
                        label: playlist.name,
                        color: Palette.chipColor(for: playlist.name)
                    ) {
                        speak(playlist.name)
                        store.go(.grid(GridSpec(
                            title: playlist.name,
                            kind: .playlist(id: playlist.id)
                        )))
                    }
                }
            }
            .padding(.horizontal, PhoneMetrics.pad)
        }
    }

    // MARK: Search field

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.dim)

            TextField(theme.copy.searchPlaceholder, text: $query)
                .font(theme.body(14.5, weight: .semibold))
                .foregroundColor(theme.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityIdentifier("browse-search-field")

            VoiceSearchMicButton(
                voice: voice,
                identifier: "browse-search-mic",
                size: 15,
                playbackActive: store.playerTarget != nil
            )

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(theme.dim)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 10, style: .continuous)
                .fill(theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 10, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
    }

    // MARK: Favorites entry

    /// Straight to the hearted items — hidden until something is hearted so
    /// it never leads a kid to an empty shelf.
    private var favoritesRow: some View {
        Button {
            speak(theme.copy.favoritesRow)
            store.go(.grid(GridSpec(title: theme.copy.favoritesRow, kind: .favorites)))
        } label: {
            HStack(spacing: 13) {
                RoundedRectangle(cornerRadius: theme.mode == .kid ? 14 : 9, style: .continuous)
                    .fill(theme.railActive)
                    .frame(width: 42, height: 42)
                    .overlay(
                        Image(systemName: "heart.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(theme.accent2)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(theme.copy.favoritesRow)
                        .font(theme.display(16.5, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                    Text(theme.copy.favoritesCount(store.favorites.count))
                        .font(theme.body(12, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .fill(theme.card)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(theme.copy.favoritesRow)
        .accessibilityIdentifier("browse-favorites")
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.bottom, 10)
    }

    // MARK: Libraries

    private func libraryIcon(for collectionType: String?) -> String {
        switch collectionType {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "homevideos": return "video"
        case "boxsets": return "square.stack"
        default: return "square.grid.2x2"
        }
    }

    private var libraryRows: some View {
        VStack(spacing: 10) {
            ForEach(store.views) { view in
                libraryRow(view)
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.bottom, 22)
    }

    private func libraryRow(_ view: MediaItem) -> some View {
        Button {
            speak(view.name)
            store.go(.grid(GridSpec(
                title: view.name,
                kind: .library(viewID: view.id, collectionType: view.collectionType)
            )))
        } label: {
            HStack(spacing: 13) {
                RoundedRectangle(cornerRadius: theme.mode == .kid ? 14 : 9, style: .continuous)
                    .fill(theme.railActive)
                    .frame(width: 42, height: 42)
                    .overlay(
                        Image(systemName: libraryIcon(for: view.collectionType))
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(theme.accent)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(view.name)
                        .font(theme.display(16.5, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                    if let count = view.childCount ?? view.recursiveItemCount {
                        Text("\(count) title\(count == 1 ? "" : "s")")
                            .font(theme.body(12, weight: .semibold))
                            .foregroundColor(theme.dim)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .fill(theme.card)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(view.name)
        .accessibilityIdentifier("library-\(view.name)")
    }

    // MARK: Category cloud

    /// Genres + tags straight from /Items/Filters — every chip leads somewhere.
    private var categories: [(name: String, kind: GridKind)] {
        var seen = Set<String>()
        var result: [(String, GridKind)] = []
        for genre in store.libraryFilters.genres.prefix(16) where seen.insert(genre).inserted {
            result.append((genre, .genre(genre)))
        }
        for tag in store.libraryFilters.tags.prefix(12) where seen.insert(tag).inserted {
            result.append((tag, .tag(tag)))
        }
        return result
    }

    @ViewBuilder
    private var categoryCloud: some View {
        if !categories.isEmpty {
            Group {
                if theme.mode == .kid {
                    Text("By category")
                        .font(theme.display(17, weight: .semibold))
                        .foregroundColor(theme.text)
                } else {
                    Text("BY CATEGORY")
                        .font(theme.body(12.5, weight: .semibold))
                        .tracking(1.1)
                        .foregroundColor(theme.dim)
                }
            }
            .padding(.horizontal, PhoneMetrics.pad)
            .padding(.bottom, 8)

            TagWrapLayout(spacing: 9) {
                ForEach(categories, id: \.name) { category in
                    PhoneChip(label: theme.copy.tagLabel(category.name), color: Palette.chipColor(for: category.name)) {
                        speak(category.name)
                        store.go(.grid(GridSpec(title: theme.copy.tagLabel(category.name), kind: category.kind)))
                    }
                }
            }
            .padding(.horizontal, PhoneMetrics.pad)
        }
    }

    // MARK: Search results

    private var visibleResults: [MediaItem] {
        store.visibleItems(store.browseSearchResults)
    }

    @ViewBuilder
    private var searchResults: some View {
        if failed {
            // Failed ≠ empty: the search never reached the server.
            EmptyStateView(
                icon: "wifi.exclamationmark",
                title: theme.copy.loadFailedTitle,
                hint: theme.copy.loadFailedHint,
                ctaLabel: theme.copy.tryAgain,
                compact: true
            ) {
                Task { await runSearch(trimmedQuery) }
            }
        } else if isSearching, visibleResults.isEmpty {
            HStack {
                Spacer()
                ProgressView().tint(theme.accent).scaleEffect(1.2)
                Spacer()
            }
            .padding(.vertical, 60)
        } else if visibleResults.isEmpty {
            EmptyStateView(
                icon: "magnifyingglass",
                title: theme.copy.searchEmptyTitle,
                hint: theme.copy.searchEmptyHint,
                compact: true
            )
        } else {
            // Stale results stay visible while a new query runs — a small
            // inline spinner beats a full-grid flicker on every keystroke.
            if isSearching {
                HStack(spacing: 8) {
                    ProgressView().tint(theme.accent).scaleEffect(0.8)
                    Text(theme.copy.searching)
                        .font(theme.body(12, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                .padding(.horizontal, PhoneMetrics.pad)
                .padding(.bottom, 10)
            } else if refreshFailed {
                // The re-run never reached the server; the stale results
                // stay up with an additive retry chip.
                RefreshFailedChip(compact: true) {
                    Task { await runSearch(trimmedQuery) }
                }
                .padding(.horizontal, PhoneMetrics.pad)
                .padding(.bottom, 10)
            }
            LazyVGrid(columns: columns, spacing: PhoneMetrics.gap) {
                ForEach(visibleResults) { item in
                    PhonePosterCard(item: item, fluid: true) {
                        open(item)
                    }
                }
            }
            .padding(.horizontal, PhoneMetrics.pad)
        }
    }

    private func runSearch(_ term: String) async {
        guard !term.isEmpty else {
            store.browseSearchQuery = ""
            store.browseSearchResults = []
            isSearching = false
            failed = false
            refreshFailed = false
            return
        }
        isSearching = true
        // Starting a (re)try clears the failed surface immediately, so the
        // CTA visibly responds with the loading state.
        failed = false
        refreshFailed = false
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        // Debounce-commit: only now does the query mirror into the store
        // (keystroke-level writes would re-render every store observer).
        store.browseSearchQuery = term
        let result = await store.fetchSearch(term)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let found):
            store.browseSearchResults = found
        case .failure:
            // Failed ≠ empty: the query never reached the server. Full-bleed
            // only when there's nothing cached to show; stale results stay
            // up with the inline chip instead.
            failed = visibleResults.isEmpty
            refreshFailed = !visibleResults.isEmpty
        }
        isSearching = false
    }

    private func open(_ item: MediaItem) {
        speak(item.name)
        store.go(.detail(item))
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}
