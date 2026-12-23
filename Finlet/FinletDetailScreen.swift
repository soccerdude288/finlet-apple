import SwiftUI

// MARK: - FinletDetailScreen
// Where every tap from Home, Browse and Downloads lands: artwork, the meta
// line, a synopsis, Play/Resume, download, favourite, mark watched, tags,
// the episode list for a series, the members of a collection, extras, more
// like this, and cast & crew.
//
// It is not a port of DetailScreen/PhoneDetailScreen. Those two are 1811
// lines of hand-built chrome — a 360pt backdrop with a gradient welded to
// `theme.bg`, an overlapping poster, a pinned circular back button, meta
// chips drawn as capsules, a hand-rolled `Layout` for the tag cloud, and a
// pair of screens that differ only in numbers. The fork gets one screen: a
// `ScrollView` inside the stack's own navigation, system text styles, and
// standard controls. What is inherited is every RULE they route through —
// `visibleItems`, `seriesPlayTarget`, `mergeServerResume`, the identity gate
// on watched and on cast, and the remove-download confirmation.
//
// The path carries an id, not the item (see FinletRoute), so this screen
// resolves the item itself.

struct FinletDetailScreen: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var nav: FinletNavigation
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let itemID: String

    @State private var fetched: MediaItem?
    /// The lookup ran and came back with nothing this profile may see. Kept
    /// separate from "no item yet" so the screen never flashes "Not
    /// Available" over an item that is still loading.
    @State private var lookupFailed = false

    @State private var episodes: [MediaItem] = []
    @State private var episodesState: LoadState = .loading
    @State private var members: [MediaItem] = []
    @State private var membersState: LoadState = .loading
    @State private var mediaInfo: VideoMediaInfo?
    /// 2D / 3D / cuts of this title; empty for the ordinary single-file case.
    @State private var versions: [MediaVersion] = []
    @State private var extras: [MediaItem] = []
    @State private var similar: [MediaItem] = []
    @State private var people: [PersonInfo] = []
    @State private var selectedSeasonID: String?
    @State private var synopsisExpanded = false
    @State private var removal: FinletDetailRemoval?

    /// Size class, not idiom — the same routing `ShellLayout.resolve` and
    /// `FinletMediaRow` use, so a compact iPad window gets phone spacing.
    private var isCompact: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    private var sidePadding: CGFloat { isCompact ? 16 : Metrics.contentPadding }

    private var localMatch: MediaItem? {
        store.downloadsByID[itemID]?.item
            ?? store.homeRows.flatMap(\.items).first { $0.id == itemID }
    }

    private var resolved: MediaItem? { localMatch ?? fetched }

    var body: some View {
        Group {
            if let item = resolved {
                content(item)
            } else if lookupFailed {
                FinletEmptyState {
                    ContentUnavailableView(
                        "Not Available",
                        systemImage: "questionmark.folder",
                        description: Text("This title isn't on the server, or isn't allowed for this profile.")
                    )
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // NO navigation title, deliberately. The screen already draws the
        // name as a large heading over the artwork, and setting it here too
        // printed it twice — once in the bar, once 40pt high underneath it.
        //
        // The heading carries `.isHeader` so VoiceOver's rotor still has
        // something to land on — that, not the bar, is what a title was
        // doing for assistive tech here.
        //
        // With no title there is nothing for the bar to draw, so hiding its
        // background lets the artwork run up behind the floating back button
        // instead of stopping at an opaque strip. The two go together: hiding
        // the background while a title was still set would leave the name
        // floating on the artwork with no plate behind it.
        .toolbarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        // Pick a TV before pressing Play. Draws nothing when no receiver has
        // been found, so the bar stays empty on a network without one.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { FinletCastButton() }
        }
        // Deep links from Top Shelf / Spotlight / Siri name an id that may be
        // in no local cache — those tiles outlive the caches, which is why
        // openDeepLink fetches too. Without this the fork would show "Not
        // Available" where the 16 app showed the title.
        .task(id: itemID) { await resolveItem() }
        // Keyed on the RESOLVED id, not on itemID: the item can arrive one
        // render after the screen does, and children fetched before it
        // exists would be fetched against nothing.
        .task(id: resolved?.id) { await loadChildren() }
        .task(id: resolved?.id) { await loadEnrichment() }
        // Warm what this screen is about to show below the fold: the episode
        // thumbs a series scrolls into, and the More-like-this posters. Both
        // are already fetched by the time this runs, so it costs one pass
        // over arrays that are in hand.
        .task(id: enrichmentPrefetchKey) { prefetchArtwork() }
        .confirmationDialog(
            removal?.title ?? "",
            isPresented: removalPresented,
            titleVisibility: .visible
        ) {
            if let removal {
                Button(removal.confirmLabel, role: .destructive) {
                    store.cancelOrDelete(removal.target)
                }
                Button(removal.cancelLabel, role: .cancel) {}
            }
        } message: {
            if let removal { Text(removal.message) }
        }
        // The card menus' remove-download dialog. Outside the screen's own
        // dialog above rather than beside it: sibling dialogs on one node
        // are the shape FinletDownloadsScreen warns about.
        .finletCardRemovalHost()
    }

    // MARK: - Content

    private func content(_ item: MediaItem) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                hero(item)

                VStack(alignment: .leading, spacing: 20) {
                    titleBlock(item)
                    FinletDetailActionRow(
                        item: item,
                        playLabel: playLabel(for: item),
                        playDisabled: playDisabled(for: item),
                        playOfflineLocked: store.offline && !store.hasOfflineContent(item),
                        loadedChildren: loadedChildren(for: item),
                        mediaInfo: mediaInfo,
                        versions: versions,
                        onSelectVersion: { selectVersion($0, for: item) },
                        onPlay: { playTapped(item) },
                        onRequestRemoval: requestRemoval
                    )
                    synopsis(item)
                }
                .padding(.horizontal, sidePadding)

                if !tags(of: item).isEmpty {
                    tagRow(item)
                }

                if item.type == .episode {
                    episodeContinuity(item)
                        .padding(.horizontal, sidePadding)
                }

                if item.isSeries {
                    FinletDetailEpisodesSection(
                        series: item,
                        episodes: episodes,
                        state: episodesState,
                        selectedSeasonID: $selectedSeasonID,
                        onRetry: { Task { await loadChildren() } },
                        onRequestRemoval: requestRemoval
                    )
                    .padding(.horizontal, sidePadding)
                }

                if item.isCollection {
                    collectionSection(item)
                }

                // `visibleItems` on similar and on collection members, but
                // NOT on extras or people: the 16 app filters exactly those
                // two lists and no others, and adding a filter it does not
                // have is as much a divergence as dropping one it does.
                if !extras.isEmpty {
                    FinletMediaRow(title: theme.copy.extrasRow, items: extras, cardWidth: theme.thumbWidth) { extra in
                        ThumbCard(
                            item: extra,
                            imageURL: store.thumbImageURL(for: extra),
                            localImageURL: store.localThumbImageURL(for: extra),
                            usesDynamicTypeCaption: true,
                            usesGlassChrome: false,
                            onTap: { open(extra, rowKey: railKey("extras")) },
                            onPlay: { play(extra) },
                            showsPlayGlyphWithoutAction: false
                        )
                        // Extras are never drawn dimmed, but offline an
                        // unsaved one is as locked as any other card.
                        .finletCardContextMenu(item: extra, isDimmed: store.offline && store.downloadState(for: extra)?.phase != .done)
                        .finletZoomSource(
                            id: FinletRoute.zoomSourceID(itemID: extra.id, rowKey: railKey("extras")),
                            cornerRadius: theme.thumbRadius
                        )
                    }
                }

                let similarItems = FinletDetailPresentation.serverRankedSimilar(
                    store.visibleItems(similar)
                )
                if !similarItems.isEmpty {
                    FinletMediaRow(title: theme.copy.moreLikeThisRow, items: similarItems) { other in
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
                            usesGlassChrome: false,
                            onTap: { open(other, rowKey: railKey("similar")) },
                            // Watched lives in finletCardContextMenu below; nil here so
                            // Cards.swift's single-verb menu does not stack with it.
                            onToggleWatched: nil
                        )
                        .finletCardContextMenu(item: other, isDimmed: store.offline && store.downloadState(for: other)?.phase != .done)
                        .finletZoomSource(
                            id: FinletRoute.zoomSourceID(itemID: other.id, rowKey: railKey("similar")),
                            cornerRadius: theme.posterRadius
                        )
                    }
                }

                // Identity-gated in the render AND in the fetch, exactly as
                // the 16 app gates it.
                if store.profileIsGrownUp, !people.isEmpty {
                    castRow
                }
            }
            .padding(.bottom, 32)
        }
        // The artwork reaches the top of the display. The scroll view keeps
        // its BOTTOM safe area (the tab bar inset the system supplies), so
        // this only pulls the hero up under the status bar and the floating
        // back button.
        .ignoresSafeArea(edges: .top)
    }

    // MARK: - Hero

    /// One landscape image, full width, fading into the background so the
    /// text below sits on the page rather than on a cut edge.
    /// `thumbImageURL` picks Thumb, then Backdrop, then Primary — an
    /// episode's Primary is already landscape — and `ItemImageView` draws
    /// deterministic art when there is no artwork at all, which the mock
    /// server has one title specifically to prove.
    private func hero(_ item: MediaItem) -> some View {
        ItemImageView(
            remoteURL: store.thumbImageURL(for: item, maxWidth: 1280),
            localURL: store.localThumbImageURL(for: item),
            seedText: item.name,
            aspect: Metrics.thumbAspect,
            blurHash: item.thumbBlurHash
        )
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, Color(.systemBackground)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 64)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Title and meta

    private func titleBlock(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if item.type == .episode, let series = item.seriesName {
                Text(series)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(item.name)
                .font(.largeTitle.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                // This IS the screen's title (see the note on the body's
                // missing .navigationTitle), so it has to read as one.
                .accessibilityAddTraits(.isHeader)

            // Side by side at the default sizes; one column once the chip
            // and the year/runtime line outgrow a phone row at accessibility
            // type sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ratingChip(for: item)
                    metaText(for: item)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ratingChip(for: item)
                    metaText(for: item)
                }
            }

            // File type / size / codecs — grown-up PROFILE only. The fork
            // ships one look, so gating on presentation mode would show a
            // kid these chips.
            if store.profileIsGrownUp, let chips = mediaInfo?.chips, !chips.isEmpty {
                Text(chips.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func ratingChip(for item: MediaItem) -> some View {
        if let rating = item.officialRating, !rating.isEmpty {
            Text(rating)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(Color(.separator))
                )
        }
    }

    private func metaText(for item: MediaItem) -> some View {
        Text(metaLine(for: item))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func metaLine(for item: MediaItem) -> String {
        var parts: [String] = []
        if item.type == .episode {
            if let line = FinletDetailPresentation.episodeIndexLine(
                season: item.parentIndexNumber,
                index: item.indexNumber
            ) {
                parts.append(line)
            }
        }
        if let year = item.productionYear { parts.append(String(year)) }
        if item.isSeries {
            // NOT `childCount` first, which is what both 16-app detail
            // screens do. On a Series, Jellyfin's ChildCount is the number
            // of SEASONS and RecursiveItemCount is the number of episodes —
            // so those screens render "1 episodes" for a four-episode show,
            // as the mock server reproduces exactly. Inheriting rules is the
            // rule; inheriting a mislabelled number is not.
            let count = item.recursiveItemCount ?? (episodes.isEmpty ? nil : episodes.count)
            if let count { parts.append("\(count) episode\(count == 1 ? "" : "s")") }
        } else if item.isCollection {
            let count = item.childCount ?? item.recursiveItemCount
                ?? (members.isEmpty ? nil : members.count)
            if let count { parts.append("\(count) title\(count == 1 ? "" : "s")") }
        } else if let minutes = item.runtimeMinutes {
            parts.append("\(minutes) min")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Synopsis

    @ViewBuilder private func synopsis(_ item: MediaItem) -> some View {
        if let overview = item.overview, !overview.isEmpty {
            // The clamp and the toggle rule are shared functions, not a
            // local guess: `synopsisLineLimit` exists because a clamped
            // synopsis with no way to expand it is unreachable text at
            // accessibility sizes.
            let wantsToggle = synopsisWantsToggle(overview)
            VStack(alignment: .leading, spacing: 4) {
                Text(overview)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(synopsisLineLimit(
                        expanded: synopsisExpanded,
                        wantsToggle: wantsToggle,
                        isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                    ))
                    .fixedSize(horizontal: false, vertical: true)
                    // Read-aloud coverage for pre-readers: tapping the
                    // synopsis reads the title and the synopsis, the way the
                    // 16 app does on the same tap.
                    .onTapGesture {
                        if store.readAloudActive {
                            ReadAloud.shared.speak("\(item.name). \(overview)")
                        }
                    }
                if wantsToggle {
                    Button(synopsisExpanded ? "Less" : "More") {
                        withAnimation { synopsisExpanded.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.plain)
                    // Secondary, not the accent: accent on small body copy
                    // is hard to read; the bold
                    // weight is what still reads as a control.
                    .foregroundStyle(.secondary)
                }
            }
            // Long synopses stop at a readable column instead of running the
            // full iPad width.
            .frame(maxWidth: 640, alignment: .leading)
        }
    }

    // MARK: - Tags

    /// Genres only — TMDB keyword tags read as noise next to real genres.
    /// A tap still opens the genre grid.
    private func tags(of item: MediaItem) -> [String] {
        FinletDetailPresentation.genrePills(genres: item.genres)
    }

    private func tagRow(_ item: MediaItem) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(tags(of: item), id: \.self) { tag in
                    Button {
                        if store.readAloudActive { ReadAloud.shared.speak(tag) }
                        nav.push(.grid(title: tag, kind: .genre(tag)))
                    } label: {
                        Text(tag)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
                }
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, sidePadding, for: .scrollContent)
    }

    // MARK: - Episode continuity

    /// Series + next-episode links so episode detail is not a dead end after
    /// Play / synopsis / genres. Back still works; this is the
    /// forward path.
    @ViewBuilder private func episodeContinuity(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let seriesID = item.seriesId {
                Button {
                    speak(item.seriesName ?? "Series")
                    nav.push(.detail(itemID: seriesID))
                } label: {
                    Label(
                        item.seriesName.map { "More from \($0)" } ?? "View series",
                        systemImage: "tv"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("detail-open-series")
            }

            if let next = nextEpisode(after: item) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Up next")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    FinletDetailEpisodeRow(
                        episode: next,
                        onOpen: { open(next) },
                        onPlay: { play(next) },
                        onRequestRemoval: requestRemoval
                    )
                }
            } else if episodesState == .loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(AppCopy(mode: store.uiMode).episodesLoading)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func nextEpisode(after item: MediaItem) -> MediaItem? {
        AppStore.nextEpisode(after: item, in: store.visibleItems(episodes)) { _ in true }
    }

    // MARK: - Collection members

    @ViewBuilder private func collectionSection(_ item: MediaItem) -> some View {
        let visible = store.visibleItems(members)
        switch membersState {
        case .loading:
            HStack(spacing: 10) {
                ProgressView()
                Text(theme.copy.collectionLoading)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, sidePadding)
        case .failed:
            // Failed is not empty — same honesty rule as the episodes section.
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
        case .empty, .loaded:
            if visible.isEmpty {
                // Loaded but genuinely empty — never an eternal "Loading…".
                Text(store.offline
                    ? "Connect to the internet to see what's inside."
                    : theme.copy.collectionEmpty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, sidePadding)
            } else {
                FinletMediaRow(title: "In this collection", items: visible) { member in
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
                        usesGlassChrome: false,
                        onTap: { open(member, rowKey: railKey("collection")) },
                        // Watched lives in finletCardContextMenu below; nil here so
                        // Cards.swift's single-verb menu does not stack with it.
                        onToggleWatched: nil
                    )
                    .finletCardContextMenu(item: member, isDimmed: store.offline && store.downloadState(for: member)?.phase != .done)
                    .finletZoomSource(
                        id: FinletRoute.zoomSourceID(itemID: member.id, rowKey: railKey("collection")),
                        cornerRadius: theme.posterRadius
                    )
                }
            }
        }
    }

    // MARK: - Cast & crew

    /// `PersonInfo` is not a `MediaItem`, so this is the one row
    /// `FinletMediaRow` cannot carry. It borrows the row's shape — heading,
    /// hidden indicators, view-aligned scrolling, matching content margins —
    /// so it reads as the same component.
    private var castRow: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
            Text(theme.copy.castAndCrewRow)
                .font(.title3.weight(.semibold))
                .padding(.horizontal, sidePadding)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(people) { person in
                        PersonTile(
                            person: person,
                            imageURL: store.personImageURL(for: person),
                            usesDynamicTypeCaption: true
                        )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, sidePadding, for: .scrollContent)
        }
    }

    // MARK: - Play

    /// The shared rule (`AppStore.seriesPlayTarget`), fed the FILTERED
    /// episodes. The 16 app feeds it the raw list, which is safe — `play`
    /// re-checks `isBlocked` and fails closed — but it lets the button read
    /// "Play Episode 1" and then do nothing when episode 1 is blocked or,
    /// offline, not saved. Filtering first makes the label point at the
    /// episode that will actually start. That is presentation converging on
    /// the store's own guard, not a new rule.
    private var seriesPlayTarget: MediaItem? {
        AppStore.seriesPlayTarget(in: store.visibleItems(episodes)) {
            store.resumeFraction(for: $0)
        }
    }

    private func playLabel(for item: MediaItem) -> String {
        if item.isSeries {
            guard let target = seriesPlayTarget else { return "Play" }
            let fraction = store.resumeFraction(for: target.id) ?? 0
            return FinletDetailPresentation.seriesPlayLabel(
                episodeIndex: target.indexNumber,
                isResume: fraction > 0.01
            )
        }
        return (store.resumeFraction(for: item.id) ?? 0) > 0.01 ? "Resume" : "Play"
    }

    /// A series has nothing to play until its episode list resolves — the
    /// target is picked from it. A Play that silently no-ops while the list
    /// loads (or after it failed) reads as broken, so it disables instead.
    private func playDisabled(for item: MediaItem) -> Bool {
        item.isSeries && (episodesState == .loading || seriesPlayTarget == nil)
    }

    /// Remembers the choice for this profile (every play path reads it from
    /// the store) and refreshes the info line and size estimates, which follow
    /// the selected file. The PlaybackInfo behind both is already cached.
    private func selectVersion(_ sourceID: String, for item: MediaItem) {
        store.setPreferredVersion(sourceID, for: item)
        Task { mediaInfo = await store.mediaInfo(for: item) }
    }

    private func playTapped(_ item: MediaItem) {
        if item.isSeries, let target = seriesPlayTarget {
            play(target)
        } else {
            speak(playLabel(for: item) == "Resume" ? "Resume \(item.name)" : "Play \(item.name)")
            store.play(item)
        }
    }

    private func play(_ item: MediaItem) {
        speak(item.name)
        store.play(item)
    }

    private func open(_ item: MediaItem, rowKey: String? = nil) {
        speak(item.name)
        nav.push(.detail(itemID: item.id, rowKey: rowKey))
    }

    /// Zoom-source prefix for one of this screen's rails. Scoped to THIS
    /// detail's id, not just the rail's role: the zoom namespace spans every
    /// tab, so a detail open on Home and another on Browse whose "More like
    /// this" rails both hold title X would otherwise both register
    /// `similar/X` and zoom from whichever card SwiftUI picked.
    private func railKey(_ role: String) -> String {
        "detail.\(itemID).\(role)"
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }

    // MARK: - Remove-download confirmation

    private var removalPresented: Binding<Bool> {
        Binding(
            get: { removal != nil },
            set: { if !$0 { removal = nil } }
        )
    }

    private func requestRemoval(_ target: MediaItem) {
        let saved = store.downloadsByID.values
            .filter { $0.seriesID == target.id && $0.phase == .done }
            .count
        let value = FinletDetailRemoval.make(
            target: target,
            savedChildren: saved,
            isSaved: store.downloadsByID[target.id]?.phase == .done
        )
        speak(value.title)
        removal = value
    }

    /// Children already on screen, so a group's watched flip carries the
    /// list the reader can see rather than leaving it stale.
    private func loadedChildren(for item: MediaItem) -> [MediaItem] {
        if item.isSeries { return episodes }
        if item.isCollection { return members }
        return []
    }

    // MARK: - Loading

    private func resolveItem() async {
        guard localMatch == nil else { return }
        lookupFailed = false
        let item = try? await store.api.item(id: itemID)
        // An unrated episode is gated by its series' rating.
        if let item { await store.resolveSeriesRatings(for: [item]) }
        guard !Task.isCancelled else { return }
        // Parental filtering is enforced at every presentation point, not
        // just in list queries — a stale tile must never become a bypass.
        if let item, !store.isBlocked(item) {
            fetched = item
        } else {
            lookupFailed = true
        }
    }

    /// Changes when either list arrives, so the warm-up runs once per load
    /// rather than on every body evaluation.
    private var enrichmentPrefetchKey: String {
        "\(episodes.count)|\(similar.count)|\(members.count)|\(resolved?.id ?? "")"
    }

    private func prefetchArtwork() {
        guard !store.offline else { return }
        var urls: [URL] = []
        // Episode rows draw thumbs; the poster rows below draw posters.
        for episode in store.visibleItems(episodes).prefix(20)
        where store.localThumbImageURL(for: episode) == nil {
            if let url = store.thumbImageURL(for: episode) { urls.append(url) }
        }
        for other in (store.visibleItems(similar) + store.visibleItems(members)).prefix(20)
        where store.localImageURL(for: other) == nil {
            if let url = store.imageURL(for: other) { urls.append(url) }
        }
        ImageLoader.shared.prefetch(urls)
    }

    private func loadChildren() async {
        guard let item = resolved else { return }

        // Folds the server's own resume position in, which is what makes
        // the Play button say "Resume" after watching on another device.
        // Nothing fails without it; the label is just quietly wrong.
        store.mergeServerResume([item])

        // Playable items carry the file/size/codec details behind the info
        // line and the download-size estimates.
        if !item.isGroup {
            mediaInfo = await store.mediaInfo(for: item)
            // Rides on the same cached PlaybackInfo as the line above.
            versions = await store.mediaVersions(for: item)
        }

        if item.isCollection {
            if members.isEmpty { membersState = .loading }
            switch await store.fetchCollectionItems(for: item) {
            case let .success(list):
                members = list
                membersState = list.isEmpty ? .empty : .loaded
            case .failure:
                // A failed re-fetch never blanks members already on screen.
                membersState = members.isEmpty ? .failed : .loaded
            }
            return
        }

        // Series list, or an episode's siblings for the continuity strip.
        let seriesID: String?
        if item.isSeries {
            seriesID = item.id
        } else if item.type == .episode {
            seriesID = item.seriesId
        } else {
            seriesID = nil
        }
        guard let seriesID else { return }

        if episodes.isEmpty { episodesState = .loading }
        switch await store.fetchEpisodes(seriesID: seriesID) {
        case let .success(list):
            store.mergeServerResume(list)
            episodes = list
            episodesState = list.isEmpty ? .empty : .loaded
            if item.isSeries { seedSelectedSeason() }
        case .failure:
            episodesState = episodes.isEmpty ? .failed : .loaded
        }
    }

    /// Extras, similar titles, and (grown-up PROFILE) cast & crew — fetched
    /// in parallel, best-effort, never blocking the content above. Server
    /// only: offline the rows simply do not render. The people fetch is
    /// identity-gated to match the render condition, so nothing is fetched
    /// that a kid's screen would then discard.
    private func loadEnrichment() async {
        guard let item = resolved, !store.offline else { return }
        async let extrasFetch = store.specialFeatures(for: item)
        async let similarFetch = store.similarItems(for: item)
        extras = await extrasFetch
        similar = await similarFetch
        if store.profileIsGrownUp {
            people = await store.people(for: item)
        }
    }

    /// The season picker follows the play target, so the season Resume
    /// points at opens selected rather than hiding the resumed episode
    /// behind season 1. Seeds only an untouched picker, and only once — a
    /// reader's own choice is never clobbered by a refresh.
    private func seedSelectedSeason() {
        guard selectedSeasonID == nil,
              let season = seriesPlayTarget?.parentIndexNumber
        else { return }
        selectedSeasonID = SeasonGroup(season: season, episodes: []).id
    }
}

// MARK: - Pure presentation helpers

/// Rules the detail screen can assert without standing up a view — Specials
/// labeling, resume copy, genre pills, and a stable "More like this" order.
enum FinletDetailPresentation {
    /// Season 0 is Specials, never `S0 E…`.
    static func episodeIndexLine(season: Int?, index: Int?) -> String? {
        guard let index else { return nil }
        if let season {
            if season == 0 { return "Specials · Episode \(index)" }
            return "S\(season) E\(index)"
        }
        return "Episode \(index)"
    }

    /// Resume keeps the episode number so "Resume" and "Play Episode 4" do
    /// not alternate for the same show.
    static func seriesPlayLabel(episodeIndex: Int?, isResume: Bool) -> String {
        let verb = isResume ? "Resume" : "Play"
        if let episodeIndex { return "\(verb) Episode \(episodeIndex)" }
        return verb
    }

    static func genrePills(genres: [String]?) -> [String] {
        var seen = Set<String>()
        return (genres ?? []).filter { seen.insert($0).inserted }
    }

    /// Jellyfin's Similar endpoint returns its own rank order. Keep that
    /// order through the iOS detail rail so it matches tvOS and the server.
    ///
    /// The rail used to be re-sorted by name because Similar is not
    /// order-stable across requests (Jellyfin 10.11.6 on my server:
    /// four back-to-back calls returned four orders and a
    /// different top 12), and the DTO carries no score, so the client cannot
    /// re-stabilise without discarding the rank. Within a session
    /// `AppStore.similarCache` (per item, 5 min TTL) serves the same list
    /// back, so a return to a detail shows the rail as it was left; a
    /// reshuffle on a later visit is accepted as the cost of the rank.
    static func serverRankedSimilar(_ items: [MediaItem]) -> [MediaItem] {
        items
    }
}
