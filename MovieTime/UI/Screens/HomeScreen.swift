import SwiftUI

// MARK: - HomeScreen
// The kid's launchpad: greeting, optional offline banner, a featured hero,
// then horizontally scrolling rows built from `store.homeRows`.

struct HomeScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// True once the initial `refreshContent()` kicked off by `.task` has
    /// finished — keeps the empty state from flashing while rows load.
    @State private var initialRefreshDone = false
    /// The empty-state message is read aloud only once per screen instance.
    @State private var spokeEmptyState = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, Metrics.contentPadding)
                    .padding(.top, 30)
                    .padding(.bottom, 8)

                if store.offline {
                    offlineBanner
                        .padding(.horizontal, Metrics.contentPadding)
                        .padding(.top, 10)
                        .padding(.bottom, 8)
                }

                // Offline kid home leads with playable saved shows rather than
                // rows of dimmed posters that only shake "Needs internet".
                if store.offline && !store.profileIsGrownUp && !offlineSavedItems.isEmpty {
                    offlineSavedRow
                        .padding(.top, 10)
                }

                if !store.offline, let hero = heroItem {
                    heroView(hero)
                        .padding(.horizontal, Metrics.contentPadding)
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                }

                // Experimental 3D store entry — only exists once the
                // Experiments toggle is on (and the OS can render it), and
                // never offline (the store streams every poster).
                if store.settings.rentalStoreEnabled && store.rentalStoreAvailable
                    && !store.offline {
                    rentalStoreCard
                        .padding(.horizontal, Metrics.contentPadding)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                }

                if homeIsEmpty {
                    if initialRefreshDone {
                        emptyState
                            .padding(.horizontal, Metrics.contentPadding)
                            .padding(.top, 40)
                    } else {
                        loadingState
                            .padding(.horizontal, Metrics.contentPadding)
                            .padding(.top, 60)
                    }
                }

                // Keyed on kind+title — two rows can share a display title
                // (a library and a genre both named "Space").
                if !(store.offline && !store.profileIsGrownUp) {
                    ForEach(store.homeRows, id: \.key) { row in
                        rowView(row)
                            .padding(.top, 10)
                    }
                }

                Spacer(minLength: 30)
            }
        }
        .background(theme.bg)
        .task {
            await store.refreshContent()
            initialRefreshDone = true
        }
        .refreshable { await store.refreshContent() }
    }

    // MARK: Header

    private var greeting: String {
        theme.copy.greeting(
            name: store.profile?.name,
            hour: Calendar.current.component(.hour, from: Date())
        )
    }

    /// Kid mode: warm greeting + prompt. Grown-up mode: the wordmark, calm.
    private var header: some View {
        HStack(alignment: .center, spacing: 20) {
            if theme.copy.showsGreeting {
                VStack(alignment: .leading, spacing: 8) {
                    // Wraps at large type instead of shrinking.
                    Text(greeting)
                        .font(theme.display(46, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(theme.copy.greetingPrompt)
                        .font(theme.body(17, weight: .semibold))
                        .foregroundColor(theme.dim)
                    #if os(iOS)
                    // Own row under the greeting, so the 46 pt name keeps the
                    // width it had before these circles (≤ 2 lines at 1024 pt).
                    if theme.mode == .kid && !store.profileIsGrownUp {
                        HStack(spacing: 16) {
                            if hasVisibleFavorites {
                                favoritesButton
                            }
                            readAloudButton
                        }
                        .padding(.top, 6)
                    }
                    #endif
                }
            } else {
                BrandLockup(tileSize: 44, wordmarkSize: 30)
            }
            Spacer(minLength: 0)
            if theme.mode == .kid {
                surpriseButton
            }
            if store.profileIsGrownUp || store.offline {
                OnlineStatusButton()
            }
        }
    }

    #if os(iOS)
    private var hasVisibleFavorites: Bool {
        guard let row = store.homeRows.first(where: {
            if case .favorites = $0.kind { return true }
            return false
        }) else { return false }
        return store.visibleItems(row.items).contains { store.favorites.contains($0.id) }
    }

    private var favoritesButton: some View {
        Button {
            speak(theme.copy.favoritesRow)
            store.go(.grid(GridSpec(title: theme.copy.favoritesRow, kind: .favorites)))
        } label: {
            Image(systemName: "heart.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(theme.accent2)
                .frame(width: 64, height: 64)
                .background(Circle().fill(theme.card))
                .contentShape(Circle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(theme.copy.favoritesRow)
        .accessibilityIdentifier("kid-favorites-button")
    }

    private var readAloudButton: some View {
        Button {
            // Device-wide on purpose: each kid has her own iPad.
            store.settings.readAloud.toggle()
            ReadAloud.shared.enabled = store.readAloudActive
            if store.settings.readAloud && store.playerTarget == nil {
                ReadAloud.shared.speak(theme.copy.readAloudSample)
            } else if !store.settings.readAloud {
                ReadAloud.shared.stop()
            }
        } label: {
            Image(systemName: store.settings.readAloud ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 27, weight: .semibold))
                .foregroundColor(store.settings.readAloud ? theme.accent : theme.dim)
                .frame(width: 64, height: 64)
                .background(Circle().fill(theme.card))
                .contentShape(Circle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(store.settings.readAloud ? theme.copy.readAloudOn : theme.copy.readAloudOff)
        .accessibilityIdentifier("kid-readaloud-toggle")
    }
    #endif

    /// Kid-mode random pick — right above the hero, prominent but not
    /// dominating. Debounced in the store (2s) so mashing the die can't
    /// turn into a request storm; works offline via downloads.
    private var surpriseButton: some View {
        PillButton(
            label: theme.copy.surpriseMe,
            icon: "die.face.5.fill",
            style: .primary,
            speaksLabel: false
        ) {
            Task { await store.surpriseMe() }
        }
        .accessibilityIdentifier("home-surprise")
    }

    // MARK: Rental store entry

    private var rentalStoreCard: some View {
        Button {
            store.showRentalStore = true
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "film.stack")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Video Store")
                        .font(theme.body(17, weight: .bold))
                        .foregroundColor(theme.text)
                    Text("Browse the aisles")
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                Spacer(minLength: 12)
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .strokeBorder(theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Video Store")
        .accessibilityIdentifier("home-rental-store")
    }

    // MARK: Offline banner

    private var completedDownloadCount: Int {
        store.downloadsByID.values.filter { $0.phase == .done && !store.isBlocked($0.item) }.count
    }

    private var homeIsEmpty: Bool {
        if store.offline && !store.profileIsGrownUp {
            return offlineSavedItems.isEmpty
        }
        return store.homeRows.isEmpty
    }

    /// Playable saved titles for the offline kid home row — episodes collapse
    /// into one series entry so kids pick by show poster, matching Saved.
    private var offlineSavedItems: [MediaItem] {
        let done = store.downloadsByID.values
            .filter { $0.phase == .done && !store.isBlocked($0.item) }
        var seriesLatest: [String: (name: String, count: Int, date: Date, sample: MediaItem)] = [:]
        var entries: [(date: Date, item: MediaItem)] = []
        for record in done {
            if record.item.type == .episode, let seriesID = record.seriesID ?? record.item.seriesId {
                let prev = seriesLatest[seriesID]
                let name = record.item.seriesName ?? prev?.name ?? "Series"
                let count = (prev?.count ?? 0) + 1
                let date = max(prev?.date ?? .distantPast, record.createdAt)
                seriesLatest[seriesID] = (name, count, date, prev?.sample ?? record.item)
            } else {
                entries.append((record.createdAt, record.item))
            }
        }
        for (seriesID, info) in seriesLatest {
            let series = MediaItem(id: seriesID, name: info.name, type: .series, childCount: info.count)
            entries.append((info.date, series))
        }
        return entries.sorted { $0.date > $1.date }.map(\.item)
    }

    private var offlineSavedRow: some View {
        MediaRow(title: theme.copy.downloadsTitle, items: offlineSavedItems, accent: theme.accent) { item in
            let fallbackEpisodeLocalURL: URL? = {
                if let url = store.localImageURL(for: item) { return url }
                guard item.isSeries else { return nil }
                return store.downloadsByID.values
                    .first { $0.phase == .done && ($0.seriesID ?? $0.item.seriesId) == item.id }
                    .flatMap { store.localImageURL(for: $0.item) }
            }()
            PosterCard(
                item: item,
                imageURL: store.imageURL(for: item, maxWidth: store.cardImageWidth(points: theme.posterWidth)),
                localImageURL: fallbackEpisodeLocalURL,
                resumeFraction: item.isSeries ? nil : store.resumeFraction(for: item.id),
                downloadPhase: .done,
                downloadProgress: 1,
                isDimmed: false,
                isWatched: store.isPlayed(item),
                onTap: {
                    if item.isSeries {
                        open(item)
                    } else {
                        speak(item.name)
                        store.play(item)
                    }
                }
            )
        }
    }

    /// Alert-colored like every other platform's offline banner (DS M8 —
    /// the iPad's was the odd accent-colored one out).
    private var offlineBanner: some View {
        let n = completedDownloadCount
        return HStack(spacing: 14) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 24, weight: .semibold))
                .foregroundColor(Palette.alertSoft)
            VStack(alignment: .leading, spacing: 2) {
                Text(theme.copy.offlineTitle)
                    .font(theme.display(19, weight: .semibold))
                    .foregroundColor(theme.text)
                Text(theme.copy.offlineDetail(count: n))
                    .font(theme.body(15, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            Spacer(minLength: 0)
            PillButton(label: theme.copy.seeSaved) {
                store.switchSection(.downloads)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                .fill(Palette.alert.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                        .strokeBorder(Palette.alert.opacity(0.25), lineWidth: 1)
                )
        )
    }

    // MARK: Loading + empty states

    /// Shown while the very first refresh is still in flight and there is
    /// nothing cached to draw — gentle, no scary blank screen.
    private var loadingState: some View {
        VStack(spacing: 18) {
            ProgressView()
                .scaleEffect(1.6)
                .tint(theme.accent)
            Text(theme.copy.loadingLibrary)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(theme.dim)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
        .accessibilityIdentifier("home-loading")
    }

    private var hasCompletedDownloads: Bool {
        store.downloadsByID.values.contains { $0.phase == .done }
    }

    private var emptyStateMessage: String {
        store.offline ? theme.copy.emptyHomeOfflineTitle : theme.copy.emptyHomeTitle
    }

    private var emptyStateHint: String {
        if store.offline {
            return theme.copy.emptyHomeOfflineHint(hasDownloads: hasCompletedDownloads)
        }
        return theme.copy.emptyHomeHint
    }

    /// Friendly dead-end-buster: big warm icon, one short line, and a big
    /// way forward (Downloads when offline, "Look again" when online).
    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: store.offline ? "wifi.slash" : "sparkles.tv.fill")
                .font(.system(size: 72, weight: .medium))
                .foregroundColor(theme.accent)
                .padding(.bottom, 8)

            Text(emptyStateMessage)
                .font(theme.display(34, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)

            Text(emptyStateHint)
                .font(theme.body(18, weight: .semibold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)

            HStack(spacing: 14) {
                if store.offline {
                    if hasCompletedDownloads {
                        PillButton(label: theme.copy.watchSaved, icon: "arrow.down.circle.fill", style: .primary) {
                            store.switchSection(.downloads)
                        }
                        .accessibilityIdentifier("home-empty-downloads")
                    }
                } else {
                    PillButton(label: "Look again", icon: "arrow.clockwise", style: .primary) {
                        Task { await store.refreshContent() }
                    }
                    .accessibilityIdentifier("home-empty-retry")
                }
            }
            .padding(.top, 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 50)
        .padding(.horizontal, 40)
        .background(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(theme.surface.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                        .strokeBorder(theme.hairline, lineWidth: 1)
                )
        )
        .accessibilityIdentifier("home-empty-state")
        .onAppear {
            guard !spokeEmptyState else { return }
            spokeEmptyState = true
            speak("\(emptyStateMessage). \(emptyStateHint)")
        }
    }

    // MARK: Featured hero

    /// First visible item of the first non-keep-watching row, plus which
    /// row it came from — the source row drops it (iPad 14: the hero
    /// duplicating the first card right below it read as a bug).
    private var heroPick: (rowKey: String, item: MediaItem)? {
        for row in store.homeRows where !row.kind.isActivityRow {
            if let item = store.visibleItems(row.items).first {
                return (row.key, item)
            }
        }
        return nil
    }

    private var heroItem: MediaItem? { heroPick?.item }

    private func heroView(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(theme.copy.heroKicker)
                .font(theme.display(16, weight: .medium))
                .tracking(theme.mode == .kid ? 0.4 : 1.5)
                .foregroundColor(theme.accent)
            Text(item.name)
                .font(theme.display(46, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            if let overview = item.overview, !overview.isEmpty {
                Text(overview)
                    .font(theme.body(17, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(2)
                    .padding(.top, 12)
            }
            HStack(spacing: 14) {
                // speaksLabel: false — the action speaks the item name
                // (more useful than "Play"/"More"); two speaks per tap
                // would clip each other.
                PillButton(label: "Play", icon: "play.fill", style: .primary, speaksLabel: false) {
                    speak(item.name)
                    store.play(item)
                }
                PillButton(label: "More", style: .secondary, speaksLabel: false) {
                    speak(item.name)
                    store.go(.detail(item))
                }
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 48)
        .padding(.vertical, 32)
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .leading)
        .background {
            GeometryReader { geo in
                ZStack {
                    ItemImageView(
                        remoteURL: store.imageURL(for: item, kind: .backdrop, maxWidth: 1200),
                        localURL: store.localImageURL(for: item, kind: .backdrop),
                        seedText: item.name,
                        aspect: geo.size.width / max(geo.size.height, 1),
                        blurHash: item.backdropBlurHash
                    )
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.9), location: 0),
                            .init(color: .black.opacity(0.78), location: 0.4),
                            .init(color: .black.opacity(0.22), location: 0.7),
                            .init(color: .clear, location: 0.88),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            }
        }
        // Token radius (theme.panelRadius) instead of the 24 literal.
        .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 25, y: 20)
    }

    // MARK: Rows

    private func rowAccent(_ row: HomeRow) -> Color {
        switch row.kind {
        case .keepWatching, .nextUp, .recentlyAdded:
            return theme.accent
        case .favorites:
            return theme.accent2
        case .library(let collectionType):
            return Palette.libraryAccent(collectionType: collectionType) ?? theme.accent
        case .tag(let tag):
            return Palette.chipColor(for: tag)
        case .genre(let genre):
            return Palette.chipColor(for: genre)
        }
    }

    /// Whether a row's items render as landscape thumbs (vs portrait posters).
    private func usesThumbs(_ row: HomeRow) -> Bool {
        switch row.kind {
        case .keepWatching, .nextUp: return true
        case .favorites, .recentlyAdded: return false
        case .library(let collectionType): return collectionType == "homevideos"
        case .tag, .genre: return false
        }
    }

    /// Mode-aware display title: Keep/Continue Watching plus the grown-up
    /// de-playfulized tag labels.
    private func rowTitle(_ row: HomeRow) -> String {
        switch row.kind {
        case .keepWatching: return theme.copy.keepWatching
        case .nextUp: return theme.copy.nextUpRow
        case .favorites: return theme.copy.favoritesRow
        case .recentlyAdded: return theme.copy.recentlyAddedRow
        default: return theme.copy.tagLabel(row.title)
        }
    }

    @ViewBuilder
    private func rowView(_ row: HomeRow) -> some View {
        let visible = store.visibleItems(row.items)
        // The hero's source row drops the hero item (it's featured above).
        // Hoisted once — heroPick walks homeRows on every access.
        let hero = heroPick
        let items = (!store.offline && hero?.rowKey == row.key)
            ? visible.filter { $0.id != hero?.item.id }
            : visible
        if items.isEmpty {
            EmptyView()
        } else if usesThumbs(row) {
            MediaRow(title: rowTitle(row), items: items, cardWidth: theme.thumbWidth, accent: rowAccent(row)) { item in
                ThumbCard(
                    item: item,
                    imageURL: store.thumbImageURL(for: item, maxWidth: store.cardImageWidth(points: theme.thumbWidth)),
                    localImageURL: store.localThumbImageURL(for: item),
                    resumeFraction: store.resumeFraction(for: item.id),
                    downloadPhase: store.downloadState(for: item)?.phase,
                    downloadProgress: store.downloadState(for: item)?.progress ?? 0,
                    isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                    isWatched: store.isPlayed(item),
                    showsPlayGlyph: store.profileIsGrownUp || item.type == .episode,
                    playsOnTap: !store.profileIsGrownUp && item.type == .episode,
                    onTap: {
                        if !store.profileIsGrownUp && item.type == .episode {
                            speak(item.name)
                            store.play(item)
                        } else { open(item) }
                    },
                    // Identity-gated: only grown-up PROFILES get
                    // the mark-watched menu; "Grown-up look" grants nothing.
                    onToggleWatched: store.profileIsGrownUp
                        ? { store.setPlayed(item, played: $0) }
                        : nil
                )
            }
        } else {
            MediaRow(title: rowTitle(row), items: items, accent: rowAccent(row)) { item in
                PosterCard(
                    item: item,
                    imageURL: store.imageURL(for: item, maxWidth: store.cardImageWidth(points: theme.posterWidth)),
                    localImageURL: store.localImageURL(for: item),
                    resumeFraction: store.resumeFraction(for: item.id),
                    downloadPhase: store.downloadState(for: item)?.phase,
                    downloadProgress: store.downloadState(for: item)?.progress ?? 0,
                    isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                    isWatched: store.isPlayed(item),
                    onTap: { open(item) },
                    // Identity-gated: only grown-up PROFILES get
                    // the mark-watched menu; "Grown-up look" grants nothing.
                    onToggleWatched: store.profileIsGrownUp
                        ? { store.setPlayed(item, played: $0) }
                        : nil
                )
            }
        }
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
