import SwiftUI

struct FinletTVSearchState {
    private(set) var profileID: String?
    private(set) var results: [MediaItem] = []
    private(set) var phase: LoadState = .empty
    /// The term the current `results` answer, so returning from Detail
    /// does not search again and reshuffle the rows under the restore.
    private(set) var answeredTerm: String?
    private var requestID: UUID?

    mutating func activate(profileID: String?) {
        self.profileID = profileID
        results = []
        phase = .empty
        answeredTerm = nil
        requestID = nil
    }

    mutating func begin(_ term: String, profileID: String?) -> UUID? {
        if self.profileID != profileID {
            activate(profileID: profileID)
        }
        guard profileID != nil, !term.isEmpty else {
            results = []
            phase = .empty
            answeredTerm = nil
            requestID = nil
            return nil
        }
        let id = UUID()
        requestID = id
        if results.isEmpty { phase = .loading }
        return id
    }

    /// May be called more than once per request: kid search publishes its
    /// local matches first, then the merged list once the server answers.
    mutating func finish(
        _ result: Result<[MediaItem], QueryError>,
        visibleResults: [MediaItem],
        profileID: String,
        requestID: UUID,
        currentProfileID: String?,
        term: String? = nil
    ) {
        guard self.profileID == profileID,
              currentProfileID == profileID,
              self.requestID == requestID else { return }
        switch result {
        case .success(let found):
            results = found
            phase = LoadState(result: .success(visibleResults))
            answeredTerm = term
        case .failure:
            phase = .failed
        }
    }

    func visibleResults(for currentProfileID: String?) -> [MediaItem] {
        profileID == currentProfileID ? results : []
    }
}

private struct FinletTVSearchTaskID: Hashable {
    let term: String
    let profileID: String?
}

