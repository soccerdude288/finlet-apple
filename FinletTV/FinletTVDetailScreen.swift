import SwiftUI

struct FinletTVDetailScreen: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme

    let itemID: String

    @State private var fetched: MediaItem?
    @FocusState private var playFocused: Bool
    @State private var lookupFailed = false
    @State private var episodes: [MediaItem] = []
    @State private var episodesState: LoadState = .loading
    @State private var members: [MediaItem] = []
    @State private var membersState: LoadState = .loading
    @State private var mediaInfo: VideoMediaInfo?
    /// 2D / 3D / cuts of this title; empty for the ordinary single-file case.
    /// Loaded for every profile — a kid choosing the 3D cut is the point —
    /// unlike `mediaInfo`, whose codec details are grown-up Info.
    @State private var versions: [MediaVersion] = []
    @State private var extras: [MediaItem] = []
    @State private var similar: [MediaItem] = []
    @State private var people: [PersonInfo] = []
    @State private var selectedSeasonID: String?
    @State private var showsDetails = false
    /// Season / series art when the detail item itself has no usable hero image.
    @State private var heroAncestor: MediaItem?
    @State private var pendingRemoval: FinletTVDetailRemoval?
    /// The full dto (taglines, studios, trailers, people). A Detail opened
    /// from a Home row starts from the row's listing dto, which lacks them.
    @State private var full: MediaItem?
    @State private var trailerRoute: FinletTVTrailerRoute?
    @State private var collectionRows: [FinletTVCollectionRow] = []
    /// Play was pressed on a series / box set before its children landed:
    /// play the target as soon as they do (Play is never disabled, so
    /// default focus can't fall through to Download all).
    @State private var pendingPlay = false
    /// Set once Detail has put focus on Play. Per screen instance, so a
    /// Detail coming back into view after a child Detail pops keeps the
    /// focus the stack restores (testTwoLevelBackRestoresEachLevel).
    @State private var claimedInitialFocus = false

    private var localMatch: MediaItem? {
        store.downloadsByID[effectiveItemID]?.item
            ?? store.homeRows.flatMap(\.items).first { $0.id == effectiveItemID }
            ?? FinletDownloadsLogic.offlineSeriesItem(
                id: effectiveItemID,
                records: store.downloadsByID.values,
                rating: store.seriesRating(forSeriesID: effectiveItemID)
            )
    }

    /// Gated: `localMatch` reads unfiltered rows and downloads,
    /// so it passes `isBlocked` like a fetched item does.
    private var resolved: MediaItem? {
        FinletTVDetailLogic.gated(local: localMatch, fetched: fetched, isBlocked: store.isBlocked)
    }
    private var sidePadding: CGFloat { 80 }
    private var effectiveItemID: String {
        #if DEBUG
        if let value = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-detail-item=") })?
            .dropFirst("--mt-detail-item=".count) {
            return String(value)
        }
        #endif
        return itemID
    }

    var body: some View {
        Group {
            if let item = resolved {
                content(item)
            } else if lookupFailed {
                ContentUnavailableView(
                    "Not Available",
                    systemImage: "questionmark.folder",
                    description: Text("This title isn't on the server, or isn't allowed for this profile.")
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Empty title + hidden nav bar: the large ghost `.navigationTitle`
        // was painting over the hero. Title lives in the body.
        .navigationTitle("")
        .toolbar(.hidden, for: .navigationBar)
        .task(id: effectiveItemID) { await resolveItem() }
        .task(id: resolved?.id) { await loadChildren() }
        .task(id: resolved?.id) { await loadEnrichment() }
        .task(id: resolved?.id) { await resolveHeroAncestor() }
        .task(id: artworkPrefetchKey) { prefetchArtwork() }
        .onAppear {
            if resolved != nil {
                FinletTVPerf.mark("detail.ready")
                claimInitialFocus()
            }
            if lookupFailed { FinletTVPerf.mark("detail.failed") }
        }
        .onChange(of: resolved?.id) { _, id in
            if id != nil {
                FinletTVPerf.mark("detail.ready")
                claimInitialFocus()
            }
        }
        .onChange(of: lookupFailed) { _, failed in
            if failed { FinletTVPerf.mark("detail.failed") }
        }
    }

    private func content(_ item: MediaItem) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if item.isSeries {
                    seriesHeader(item)
                } else {
                    // Movies and episodes open on one full screen of backdrop
                    // with the title, synopsis and actions set on it, the
                    // Apple TV app's product page. The old 46% art band
                    // stacked everything under it and ran off the bottom of
                    // the screen (overscan) on a real TV.
                    heroViewport(item)
                }

                if !chips(for: item).isEmpty {
                    tagRow(item)
                        .focusSection()
                }

                if item.isCollection {
                    collectionSection
                }

                // "Part of the X Collection". Members already passed
                // `visibleItems` in FinletTVCollectionIndex.rows; filtered
                // again here so a rating-limit change while the screen is up
                // still applies.
                ForEach(collectionRows) { row in
                    let visible = store.visibleItems(row.members)
                    if !visible.isEmpty {
                        FinletTVRow(
                            title: FinletTVDetailLogic.collectionRowTitle(row.boxSet.name),
                            items: visible
                        ) { member in
                            PosterCard(
                                item: member,
                                imageURL: store.imageURL(for: member),
                                localImageURL: store.localImageURL(for: member),
                                resumeFraction: store.resumeFraction(for: member.id),
                                downloadPhase: store.downloadState(for: member)?.phase,
                                downloadProgress: store.downloadState(for: member)?.progress ?? 0,
                                isDimmed: store.offline && store.downloadState(for: member)?.phase != .done,
                                isWatched: store.isPlayed(member),
                                usesDynamicTypeCaption: true,
                                onTap: { open(member) },
                                onToggleWatched: store.profileIsGrownUp ? { store.setPlayed(member, played: $0) } : nil
                            )
                            .accessibilityIdentifier("detail-collection-\(member.id)")
                        }
                    }
                }

                // `specialFeatures` returns extras stamped with this title's
                // rating, so this render-time filter admits a kid's
                // extras of a title they may watch.
                let visibleExtras = store.visibleItems(extras)
                if !visibleExtras.isEmpty {
                    FinletTVRow(
                        title: theme.copy.extrasRow,
                        items: visibleExtras,
                        cardWidth: theme.thumbWidth
                    ) { extra in
                        ThumbCard(
                            item: extra,
                            imageURL: store.thumbImageURL(for: extra),
                            localImageURL: store.localThumbImageURL(for: extra),
                            resumeFraction: store.resumeFraction(for: extra.id),
                            downloadPhase: store.downloadState(for: extra)?.phase,
                            downloadProgress: store.downloadState(for: extra)?.progress ?? 0,
                            isDimmed: store.offline && store.downloadState(for: extra)?.phase != .done,
                            isWatched: store.isPlayed(extra),
                            usesDynamicTypeCaption: true,
                            onTap: { play(extra) },
                            onToggleWatched: store.profileIsGrownUp ? { store.setPlayed(extra, played: $0) } : nil
                        )
                    }
                }

                let visibleSimilar = store.visibleItems(similar)
                if !visibleSimilar.isEmpty {
                    FinletTVRow(title: theme.copy.moreLikeThisRow, items: visibleSimilar) { other in
                        PosterCard(
                            item: other,
                            imageURL: store.imageURL(for: other),
                            localImageURL: store.localImageURL(for: other),
                            resumeFraction: store.resumeFraction(for: other.id),
                            downloadPhase: store.downloadState(for: other)?.phase,
                            downloadProgress: store.downloadState(for: other)?.progress ?? 0,
                            isDimmed: store.offline && store.downloadState(for: other)?.phase != .done,
                            isWatched: store.isPlayed(other),
                            usesDynamicTypeCaption: true,
                            onTap: { open(other) },
                            onToggleWatched: store.profileIsGrownUp ? { store.setPlayed(other, played: $0) } : nil
                        )
                        .accessibilityIdentifier("detail-similar-\(other.id)")
                    }
                }

                if store.profileIsGrownUp, !people.isEmpty {
                    castRow
                }
            }
            .padding(.bottom, 80)
        }
        .background(theme.bg.ignoresSafeArea())
        // Bleed the hero under the tab bar and past the TV safe-area inset
        // that was leaving ~80pt gutters on each side of the backdrop.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .ignoresSafeArea(edges: [.top, .horizontal])
        .sheet(isPresented: $showsDetails) { detailsSheet(meta(item)) }
    }

    /// Series keep a short art band so title, Play and the episode rail all
    /// fit the first screen.
    private func seriesHeader(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            hero(item)

            // Pull title into the hero dissolve so the panel doesn't
            // meet a hard art edge.
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 24) {
                    titleBlock(item)
                    actionRow(item)
                        .focusSection()
                        // Coming back down from the tab bar lands on Play,
                        // not whichever button sits under the tab you left
                        // from. `.automatic` ignores user Down.
                        .defaultFocus($playFocused, true, priority: .userInitiated)
                }
                .padding(.horizontal, sidePadding)
                // Series: episodes before synopsis/tags so the first
                // 1080p viewport shows a playable episode rail. Full width:
                // the rail insets its own content so edge cards aren't
                // clipped when focused.
                FinletTVDetailEpisodesSection(
                    series: item,
                    episodes: episodes,
                    state: episodesState,
                    seriesTarget: seriesPlayTarget,
                    selectedSeasonID: $selectedSeasonID,
                    sidePadding: sidePadding,
                    onRetry: { Task { await loadChildren() } },
                    onOpen: open,
                    onPlay: play
                )
                synopsis(item)
                    .padding(.horizontal, sidePadding)
            }
            .padding(.top, -56)
        }
    }

    /// One screen tall: backdrop, a scrim from the leading and bottom edges,
    /// and the info block in the lower left inside the TV-safe inset.
    private func heroViewport(_ item: MediaItem) -> some View {
        let height = UIScreen.main.bounds.height * Self.heroHeightFraction(isSeries: false)
        return VStack(alignment: .leading, spacing: 24) {
            titleBlock(item)
            synopsis(item)
            actionRow(item)
                // Every label on one line: squeezed, "Mark watched" wrapped.
                .fixedSize(horizontal: true, vertical: false)
                .focusSection()
                .defaultFocus($playFocused, true, priority: .userInitiated)
                .padding(.top, 8)
        }
        .frame(maxWidth: 1400, alignment: .leading)
        .padding(.leading, sidePadding)
        // High enough that focusing Play needs no scroll: the focus engine
        // scrolled a lower row up ~80 pt, which collapsed the tab bar and
        // left Up with nowhere to go (testTabRoundTripKeepsStack).
        .padding(.bottom, 84)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .frame(height: height)
        .background {
            heroArtLayer(item)
                .overlay {
                    ZStack {
                        // Under the floating tab bar.
                        LinearGradient(
                            colors: [Color.black.opacity(0.55), .clear],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.22)
                        )
                        // Behind the text, from the leading edge.
                        LinearGradient(
                            stops: [
                                .init(color: theme.bg.opacity(0.88), location: 0),
                                .init(color: theme.bg.opacity(0.55), location: 0.38),
                                .init(color: .clear, location: 0.7)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        // Into the page below.
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.4),
                                .init(color: theme.bg.opacity(0.7), location: 0.78),
                                .init(color: theme.bg, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .allowsHitTesting(false)
                }
                .clipped()
                .accessibilityHidden(true)
        }
    }

    private func heroArtLayer(_ item: MediaItem) -> some View {
        let art = heroArt(for: item)
        return GeometryReader { geo in
            ItemImageView(
                remoteURL: art.remote,
                localURL: art.local,
                seedText: item.name,
                aspect: geo.size.width / max(geo.size.height, 1),
                blurHash: art.blurHash
            )
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    // MARK: - Hero

    /// Series uses a shorter hero so title + Play + episode rail fit the first
    /// 1080pt viewport. Movies/episodes fill most of the screen with the
    /// backdrop and let the next row peek in under it: a row wholly below the
    /// screen edge is one Down from Play cannot find.
    static func heroHeightFraction(isSeries: Bool) -> CGFloat {
        isSeries ? 0.30 : 0.92
    }

    /// The backdrop at the TV's real pixel width (3840 on an Apple TV 4K):
    /// 1920 was half of it, so the hero was upscaled 2x and looked soft.
    private static var heroPixelWidth: Int {
        Int(max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height))
    }

    private func hero(_ item: MediaItem) -> some View {
        let height = UIScreen.main.bounds.height * Self.heroHeightFraction(isSeries: item.isSeries)
        return Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background { heroArtLayer(item) }
            .overlay {
                VStack(spacing: 0) {
                    // Soften under the floating tab bar.
                    LinearGradient(
                        colors: [Color.black.opacity(0.65), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: height * 0.22)
                    Spacer(minLength: 0)
                    // Dissolve the bottom ~35% into the page panel.
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: theme.bg.opacity(0.35), location: 0.35),
                            .init(color: theme.bg.opacity(0.82), location: 0.72),
                            .init(color: theme.bg, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: height * 0.38)
                }
                .allowsHitTesting(false)
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private struct HeroArt {
        var remote: URL?
        var local: URL?
        var blurHash: String?
    }

    private func heroArt(for item: MediaItem) -> HeroArt {
        let source = heroArtSource(for: item)
        if Self.hasBackdrop(source) {
            return HeroArt(
                remote: store.imageURL(for: source, kind: .backdrop, maxWidth: Self.heroPixelWidth),
                local: store.localImageURL(for: source, kind: .backdrop)
                    ?? store.localImageURL(for: source),
                blurHash: source.backdropBlurHash ?? source.primaryBlurHash
            )
        }
        // Primary / Thumb (episodes are already landscape Primary), then any
        // leftover primary URL so a tag-less but present Primary still loads.
        return HeroArt(
            remote: store.thumbImageURL(for: source, maxWidth: Self.heroPixelWidth)
                ?? store.imageURL(for: source, kind: .primary, maxWidth: Self.heroPixelWidth),
            local: store.localThumbImageURL(for: source)
                ?? store.localImageURL(for: source),
            blurHash: source.thumbBlurHash ?? source.primaryBlurHash
        )
    }

    /// Prefer the item's own art; otherwise the season / series ancestor.
    private func heroArtSource(for item: MediaItem) -> MediaItem {
        if Self.hasBackdrop(item) || Self.hasPrimaryOrThumb(item) { return item }
        return heroAncestor ?? item
    }

    private static func hasBackdrop(_ item: MediaItem) -> Bool {
        if let tags = item.backdropImageTags, !tags.isEmpty { return true }
        return item.imageTags?["Backdrop"] != nil
    }

    private static func hasPrimaryOrThumb(_ item: MediaItem) -> Bool {
        item.imageTags?["Primary"] != nil || item.imageTags?["Thumb"] != nil
    }

    /// Episode / season with no own art: walk season → series for a backdrop
    /// or primary the hero can paint.
    private func resolveHeroAncestor() async {
        heroAncestor = nil
        guard let item = resolved else { return }
        guard !Self.hasBackdrop(item), !Self.hasPrimaryOrThumb(item) else { return }
        if item.type == .episode || item.type == .season {
            if let seasonId = item.seasonId, seasonId != item.id,
               let season = try? await store.api.item(id: seasonId),
               Self.hasBackdrop(season) || Self.hasPrimaryOrThumb(season) {
                guard !Task.isCancelled else { return }
                heroAncestor = season
                return
            }
            if let seriesId = item.seriesId ?? (item.isSeries ? item.id : nil),
               seriesId != item.id,
               let series = try? await store.api.item(id: seriesId) {
                guard !Task.isCancelled else { return }
                heroAncestor = series
            }
        }
    }

    // MARK: - Title / actions / synopsis

    /// The richer item for metadata: the full dto once it lands.
    private func meta(_ item: MediaItem) -> MediaItem {
        guard let full, full.id == item.id else { return item }
        return full
    }

    private func logoURL(for item: MediaItem) -> URL? {
        guard !store.offline, let source = meta(item).logoImageSource else { return nil }
        return store.api.imageURL(itemID: source.itemID, kind: .logo, tag: source.tag, maxWidth: 1200)
    }

    /// Logo art in place of the text title when the server has one:
    /// an episode shows its series' logo over the episode's own name.
    private func titleBlock(_ item: MediaItem) -> some View {
        let info = meta(item)
        let isEpisode = item.type == .episode
        return VStack(alignment: .leading, spacing: 12) {
            if isEpisode {
                FinletTVLogoTitle(
                    url: logoURL(for: item),
                    title: item.seriesName ?? "",
                    maxHeight: 110,
                    fallbackFont: .headline,
                    fallbackStyle: .secondary
                )
                Text(item.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
            } else {
                FinletTVLogoTitle(
                    url: logoURL(for: item),
                    title: item.name,
                    maxHeight: item.isSeries ? 140 : 180,
                    fallbackFont: .largeTitle.weight(.bold),
                    fallbackStyle: .primary
                )
                .accessibilityAddTraits(.isHeader)
            }
            if let tagline = info.tagline {
                Text(tagline)
                    .font(.headline.italic())
                    .foregroundStyle(theme.text.opacity(0.85))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 1100, alignment: .leading)
            }
            metaRow(info)
        }
    }

    /// Rating · year · runtime · genres · ★ 7.4 · 87% · Ends at 9:42 PM.
    private func metaRow(_ item: MediaItem) -> some View {
        let text = ([metaLine(for: item)] + [(item.genres ?? []).prefix(3).joined(separator: ", ")])
            .filter { !$0.isEmpty }
            .joined(separator: "  ·  ")
        return HStack(spacing: 20) {
            if !text.isEmpty { Text(text) }
            if let score = FinletTVDetailLogic.communityScore(item) {
                Label(score, systemImage: "star.fill")
                    .accessibilityLabel("Community score \(score)")
            }
            if let critics = FinletTVDetailLogic.criticScore(item) {
                Label(critics, systemImage: "checkmark.seal.fill")
                    .accessibilityLabel("Critics \(critics)")
            }
            if !item.isGroup {
                TimelineView(.everyMinute) { context in
                    if let end = FinletTVDetailLogic.endsAt(
                        for: item,
                        resume: store.continueStates[item.id],
                        now: context.date
                    ) {
                        Text(FinletTVDetailLogic.endsAtText(end))
                            .accessibilityIdentifier("detail-ends-at")
                    }
                }
            }
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// Full synopsis plus, for grown-ups, the file/codec details. One sheet
    /// replaces the separate More and Info buttons that sat under the
    /// synopsis and pushed off the bottom of the screen.
    private func detailsSheet(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 32) {
            Text(item.name)
                .font(.title2.weight(.bold))
            Text(metaLine(for: item))
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
            if let overview = item.overview, !overview.isEmpty {
                Text(overview)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.profileIsGrownUp, let tags = item.tags, !tags.isEmpty {
                // Keywords live here now, not as a row of focus stops
                // between the buttons and More Like This.
                Text(tags.joined(separator: ", "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if store.profileIsGrownUp, let chips = mediaInfo?.chips, !chips.isEmpty {
                Text(chips.joined(separator: "  ·  "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 1200, alignment: .leading)
        .padding(60)
    }

    private func wantsDetails(_ item: MediaItem) -> Bool {
        if let overview = item.overview, synopsisWantsToggle(overview, threshold: 200) { return true }
        if store.profileIsGrownUp, !(item.tags ?? []).isEmpty { return true }
        return store.profileIsGrownUp && !(mediaInfo?.chips ?? []).isEmpty
    }

    /// The chosen version as the menu shows it: the stored choice while the
    /// server still lists it, else the primary — what Play will actually use.
    private func selectedVersion(for item: MediaItem) -> MediaVersion? {
        let stored = store.preferredMediaSourceID(for: item)
        return versions.first { $0.id == stored } ?? versions.first
    }

    private func versionMenu(for item: MediaItem) -> some View {
        let selected = selectedVersion(for: item)
        return Menu {
            ForEach(versions) { version in
                Button {
                    store.setPreferredVersion(version.id, for: item)
                    Task { await refreshMediaInfo(for: item) }
                } label: {
                    if version.id == selected?.id {
                        Label(version.label, systemImage: "checkmark")
                    } else {
                        Text(version.label)
                    }
                }
            }
        } label: {
            Label(selected?.label ?? "Version", systemImage: "square.stack.3d.up")
        }
        .controlSize(.large)
        .accessibilityIdentifier("detail-version")
    }

    private func refreshMediaInfo(for item: MediaItem) async {
        guard store.profileIsGrownUp else { return }
        mediaInfo = await store.mediaInfo(for: item)
    }

    @ViewBuilder private func actionRow(_ item: MediaItem) -> some View {
        HStack(spacing: 16) {
            // Always enabled, on every kind of item, so the default focus
            // always has Play to land on. A press before a series'
            // episodes arrive is held and honoured when they do.
            Button(action: { playTapped(item) }) {
                HStack(spacing: 12) {
                    if pendingPlay {
                        ProgressView()
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text(playLabel(for: item))
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .focused($playFocused)
            .accessibilityLabel(playLabel(for: item))
            .accessibilityIdentifier("detail-play")

            if let target = startOverTarget(for: item) {
                Button {
                    startOver(target)
                } label: {
                    Label("Start Over", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("detail-start-over")
            }

            if let trailerRoute {
                FinletTVTrailerButton(route: trailerRoute, parent: item, onPlay: play)
            }

            if item.type == .episode, let seriesID = item.seriesId, !seriesID.isEmpty {
                Button {
                    navigation.push(.detail(itemID: seriesID))
                } label: {
                    Label("Go to Series", systemImage: "rectangle.stack")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("detail-go-to-series")
            }

            if !item.isCollection, versions.count > 1 {
                versionMenu(for: item)
            }

            FinletTVDetailDownloadControl(
                item: item,
                mediaInfo: mediaInfo,
                groupCount: groupCount(for: item),
                onRequestRemoval: { target in
                    pendingRemoval = FinletTVDetailRemoval.make(
                        target: target,
                        savedChildren: savedEpisodeCount(for: target),
                        isSaved: store.downloadState(for: target)?.phase == .done
                    )
                }
            )

            // Secondary actions are icon-only, as on the Apple TV app's
            // product page, so Play, Start Over and Trailer keep the room.
            Button {
                store.toggleFavorite(item)
            } label: {
                Label("Favorite", systemImage: store.isFavorite(item) ? "heart.fill" : "heart")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel(store.isFavorite(item) ? "Remove favorite" : "Add favorite")
            .accessibilityIdentifier("detail-favorite")

            if store.profileIsGrownUp {
                Button {
                    store.setPlayed(item, played: !store.isPlayed(item), children: loadedChildren(for: item))
                } label: {
                    Label(
                        store.isPlayed(item) ? theme.copy.markUnwatched : theme.copy.markWatched,
                        systemImage: store.isPlayed(item) ? "checkmark.circle.fill" : "checkmark.circle"
                    )
                    .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(store.isPlayed(item) ? theme.copy.markUnwatched : theme.copy.markWatched)
                .accessibilityIdentifier("detail-watched")
            }

            if wantsDetails(item) {
                Button {
                    showsDetails = true
                } label: {
                    Label("Details", systemImage: "info.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("Details")
                .accessibilityIdentifier("detail-details")
            }
        }
        .alert(
            pendingRemoval?.title ?? "",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            if let removal = pendingRemoval {
                Button(removal.confirmLabel, role: .destructive) {
                    store.cancelOrDelete(removal.target)
                    pendingRemoval = nil
                }
                Button(removal.cancelLabel, role: .cancel) {
                    pendingRemoval = nil
                }
            }
        } message: {
            if let removal = pendingRemoval {
                Text(removal.message)
            }
        }
    }

    /// Completed child downloads under a series / box set — drives the
    /// remove-vs-stop wording on the Save confirmation.
    private func savedEpisodeCount(for group: MediaItem) -> Int {
        guard group.isGroup else { return 0 }
        let children = loadedChildren(for: group)
        if !children.isEmpty {
            return children.filter { store.downloadState(for: $0)?.phase == .done }.count
        }
        return store.downloadsByID.values.filter {
            $0.phase == .done && ($0.seriesID == group.id || $0.item.seriesId == group.id)
        }.count
    }

    /// Body-size synopsis, three lines; the whole text is in Details. It was
    /// title3 and brighter than the metadata.
    @ViewBuilder private func synopsis(_ item: MediaItem) -> some View {
        if let overview = item.overview, !overview.isEmpty {
            Text(overview)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 1000, alignment: .leading)
        }
    }

    private func tagRow(_ item: MediaItem) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(chips(for: item)) { chip in
                    Button {
                        navigation.push(chip.route)
                    } label: {
                        if chip.isStudio {
                            Label(chip.title, systemImage: "building.2")
                        } else {
                            Text(chip.title)
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier(chip.isStudio ? "detail-studio-\(chip.id)" : "detail-genre-\(chip.title)")
                }
            }
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .contentMargins(.horizontal, sidePadding, for: .scrollContent)
    }

    private struct Chip: Identifiable {
        var id: String
        var title: String
        var isStudio: Bool
        var route: FinletRoute
    }

    /// Studios first, then genres. Keyword tags moved to Details.
    /// Studio pages load through `fetchStudioItems`, which is kid-filtered,
    /// so the chip shows for every profile.
    private func chips(for item: MediaItem) -> [Chip] {
        let info = meta(item)
        let studios = (info.studios ?? []).prefix(2).map {
            Chip(id: "studio-\($0.id)", title: $0.name, isStudio: true, route: .studio(id: $0.id, name: $0.name))
        }
        var seen = Set<String>()
        let genres = (info.genres ?? []).filter { seen.insert($0).inserted }.map {
            Chip(id: "genre-\($0)", title: $0, isStudio: false, route: .grid(title: $0, kind: .genre($0)))
        }
        return studios + genres
    }

    @ViewBuilder private var collectionSection: some View {
        let visible = store.visibleItems(members)
        if membersState == .loading {
            HStack(spacing: 12) {
                ProgressView()
                Text(theme.copy.collectionLoading)
            }
            .padding(.horizontal, sidePadding)
        } else if membersState == .failed {
            ContentUnavailableView {
                Label(theme.copy.loadFailedTitle, systemImage: "wifi.exclamationmark")
            } description: {
                Text(theme.copy.loadFailedHint)
            } actions: {
                Button(theme.copy.tryAgain) {
                    Task { await loadChildren() }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, sidePadding)
        } else if visible.isEmpty {
            Text(store.offline ? "Connect to the internet to see what's inside." : theme.copy.collectionEmpty)
                .foregroundStyle(.secondary)
                .padding(.horizontal, sidePadding)
        } else {
            FinletTVRow(title: "In this collection", items: visible) { member in
                PosterCard(
                    item: member,
                    imageURL: store.imageURL(for: member),
                    localImageURL: store.localImageURL(for: member),
                    resumeFraction: store.resumeFraction(for: member.id),
                    downloadPhase: store.downloadState(for: member)?.phase,
                    downloadProgress: store.downloadState(for: member)?.progress ?? 0,
                    isDimmed: store.offline && store.downloadState(for: member)?.phase != .done,
                    isWatched: store.isPlayed(member),
                    usesDynamicTypeCaption: true,
                    onTap: { open(member) },
                    onToggleWatched: store.profileIsGrownUp ? { store.setPlayed(member, played: $0) } : nil
                )
            }
        }
    }

    /// Grown-up only (the caller checks), which also keeps kids off person
    /// pages. Each tile opens that person's titles.
    private var castRow: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(theme.copy.castAndCrewRow)
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text)
                .padding(.horizontal, sidePadding)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 36) {
                    ForEach(people) { person in
                        Button {
                            navigation.push(.person(id: person.id, name: person.name))
                        } label: {
                            PersonTile(
                                person: person,
                                imageURL: store.personImageURL(for: person, maxWidth: 300),
                                size: 140,
                                nameSize: 24,
                                roleSize: 22,
                                usesDynamicTypeCaption: true
                            )
                            .frame(width: 160)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("detail-person-\(person.id)")
                    }
                }
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
            .contentMargins(.horizontal, sidePadding, for: .scrollContent)
            .focusSection()
        }
        .padding(.bottom, 20)
    }

    private func metaLine(for item: MediaItem) -> String {
        var parts: [String] = []
        if let rating = item.officialRating, !rating.isEmpty { parts.append(rating) }
        if item.type == .episode {
            if let season = item.parentIndexNumber, let index = item.indexNumber {
                if season == 0 {
                    parts.append("Specials · Episode \(index)")
                } else {
                    parts.append("Season \(season) · Episode \(index)")
                }
            } else if let index = item.indexNumber {
                parts.append("Episode \(index)")
            }
        }
        if let year = item.productionYear { parts.append(String(year)) }
        if item.isSeries {
            let count = item.recursiveItemCount ?? (episodes.isEmpty ? nil : episodes.count)
            if let count { parts.append("\(count) episode\(count == 1 ? "" : "s")") }
        } else if item.isCollection {
            let count = item.childCount ?? item.recursiveItemCount ?? (members.isEmpty ? nil : members.count)
            if let count { parts.append("\(count) title\(count == 1 ? "" : "s")") }
        } else if let minutes = item.runtimeMinutes {
            parts.append("\(minutes) min")
        }
        return parts.joined(separator: "  ·  ")
    }

    private var seriesPlayTarget: MediaItem? {
        FinletTVDetailLogic.seriesTarget(in: store.visibleItems(episodes)) {
            store.continueStates[$0]
        }
    }

    private var collectionPlayTarget: MediaItem? {
        AppStore.collectionPlayTarget(in: store.visibleItems(members))
    }

    private func playLabel(for item: MediaItem) -> String {
        FinletTVDetailLogic.playLabel(
            for: item,
            seriesTarget: seriesPlayTarget,
            resume: { store.continueStates[$0] }
        )
    }

    private func startOverTarget(for item: MediaItem) -> MediaItem? {
        FinletTVDetailLogic.startOverTarget(
            for: item,
            seriesTarget: seriesPlayTarget,
            resume: { store.continueStates[$0] }
        )
    }

    /// Visible children a Save-all would queue, for its confirmation.
    private func groupCount(for item: MediaItem) -> Int? {
        if item.isSeries {
            return episodes.isEmpty ? item.recursiveItemCount : store.visibleItems(episodes).count
        }
        if item.isCollection {
            return members.isEmpty ? item.childCount : store.visibleItems(members).count
        }
        return nil
    }

    /// Detail opens on Play, every time. `defaultFocus` covers the
    /// usual push; this covers the opens where focus stayed on the tab bar
    /// (cold launch into Detail, a deep link, ~2 in 10 opens in the 11-07
    /// walk) and the slow series load that used to leave it on Save all.
    private func claimInitialFocus() {
        guard !claimedInitialFocus else { return }
        claimedInitialFocus = true
        Task { @MainActor in
            // One runloop turn so the action row exists to take focus.
            try? await Task.sleep(for: .milliseconds(150))
            playFocused = true
        }
    }

    private func playTapped(_ item: MediaItem) {
        guard item.isGroup else { return play(item) }
        let target = item.isSeries ? seriesPlayTarget : collectionPlayTarget
        let loading = item.isSeries ? episodesState == .loading : membersState == .loading
        if let target {
            play(target)
        } else if loading {
            pendingPlay = true
        } else {
            // Nothing loaded (offline / failed): the store resolves the
            // group itself and says why if it can't.
            play(item)
        }
    }

    /// Honour a Play pressed while the children were loading.
    private func resolvePendingPlay() {
        guard pendingPlay, let item = resolved else { return }
        pendingPlay = false
        let target = item.isSeries ? seriesPlayTarget : collectionPlayTarget
        if let target { play(target) } else { play(item) }
    }

    /// Play from 0:00: drop the local position and hand the player
    /// a copy without the server's, so neither is resumed.
    private func startOver(_ target: MediaItem) {
        store.clearResume(itemID: target.id)
        play(FinletTVDetailLogic.fromBeginning(target))
    }

    private func play(_ item: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(item.name) }
        store.play(item)
    }

    private func open(_ item: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(item.name) }
        navigation.push(.detail(itemID: item.id))
    }

    private func loadedChildren(for item: MediaItem) -> [MediaItem] {
        if item.isSeries { return episodes }
        if item.isCollection { return members }
        return []
    }

    private func resolveItem() async {
        if let local = localMatch {
            lookupFailed = false
            guard store.isBlocked(local) else { return }
            // The gate may only be missing a series' rating or a box set's
            // members; resolve them, then fail closed.
            await store.resolveSeriesRatings(for: [local])
            guard !Task.isCancelled else { return }
            lookupFailed = store.isBlocked(local)
            return
        }
        lookupFailed = false
        let item = try? await store.api.item(id: effectiveItemID)
        // An unrated episode is gated by its series' rating.
        if let item { await store.resolveSeriesRatings(for: [item]) }
        guard !Task.isCancelled else { return }
        if let item, !store.isBlocked(item) {
            fetched = item
        } else {
            lookupFailed = true
        }
    }

    private var artworkPrefetchKey: String {
        "\(effectiveItemID)|\(resolved?.id ?? "")|\(heroAncestor?.id ?? "")|\(episodes.count)|\(members.count)|\(similar.count)|\(full?.id ?? "")"
    }

    private func prefetchArtwork() {
        guard !store.offline else { return }
        var urls: [URL] = []
        if let item = resolved, let hero = heroArt(for: item).remote {
            urls.append(hero)
        }
        if let item = resolved, let logo = logoURL(for: item) {
            urls.append(logo)
        }
        urls += store.visibleItems(episodes).prefix(20).compactMap { store.thumbImageURL(for: $0) }
        urls += (store.visibleItems(members) + store.visibleItems(similar) + store.visibleItems(extras))
            .prefix(20)
            .compactMap { store.imageURL(for: $0) }
        ImageLoader.shared.prefetch(urls)
    }

    private func loadChildren() async {
        guard let item = resolved else { return }
        store.mergeServerResume([item])
        if !item.isGroup {
            versions = await store.mediaVersions(for: item)
        }
        // Codec / container / size are grown-up Info only — never fetch for kids.
        if !item.isGroup, store.profileIsGrownUp {
            mediaInfo = await store.mediaInfo(for: item)
        } else {
            mediaInfo = nil
        }
        if item.isCollection {
            if members.isEmpty { membersState = .loading }
            let update = Self.collectionUpdate(
                from: await store.fetchCollectionItems(for: item),
                retaining: members
            )
            members = update.members
            membersState = update.state
            resolvePendingPlay()
            return
        }
        guard item.isSeries else { return }
        if episodes.isEmpty { episodesState = .loading }
        switch await store.fetchEpisodes(seriesID: item.id) {
        case let .success(list):
            store.mergeServerResume(list)
            episodes = list
            episodesState = list.isEmpty ? .empty : .loaded
            seedSelectedSeason()
        case .failure:
            episodesState = episodes.isEmpty ? .failed : .loaded
        }
        resolvePendingPlay()
    }

    static func collectionUpdate(
        from result: Result<[MediaItem], QueryError>,
        retaining cached: [MediaItem]
    ) -> (members: [MediaItem], state: LoadState) {
        switch result {
        case let .success(list):
            return (list, list.isEmpty ? .empty : .loaded)
        case .failure:
            return (cached, cached.isEmpty ? .failed : .loaded)
        }
    }

    /// Everything below the fold, fetched together. The full dto is reused
    /// when `resolveItem` already fetched it (no second request), and cast
    /// reads its People rather than fetching the item again.
    private func loadEnrichment() async {
        guard let item = resolved, !store.offline else { return }
        let alreadyFull = fetched?.id == item.id ? fetched : nil
        async let extrasFetch = store.specialFeatures(for: item)
        async let similarFetch = store.similarItems(for: item)
        async let fullFetch: MediaItem? = alreadyFull == nil ? (try? await store.api.item(id: item.id)) : alreadyFull
        async let collectionFetch = FinletTVCollectionIndex.shared.rows(for: item, store: store)
        let fullItem = await fullFetch
        guard !Task.isCancelled else { return }
        full = fullItem
        let source = fullItem ?? item
        async let trailersFetch = store.localTrailers(for: source)
        if store.profileIsGrownUp {
            people = await store.people(for: source)
        }
        trailerRoute = FinletTVTrailerRoute.resolve(
            localTrailers: await trailersFetch,
            remoteTrailers: source.remoteTrailers,
            isGrownUp: store.profileIsGrownUp,
            canOpen: { UIApplication.shared.canOpenURL($0) }
        )
        extras = await extrasFetch
        similar = await similarFetch
        collectionRows = await collectionFetch.map {
            FinletTVCollectionRow(boxSet: $0.boxSet, members: $0.members)
        }
    }

    private func seedSelectedSeason() {
        guard selectedSeasonID == nil,
              let season = seriesPlayTarget?.parentIndexNumber
        else { return }
        selectedSeasonID = SeasonGroup(season: season, episodes: []).id
    }
}
