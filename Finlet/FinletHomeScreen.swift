import SwiftUI

/// Whether Home's skeleton has ended. Pure so the first-sign-in and
/// profile-switch rules are testable: the session's own refresh fills
/// `homeRows`; Home never starts a second one.
struct FinletHomeLoadGate: Equatable {
    private(set) var done: Bool

    init(hasRows: Bool) { done = hasRows }

    /// A different profile starts over: its rows are not loaded yet unless
    /// they came from cache.
    mutating func profileChanged(hasRows: Bool) { done = hasRows }

    /// Rows landing end the skeleton. The empty publish that `loadUserState`
    /// makes on a profile switch is not a landing.
    mutating func rowsPublished(isEmpty: Bool) { if !isEmpty { done = true } }

    /// Backstop for a refresh that legitimately yields no rows.
    mutating func settle() { done = true }
}

struct FinletHomeScreen: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var nav: FinletNavigation
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// False until Home has seen one refresh land (or had rows from the
    /// start). Until then an empty `homeRows` means "still arriving", not
    /// "nothing here" — the old screen showed the empty state for the whole
    /// first fetch of a fresh sign-in, then swapped everything in at once.
    @State private var loadGate = FinletHomeLoadGate(hasRows: false)
    private var initialLoadDone: Bool { loadGate.done }

    /// Size class, not idiom — same routing as `ShellLayout.resolve` and
    /// `FinletMediaRow`, so a compact iPad window gets phone spacing.
    private var isCompact: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    private var sidePadding: CGFloat { isCompact ? 16 : Metrics.contentPadding }

    /// The featured title, chosen from what this profile may see — see
    /// `FinletHomeFeature.pick`.
    private var feature: FinletHomeFeature? {
        FinletHomeFeature.pick(rows: store.homeRows, visible: store.visibleItems)
    }

    /// Whether ANY row survives the filter. A kid whose every row is above
    /// their rating has rows and nothing to draw; that is the empty state,
    /// not a blank scroll view.
    private var hasVisibleContent: Bool {
        store.homeRows.contains { !store.visibleItems($0.items).isEmpty }
    }

    var body: some View {
        Group {
            if hasVisibleContent {
                content
            } else if !initialLoadDone && !store.offline {
                FinletHomeSkeleton(isCompact: isCompact)
            } else {
                homeEmptyState
            }
        }
        .animation(.easeOut(duration: 0.25), value: hasVisibleContent)
        .refreshable { await store.refreshFromUser() }
        // The session fetches Home itself on entry (`authenticate` /
        // `selectProfileWithStoredToken` await `refreshContent()`), so Home
        // starts no refresh of its own: a second one raced the first and
        // doubled the fan-out. The skeleton ends when rows land; the wait
        // below only backstops a refresh that returns nothing at all. Keyed
        // on the profile so a switch gets a fresh skeleton, not the previous
        // profile's "done".
        .task(id: store.profile?.id) {
            loadGate.profileChanged(hasRows: !store.homeRows.isEmpty)
            guard !loadGate.done else { return }
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            loadGate.settle()
        }
        .onReceive(store.$homeRows.dropFirst()) { rows in
            loadGate.rowsPublished(isEmpty: rows.isEmpty)
        }
        // Warm the artwork for rows the user has not scrolled to yet.
        //
        // The cards live in a LazyVStack of LazyHStacks, so without this the
        // FIRST sight of every poster is the moment it scrolls into view —
        // blurhash, then a quarter-second fade. That is the "lazy loading"
        // being felt: correct behaviour, visible at exactly the wrong time.
        //
        // Keyed on the row identities rather than run once, so a pull to
        // refresh or a profile switch re-warms what actually changed.
        .task(id: prefetchKey) { prefetchArtwork() }
        // The one remove-download dialog for every card menu on the screen.
        .finletCardRemovalHost()
    }

    // The active profile no longer sits in this screen's title bar:
    // it crowded the native bar, and who-is-watching is a
    // Settings matter. Settings shows it above the grown-up gate — see
    // `FinletSettingsScreen.lockedContent`.

    private var content: some View {
        ScrollView {
            // Tighter between rows on a phone: in grown-up mode each
            // card carries a caption block underneath, so the gap a
            // reader sees is this spacing PLUS two lines of text.
            // 28 was tuned against the iPad's in-art titles.
            LazyVStack(alignment: .leading, spacing: isCompact ? 24 : 32) {
                if let feature {
                    FinletHomeHero(
                        feature: feature,
                        resumeFraction: store.resumeFraction(for: feature.item.id),
                        isCompact: isCompact,
                        onPlay: { play(feature.item) },
                        onDetails: { open(feature.item, rowKey: FinletHomeFeature.zoomRowKey) }
                    )
                    .padding(.horizontal, sidePadding)
                }

                FinletRentalStoreEntry()
                    .padding(.horizontal, sidePadding)

                ForEach(store.homeRows, id: \.key) { row in
                    rowView(row)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .finletSteadyHeader()
    }

    // MARK: Prefetch

    /// Changes when the rows do — new row set, reordered, or different items
    /// in the same rows.
    private var prefetchKey: String {
        store.homeRows.map { row in
            "\(row.key):\(row.items.count):\(row.items.first?.id ?? "")"
        }.joined(separator: "|")
    }

    /// The feature first, then the first two rows in full, a screen's worth
    /// of every row after.
    ///
    /// Not a flat cap: row 0 is what the user is looking at while the rest of
    /// Home is still arriving, and row 7 is somewhere they may never go. A
    /// uniform budget spends the same bytes in the wrong places.
    ///
    /// `visibleItems` first, as everywhere else — prefetching artwork for a
    /// title this profile may not see would fetch it, cache it, and put it on
    /// no screen, which is wasted bytes rather than a leak, but the rule is
    /// the rule and the filter is one call.
    private func prefetchArtwork() {
        guard !store.offline else { return }
        var urls: [URL] = []
        if let feature, FinletHomeHero.localArtURL(for: feature.item, store: store) == nil {
            if let url = FinletHomeHero.remoteArtURL(for: feature.item, store: store) {
                urls.append(url)
            }
            if let logo = FinletHomeHero.logoURL(for: feature.item, store: store) {
                urls.append(logo)
            }
        }
        for (index, row) in store.homeRows.enumerated() {
            let items = store.visibleItems(row.items)
            let slice = index < 2 ? items : Array(items.prefix(8))
            for item in slice {
                // Already saved for offline: the local file wins in
                // ItemImageView, so the remote bytes would never be shown.
                let hasLocal = usesThumbs(row)
                    ? store.localThumbImageURL(for: item) != nil
                    : store.localImageURL(for: item) != nil
                guard !hasLocal else { continue }
                let url = usesThumbs(row)
                    ? store.thumbImageURL(for: item)
                    : store.imageURL(for: item)
                if let url { urls.append(url) }
            }
        }
        ImageLoader.shared.prefetch(urls)
    }

    // MARK: Rows

    /// `visibleItems` is the rating filter — a row must never be drawn from
    /// `row.items` directly, or a kid sees what a parent excluded. The
    /// featured title is then lifted out of the row it came from, so the
    /// first thing under the hero is not the hero again.
    @ViewBuilder private func rowView(_ row: HomeRow) -> some View {
        let items = FinletHomeFeature.rowItems(row, visible: store.visibleItems, feature: feature)
        if items.isEmpty {
            EmptyView()
        } else if usesThumbs(row) {
            FinletMediaRow(
                title: rowTitle(row),
                items: items,
                cardWidth: theme.thumbWidth
            ) { item in
                ThumbCard(
                    item: item,
                    imageURL: store.thumbImageURL(for: item),
                    localImageURL: store.localThumbImageURL(for: item),
                    resumeFraction: store.resumeFraction(for: item.id),
                    downloadPhase: store.downloadState(for: item)?.phase,
                    downloadProgress: store.downloadState(for: item)?.progress ?? 0,
                    isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                    isWatched: store.isPlayed(item),
                    isNew: store.showsNewBadge(item),
                    usesDynamicTypeCaption: true,
                    usesGlassChrome: false,
                    onTap: { open(item, rowKey: row.key) },
                    onPlay: { play(item) },
                    showsPlayGlyphWithoutAction: false,
                    // Watched lives in finletCardContextMenu below; nil here so
                    // Cards.swift's single-verb menu does not stack with it.
                    onToggleWatched: nil
                )
                .finletCardContextMenu(item: item, isDimmed: store.offline && store.downloadState(for: item)?.phase != .done)
                .finletZoomSource(
                    id: FinletRoute.zoomSourceID(itemID: item.id, rowKey: row.key),
                    cornerRadius: theme.thumbRadius
                )
            }
        } else {
            FinletMediaRow(
                title: rowTitle(row),
                items: items
            ) { item in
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
                    usesGlassChrome: false,
                    onTap: { open(item, rowKey: row.key) },
                    // Watched lives in finletCardContextMenu below; nil here so
                    // Cards.swift's single-verb menu does not stack with it.
                    onToggleWatched: nil
                )
                .finletCardContextMenu(item: item, isDimmed: store.offline && store.downloadState(for: item)?.phase != .done)
                .finletZoomSource(
                    id: FinletRoute.zoomSourceID(itemID: item.id, rowKey: row.key),
                    cornerRadius: theme.posterRadius
                )
            }
        }
    }

    /// Which rows are landscape, and what each is called. Carried over from
    /// `HomeScreen` — decisions about the library, not presentation the fork
    /// gets to re-answer.
    ///
    /// Its third decision, `rowAccent`, is deliberately NOT here: the 16 app
    /// tints each row title by kind, and one flat label colour is most of
    /// what makes this read as the platform rather than as a theme.
    private func usesThumbs(_ row: HomeRow) -> Bool {
        switch row.kind {
        case .keepWatching, .nextUp: return true
        case .favorites, .recentlyAdded: return false
        case .library(let collectionType): return collectionType == "homevideos"
        case .tag, .genre: return false
        }
    }

    private func rowTitle(_ row: HomeRow) -> String {
        let copy = FinletCopy()
        switch row.kind {
        case .keepWatching: return copy.keepWatching
        case .nextUp: return copy.nextUpRow
        case .favorites: return copy.favoritesRow
        case .recentlyAdded: return copy.recentlyAddedRow
        default: return copy.tagLabel(row.title)
        }
    }

    /// The cards call back rather than wrapping a `NavigationLink`, so the
    /// push is explicit — and read-aloud speaks the name first, as the 16
    /// app does on the same tap.
    private func open(_ item: MediaItem, rowKey: String) {
        if store.readAloudActive { ReadAloud.shared.speak(item.name) }
        nav.push(.detail(itemID: item.id, rowKey: rowKey))
    }

    private func play(_ item: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(item.name) }
        store.play(item)
    }

    private var homeEmptyState: some View {
        let presentation = FinletHomeEmptyPresentation.resolve(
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
}

// MARK: - Feature selection

/// The one title Home leads with. Pure, so the parental half — it is drawn
/// only from what `visibleItems` lets through — is pinned in tests.
struct FinletHomeFeature: Equatable {
    enum Source: Equatable { case resume, nextUp, recentlyAdded }

    let item: MediaItem
    let source: Source
    /// The row it was lifted from, so that row can leave it out.
    let rowKey: String

    /// The hero's own zoom key: a detail opened from the hero zooms out of
    /// the hero, not out of a card that is no longer in its row.
    static let zoomRowKey = "home-feature"

    /// Something mid-watch first (the obvious next tap), then the next
    /// episode of a series in progress, then the newest addition. Each row
    /// goes through `visible` BEFORE anything is picked: offline, that is
    /// what keeps the feature to downloaded titles; for a kid, to titles
    /// inside their rating.
    static func pick(
        rows: [HomeRow],
        visible: ([MediaItem]) -> [MediaItem]
    ) -> FinletHomeFeature? {
        let order: [(RowKind, Source)] = [
            (.keepWatching, .resume), (.nextUp, .nextUp), (.recentlyAdded, .recentlyAdded),
        ]
        for (kind, source) in order {
            guard let row = rows.first(where: { $0.kind == kind }),
                  let item = visible(row.items).first
            else { continue }
            return FinletHomeFeature(item: item, source: source, rowKey: row.key)
        }
        return nil
    }

    /// A row's cards: filtered, minus the feature when it came from here.
    static func rowItems(
        _ row: HomeRow,
        visible: ([MediaItem]) -> [MediaItem],
        feature: FinletHomeFeature?
    ) -> [MediaItem] {
        let items = visible(row.items)
        guard let feature, feature.rowKey == row.key else { return items }
        return items.filter { $0.id != feature.item.id }
    }
}

// MARK: - Hero

/// The large lead card. Landscape art with the copy laid over a dark scrim,
/// the way the App Store's Today cards and the TV app's billboards read:
/// one picture, one title, one obvious action.
///
/// The copy is always light-on-dark whatever the device appearance — it sits
/// on artwork, not on the system background — so the subtree is pinned dark
/// and the glass buttons and secondary styles resolve against that.
struct FinletHomeHero: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The wide hero's title, a step above `.largeTitle` and scaling with it.
    @ScaledMetric(relativeTo: .largeTitle) private var wideTitleSize: CGFloat = 44

    let feature: FinletHomeFeature
    let resumeFraction: Double?
    let isCompact: Bool
    let onPlay: () -> Void
    let onDetails: () -> Void

    private var item: MediaItem { feature.item }

    /// Near-square on a phone so the art carries the screen without pushing
    /// the first shelf off it; a wide band on iPad, capped so a landscape
    /// 13-inch does not spend half its height on one title.
    private var aspect: CGFloat { isCompact ? 1.2 : 2.2 }
    private var maxArtHeight: CGFloat { isCompact ? 420 : 480 }
    static let cornerRadius: CGFloat = 28

    private var isResuming: Bool { (resumeFraction ?? 0) > 0.01 }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Sets the minimum height from the width; the copy can still
            // grow the card past it at large type sizes instead of clipping.
            Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: maxArtHeight)
            copy
        }
        .frame(maxWidth: .infinity)
        .background { artwork }
        .clipShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
        .contentShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
        .onTapGesture(perform: onDetails)
        .finletZoomSource(
            id: FinletRoute.zoomSourceID(itemID: item.id, rowKey: FinletHomeFeature.zoomRowKey),
            cornerRadius: Self.cornerRadius
        )
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(titleText)
        .accessibilityIdentifier("home-feature")
    }

    // MARK: Copy

    private var copy: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 12) {
            // Why this title is here — only where the buttons do not
            // already say it (Resume and the progress bar do for resume).
            if let sourceLabel {
                Text(sourceLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.78))
            }

            title

            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(2)
            }

            if !isCompact, let overview = item.overview, !overview.isEmpty {
                Text(overview)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(3)
                    .frame(maxWidth: 520, alignment: .leading)
            }

            if isResuming, let fraction = resumeFraction {
                progress(fraction)
            }

            actions
                .padding(.top, 4)
        }
        .padding(isCompact ? 20 : 32)
        .frame(maxWidth: isCompact ? .infinity : 640, alignment: .leading)
    }

    /// The studio logo when the server has one — it is most of what makes a
    /// billboard read as a billboard — else the name set large. The logo
    /// slot is a fixed height whether or not the image has arrived, so the
    /// copy under it never jumps.
    @ViewBuilder private var title: some View {
        if let logoURL = Self.logoURL(for: item, store: store) {
            FinletHeroLogo(url: logoURL, fallback: titleText, height: isCompact ? 64 : 88, font: titleFont)
        } else {
            Text(titleText)
                .font(titleFont)
                .foregroundStyle(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.8)
        }
    }

    private var titleFont: Font {
        isCompact
            ? .system(.largeTitle, weight: .bold)
            : .system(size: wideTitleSize, weight: .bold).leading(.tight)
    }

    private var titleText: String {
        if item.type == .episode, let series = item.seriesName, !series.isEmpty { return series }
        return item.name
    }

    private var sourceLabel: String? {
        switch feature.source {
        case .resume: return nil
        case .nextUp: return FinletCopy().nextUpRow
        case .recentlyAdded: return FinletCopy().recentlyAddedRow
        }
    }

    /// Rating, year, runtime for a film; season, episode and the episode's
    /// own name for an episode — the series name is already the title.
    private var metaLine: String {
        var parts: [String] = []
        if item.type == .episode {
            if let season = item.parentIndexNumber, let episode = item.indexNumber {
                parts.append("S\(season), E\(episode)")
            }
            parts.append(item.name)
        } else {
            if let rating = item.officialRating, !rating.isEmpty { parts.append(rating) }
            if let year = item.productionYear { parts.append(String(year)) }
            if let minutes = item.runtimeMinutes, minutes > 0 { parts.append(Self.duration(minutes)) }
        }
        return parts.joined(separator: " · ")
    }

    private func progress(_ fraction: Double) -> some View {
        HStack(spacing: 10) {
            Capsule()
                .fill(.white.opacity(0.28))
                .frame(width: 96, height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(.white)
                        .frame(width: 96 * min(max(fraction, 0), 1), height: 4)
                }
            if let left = Self.remainingText(runtimeMinutes: item.runtimeMinutes, fraction: fraction) {
                Text(left)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Self.remainingText(runtimeMinutes: item.runtimeMinutes, fraction: fraction)
                ?? "\(Int(fraction * 100)) percent watched"
        )
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) { buttons }
        } else {
            HStack(spacing: 12) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button(action: onPlay) {
            Label(isResuming ? FinletCopy().resume : "Play", systemImage: "play.fill")
                .padding(.horizontal, 6)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .accessibilityLabel("\(isResuming ? FinletCopy().resume : "Play") \(titleText)")
        .accessibilityIdentifier("home-feature-play")

        Button(action: onDetails) {
            Text("Details")
                .padding(.horizontal, 6)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityLabel("Details about \(titleText)")
        .accessibilityIdentifier("home-feature-details")
    }

    // MARK: Artwork

    private var artwork: some View {
        ZStack {
            // ItemImageView sizes itself to the aspect it is given, so it
            // is handed the card's REAL shape — which large type can make
            // taller than `aspect` — and fills it, cropping the art.
            GeometryReader { geo in
                ItemImageView(
                    remoteURL: Self.remoteArtURL(for: item, store: store),
                    localURL: Self.localArtURL(for: item, store: store),
                    seedText: item.name,
                    aspect: geo.size.width / max(geo.size.height, 1),
                    blurHash: item.backdropBlurHash
                )
                .frame(width: geo.size.width, height: geo.size.height)
            }

            // Bottom-up scrim under the copy. Deep enough at the base that
            // white text clears contrast on a bright frame; clear across the
            // top so the picture still reads as a picture.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0), location: isCompact ? 0.25 : 0.2),
                    .init(color: .black.opacity(0.45), location: 0.6),
                    .init(color: .black.opacity(0.82), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            if !isCompact {
                // The copy sits bottom-left on a wide band; darken that
                // side, leave the right of the frame alone.
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.55), location: 0),
                        .init(color: .black.opacity(0), location: 0.62),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Artwork pickers (pure enough to share with prefetch)
    //
    // Landscape art first: Backdrop, which is clean of baked-in title text
    // (Thumb often is not, and the hero sets its own title over it); an
    // episode's own Primary, which IS a landscape still; a Thumb; and only
    // then a portrait Primary, center-cropped. A kind is requested only
    // when the item carries a tag for it — an untagged request 404s and
    // leaves the blurhash up for good. Same rule as FinletTVHeroView, which
    // lives in the tvOS target and cannot be shared.

    private static func hasBackdrop(_ item: MediaItem) -> Bool {
        if let tags = item.backdropImageTags, !tags.isEmpty { return true }
        if let tag = item.imageTags?["Backdrop"], !tag.isEmpty { return true }
        return false
    }

    private static func artKind(for item: MediaItem) -> ImageKind {
        if hasBackdrop(item) { return .backdrop }
        if item.type == .episode { return .primary }
        if item.imageTags?["Thumb"] != nil { return .thumb }
        return .primary
    }

    static func remoteArtURL(for item: MediaItem, store: AppStore) -> URL? {
        store.imageURL(for: item, kind: artKind(for: item), maxWidth: 1600)
    }

    /// Downloads snapshot Primary and Backdrop only.
    static func localArtURL(for item: MediaItem, store: AppStore) -> URL? {
        if hasBackdrop(item) {
            return store.localImageURL(for: item, kind: .backdrop) ?? store.localImageURL(for: item)
        }
        return store.localImageURL(for: item) ?? store.localImageURL(for: item, kind: .backdrop)
    }

    /// The title treatment, when this item has one. Episodes carry none of
    /// their own; the series' logo would need its own lookup, so an episode
    /// falls back to the set name.
    static func logoURL(for item: MediaItem, store: AppStore) -> URL? {
        guard item.type != .episode, item.imageTags?["Logo"] != nil else { return nil }
        return store.imageURL(for: item, kind: .logo, maxWidth: 800)
    }

    // MARK: Pure helpers (tested)

    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    /// "42 min left", from the runtime and the resume fraction. nil when the
    /// runtime is unknown, rather than a guess.
    static func remainingText(runtimeMinutes: Int?, fraction: Double) -> String? {
        guard let runtimeMinutes, runtimeMinutes > 0 else { return nil }
        let left = Int((Double(runtimeMinutes) * (1 - min(max(fraction, 0), 1))).rounded(.up))
        guard left > 0 else { return nil }
        return "\(duration(left)) left"
    }
}

/// A title logo with a fixed slot height. Shows the name in the slot until
/// (and unless) the image arrives, then crossfades — no layout change either
/// way.
private struct FinletHeroLogo: View {
    let url: URL
    let fallback: String
    let height: CGFloat
    let font: Font

    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 320, maxHeight: height, alignment: .bottomLeading)
                    .transition(.opacity)
                    .accessibilityLabel(fallback)
            } else {
                Text(fallback)
                    .font(font)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(height: height, alignment: .bottomLeading)
        .task(id: url) {
            let loaded = await ImageLoader.shared.image(from: url)
            withAnimation(.easeIn(duration: 0.2)) { image = loaded }
        }
    }
}

// MARK: - Loading skeleton

/// Home's shape before Home has content: the hero card and two shelves, at
/// the real metrics, so rows arriving fill the shapes instead of shoving
/// the screen down. A slow breathe, not a shimmer; still when Reduce Motion
/// is on.
struct FinletHomeSkeleton: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isCompact: Bool

    @State private var dim = false

    private var sidePadding: CGFloat { isCompact ? 16 : Metrics.contentPadding }
    private var cardGap: CGFloat { isCompact ? 12 : Metrics.rowGap }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompact ? 24 : 32) {
                RoundedRectangle(cornerRadius: FinletHomeHero.cornerRadius, style: .continuous)
                    .fill(.fill.tertiary)
                    .aspectRatio(isCompact ? 1.2 : 2.2, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: isCompact ? 420 : 480)
                    .padding(.horizontal, sidePadding)
                shelf(width: theme.thumbWidth, aspect: 16.0 / 9.0, radius: theme.thumbRadius)
                shelf(width: theme.posterWidth, aspect: 2.0 / 3.0, radius: theme.posterRadius)
            }
            .padding(.top, 4)
        }
        .scrollDisabled(true)
        .opacity(dim ? 0.55 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Home")
    }

    private func shelf(width token: CGFloat, aspect: CGFloat, radius: CGFloat) -> some View {
        let width = CardDynamicTypeWidth.width(token: token, for: dynamicTypeSize)
        return VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
            Capsule()
                .fill(.fill.tertiary)
                .frame(width: 150, height: 18)
                .padding(.horizontal, sidePadding)
            HStack(alignment: .top, spacing: cardGap) {
                ForEach(0..<8, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(.fill.tertiary)
                            .frame(width: width, height: width / aspect)
                        Capsule().fill(.fill.quaternary).frame(width: width * 0.8, height: 12)
                        Capsule().fill(.fill.quaternary).frame(width: width * 0.5, height: 10)
                    }
                }
            }
            .padding(.horizontal, sidePadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
    }
}

/// Selects the explanation for a Home with no rows, including a failed refresh.
enum FinletHomeEmptyPresentation: Equatable {
    case offline, failed, empty

    static func resolve(offline: Bool, serverAnswered: Bool) -> Self {
        if offline { return .offline }
        return serverAnswered ? .empty : .failed
    }

    var offersRetry: Bool { self == .failed }

    var systemImage: String {
        switch self {
        case .offline: return "wifi.slash"
        case .failed: return "wifi.exclamationmark"
        case .empty: return "popcorn"
        }
    }

    func title(_ copy: FinletCopy) -> String {
        self == .failed ? copy.loadFailedTitle : copy.emptyHomeTitle
    }

    func hint(_ copy: FinletCopy) -> String {
        switch self {
        case .offline: return "You're offline. Reconnect to see Home, or open Downloads for saved titles."
        case .failed: return copy.loadFailedHint
        case .empty: return copy.emptyHomeHint
        }
    }
}