/// Search. A grown-up gets grouped results (Movies, Shows, Episodes, People,
/// Collections) and recent searches. A kid gets big picture suggestions
/// before typing and large posters grouped Shows / Movies, matched
/// forgivingly against their own visible library. Both keep the
/// system `.searchable` keyboard and its dictation.
///
/// Kid filter: every item drawn here comes out of `visibleResults` or
/// `kidLibrary`, both passed through `store.visibleItems` at the point of
/// drawing, and every route out (Detail, a genre grid) is itself filtered.
struct FinletTVSearchScreen: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme
    @Namespace private var searchNS

    @State private var query = ""
    @State private var searchState = FinletTVSearchState()

    /// The kid's visible library, the local index's source.
    @State private var library: [MediaItem] = []
    @State private var libraryProfileID: String?
    @State private var index: [FinletTVSearchMatcher.Entry] = []
    @State private var recentSearches: [String] = []

    /// "row/itemID" of the focused card, and of the card that opened Detail.
    @FocusState private var focusedKey: String?
    @State private var openedKey: String?
    @State private var restoreTask: Task<Void, Never>?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isKid: Bool { !store.profileIsGrownUp }

    /// By profile, not by look: a kid in the grown-up look still gets the
    /// kid search, so the prompt follows the profile too.
    private var searchPrompt: String {
        isKid ? "Find a show or movie" : "Movies, shows, episodes and people"
    }

    /// Rating filter is applied here — never render `results` raw.
    private var visibleResults: [MediaItem] {
        store.visibleItems(searchState.visibleResults(for: store.profile?.id))
    }

    /// The local library, re-filtered at the point of use.
    private var kidLibrary: [MediaItem] {
        libraryProfileID == store.profile?.id ? store.visibleItems(library) : []
    }

    var body: some View {
        Group {
            switch searchState.phase {
            case .failed where visibleResults.isEmpty && !trimmedQuery.isEmpty:
                ContentUnavailableView {
                    Label(theme.copy.loadFailedTitle, systemImage: "wifi.exclamationmark")
                } description: {
                    Text(theme.copy.loadFailedHint)
                } actions: {
                    Button(theme.copy.tryAgain) {
                        Task { await runSearch(trimmedQuery, force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .failed, .loading, .empty, .loaded:
                resultsBody
            }
        }
        .focusScope(searchNS)
        .searchable(text: $query, prompt: searchPrompt)
        .onAppear {
            if let seeded = FinletTVLaunchHooks.takeSearchQuery() { query = seeded }
            recentSearches = FinletTVRecentSearches().load(profileID: store.profile?.id)
        }
        .autocorrectionDisabled()
        .task(id: store.profile?.id) { await loadLibrary() }
        .task(id: FinletTVSearchTaskID(term: trimmedQuery, profileID: store.profile?.id)) {
            await runSearch(trimmedQuery)
        }
        .onChange(of: store.profile?.id) { _, profileID in
            if searchState.profileID != profileID {
                searchState.activate(profileID: profileID)
            }
            recentSearches = FinletTVRecentSearches().load(profileID: profileID)
            openedKey = nil
        }
        .onChange(of: navigation.searchPath.count) { oldCount, newCount in
            if newCount < oldCount, newCount == 0 { restoreFocus() }
        }
        .background(theme.bg.ignoresSafeArea())
    }

    // MARK: Body

    @ViewBuilder private var resultsBody: some View {
        if trimmedQuery.isEmpty {
            if isKid {
                kidSuggestions
            } else {
                grownUpEmptyState
            }
        } else if visibleResults.isEmpty {
            // Keep a non-focusable spinner so swapping to ProgressView cannot
            // yank focus off the system keyboard.
            if searchState.phase == .loading {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if isKid {
                ContentUnavailableView(
                    "Nothing Called “\(trimmedQuery)”",
                    systemImage: "sparkle.magnifyingglass",
                    description: Text("Try another word, or hold the microphone button and say it.")
                )
            } else {
                ContentUnavailableView.search(text: trimmedQuery)
            }
        } else {
            groupedResults
        }
    }

    private var groupedResults: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isKid ? 48 : 36) {
                    if searchState.phase == .failed {
                        HStack(spacing: 24) {
                            Label(theme.copy.loadFailedHint, systemImage: "wifi.exclamationmark")
                            Button(theme.copy.tryAgain) {
                                Task { await runSearch(trimmedQuery, force: true) }
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.horizontal, 80)
                    }
                    ForEach(FinletTVSearchGroup.grouped(visibleResults, kid: isKid)) { section in
                        resultRow(section.group, items: section.items)
                    }
                }
                .padding(.vertical, 24)
            }
            .onChange(of: focusedKey) { _, key in
                // Keep a restored card on screen.
                if let key, key == openedKey { proxy.scrollTo(key, anchor: .center) }
            }
        }
        // Results must not take focus from the keyboard while typing.
        .prefersDefaultFocus(false, in: searchNS)
    }

    @ViewBuilder
    private func resultRow(_ group: FinletTVSearchGroup, items: [MediaItem]) -> some View {
        let rowKey = "search-\(group.rawValue)"
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(group.title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: isKid ? 48 : 40) {
                    ForEach(items) { item in
                        card(for: item, group: group, rowKey: rowKey)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 28)
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private func card(for item: MediaItem, group: FinletTVSearchGroup, rowKey: String) -> some View {
        let key = "\(rowKey)/\(item.id)"
        switch group {
        case .people:
            FinletTVSearchPersonCard(
                name: item.name,
                imageURL: store.imageURL(for: item, maxWidth: 400)
            ) {
                openedKey = key
                recordSearch()
                navigation.openPerson(id: item.id, name: item.name)
            }
            .focused($focusedKey, equals: key)
            .id(key)
            .accessibilityIdentifier("search-person-\(item.id)")
        case .episodes:
            FinletTVSearchCard(
                item: item,
                style: .episode,
                imageURL: store.imageURL(for: item, kind: store.thumbImageKind(for: item), maxWidth: 800),
                localImageURL: store.localImageURL(for: item),
                isWatched: store.isPlayed(item)
            ) { open(item, key: key) }
            .focused($focusedKey, equals: key)
            .contextMenu { FinletTVCardMenu(item: item) }
            .id(key)
            .accessibilityIdentifier("search-result-\(item.id)")
        default:
            FinletTVSearchCard(
                item: item,
                style: isKid ? .kidPoster : .poster,
                imageURL: store.imageURL(for: item, maxWidth: 600),
                localImageURL: store.localImageURL(for: item),
                isWatched: store.isPlayed(item)
            ) { open(item, key: key) }
            .focused($focusedKey, equals: key)
            .contextMenu { FinletTVCardMenu(item: item) }
            .id(key)
            .accessibilityIdentifier("search-result-\(item.id)")
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(isKid ? .title2.weight(.bold) : .title3.weight(.semibold))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 80)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Grown-up before typing

    @ViewBuilder private var grownUpEmptyState: some View {
        if recentSearches.isEmpty {
            ContentUnavailableView(
                "Search",
                systemImage: "magnifyingglass",
                description: Text("Movies, shows, episodes, people and collections.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sectionTitle("Recent Searches")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 24) {
                            ForEach(recentSearches, id: \.self) { term in
                                Button {
                                    query = term
                                } label: {
                                    Label(term, systemImage: "clock.arrow.circlepath")
                                        .font(.callout.weight(.medium))
                                        .padding(.horizontal, 8)
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                            }
                            Button("Clear", role: .destructive) {
                                FinletTVRecentSearches().clear(profileID: store.profile?.id)
                                recentSearches = []
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                        }
                        .padding(.horizontal, 80)
                        .padding(.vertical, 16)
                    }
                }
                .padding(.vertical, 24)
            }
            .focusSection()
            .prefersDefaultFocus(false, in: searchNS)
        }
    }

    // MARK: Kid before typing

    private var suggestions: FinletTVKidSuggestions {
        FinletTVKidSuggestions.build(
            library: kidLibrary,
            recent: store.finletTVRecentActivity,
            favoriteIDs: store.favorites
        )
    }

    @ViewBuilder private var kidSuggestions: some View {
        let picks = suggestions
        if picks.isEmpty {
            if libraryProfileID != store.profile?.id {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                ContentUnavailableView(
                    "What Do You Want to Watch?",
                    systemImage: "mic.circle",
                    description: Text("Type a name, or hold the microphone button and say it.")
                )
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 48) {
                        posterRow("Watch Again", items: picks.recentlyWatched, rowKey: "kid-recent")
                        posterRow("Your Shows", items: picks.yourShows, rowKey: "kid-shows")
                        posterRow(theme.copy.favoritesRow, items: picks.favorites, rowKey: "kid-favorites")
                        if !picks.franchises.isEmpty {
                            tileRow("Favorite Friends", rowKey: "kid-franchise") {
                                ForEach(picks.franchises) { franchise in
                                    tile(
                                        title: franchise.name,
                                        artwork: franchise.items[0],
                                        key: "kid-franchise/\(franchise.key)"
                                    ) {
                                        // Searching the name shows the whole
                                        // family of titles, matched locally.
                                        query = franchise.name
                                    }
                                }
                            }
                        }
                        if !picks.genres.isEmpty {
                            tileRow("Kinds of Stories", rowKey: "kid-genre") {
                                ForEach(picks.genres) { genre in
                                    tile(title: genre.name, artwork: genre.artwork, key: "kid-genre/\(genre.name)") {
                                        openedKey = "kid-genre/\(genre.name)"
                                        // The genre grid filters through
                                        // `visibleItems` like every grid.
                                        navigation.push(.grid(title: genre.name, kind: .genre(genre.name)))
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 24)
                }
                .onChange(of: focusedKey) { _, key in
                    if let key, key == openedKey { proxy.scrollTo(key, anchor: .center) }
                }
            }
            .prefersDefaultFocus(false, in: searchNS)
        }
    }

    @ViewBuilder
    private func posterRow(_ title: String, items: [MediaItem], rowKey: String) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 48) {
                        ForEach(store.visibleItems(items)) { item in
                            let key = "\(rowKey)/\(item.id)"
                            FinletTVSearchCard(
                                item: item,
                                style: .kidPoster,
                                imageURL: store.imageURL(for: item, maxWidth: 600),
                                localImageURL: store.localImageURL(for: item),
                                isWatched: false
                            ) { open(item, key: key, record: false) }
                            .focused($focusedKey, equals: key)
                            .contextMenu { FinletTVCardMenu(item: item) }
                            .id(key)
                            .accessibilityIdentifier("\(rowKey)-\(item.id)")
                        }
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 28)
                }
            }
            .focusSection()
        }
    }

    private func tileRow<Content: View>(_ title: String, rowKey: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    content()
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 28)
            }
        }
        .focusSection()
    }

    private func tile(title: String, artwork: MediaItem, key: String, action: @escaping () -> Void) -> some View {
        let kind = store.thumbImageKind(for: artwork)
        return FinletTVSearchTile(
            title: title,
            imageURL: store.imageURL(for: artwork, kind: kind, maxWidth: 800),
            localImageURL: store.localThumbImageURL(for: artwork),
            blurHash: artwork.primaryBlurHash,
            action: action
        )
        .focused($focusedKey, equals: key)
        .id(key)
        .accessibilityIdentifier("search-tile-\(title)")
    }

    // MARK: Actions

    private func open(_ item: MediaItem, key: String, record: Bool = true) {
        openedKey = key
        if record { recordSearch() }
        navigation.openDetail(itemID: item.id, rememberingFocus: true)
    }

    private func recordSearch() {
        guard !isKid, !trimmedQuery.isEmpty else { return }
        recentSearches = FinletTVRecentSearches().record(trimmedQuery, profileID: store.profile?.id)
    }

    /// Back from Detail: put focus back on the card that opened it.
    /// The system search controller claims focus for its keyboard a moment
    /// after the pop, so the restore re-asserts for a short window, and
    /// only while focus is on nothing of ours or on the keyboard.
    private func restoreFocus() {
        guard let key = openedKey else { return }
        restoreTask?.cancel()
        restoreTask = Task { @MainActor in
            let deadline = Date().addingTimeInterval(2.0)
            var landed = false
            while Date() < deadline, !Task.isCancelled {
                if focusedKey == key {
                    landed = true
                } else if focusedKey == nil || !landed {
                    focusedKey = key
                } else {
                    // The viewer moved on from the restored card: stop.
                    break
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    // MARK: Loading

    private func loadLibrary() async {
        guard isKid, let profileID = store.profile?.id else {
            library = []
            index = []
            libraryProfileID = store.profile?.id
            return
        }
        // Already indexed for this profile: returning from Detail must not
        // re-run the search under the focus restore.
        if libraryProfileID == profileID, !library.isEmpty { return }
        guard case .success(let items) = await store.finletTVSearchLibrary(),
              !Task.isCancelled, store.profile?.id == profileID else {
            if store.profile?.id == profileID { libraryProfileID = profileID }
            return
        }
        library = items
        index = FinletTVSearchMatcher.index(store.visibleItems(items))
        libraryProfileID = profileID
        // A query typed before the index arrived gets its local matches now.
        if !trimmedQuery.isEmpty { await runSearch(trimmedQuery, force: true) }
    }

    private func runSearch(_ term: String, force: Bool = false) async {
        let profileID = store.profile?.id
        if !force, !term.isEmpty, searchState.answeredTerm == term,
           searchState.profileID == profileID, searchState.phase == .loaded {
            return
        }
        guard let requestID = searchState.begin(term, profileID: profileID),
              let profileID else { return }

        let kid = isKid
        if kid, libraryProfileID == profileID, !index.isEmpty {
            // Local matches paint at once; the server answer merges in.
            let local = store.visibleItems(FinletTVSearchMatcher.search(term, in: index))
            if !local.isEmpty {
                searchState.finish(
                    .success(local),
                    visibleResults: local,
                    profileID: profileID,
                    requestID: requestID,
                    currentProfileID: store.profile?.id
                )
            }
        }

        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, store.profile?.id == profileID else { return }
        var result = kid ? await store.fetchSearch(term) : await store.finletTVSearchEverything(term)
        guard !Task.isCancelled else { return }
        if kid {
            let local = libraryProfileID == profileID ? FinletTVSearchMatcher.search(term, in: index) : []
            switch result {
            case .success(let server):
                result = .success(FinletTVSearchMatcher.merge(local: local, server: server))
            case .failure where !local.isEmpty:
                // The library answers even when the search call fails.
                result = .success(local)
            case .failure:
                break
            }
        }
        let visible: [MediaItem]
        switch result {
        case .success(let found): visible = store.visibleItems(found)
        case .failure: visible = []
        }
        searchState.finish(
            result,
            visibleResults: visible,
            profileID: profileID,
            requestID: requestID,
            currentProfileID: store.profile?.id,
            term: term
        )
    }
}

// MARK: - Cards

/// A search result: a poster (large for a kid), or a 16:9 still for an
/// episode. Borderless like the Grid's posters, so the system lift sits on
/// the art and the caption stays clean.
struct FinletTVSearchCard: View {
    enum Style { case poster, kidPoster, episode }

    @Environment(\.theme) private var theme
    let item: MediaItem
    let style: Style
    let imageURL: URL?
    let localImageURL: URL?
    let isWatched: Bool
    let action: () -> Void

    private var width: CGFloat {
        switch style {
        case .poster: return 240
        case .kidPoster: return 300
        case .episode: return 420
        }
    }

    private var aspect: CGFloat { style == .episode ? 16.0 / 9.0 : Metrics.posterAspect }

    private var caption: String {
        if style == .episode, let series = item.seriesName { return series }
        return item.name
    }

    private var subCaption: String? {
        switch style {
        case .episode:
            var parts: [String] = []
            if let season = item.parentIndexNumber, let episode = item.indexNumber {
                parts.append("S\(season), E\(episode)")
            }
            parts.append(item.name)
            return parts.joined(separator: " · ")
        case .poster:
            return item.productionYear.map(String.init)
        case .kidPoster:
            return nil
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 24) {
                ItemImageView(
                    remoteURL: imageURL,
                    localURL: localImageURL,
                    seedText: item.seriesName ?? item.name,
                    aspect: aspect,
                    blurHash: item.primaryBlurHash
                )
                .overlay(alignment: .topLeading) {
                    if isWatched {
                        WatchedBadge(size: 30, usesGlassChrome: true).padding(10)
                    }
                }
                .frame(width: width, height: width / aspect)
                .clipShape(RoundedRectangle(cornerRadius: style == .episode ? theme.thumbRadius : theme.posterRadius, style: .continuous))
                .hoverEffect(.highlight)

                VStack(alignment: .leading, spacing: 4) {
                    Text(caption)
                        .font(style == .kidPoster ? .callout.weight(.semibold) : .caption.weight(.semibold))
                        .foregroundStyle(theme.text)
                        .lineLimit(style == .kidPoster ? 1 : 2, reservesSpace: style != .kidPoster)
                    if let subCaption {
                        Text(subCaption)
                            .font(.caption2)
                            .foregroundStyle(theme.dim)
                            .lineLimit(1)
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(style == .episode ? "\(caption), \(item.name)" : item.name)
    }
}

/// A person in grown-up results: a round photo and the name.
struct FinletTVSearchPersonCard: View {
    @Environment(\.theme) private var theme
    let name: String
    let imageURL: URL?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 20) {
                ItemImageView(remoteURL: imageURL, localURL: nil, seedText: name, aspect: 1)
                    .frame(width: 200, height: 200)
                    .clipShape(Circle())
                    // The lift and sheen follow the circle, not a square platter.
                    .contentShape(.hoverEffect, Circle())
                    .hoverEffect(.highlight)
                Text(name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                    .frame(width: 220)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(name)
    }
}

/// A 16:9 picture tile with a name set on it: a kid's franchise or kind of
/// story, readable without reading much.
struct FinletTVSearchTile: View {
    @Environment(\.theme) private var theme
    let title: String
    let imageURL: URL?
    let localImageURL: URL?
    let blurHash: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ItemImageView(
                remoteURL: imageURL,
                localURL: localImageURL,
                seedText: title,
                aspect: 16.0 / 9.0,
                blurHash: blurHash
            )
            .frame(width: 440, height: 440 * 9 / 16)
            .overlay(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    Text(title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(24)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }
}
