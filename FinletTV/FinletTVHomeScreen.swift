import SwiftUI

enum FinletTVHomeFocus: Hashable {
    case heroPlay
    case heroMoreInfo
    case heroSurprise
    case tryAgain
    case changeServer
}

/// Timing for Home's focus claims (hero Play at launch, Try Again on the
/// unreachable panel): the first try one runloop turn after the target
/// appears, then a few more while the focus engine settles.
enum FinletTVHomeFocusClaim {
    static let attemptDelays: [Duration] = [
        .milliseconds(150), .milliseconds(250), .milliseconds(400), .milliseconds(700), .milliseconds(1000),
    ]
}

/// Pure presentation for Home's empty / failed / content branches — unit-tested
/// so empty-online failure cannot silently render as "No titles yet".
enum FinletTVHomePresentation: Equatable {
    case loading
    case failed
    case empty
    case content

    static func resolve(
        initialRefreshDone: Bool,
        rowsEmpty: Bool,
        refreshFailed: Bool
    ) -> FinletTVHomePresentation {
        if !initialRefreshDone && rowsEmpty { return .loading }
        if rowsEmpty { return refreshFailed ? .failed : .empty }
        return .content
    }

    /// Preferred focus target when a retry control is on screen.
    static func preferredFocus(
        presentation: FinletTVHomePresentation,
        showsRetry: Bool,
        hasHero: Bool
    ) -> FinletTVHomeFocus? {
        switch presentation {
        case .failed: return .tryAgain
        case .empty: return showsRetry ? .tryAgain : nil
        case .content: return hasHero ? .heroPlay : nil
        case .loading: return nil
        }
    }
}

struct FinletTVHomeRefreshState {
    private var newestRequestID = 0
    private(set) var initialRefreshDone = false
    private(set) var refreshFailed = false

    mutating func begin() -> Int {
        newestRequestID += 1
        refreshFailed = false
        return newestRequestID
    }

    mutating func finish(requestID: Int, serverAnswered: Bool) {
        guard requestID == newestRequestID else { return }
        initialRefreshDone = true
        refreshFailed = !serverAnswered
    }
}

/// Home's lead is chosen only after the active profile's content policy has
/// removed titles the viewer cannot see. A fresh profile still gets a lead.
struct FinletTVHomeFeature {
    let item: MediaItem
    let rowKey: String

    static func pick(rows: [HomeRow], visible: ([MediaItem]) -> [MediaItem]) -> Self? {
        let preferred: [RowKind] = [.keepWatching, .nextUp, .recentlyAdded]
        for kind in preferred {
            if let row = rows.first(where: { $0.kind == kind }),
               let item = visible(row.items).first {
                return Self(item: item, rowKey: row.key)
            }
        }
        for row in rows {
            if let item = visible(row.items).first {
                return Self(item: item, rowKey: row.key)
            }
        }
        return nil
    }
}

