import SwiftUI

// MARK: - Detail screen (movie / series / home video)
// Full-bleed backdrop, overlapping poster, meta chips, Play/Resume +
// Download + Favorite, tag chips, and (for series) the episode list with
// the per-series "Auto-save next episodes" toggle.

struct DetailScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let item: MediaItem

    @State private var episodes: [MediaItem] = []
    @State private var episodesState: LoadState = .loading
    @State private var collectionItems: [MediaItem] = []
    @State private var collectionState: LoadState = .loading
    @State private var mediaInfo: VideoMediaInfo?
    /// 2D / 3D / cuts of this title; empty for the ordinary single-file case.
    @State private var versions: [MediaVersion] = []
    /// Detail enrichment — extras (SpecialFeatures), "More like this", and
    /// cast & crew. All best-effort: empty simply hides the row.
    @State private var extras: [MediaItem] = []
    @State private var similar: [MediaItem] = []
    @State private var people: [PersonInfo] = []
    @State private var appeared = false
    @State private var pendingRemoval: MediaItem?
    @State private var confirmRemoval = false
    /// The Stop / Pause / Remove sheet a series' download button opens while
    /// its episodes are still coming down.
    @State private var showGroupDownloadOptions = false
    /// Synopsis expanded past its 3-line clamp.
    @State private var synopsisExpanded = false
    /// Selected `SeasonGroup.id`; nil → the first group.
    @State private var selectedSeasonID: String?

    init(item: MediaItem) {
        self.item = item
    }

    private var downloadRecord: DownloadRecord? {
        guard item.isGroup else { return store.downloadState(for: item) }
        return store.groupDownloadState(for: item, totalMembers: seriesEpisodeTotal)
    }

    /// How many episodes the series has for THIS profile, once they are
    /// loaded — so one saved episode doesn't read as the whole show saved.
    /// Nil offline / before load, where the manifest is the whole list.
    private var seriesEpisodeTotal: Int? {
        guard item.isSeries, !store.offline, episodesState == .loaded else { return nil }
        return store.visibleItems(episodes).count
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                backdrop
                content
            }
        }
        .background(theme.bg)
        // Pinned above the ScrollView so a kid deep in a long episode list
        // never loses the back arrow.
        .overlay(alignment: .topLeading) { backButton }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 18)
        .alert(removalAlertTitle, isPresented: $confirmRemoval) {
            Button(removalConfirmLabel, role: .destructive) {
                if let target = pendingRemoval {
                    store.cancelOrDelete(target)
                }
                pendingRemoval = nil
            }
            Button(removalCancelLabel, role: .cancel) {
                pendingRemoval = nil
            }
        } message: {
            Text(removalAlertMessage)
        }
        .confirmationDialog(
            theme.copy.groupDownloadingTitle(name: item.name),
            isPresented: $showGroupDownloadOptions,
            titleVisibility: .visible
        ) {
            let summary = store.downloadSummary(forGroup: item)
            if summary.inFlight > 0 {
                Button(theme.copy.pauseAllAction) { store.pauseDownloads(forGroup: item) }
            }
            if summary.paused > 0 {
                Button(theme.copy.resumeAllAction) { store.resumeDownloads(forGroup: item) }
            }
            Button(theme.copy.stopRemainingAction(remaining: summary.unfinished), role: .destructive) {
                store.stopUnfinishedDownloads(forGroup: item)
            }
            if summary.saved > 0 {
                Button(theme.copy.removeEverythingAction(saved: summary.saved), role: .destructive) {
                    requestRemoval(item)
                }
            }
            Button(theme.copy.removeCancel, role: .cancel) {}
        } message: {
            let summary = store.downloadSummary(forGroup: item)
            Text(theme.copy.groupDownloadingMessage(saved: summary.saved, remaining: summary.unfinished))
        }
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            }
            // The card/tile that routed here already spoke the title on tap,
            // so speaking again on appear would cut it off mid-word.
        }
        .task { await loadEpisodes() }
        .task { await loadEnrichment() }
    }

    private var backButton: some View {
        Group {
            if theme.mode == .kid {
                Button(action: {
                    speak("Back")
                    store.back()
                }) {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .bold))
                        Text("Back")
                            .font(theme.display(17, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .frame(minWidth: 60, minHeight: 60)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .contentShape(Capsule())
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel("Back")
                .accessibilityIdentifier("detail-back")
                .padding(20)
            } else {
                Button(action: { store.back() }) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel("Back")
                .accessibilityIdentifier("detail-back")
                .padding(24)
            }
        }
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        GeometryReader { geo in
            ItemImageView(
                remoteURL: store.imageURL(for: item, kind: .backdrop, maxWidth: 1280),
                localURL: store.localImageURL(for: item, kind: .backdrop),
                seedText: item.name,
                aspect: Metrics.thumbAspect
            )
            // Full bleed: as wide as the screen at the art's own aspect,
            // cropped to the band by the clip below. (A width-only frame let
            // `.fit` shrink the art to the band's height — a narrow strip.)
            .frame(width: geo.size.width, height: geo.size.width / Metrics.thumbAspect)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .frame(height: store.profileIsGrownUp ? 360 : 170)
        .clipped()
        .overlay(
            LinearGradient(
                gradient: Gradient(stops: [
                    .init(color: Color.black.opacity(0.45), location: 0),
                    .init(color: Color.black.opacity(0.2), location: 0.4),
                    .init(color: theme.bg, location: 0.96),
                    .init(color: theme.bg, location: 1),
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    // MARK: - Content

    private var content: some View {
        Group {
            if store.profileIsGrownUp {
                VStack(alignment: .leading, spacing: 30) {
                    header
                    if !allTags.isEmpty { tagsView }
                    if item.isSeries { episodesSection }
                    if item.isCollection { collectionSection }
                    if !extras.isEmpty { extrasSection }
                    if !similar.isEmpty { similarSection }
                    if !people.isEmpty { peopleSection }
                }
                .padding(.top, -70)
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    kidHeader
                    if item.isSeries { kidEpisodeStrip }
                    kidMoreInfo
                    if !allTags.isEmpty && !store.offline { tagsView }
                    // The strip above shows the loading state for both.
                    if item.isSeries && episodesState != .loading { episodesSection }
                    if item.isCollection { collectionSection }
                    if !extras.isEmpty { extrasSection }
                    if !similar.isEmpty { similarSection }
                }
                .padding(.top, -38)
            }
        }
        .padding(.horizontal, Metrics.contentPadding)
        .padding(.bottom, 50)
    }

    private var kidHeader: some View {
        HStack(alignment: .bottom, spacing: 24) {
            ItemImageView(
                remoteURL: store.imageURL(for: item, maxWidth: 400),
                localURL: store.localImageURL(for: item),
                seedText: item.name,
                aspect: Metrics.posterAspect
            )
            .frame(width: 155)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.posterRadius, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 14, y: 10)

            VStack(alignment: .leading, spacing: 14) {
                Text(item.name)
                    .font(theme.display(38, weight: .semibold))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !item.isCollection {
                    Button(action: playTapped) {
                        Label(
                            playOfflineLocked ? AppCopy.needsInternet : playLabel,
                            systemImage: playOfflineLocked ? "wifi.slash" : "play.fill"
                        )
                            .font(theme.display(23, weight: .bold))
                            .foregroundColor(theme.bg)
                            .frame(maxWidth: .infinity, minHeight: 72)
                            .background(RoundedRectangle(cornerRadius: theme.buttonRadius).fill(theme.accent))
                    }
                    .buttonStyle(CardPressStyle(enabled: !playDisabled))
                    .disabled(playDisabled)
                    .opacity(playDisabled ? 0.5 : 1)
                    .accessibilityIdentifier("detail-play")
                    .accessibilityHint(playOfflineLocked ? AppCopy.needsInternetHint : "")
                }

                actionRow(includePlay: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Kid Detail: how many episodes ride above the fold. The full list
    /// below starts after them, so no episode shows twice.
    private static let kidStripCount = 6

    /// Visible episodes grouped by season (the list and the strip share it).
    private var seasonGroups: [SeasonGroup] {
        SeasonGroup.group(store.visibleItems(episodes))
    }

    /// The selected season's first visible episodes.
    private var kidStripEpisodes: [MediaItem] {
        Array(displayedEpisodes(in: seasonGroups).prefix(Self.kidStripCount))
    }

    /// Hidden (heading too) once loading ends with nothing visible to play;
    /// a failed load keeps its retry in the full section below.
    @ViewBuilder
    private var kidEpisodeStrip: some View {
        let stripEpisodes = kidStripEpisodes
        if episodesState == .loading || !stripEpisodes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Episodes")
                    .font(theme.display(26, weight: .semibold))
                    .foregroundColor(theme.text)
                if episodesState == .loading {
                    ProgressView().tint(theme.accent)
                        .frame(height: 100)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(stripEpisodes) { episode in
                                let record = store.downloadsByID[episode.id]
                                ThumbCard(
                                    item: episode,
                                    imageURL: store.thumbImageURL(for: episode),
                                    localImageURL: store.localThumbImageURL(for: episode),
                                    resumeFraction: store.resumeFraction(for: episode.id),
                                    // Read-only badge only — keep the entire thumbnail pure
                                    // tap-to-play so small hands never mis-tap a download button
                                    // into a parent PIN gate. Individual saves live in the list below.
                                    downloadPhase: record?.phase,
                                    downloadProgress: record?.progress ?? 0,
                                    isDimmed: store.offline && record?.phase != .done,
                                    isWatched: store.isPlayed(episode),
                                    width: 190,
                                    playsOnTap: true,
                                    // Too short for a title AND the play
                                    // circle on the art: title goes below.
                                    captionBelow: true,
                                    onTap: {
                                        speak(episodeTitle(episode))
                                        store.play(episode)
                                    }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var kidMoreInfo: some View {
        VStack(alignment: .leading, spacing: 12) {
            metaChips
            if let overview = item.overview, !overview.isEmpty {
                let wantsToggle = synopsisWantsToggle(overview)
                VStack(alignment: .leading, spacing: 4) {
                    Text(overview)
                        .font(theme.body(17, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .lineSpacing(4)
                        .lineLimit(synopsisLineLimit(
                            expanded: synopsisExpanded,
                            wantsToggle: wantsToggle,
                            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                        ))
                        .onTapGesture { ReadAloud.shared.speak("\(item.name). \(overview)") }
                    if wantsToggle { SynopsisToggle(expanded: $synopsisExpanded) }
                }
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
    }

    private var header: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 28) {
                    headerPoster
                    headerDetails
                }
            } else {
                HStack(alignment: .bottom, spacing: 28) {
                    headerPoster
                    headerDetails
                }
            }
        }
    }

    private var headerPoster: some View {
        ItemImageView(
            remoteURL: store.imageURL(for: item, maxWidth: 600),
            localURL: store.localImageURL(for: item),
            seedText: item.name,
            aspect: Metrics.posterAspect
        )
        .frame(width: Metrics.posterWidthLarge)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.posterRadius, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 22, y: 18)
    }

    private var headerDetails: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.name)
                .font(theme.display(46, weight: .semibold))
                .foregroundColor(theme.text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)

            metaChips

            // File type / size / codecs — grown-up mode only (DS m9).
            if theme.mode == .grownup, let info = mediaInfo, !info.chips.isEmpty {
                Text(info.chips.joined(separator: "  ·  "))
                    .font(theme.body(15, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .padding(.top, 10)
            }

            if let overview = item.overview, !overview.isEmpty {
                let wantsToggle = synopsisWantsToggle(overview)
                VStack(alignment: .leading, spacing: 4) {
                    Text(overview)
                        .font(theme.body(17, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .lineSpacing(4)
                        // The character heuristic assumes 1.0× type — at
                        // AX sizes a toggle-less synopsis renders
                        // unclamped so clamped-without-toggle is
                        // impossible (see synopsisLineLimit).
                        .lineLimit(synopsisLineLimit(
                            expanded: synopsisExpanded,
                            wantsToggle: wantsToggle,
                            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                        ))
                        // Read-aloud coverage for pre-readers:
                        // tapping the synopsis reads title + overview.
                        .onTapGesture {
                            ReadAloud.shared.speak("\(item.name). \(overview)")
                        }
                    if wantsToggle {
                        SynopsisToggle(expanded: $synopsisExpanded)
                    }
                }
                // Measure cap: long synopses stop at a readable column
                // instead of running the full iPad width (~640pt, the
                // same cap the Home hero uses).
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.top, 18)
            }

            actionRow(includePlay: true)
                .padding(.top, 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
    }

    // MARK: - Meta chips

    private var metaChipTexts: [String] {
        var chips: [String] = []
        if let rating = item.officialRating, !rating.isEmpty {
            chips.append(rating)
        }
        if let year = item.productionYear {
            chips.append(String(year))
        }
        if item.isSeries {
            // A series' childCount is its SEASON count; prefer the loaded
            // (parental-filtered) episodes, then the server's episode total.
            let count = episodes.isEmpty ? item.recursiveItemCount : store.visibleItems(episodes).count
            if let count, count > 0 { chips.append(count == 1 ? "1 episode" : "\(count) episodes") }
        } else if item.isCollection {
            let count = item.childCount ?? item.recursiveItemCount ?? (collectionItems.isEmpty ? nil : collectionItems.count)
            if let count { chips.append("\(count) title\(count == 1 ? "" : "s")") }
        } else if let minutes = item.runtimeMinutes {
            chips.append("\(minutes) min")
        }
        return chips
    }

    private var metaChips: some View {
        HStack(spacing: 10) {
            ForEach(metaChipTexts, id: \.self) { chip in
                Text(chip)
                    .font(theme.display(15, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(theme.surface))
            }
        }
    }

    // MARK: - Action row (Play / Download / Favorite)

    private var playOfflineLocked: Bool {
        !item.isGroup && store.offline && downloadRecord?.phase != .done
    }

    /// A series has nothing to play until its episode list resolves (the
    /// play target is picked from it) — a Play that silently no-ops while
    /// the list loads (or failed) reads as broken, so it disables instead.
    /// Offline non-downloaded movies/episodes also disable rather than
    /// opening the player into an error panel.
    private var playDisabled: Bool {
        if item.isSeries {
            return episodesState == .loading || seriesPlayTarget == nil
        }
        return playOfflineLocked
    }

    /// The buttons, and beneath them the Version menu when the title has
    /// more than one (a row of its own — the buttons already fill this one).
    private func actionRow(includePlay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            actionButtons(includePlay: includePlay)
            #if os(iOS)
            if !item.isCollection, versions.count > 1 {
                VersionMenu(
                    versions: versions,
                    selectedID: selectedVersionID,
                    note: savedVersionNote,
                    onSelect: selectVersion
                )
            }
            #endif
        }
    }

    /// The stored choice while the server still lists it, else the primary —
    /// the version Play will actually use.
    private var selectedVersionID: String {
        let stored = store.preferredMediaSourceID(for: item)
        if let stored, versions.contains(where: { $0.id == stored }) { return stored }
        return versions.first?.id ?? ""
    }

    private var savedVersionNote: String? {
        MediaVersions.savedCopyNote(
            hasSavedCopy: downloadRecord?.phase == .done,
            savedSourceID: downloadRecord?.mediaSourceID,
            selectedSourceID: selectedVersionID,
            itemID: item.id,
            versions: versions
        )
    }

    /// Remembers the choice for this profile (every play path reads it from
    /// the store) and refreshes the info line and size estimates.
    private func selectVersion(_ sourceID: String) {
        store.setPreferredVersion(sourceID, for: item)
        Task { mediaInfo = await store.mediaInfo(for: item) }
    }

    /// Diameter of the Download / Favorite / Watched circles.
    private static let actionCircle: CGFloat = 60

    private func actionButtons(includePlay: Bool) -> some View {
        HStack(alignment: .center, spacing: 18) {
            // A collection has no media of its own — playing happens from
            // the member tiles below.
            if includePlay && !item.isCollection {
                // speaksLabel: false — playTapped speaks the fuller
                // "Play/Resume <title>" line; one speech per tap.
                PillButton(
                    label: playOfflineLocked ? AppCopy.needsInternet : playLabel,
                    icon: playOfflineLocked ? "wifi.slash" : "play.fill",
                    style: .primary,
                    speaksLabel: false
                ) {
                    playTapped()
                }
                .disabled(playDisabled)
                .opacity(playDisabled ? 0.5 : 1)
                .accessibilityHint(playOfflineLocked ? AppCopy.needsInternetHint : "")
            }

            VStack(spacing: 7) {
                // This iPad screen is also compiled into the tvOS target, where
                // SwiftUI Menu is unavailable (tvOS 16) — but tvOS uses
                // TVDetailScreen, so the fallback below never actually shows.
                #if os(iOS)
                if downloadRecord?.phase == nil && store.profileIsGrownUp {
                    // Grown-ups get quality options with size estimates; kids
                    // stay on the parent-configured default quality (no 2.3 GB
                    // Original trap on 32 GB iPads).
                    DownloadQualityMenu(
                        sizeFor: downloadSizeText,
                        onSelect: { quality in
                            Task { await store.requestDownload(item, quality: quality) }
                        }
                    ) {
                        DownloadGlyph(phase: nil, size: Self.actionCircle, idleStyle: .flat)
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityLabel(item.isGroup ? theme.copy.saveAll : theme.copy.save)
                } else {
                    Button(action: downloadTapped) {
                        DownloadGlyph(
                            phase: downloadRecord?.phase,
                            progress: downloadRecord?.progress ?? 0,
                            size: Self.actionCircle,
                            idleStyle: .flat
                        )
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityLabel(item.isGroup && downloadRecord?.phase == nil
                        ? theme.copy.saveAll : downloadCaption)
                    .accessibilityIdentifier("download-button")
                }
                #else
                DownloadButton(
                    phase: downloadRecord?.phase,
                    progress: downloadRecord?.progress ?? 0,
                    size: Self.actionCircle
                ) {
                    downloadTapped()
                }
                #endif
                Text(downloadCaption)
                    .font(theme.display(13, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            // The caption hangs below the circle, so the stack's own centre is
            // below the circle's. Report the circle's centre instead, so it
            // lines up with Play / Favorite / Watched.
            .alignmentGuide(VerticalAlignment.center) { _ in Self.actionCircle / 2 }

            Button(action: {
                let willBeFavorite = !store.isFavorite(item)
                store.toggleFavorite(item)
                speak(willBeFavorite
                    ? (theme.mode == .kid ? "Added to my favorites!" : "Added to favorites")
                    : "Removed from favorites")
            }) {
                Image(systemName: store.isFavorite(item) ? "heart.fill" : "heart")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(store.isFavorite(item) ? theme.accent2 : theme.dim)
                    .frame(width: Self.actionCircle, height: Self.actionCircle)
                    .background(Circle().fill(theme.card))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(store.isFavorite(item) ? "Remove favorite" : "Add favorite")

            // Explicit watched toggle — grown-up PROFILES only (identity,
            // Kids don't get bulk-marking, and the cosmetic
            // "Grown-up look" grants nothing).
            if store.profileIsGrownUp {
                watchedButton
            }
        }
    }

    /// A group's currently-loaded children — passed with a group-level mark
    /// so already-rendered episode/member lists flip coherently.
    private var loadedChildren: [MediaItem] {
        if item.isSeries { return episodes }
        if item.isCollection { return collectionItems }
        return []
    }

    /// Grown-up-profile-only mark watched/unwatched.
    private var watchedButton: some View {
        Button(action: {
            store.setPlayed(item, played: !store.isPlayed(item), children: loadedChildren)
        }) {
            Image(systemName: store.isPlayed(item) ? "checkmark.circle.fill" : "checkmark.circle")
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(store.isPlayed(item) ? Palette.good : theme.dim)
                .frame(width: Self.actionCircle, height: Self.actionCircle)
                .background(Circle().fill(theme.card))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(store.isPlayed(item) ? theme.copy.markUnwatched : theme.copy.markWatched)
        .accessibilityIdentifier("detail-watched")
    }

    /// Shared rule (AppStore.seriesPlayTarget): first episode with a resume
    /// position, else first unplayed, else first. Kids pick only among the
    /// episodes they can see; grown-ups keep the full list.
    private var seriesPlayTarget: MediaItem? {
        let candidates = store.profileIsGrownUp ? episodes : store.visibleItems(episodes)
        return AppStore.seriesPlayTarget(in: candidates) { store.resumeFraction(for: $0) }
    }

    private var playLabel: String {
        if item.isSeries {
            guard let target = seriesPlayTarget else { return "Play" }
            if (store.resumeFraction(for: target.id) ?? 0) > 0.01 { return "Resume" }
            if let index = target.indexNumber { return "Play Episode \(index)" }
            return "Play"
        }
        return (store.resumeFraction(for: item.id) ?? 0) > 0.01 ? "Resume" : "Play"
    }

    private func playTapped() {
        if item.isSeries {
            if let target = seriesPlayTarget {
                speak(episodeTitle(target))
                store.play(target)
            }
        } else {
            speak(playLabel == "Resume" ? "Resume \(item.name)" : "Play \(item.name)")
            store.play(item)
        }
    }

    private var downloadCaption: String {
        switch downloadRecord?.phase {
        case .done: return theme.copy.savedShort
        case .downloading:
            return "\(theme.copy.saving) \(Int((downloadRecord?.progress ?? 0) * 100).clampedPercentText)"
        case .queued: return "Waiting"
        case .paused: return "Paused"
        case .failed: return "Try again"
        case nil:
            // A series with some episodes saved but not all.
            let saved = item.isSeries ? store.downloadSummary(forGroup: item).saved : 0
            if saved > 0, let total = seriesEpisodeTotal { return "\(saved) of \(total) saved" }
            return item.isGroup ? theme.copy.saveAll : theme.copy.save
        }
    }

    private func downloadTapped() {
        let phase = downloadRecord?.phase
        if item.isGroup, let phase, phase != .done {
            // A group's controls act on its unfinished episodes only — the
            // single-item paths below would resume nothing (the children
            // already exist) or, worse, offer to delete what is saved.
            switch phase {
            case .paused, .failed: manageDownload { store.resumeDownloads(forGroup: item) }
            default: manageDownload { showGroupDownloadOptions = true }
            }
            return
        }
        if phase == nil || phase == .failed {
            if item.isGroup && !store.profileIsGrownUp {
                // "Save all" on a whole series can fill a 32 GB kid iPad in
                // one stray tap — require parent proof for bulk group saves.
                manageDownload { Task { await store.requestDownload(item) } }
            } else {
                // Single movie/episode save (or retry) stays a single friendly tap.
                Task { await store.requestDownload(item) }
            }
        } else if phase == .paused {
            // A paused download's obvious next step is to continue it —
            // cancelling stays available on the Downloads screen.
            manageDownload { Task { await store.resumeDownload(item) } }
        } else {
            manageDownload { requestRemoval(item) }
        }
    }

    /// Kid profiles: resuming, cancelling or removing a save sits behind the
    /// same parent proof as Saved's Manage; starting one stays a single tap.
    private func manageDownload(_ action: @escaping () -> Void) {
        if store.profileIsGrownUp {
            action()
        } else {
            store.requestParentProof(reason: theme.copy.manageDownloadsReason, then: action)
        }
    }

    /// Estimated size label for a quality tier in the download menu; nil (no
    /// size shown) for groups or when the runtime/source size is unknown.
    private func downloadSizeText(_ quality: DownloadQuality) -> String? {
        guard let bytes = store.estimatedDownloadBytes(
            for: item, quality: quality, sourceSize: mediaInfo?.sizeBytes
        ) else { return nil }
        return (quality.isOriginal ? "" : "~") + ByteFormat.string(bytes)
    }

    // MARK: - Remove-download confirmation
    // One stray tap on the inviting "Saved" checkmark must never silently
    // delete a download (for a series it would wipe every episode), so
    // anything past "not downloaded" asks first.

    private func requestRemoval(_ target: MediaItem) {
        pendingRemoval = target
        confirmRemoval = true
        speak(removalAlertTitle)
    }

    /// Completed child downloads linked to a series or collection.
    private func savedEpisodeCount(for group: MediaItem) -> Int {
        store.downloadsByID.values
            .filter { $0.seriesID == group.id && $0.phase == .done }
            .count
    }

    private var pendingRemovalIsSaved: Bool {
        guard let target = pendingRemoval else { return false }
        if target.isGroup { return savedEpisodeCount(for: target) > 0 }
        return store.downloadsByID[target.id]?.phase == .done
    }

    private var removalAlertTitle: String {
        guard let target = pendingRemoval else { return "Remove this?" }
        if target.isGroup {
            let noun = target.isSeries ? "episode" : "video"
            let saved = savedEpisodeCount(for: target)
            if saved == 1 { return "Remove the saved \(noun)?" }
            if saved > 1 { return "Remove all \(saved) saved \(noun)s?" }
            return "Stop saving these \(noun)s?"
        }
        return pendingRemovalIsSaved ? "Remove this saved video?" : "Stop saving this video?"
    }

    private var removalAlertMessage: String {
        guard let target = pendingRemoval else { return "" }
        if pendingRemovalIsSaved {
            return "\(target.name) won't be here to watch without the internet."
        }
        return "\(target.name) will stop saving to this iPad."
    }

    private var removalConfirmLabel: String {
        pendingRemovalIsSaved ? "Remove" : "Stop saving"
    }

    private var removalCancelLabel: String {
        pendingRemovalIsSaved ? "Keep it" : "Keep saving"
    }

    // MARK: - Tags

    private var allTags: [String] {
        var seen = Set<String>()
        return ((item.tags ?? []) + (item.genres ?? [])).filter { seen.insert($0).inserted }
    }

    private var tagsView: some View {
        DetailTagFlowLayout(spacing: 10) {
            ForEach(allTags, id: \.self) { tag in
                TagChip(name: tag) {
                    speak(tag)
                    store.go(.grid(GridSpec(title: tag, kind: .tag(tag))))
                }
            }
        }
    }

    // MARK: - Episodes (series)

    /// Auto-save is a low-stakes playback preference, not restricted content,
    /// so the switch applies directly — no grown-up gate. Off unless turned on
    /// for this series; it displays the same switch the download hook reads,
    /// so it never lies about what will happen.
    private var autoNextBinding: Binding<Bool> {
        Binding(
            get: { store.autoDownloadNextEnabled(forSeries: item.id) },
            set: { newValue in
                store.setAutoSaveNext(seriesID: item.id, on: newValue)
            }
        )
    }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                if let heading = episodesHeading {
                    Text(heading)
                        .font(theme.display(28, weight: .semibold))
                        .foregroundColor(theme.text)
                }
                Spacer()
                // Grown-up-only: prevents kids from flipping auto-save on and
                // quietly filling a 32 GB iPad.
                if store.profileIsGrownUp {
                    HStack(spacing: 10) {
                        Text("Auto-save next episodes")
                            .font(theme.display(15, weight: .semibold))
                            .foregroundColor(theme.dim)
                        Toggle("", isOn: autoNextBinding)
                            .labelsHidden()
                            .tint(theme.accent)
                    }
                }
            }

            if episodesState == .loading {
                HStack(spacing: 12) {
                    ProgressView().tint(theme.accent)
                    Text(theme.copy.episodesLoading)
                        .font(theme.body(15, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                .padding(.vertical, 24)
            } else if episodesState == .failed {
                // Failed ≠ empty: the episode list never arrived.
                EmptyStateView(
                    icon: "wifi.exclamationmark",
                    title: theme.copy.episodesLoadFailed,
                    hint: theme.copy.loadFailedHint,
                    ctaLabel: theme.copy.tryAgain
                ) {
                    Task { await loadEpisodes() }
                }
            } else {
                let groups = seasonGroups
                // Multi-season series get a season picker filtering the
                // list; flat/single-season libraries render exactly as
                // before (every episode, no chrome).
                if groups.count > 1 {
                    SeasonPickerRow(groups: groups, selectedID: $selectedSeasonID) { group in
                        speak(group.label)
                    }
                }
                // Lazy: a 100-episode season no longer builds every row up
                // front (the old eager VStack did).
                LazyVStack(spacing: 12) {
                    ForEach(listedEpisodes(in: groups)) { episode in
                        episodeRow(episode)
                    }
                }
            }
        }
        .padding(.top, 10)
    }

    /// All visible episodes for the selected season — kept complete even when
    /// the kid strip shows the first 6 above the fold, so parents can still
    /// save any individual episode (1–6 included) without overlaying tiny
    /// download buttons on the kid strip thumbnails.
    private func listedEpisodes(in groups: [SeasonGroup]) -> [MediaItem] {
        displayedEpisodes(in: groups)
    }

    /// "Episodes" for grown-ups (and kids without a strip); "All episodes"
    /// under a kid strip.
    private var episodesHeading: String? {
        guard !store.profileIsGrownUp, !kidStripEpisodes.isEmpty else { return "Episodes" }
        return "All episodes"
    }

    /// Episodes for the selected season — or every episode when the series
    /// has a single (or no) season grouping.
    private func displayedEpisodes(in groups: [SeasonGroup]) -> [MediaItem] {
        guard groups.count > 1 else { return groups.first?.episodes ?? [] }
        return SeasonGroup.selected(in: groups, id: selectedSeasonID)?.episodes ?? []
    }

    private func episodeRow(_ episode: MediaItem) -> some View {
        let record = store.downloadsByID[episode.id]
        let locked = store.offline && record?.phase != .done

        return HStack(alignment: .center, spacing: 18) {
            Button(action: {
                if !locked {
                    speak(episodeTitle(episode))
                    store.play(episode)
                }
            }) {
                HStack(alignment: .center, spacing: 18) {
                    ItemImageView(
                        remoteURL: store.imageURL(for: episode),
                        localURL: store.localImageURL(for: episode),
                        seedText: episode.seriesName ?? episode.name,
                        aspect: Metrics.thumbAspect
                    )
                    .frame(width: 150)
                    .overlay(
                        ZStack {
                            Color.black.opacity(0.25)
                            Image(systemName: locked ? "wifi.slash" : "play.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(Color.black.opacity(0.35)))
                        }
                    )
                    .overlay(alignment: .bottom) {
                        if let fraction = store.resumeFraction(for: episode.id), fraction > 0 {
                            KidProgressBar(fraction: fraction, height: 4)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Text(episodeTitle(episode))
                                .font(theme.display(19, weight: .semibold))
                                .foregroundColor(theme.text)
                                .lineLimit(1)
                            if store.isPlayed(episode) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(Palette.good)
                                    .accessibilityLabel(AppCopy.watched)
                            }
                        }
                        if let overview = episode.overview, !overview.isEmpty {
                            Text(overview)
                                .font(theme.body(14, weight: .semibold))
                                .foregroundColor(theme.dim)
                                .lineLimit(2)
                        }
                        if let minutes = episode.runtimeMinutes {
                            Text("\(minutes) min")
                                .font(theme.body(14, weight: .semibold))
                                .foregroundColor(theme.dim)
                                .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle(enabled: !locked))
            .accessibilityLabel("Play \(episode.name)")

            DownloadButton(
                phase: record?.phase,
                progress: record?.progress ?? 0,
                size: 48
            ) {
                if record == nil || record?.phase == .failed {
                    // First download / retry stays a single friendly tap.
                    Task { await store.requestDownload(episode) }
                } else {
                    manageDownload { requestRemoval(episode) }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: Metrics.thumbRadius, style: .continuous)
                .fill(theme.card)
        )
        .opacity(locked ? 0.45 : 1)
        // Long-press mark watched/unwatched (grown-up PROFILES, iOS only —
        // this file also compiles into tvOS, where the helper is a no-op).
        .markWatchedContextMenu(
            isWatched: store.isPlayed(episode),
            enabled: store.profileIsGrownUp && !locked,
            copy: theme.copy
        ) { store.setPlayed(episode, played: $0) }
    }

    // MARK: - Collection members (BoxSet)

    private var collectionSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("In this collection")
                .font(theme.display(28, weight: .semibold))
                .foregroundColor(theme.text)

            if collectionState == .loading {
                Text(theme.copy.collectionLoading)
                    .font(theme.body(16, weight: .semibold))
                    .foregroundColor(theme.dim)
            } else if collectionState == .failed {
                EmptyStateView(
                    icon: "wifi.exclamationmark",
                    title: theme.copy.loadFailedTitle,
                    hint: theme.copy.loadFailedHint,
                    ctaLabel: theme.copy.tryAgain
                ) {
                    Task { await loadEpisodes() }
                }
            } else if collectionItems.isEmpty {
                // Loaded but genuinely empty — never an eternal "Loading…".
                Text(store.offline
                    ? "Connect to the internet to see what's inside."
                    : theme.copy.collectionEmpty)
                    .font(theme.body(16, weight: .semibold))
                    .foregroundColor(theme.dim)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Metrics.gridGap) {
                        ForEach(store.visibleItems(collectionItems)) { member in
                            PosterCard(
                                item: member,
                                imageURL: store.imageURL(for: member),
                                localImageURL: store.localImageURL(for: member),
                                resumeFraction: store.resumeFraction(for: member.id),
                                downloadPhase: store.downloadState(for: member)?.phase,
                                downloadProgress: store.downloadState(for: member)?.progress ?? 0,
                                isDimmed: store.offline && store.downloadState(for: member)?.phase != .done,
                                onTap: {
                                    speak(member.name)
                                    store.go(.detail(member))
                                }
                            )
                        }
                    }
                }
            }
        }
        .padding(.top, 10)
    }

    private func episodeTitle(_ episode: MediaItem) -> String {
        if let index = episode.indexNumber {
            return "\(index). \(episode.name)"
        }
        return episode.name
    }

    // MARK: - Extras (SpecialFeatures — server-local bonus content)

    private var extrasSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(theme.copy.extrasRow)
                .font(theme.display(28, weight: .semibold))
                .foregroundColor(theme.text)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Metrics.gridGap) {
                    ForEach(extras) { extra in
                        ThumbCard(
                            item: extra,
                            imageURL: store.thumbImageURL(for: extra),
                            localImageURL: store.localThumbImageURL(for: extra),
                            onTap: {
                                speak(extra.name)
                                store.play(extra)
                            }
                        )
                    }
                }
            }
        }
        .padding(.top, 10)
    }

    // MARK: - More like this (Similar)

    private var similarSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(theme.copy.moreLikeThisRow)
                .font(theme.display(28, weight: .semibold))
                .foregroundColor(theme.text)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Metrics.gridGap) {
                    ForEach(similar) { member in
                        PosterCard(
                            item: member,
                            imageURL: store.imageURL(for: member),
                            localImageURL: store.localImageURL(for: member),
                            resumeFraction: store.resumeFraction(for: member.id),
                            downloadPhase: store.downloadState(for: member)?.phase,
                            downloadProgress: store.downloadState(for: member)?.progress ?? 0,
                            isDimmed: store.offline && store.downloadState(for: member)?.phase != .done,
                            isWatched: store.isPlayed(member),
                            onTap: {
                                speak(member.name)
                                store.go(.detail(member))
                            }
                        )
                    }
                }
            }
        }
        .padding(.top, 10)
    }

    // MARK: - Cast & crew (grown-up only; no navigation in v1)

    private var peopleSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(theme.copy.castAndCrewRow)
                .font(theme.display(28, weight: .semibold))
                .foregroundColor(theme.text)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 22) {
                    ForEach(people) { person in
                        PersonTile(
                            person: person,
                            imageURL: store.personImageURL(for: person)
                        )
                    }
                }
            }
        }
        .padding(.top, 10)
    }

    // MARK: - Read aloud

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }

    // MARK: - Episode loading

    /// Online: fetch from the API (failures land in the visible failed
    /// states, never a silent empty list). Offline: the store rebuilds the
    /// children from the download manifest's metadata snapshots so the
    /// screen still works with no network at all.
    private func loadEpisodes() async {
        // The item's own server position feeds its Resume label too.
        store.mergeServerResume([item])
        // Playable items carry file/size/codec details for the info line and
        // the download size estimates.
        if !item.isGroup {
            mediaInfo = await store.mediaInfo(for: item)
            // Rides on the same cached PlaybackInfo as the line above.
            versions = await store.mediaVersions(for: item)
        }
        if item.isCollection {
            if collectionItems.isEmpty { collectionState = .loading }
            let result = await store.fetchCollectionItems(for: item)
            switch result {
            case .success(let members):
                collectionItems = members
                collectionState = members.isEmpty ? .empty : .loaded
            case .failure:
                // Failed shows only with nothing cached — a failed re-fetch
                // never blanks members that are already on screen.
                collectionState = collectionItems.isEmpty ? .failed : .loaded
            }
            return
        }
        guard item.isSeries else { return }
        if episodes.isEmpty { episodesState = .loading }
        let result = await store.fetchEpisodes(seriesID: item.id)
        switch result {
        case .success(let list):
            // Fold server positions into local resume state so the Resume
            // labels below reflect cross-device progress.
            store.mergeServerResume(list)
            episodes = list
            episodesState = list.isEmpty ? .empty : .loaded
            seedSelectedSeason()
        case .failure:
            // Failed shows only with nothing cached — a failed re-fetch
            // never blanks an episode list that's already on screen.
            episodesState = episodes.isEmpty ? .failed : .loaded
        }
    }

    /// Extras, similar titles, and (grown-up-profile) cast & crew — fetched
    /// in parallel, best-effort, never blocking the main content. Server-
    /// only: offline the rows simply don't render. The people fetch is
    /// identity-gated, matching the render condition.
    private func loadEnrichment() async {
        guard !store.offline else { return }
        async let extrasFetch = store.specialFeatures(for: item)
        async let similarFetch = store.similarItems(for: item)
        extras = await extrasFetch
        similar = await similarFetch
        if store.profileIsGrownUp {
            people = await store.people(for: item)
        }
    }

    /// Season picker follows the play target: the season of the episode
    /// Resume points at opens selected, so the resumed episode is never
    /// hidden behind the default first season. Only seeds an untouched
    /// picker (nil), and only once — a user's selection is never clobbered
    /// by a refresh. No season data → nil → the first group (unchanged).
    private func seedSelectedSeason() {
        guard selectedSeasonID == nil,
              let season = seriesPlayTarget?.parentIndexNumber
        else { return }
        selectedSeasonID = SeasonGroup(season: season, episodes: []).id
    }
}

// MARK: - Helpers

private extension Int {
    /// "NN%" clamped to 0...100 so the caption never shows odd values.
    var clampedPercentText: String { "\(Swift.min(100, Swift.max(0, self)))%" }
}

/// Minimal wrap layout for the tag chip cloud (iOS 16 `Layout`).
private struct DetailTagFlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offsets = arrange(maxWidth: bounds.width, subviews: subviews).offsets
        for (subview, offset) in zip(subviews, offsets) {
            subview.place(
                at: CGPoint(x: bounds.minX + offset.x, y: bounds.minY + offset.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, offsets: [CGPoint]) {
        var offsets: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            offsets.append(CGPoint(x: x, y: y))
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x + size.width)
            x += size.width + spacing
        }
        return (CGSize(width: maxX, height: y + rowHeight), offsets)
    }
}
