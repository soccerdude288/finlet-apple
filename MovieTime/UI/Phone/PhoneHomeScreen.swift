import SwiftUI

// MARK: - PhoneHomeScreen
// Home: greeting (kid) or wordmark (grown) + read-aloud toggle
// (kid) + online pill; kid hero card (190, radius 22, Play accent pill +
// More glass pill); then Keep/Continue Watching, library rows, tag rows.
// 16px side padding, 12px gaps; offline shows a friendly banner and rows
// filter to downloads.

struct PhoneHomeScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var initialRefreshDone = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, PhoneMetrics.pad)
                    .padding(.top, 10)
                    .padding(.bottom, 14)

                if store.offline {
                    PhoneOfflineBanner()
                }

                if theme.mode == .kid, !store.offline, let hero = heroItem {
                    heroView(hero)
                        .padding(.horizontal, PhoneMetrics.pad)
                        .padding(.bottom, 10)
                }

                // Kid-mode random pick — right under the hero (or up top when
                // offline hides it); works offline via downloads.
                if theme.mode == .kid {
                    surpriseButton
                        .padding(.horizontal, PhoneMetrics.pad)
                        .padding(.bottom, 18)
                }

                // Experimental 3D store entry — only exists once the
                // Experiments toggle is on (and the OS can render it), and
                // never offline (the store streams every poster).
                if store.settings.rentalStoreEnabled && store.rentalStoreAvailable
                    && !store.offline {
                    rentalStoreCard
                        .padding(.horizontal, PhoneMetrics.pad)
                        .padding(.bottom, 14)
                }

                if store.homeRows.isEmpty {
                    if initialRefreshDone {
                        emptyState
                    } else {
                        loadingState
                    }
                }

                // Keyed on kind+title — two rows can share a display title
                // (a library and a genre both named "Space").
                ForEach(store.homeRows, id: \.key) { row in
                    rowView(row)
                }

                Spacer(minLength: PhoneMetrics.tabBarClearance)
            }
        }
        .background(theme.bg)
        .task {
            await store.refreshContent()
            initialRefreshDone = true
        }
        .refreshable { await store.refreshContent() }
    }

    // MARK: Rental store entry

    private var rentalStoreCard: some View {
        Button {
            store.showRentalStore = true
        } label: {
            HStack(spacing: 13) {
                Image(systemName: "film.stack")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Video Store")
                        .font(theme.body(15, weight: .bold))
                        .foregroundColor(theme.text)
                    Text("Browse the aisles")
                        .font(theme.body(12, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                Spacer(minLength: 10)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Video Store")
        .accessibilityIdentifier("home-rental-store")
    }

    // MARK: Header

    private var greeting: String {
        theme.copy.greeting(
            name: store.profile?.name,
            hour: Calendar.current.component(.hour, from: Date())
        )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            if theme.copy.showsGreeting {
                VStack(alignment: .leading, spacing: 3) {
                    // Wraps at large type instead of shrinking.
                    Text(greeting)
                        .font(theme.display(23, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(theme.copy.greetingPrompt)
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
            } else {
                FinletWordmark(mode: theme.mode, size: 24, color: theme.text)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                if theme.mode == .kid {
                    PhoneReadAloudButton()
                }
                OnlineStatusButton(compact: true)
            }
            .padding(.top, 2)
        }
    }

    // MARK: Hero (kids only)

    /// First visible item of the first non-keep-watching row, plus which
    /// row it came from — the source row drops it (iPhone n2).
    private var heroPick: (rowKey: String, item: MediaItem)? {
        for row in store.homeRows where !row.kind.isActivityRow {
            if let item = store.visibleItems(row.items).first {
                return (row.key, item)
            }
        }
        return nil
    }

    private var heroItem: MediaItem? { heroPick?.item }

    /// Whether the hero card actually renders (kid mode, online).
    private var heroShown: Bool {
        theme.mode == .kid && !store.offline && heroItem != nil
    }

    private func heroView(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(item.name)
                .font(theme.display(22, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(0.5), radius: 5, y: 2)
            HStack(spacing: 8) {
                Button {
                    speak("Play \(item.name)")
                    store.play(item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text("Play")
                            .font(theme.display(14, weight: .semibold))
                    }
                    .foregroundColor(Brand.inkOnAccent)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(theme.accent))
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("hero-play")

                Button {
                    speak(item.name)
                    store.go(.detail(item))
                } label: {
                    Text("More")
                        .font(theme.display(14, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                }
                .buttonStyle(CardPressStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .bottomLeading)
        .background {
            GeometryReader { geo in
                ZStack {
                    ItemImageView(
                        remoteURL: store.imageURL(for: item, kind: .backdrop, maxWidth: 900),
                        localURL: store.localImageURL(for: item, kind: .backdrop),
                        seedText: item.name,
                        aspect: geo.size.width / max(geo.size.height, 1),
                        blurHash: item.backdropBlurHash
                    )
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.62), location: 0),
                            .init(color: .clear, location: 0.65),
                        ],
                        startPoint: .bottom,
                        endPoint: .top
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous))
        .shadow(color: .black.opacity(0.4), radius: 17, y: 10)
    }

    // MARK: Surprise me (kids)

    /// Debounced in the store (2s) so mashing the die can't storm the server.
    private var surpriseButton: some View {
        Button {
            Task { await store.surpriseMe() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "die.face.5.fill")
                    .font(.system(size: 15, weight: .bold))
                Text(theme.copy.surpriseMe)
                    .font(theme.display(15, weight: .semibold))
            }
            .foregroundColor(theme.text)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(Capsule().fill(theme.surface))
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(theme.copy.surpriseMe)
        .accessibilityIdentifier("home-surprise")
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

    private func usesThumbs(_ row: HomeRow) -> Bool {
        switch row.kind {
        case .keepWatching, .nextUp: return true
        case .favorites, .recentlyAdded: return false
        case .library(let collectionType): return collectionType == "homevideos"
        case .tag, .genre: return false
        }
    }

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
        let items = (heroShown && hero?.rowKey == row.key)
            ? visible.filter { $0.id != hero?.item.id }
            : visible
        if items.isEmpty {
            EmptyView()
        } else if usesThumbs(row) {
            PhoneMediaRow(title: rowTitle(row), items: items, accent: rowAccent(row)) { item in
                PhoneThumbCard(item: item, episode: item.type == .episode) {
                    open(item)
                }
            }
        } else {
            PhoneMediaRow(title: rowTitle(row), items: items, accent: rowAccent(row)) { item in
                PhonePosterCard(item: item) {
                    open(item)
                }
            }
        }
    }

    private func open(_ item: MediaItem) {
        speak(item.name)
        // Episodes and home videos play directly; everything else opens detail.
        if item.type == .episode || item.type == .video {
            store.play(item)
        } else {
            store.go(.detail(item))
        }
    }

    // MARK: Loading + empty states

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .scaleEffect(1.3)
                .tint(theme.accent)
            Text(theme.copy.loadingLibrary)
                .font(theme.display(17, weight: .semibold))
                .foregroundColor(theme.dim)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
        .accessibilityIdentifier("home-loading")
    }

    private var hasCompletedDownloads: Bool {
        store.downloadsByID.values.contains { $0.phase == .done }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: store.offline ? "wifi.slash" : "sparkles.tv.fill")
                .font(.system(size: 44, weight: .medium))
                .foregroundColor(theme.accent)
                .padding(.bottom, 6)
            Text(store.offline ? theme.copy.emptyHomeOfflineTitle : theme.copy.emptyHomeTitle)
                .font(theme.display(20, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)
            Text(store.offline
                ? theme.copy.emptyHomeOfflineHint(hasDownloads: hasCompletedDownloads)
                : theme.copy.emptyHomeHint)
                .font(theme.body(13.5, weight: .semibold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)

            if store.offline {
                if hasCompletedDownloads {
                    PillButton(label: theme.copy.watchSaved, icon: "arrow.down.circle.fill") {
                        store.switchSection(.downloads)
                    }
                    .padding(.top, 10)
                }
            } else {
                PillButton(label: "Look again", icon: "arrow.clockwise") {
                    Task { await store.refreshContent() }
                }
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
        .background(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(theme.surface.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                        .strokeBorder(theme.hairline, lineWidth: 1)
                )
        )
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.top, 24)
        .accessibilityIdentifier("home-empty-state")
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}