struct FinletTVHomeScreen: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme
    @FocusState private var focusedItemID: String?
    @FocusState private var homeFocus: FinletTVHomeFocus?

    @State private var refreshState = FinletTVHomeRefreshState()
    /// Grown-up Collections row; nil until fetched.
    @State private var collections: [AppStore.HomeCollection]?
    @State private var showsChangeServerGate = false
    /// The card that started playback, so closing the player lands back on
    /// it rather than wherever the hero's default focus points.
    @State private var playedFromCardID: String?
    /// Home takes focus from the tab pill once per launch, on the
    /// first paint of real content. Static so a tab round trip never steals
    /// focus back from the tab bar later.
    private static var didClaimLaunchFocus = false

    private var presentation: FinletTVHomePresentation {
        FinletTVHomePresentation.resolve(
            initialRefreshDone: refreshState.initialRefreshDone,
            rowsEmpty: !store.homeRows.contains { !store.visibleItems($0.items).isEmpty },
            refreshFailed: refreshState.refreshFailed
        )
    }

    var body: some View {
        Group {
            switch presentation {
            case .loading: loadingState
            case .failed: unreachableState
            case .empty:
                if store.offline { unreachableState } else { emptyState }
            case .content: homeContent
            }
        }
        .task {
            await refresh()
        }
        .task(id: prefetchKey) { prefetchArtwork() }
        // Collections load once the shelves are up and the server answers,
        // never ahead of them (the row sits below the fold). Keyed so a
        // profile switch or coming back online fetches again; members are
        // cached, so a repeat is cheap.
        .task(id: collectionsKey) { await refreshCollections() }
        #if DEBUG
        // Perf breadcrumb only: the id walks `homeRows` on
        // every body pass and the task awaits the art, so the whole modifier
        // stays out of tester builds, not just the mark it emits.
        .task(id: firstShelfArtKey) { await watchFirstShelfArt() }
        .task(id: heroItem?.id) { await watchHeroArt() }
        #endif
        .onChange(of: presentation) { _, newValue in
            if newValue == .content {
                FinletTVPerf.mark("home.structure")
            }
            claimLaunchFocusIfNeeded()
        }
        .fullScreenCover(isPresented: $showsChangeServerGate) {
            FinletTVParentGate(
                method: .pinOrMath,
                reason: "change servers",
                onProved: {
                    showsChangeServerGate = false
                    store.beginAddServer()
                },
                chrome: .overlay(onCancel: { showsChangeServerGate = false })
            )
        }
        .onChange(of: store.playerTarget == nil) { _, closed in
            if closed { restoreFocusAfterPlayer() }
        }
        .onChange(of: navigation.homePath.count) { oldCount, newCount in
            // Returning to Home itself: put focus back on the card that
            // opened the stack. Only on a pop that lands on Home — a pop
            // from Detail B to Detail A would otherwise pull focus onto a
            // Home card hidden under the stack.
            if newCount < oldCount, newCount == 0, let id = navigation.focusRestoreID {
                focusedItemID = id
            }
        }
        .background(theme.bg.ignoresSafeArea())
    }

    // MARK: Content

    private var homeContent: some View {
        ScrollView {
            // Hero outside LazyVStack so it exists for the focus engine on
            // first paint (LazyVStack deferred it; TabView kept the tab pill).
            VStack(alignment: .leading, spacing: 0) {
                if !featured.isEmpty {
                    FinletTVHeroView(
                        items: featured,
                        showSurpriseMe: !store.profileIsGrownUp,
                        focus: $homeFocus
                    )
                } else {
                    // No hero: keep the first shelf clear of the tab bar.
                    Color.clear.frame(height: 150)
                }

                if refreshState.refreshFailed {
                    refreshFailedBanner
                        .padding(.bottom, 12)
                }

                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(store.homeRows.enumerated()), id: \.element.key) { index, row in
                        rowView(row)
                            .onAppear { prefetchRowAhead(of: index) }
                        if index == 0 && showStoreEntry {
                            FinletTVRentalStoreHomeCard { store.showRentalStore = true }
                                .padding(.horizontal, 80)
                        }
                        if index == collectionsRowAnchor {
                            collectionsRow
                        }
                    }
                }
            }
            .padding(.bottom, 48)
            // Prefer the hero cohort when Down enters this stack from the tab bar.
            .focusSection()
        }
        // Full bleed: the billboard runs under the tab bar and past the TV
        // safe-area inset, as on Detail. Shelves keep their own 80 pt inset.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .ignoresSafeArea(edges: [.top, .horizontal])
        // `.automatic` ignores user Down from the tab pill.
        .defaultFocus($homeFocus, .heroPlay, priority: .userInitiated)
        .onAppear {
            FinletTVPerf.mark("home.structure")
            claimLaunchFocusIfNeeded()
        }
    }

    /// On the first content paint of this launch, move focus from the
    /// tab pill to the hero's Play. Once only, and only when Home is the
    /// screen on show.
    private func claimLaunchFocusIfNeeded() {
        guard !Self.didClaimLaunchFocus,
              presentation == .content,
              !featured.isEmpty,
              navigation.selection == .home,
              navigation.homePath.isEmpty else { return }
        Self.didClaimLaunchFocus = true
        claimFocus(.heroPlay)
    }

    /// Moves focus from the tab pill to `target`, retrying briefly. A
    /// single attempt can land before the focus engine is ready: during the
    /// launch transition, or when the target is momentarily disabled. tvOS
    /// then settles on the tab pill. That happened with the unreachable
    /// panel, which can appear within milliseconds of launch. It stops once
    /// focus is anywhere in Home's own controls or Home is no longer the
    /// screen on show.
    private func claimFocus(_ target: FinletTVHomeFocus) {
        Task { @MainActor in
            for delay in FinletTVHomeFocusClaim.attemptDelays {
                try? await Task.sleep(for: delay)
                guard navigation.selection == .home, navigation.homePath.isEmpty,
                      homeFocus == nil else { return }
                homeFocus = target
            }
        }
    }

    private var refreshFailedBanner: some View {
        // One row while the label fits beside the button; stacked once
        // larger text would crowd them.
        ViewThatFits(in: .horizontal) {
            HStack {
                refreshFailedLabel
                Spacer(minLength: 12)
                refreshFailedButton
            }
            VStack(alignment: .leading, spacing: 16) {
                refreshFailedLabel
                refreshFailedButton
            }
        }
        .padding(.horizontal, 80)
        .focusSection()
    }

    private var refreshFailedLabel: some View {
        Label(FinletTVUnreachableCopy.bannerTitle(serverName: store.activeServer?.name), systemImage: "wifi.exclamationmark")
            .font(.title3)
            .foregroundStyle(theme.dim)
            .lineLimit(3)
    }

    private var refreshFailedButton: some View {
        Button(FinletTVUnreachableCopy.tryAgain) { Task { await retry() } }
            .buttonStyle(.bordered)
    }

    private var loadingState: some View {
        VStack(spacing: 28) {
            ProgressView()
                .controlSize(.large)
            // Redacted shelf placeholders so the first paint isn't a blank void.
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 18) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.card)
                        .frame(width: 220, height: 28)
                        .padding(.horizontal, 48)
                    HStack(spacing: 36) {
                        ForEach(0..<5, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(theme.card)
                                .frame(width: theme.posterWidth, height: theme.posterWidth * 1.5)
                        }
                    }
                    .padding(.horizontal, 48)
                }
                .redacted(reason: .placeholder)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 48)
    }

    /// The server didn't answer (offline, or a refresh that never
    /// heard back) and there is nothing cached to show. Names the server,
    /// says what to check, and offers the two ways out. Focus lands on
    /// Try Again.
    private var unreachableState: some View {
        ContentUnavailableView {
            Label(
                FinletTVUnreachableCopy.title(serverName: store.activeServer?.name),
                systemImage: "wifi.exclamationmark"
            )
        } description: {
            Text(FinletTVUnreachableCopy.hint(
                address: FinletTVUnreachableCopy.addressText(store.activeServer),
                hasDownloads: hasCompletedDownloads
            ))
        } actions: {
            Button {
                Task { await retry() }
            } label: {
                if store.isCheckingConnection {
                    Label(FinletTVUnreachableCopy.checking, systemImage: "arrow.clockwise")
                } else {
                    Label(FinletTVUnreachableCopy.tryAgain, systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isCheckingConnection)
            .focused($homeFocus, equals: .tryAgain)
            .accessibilityIdentifier("home-try-again")

            Button {
                changeServer()
            } label: {
                Label(FinletTVUnreachableCopy.changeServer, systemImage: "externaldrive.badge.wifi")
            }
            .buttonStyle(.bordered)
            .focused($homeFocus, equals: .changeServer)
            .accessibilityIdentifier("home-change-server")

            if hasCompletedDownloads {
                Button(theme.copy.watchSaved) { navigation.selection = .saved }
                    .buttonStyle(.bordered)
            }
        }
        .focusSection()
        .defaultFocus($homeFocus, .tryAgain, priority: .userInitiated)
        .onAppear { claimRetryFocus() }
        // Try Again is disabled while a recheck runs, so focus can't rest
        // on it then; offer it again once the check ends.
        .onChange(of: store.isCheckingConnection) { _, checking in
            if !checking { claimRetryFocus() }
        }
    }

    /// The unreachable panel takes focus from the tab pill so one Select
    /// retries.
    private func claimRetryFocus() {
        guard navigation.selection == .home, navigation.homePath.isEmpty else { return }
        claimFocus(.tryAgain)
    }

    /// Re-probes the server's addresses when offline (a plain refresh only
    /// reloads the cache then), then refreshes Home.
    private func retry() async {
        if store.offline {
            await store.recheckConnection()
        }
        await refresh()
    }

    /// Grown-ups go straight to server setup, as Settings does. A kid
    /// profile proves a parent first (`changeServerNeedsGate`'s rule).
    private func changeServer() {
        if store.profileIsGrownUp || !store.changeServerNeedsGate {
            store.beginAddServer()
        } else {
            showsChangeServerGate = true
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(theme.copy.emptyHomeTitle, systemImage: "popcorn")
        } description: {
            Text(theme.copy.emptyHomeHint)
        } actions: {
            Button(theme.copy.tryAgain) { Task { await refresh() } }
                .buttonStyle(.borderedProminent)
                .focused($homeFocus, equals: .tryAgain)
            Button("Browse Library") { navigation.selection = .browse }
                .buttonStyle(.bordered)
            Button("Search") { navigation.selection = .search }
                .buttonStyle(.bordered)
        }
        .focusSection()
        .defaultFocus($homeFocus, .tryAgain, priority: .userInitiated)
    }

    private var hasCompletedDownloads: Bool {
        store.downloadsByID.values.contains { $0.phase == .done }
    }

    private var showStoreEntry: Bool {
        FinletTVRentalStoreChrome.showHomeEntry(
            enabled: store.settings.rentalStoreEnabled,
            available: store.rentalStoreAvailable,
            offline: store.offline
        )
    }

    // MARK: Hero

    /// The billboard's titles: picked through `visibleItems`, so a kid only
    /// ever gets a kid-safe hero, and stable for the day.
    private var featured: [MediaItem] {
        FinletTVHomeFeatured.titles(
            rows: store.homeRows,
            visible: store.visibleItems,
            isUnstarted: isUnstarted,
            seed: FinletTVHomeFeatured.daySeed(profileID: store.profile?.id)
        )
    }

    private func isUnstarted(_ item: MediaItem) -> Bool {
        guard !store.isPlayed(item), (store.resumeFraction(for: item.id) ?? 0) <= 0 else { return false }
        let data = item.userData
        return (data?.playbackPositionTicks ?? 0) <= 0 && (data?.playedPercentage ?? 0) <= 0
    }

    private var heroItem: MediaItem? { featured.first }

    // MARK: Rows

    @ViewBuilder private func rowView(_ row: HomeRow) -> some View {
        let items = rowItems(row)
        if items.isEmpty {
            EmptyView()
        } else if usesThumbs(row) {
            FinletTVRow(title: rowTitle(row), items: items, cardWidth: theme.thumbWidth) { item in
                let plays = row.kind == .keepWatching || row.kind == .nextUp
                FinletTVThumbShelfCard(
                    item: item,
                    imageURL: store.thumbImageURL(for: item),
                    localImageURL: store.localThumbImageURL(for: item),
                    resumeFraction: store.resumeFraction(for: item.id),
                    isWatched: store.isPlayed(item),
                    isNew: store.showsNewBadge(item),
                    isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                    onTap: { plays ? play(item) : open(item) },
                    onPlay: { play(item) },
                    menu: cardMenu(item, row: row)
                )
                .focused($focusedItemID, equals: item.id)
                .accessibilityIdentifier("home-thumb-\(item.id)")
            }
        } else {
            FinletTVRow(title: rowTitle(row), items: items) { item in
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
                    usesDynamicTypeCaption: true,
                    onTap: { open(item) },
                    onToggleWatched: nil
                )
                .buttonStyle(.card)
                .onPlayPauseCommand { play(item) }
                .modifier(cardMenu(item, row: row))
                .focused($focusedItemID, equals: item.id)
                .accessibilityIdentifier("home-poster-\(item.id)")
            }
        }
    }

    private func cardMenu(_ item: MediaItem, row: HomeRow) -> FinletTVHomeCardMenu {
        FinletTVHomeCardMenu(
            item: item,
            actions: .resolve(
                item: item,
                rowKind: row.kind,
                isPlayed: store.isPlayed(item),
                resumeFraction: store.resumeFraction(for: item.id),
                canEditWatchState: store.canEditWatchState,
                offline: store.offline,
                showBlocked: item.seriesId.map(store.finletTVIsShowBlocked) ?? true
            ),
            onGoToShow: {
                guard let seriesID = item.seriesId, !store.finletTVIsShowBlocked(seriesID) else { return }
                navigation.openDetail(itemID: seriesID, rememberingFocus: true)
            },
            onPlayFromBeginning: {
                playedFromCardID = item.id
                store.playFromBeginning(item)
            },
            onSetWatched: { store.setPlayed(item, played: $0) },
            onRemove: { Task { await store.removeFromContinueWatching(item) } }
        )
    }

    // MARK: Collections

    /// After the third shelf, or the last one when there are fewer.
    private var collectionsRowAnchor: Int {
        min(2, max(0, store.homeRows.count - 1))
    }

    @ViewBuilder private var collectionsRow: some View {
        if store.profileIsGrownUp, let collections, !collections.isEmpty {
            FinletTVRow(title: "Collections", items: collections.map(\.collection)) { set in
                let count = collections.first { $0.id == set.id }?.visibleMembers.count ?? 0
                PosterCard(
                    item: set,
                    imageURL: store.imageURL(for: set),
                    localImageURL: store.localImageURL(for: set),
                    resumeFraction: nil,
                    downloadPhase: nil,
                    downloadProgress: 0,
                    isDimmed: false,
                    isWatched: false,
                    isNew: false,
                    usesDynamicTypeCaption: true,
                    onTap: { open(set) },
                    onToggleWatched: nil
                )
                .buttonStyle(.card)
                .focused($focusedItemID, equals: set.id)
                .accessibilityValue("\(count) titles")
                .accessibilityIdentifier("home-collection-\(set.id)")
            }
        }
    }

    private var collectionsKey: String {
        "\(store.profile?.id ?? "-")|\(store.profileIsGrownUp)|\(store.offline)|\(presentation == .content)"
    }

    private func refreshCollections() async {
        guard store.profileIsGrownUp, !store.offline, presentation == .content else { return }
        let fetched = await store.fetchHomeCollections()
        if let fetched { collections = fetched }
    }

    /// Every visible title in the row, in the server's order. The billboard
    /// rotates through several titles now, so nothing is pulled out of a
    /// shelf for it; the picker avoids leading with a row's first card.
    private func rowItems(_ row: HomeRow) -> [MediaItem] {
        store.visibleItems(row.items)
    }

    private func usesThumbs(_ row: HomeRow) -> Bool {
        switch row.kind {
        case .keepWatching, .nextUp: return true
        case .favorites, .recentlyAdded, .tag, .genre: return false
        case .library(let collectionType): return collectionType == "homevideos"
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

    private func play(_ item: MediaItem) {
        playedFromCardID = item.id
        store.play(item)
    }

    /// Player closed: put focus back on the card that started it. The
    /// hero's featured titles and Keep Watching both change when playback
    /// reports progress, so the focus engine's own memory loses the card.
    private func restoreFocusAfterPlayer() {
        guard let id = playedFromCardID else { return }
        playedFromCardID = nil
        guard navigation.selection == .home, navigation.homePath.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            focusedItemID = id
        }
    }

    private func open(_ item: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(item.name) }
        navigation.openDetail(itemID: item.id, rememberingFocus: true)
    }

    // MARK: Prefetch — current row + one ahead

    private var prefetchKey: String {
        store.homeRows.map { row in
            "\(row.key):\(row.items.count):\(row.items.first?.id ?? "")"
        }.joined(separator: "|")
    }

    #if DEBUG
    /// First visible shelf thumb (or poster) URL.
    /// Shared Inflight with ItemImageView so this
    /// await is the same bytes the card paints. DEBUG-only with the
    /// `.task` above: it exists to time `home.firstArt`, nothing else.
    private var firstShelfArtKey: String {
        firstShelfArtURL?.absoluteString ?? ""
    }

    private var firstShelfArtURL: URL? {
        for row in store.homeRows {
            let items = rowItems(row)
            guard let item = items.first else { continue }
            if usesThumbs(row) {
                if store.localThumbImageURL(for: item) != nil { return nil }
                return store.thumbImageURL(for: item)
            }
            if store.localImageURL(for: item) != nil { return nil }
            return store.imageURL(for: item)
        }
        return nil
    }

    /// `home.heroArt`: the lead billboard backdrop at full TV resolution.
    private func watchHeroArt() async {
        guard let hero = heroItem,
              FinletTVHeroView.heroLocalURL(for: hero, store: store) == nil,
              let url = FinletTVHeroView.heroRemoteURL(
                  for: hero, store: store, maxWidth: FinletTVHeroView.heroPixelWidth
              ) else { return }
        if await ImageLoader.shared.image(from: url) != nil {
            FinletTVPerf.mark("home.heroArt")
        }
    }

    private func watchFirstShelfArt() async {
        guard let url = firstShelfArtURL else { return }
        if await ImageLoader.shared.image(from: url) != nil {
            FinletTVPerf.mark("home.firstArt")
        }
    }
    #endif

    private func prefetchArtwork() {
        guard !store.offline else { return }
        if let hero = heroItem {
            ImageLoader.shared.prefetch(FinletTVHeroView.prefetchURLs(for: hero, store: store))
        }
        prefetchRows(from: 0, count: 2)
    }

    private func prefetchRowAhead(of index: Int) {
        guard !store.offline else { return }
        prefetchRows(from: index, count: 2)
    }

    private func prefetchRows(from start: Int, count: Int) {
        let end = min(store.homeRows.count, start + count)
        guard start < end else { return }
        var urls: [URL] = []
        for index in start..<end {
            let row = store.homeRows[index]
            let items = store.visibleItems(row.items)
            let slice = index == start ? items : Array(items.prefix(8))
            for item in slice {
                let hasLocal = usesThumbs(row)
                    ? store.localThumbImageURL(for: item) != nil
                    : store.localImageURL(for: item) != nil
                guard !hasLocal else { continue }
                if let url = usesThumbs(row)
                    ? store.thumbImageURL(for: item)
                    : store.imageURL(for: item) {
                    urls.append(url)
                }
            }
        }
        ImageLoader.shared.prefetch(urls)
    }

    private func refresh() async {
        let requestID = refreshState.begin()
        await store.refreshContent()
        // refreshContent keeps cache when the server is mute; surface that as
        // a retryable failure instead of a silent empty / stale Home.
        refreshState.finish(requestID: requestID, serverAnswered: store.lastRefreshServerAnswered)
    }
}
