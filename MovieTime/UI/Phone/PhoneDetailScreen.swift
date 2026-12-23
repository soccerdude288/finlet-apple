import SwiftUI

// MARK: - PhoneDetailScreen
// Detail: 236px backdrop fading into the bg, floating back circle
// (38), poster 116×174 overlapping −72 beside title + meta chips, overview,
// full-width Play/Resume (height 50, dark text), DownloadButton 50, heart 50,
// status caption, tag chips, and the series episode list with the
// "Auto-save next" switch.

struct PhoneDetailScreen: View {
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
    /// Wiggle counter for a Play tap that can't work right now (offline,
    /// nothing downloaded) — same feedback as the dimmed cards.
    @State private var playShakes: CGFloat = 0
    /// Synopsis expanded past its 3-line clamp. An
    /// unclamped overview pushed the actions off-screen.
    @State private var synopsisExpanded = false
    /// Selected `SeasonGroup.id`; nil → the first group.
    @State private var selectedSeasonID: String?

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
        // The scroll content ignores the top safe area (the backdrop runs
        // under the now-visible status bar), but the pinned back button is a
        // sibling in a ZStack that RESPECTS it — anchoring the overlay to
        // the ignoring view would park the 44pt button under the clock.
        ZStack(alignment: .topLeading) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    backdrop
                    posterHeader
                    overviewView
                    actionRow
                    statusCaption
                    tagsView
                    if item.isSeries { episodesSection }
                    if item.isCollection { collectionSection }
                    if !extras.isEmpty { extrasSection }
                    if !similar.isEmpty { similarSection }
                    // Identity-gated: the profile, never the mode.
                    if store.profileIsGrownUp, !people.isEmpty { peopleSection }
                    Spacer(minLength: PhoneMetrics.tabBarClearance)
                }
            }
            .ignoresSafeArea(edges: .top)

            backButton
        }
        .background(theme.bg.ignoresSafeArea())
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
        }
        .task { await loadChildren() }
        .task { await loadEnrichment() }
    }

    // MARK: Backdrop + back

    private var backdrop: some View {
        GeometryReader { geo in
            ItemImageView(
                remoteURL: store.imageURL(for: item, kind: .backdrop, maxWidth: 900),
                localURL: store.localImageURL(for: item, kind: .backdrop),
                seedText: item.name,
                aspect: geo.size.width / max(geo.size.height, 1)
            )
        }
        .frame(height: 236)
        .clipped()
        .overlay(
            LinearGradient(
                stops: [
                    .init(color: theme.bg, location: 0),
                    .init(color: .clear, location: 0.55),
                ],
                startPoint: .bottom,
                endPoint: .top
            )
        )
        // Short top scrim: the backdrop now runs under the visible status
        // bar — keep the clock/battery glyphs legible over bright art.
        .overlay(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.45), location: 0),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 70)
        }
    }

    private var backButton: some View {
        Button(action: { store.back() }) {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.white)
                // ≥44pt target (kid pass) — the glyph stays the same size.
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.black.opacity(0.45)))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Back")
        .accessibilityIdentifier("detail-back")
        .padding(.leading, PhoneMetrics.pad)
        .padding(.top, 10)
    }

    // MARK: Poster + title + meta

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
        // File type / size / resolution / codecs — grown-up mode only
        // (kids don't need HEVC/bitrate trivia — DS m9).
        if theme.mode == .kid { return chips }
        return chips + (mediaInfo?.chips ?? [])
    }

    private var posterHeader: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 14) {
                    posterArtwork
                    titleAndMeta
                }
            } else {
                HStack(alignment: .bottom, spacing: 14) {
                    posterArtwork
                    titleAndMeta
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.top, -72)
    }

    private var posterArtwork: some View {
        ItemImageView(
            remoteURL: store.imageURL(for: item, maxWidth: 400),
            localURL: store.localImageURL(for: item),
            seedText: item.name,
            aspect: PhoneMetrics.posterAspect
        )
        .frame(width: 116, height: 174)
        .clipShape(RoundedRectangle(cornerRadius: theme.posterRadius, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 17, y: 10)
    }

    private var titleAndMeta: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.name)
                .font(theme.display(23, weight: theme.mode == .kid ? .semibold : .medium))
                .foregroundColor(theme.text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            TagWrapLayout(spacing: 6) {
                ForEach(metaChipTexts, id: \.self) { chip in
                    Text(chip)
                        .font(theme.body(11, weight: .bold))
                        .foregroundColor(theme.dim)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 6, style: .continuous)
                                .fill(theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 6, style: .continuous)
                                .strokeBorder(theme.hairline, lineWidth: 1)
                        )
                }
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var overviewView: some View {
        if let overview = item.overview, !overview.isEmpty {
            let wantsToggle = synopsisWantsToggle(overview, threshold: 120)
            VStack(alignment: .leading, spacing: 2) {
                Text(overview)
                    .font(theme.body(13.5, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .lineSpacing(4)
                    // 3-line clamp with More/Less — a long synopsis used to
                    // push Play below the fold (same fix as the iPad). At AX
                    // type sizes a toggle-less synopsis renders unclamped so
                    // clamped-without-toggle is impossible.
                    .lineLimit(synopsisLineLimit(
                        expanded: synopsisExpanded,
                        wantsToggle: wantsToggle,
                        isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                    ))
                    // Read-aloud coverage for pre-readers: tapping
                    // the synopsis reads the title + overview. No-op with
                    // the setting off (ReadAloud gates itself).
                    .onTapGesture {
                        ReadAloud.shared.speak("\(item.name). \(overview)")
                    }
                if wantsToggle {
                    SynopsisToggle(expanded: $synopsisExpanded)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PhoneMetrics.pad)
            .padding(.top, 14)
        }
    }

    // MARK: Actions

    /// Shared rule (AppStore.seriesPlayTarget): first episode with a resume
    /// position, else first unplayed, else first.
    private var seriesPlayTarget: MediaItem? {
        AppStore.seriesPlayTarget(in: episodes) { store.resumeFraction(for: $0) }
    }

    private var playLabel: String {
        if item.isSeries {
            if episodesState == .loading { return "Play" }
            guard let target = seriesPlayTarget else { return "Play" }
            if (store.resumeFraction(for: target.id) ?? 0) > 0.01 { return "Resume" }
            if let index = target.indexNumber { return "Play Episode \(index)" }
            return "Play"
        }
        return (store.resumeFraction(for: item.id) ?? 0) > 0.01 ? "Resume" : "Play"
    }

    /// Offline with nothing downloaded, this item can't play — the button
    /// dims and answers taps with the same wiggle/nudge as dimmed cards.
    private var playOfflineLocked: Bool {
        store.offline && !store.hasOfflineContent(item)
    }

    /// A series has nothing to play until its episode list resolves; a Play
    /// that silently no-ops while it loads (or failed) reads as broken.
    private var playDisabled: Bool {
        item.isSeries && (episodesState == .loading || seriesPlayTarget == nil)
    }

    /// The buttons, and beneath them the Version menu when the title has more
    /// than one (a row of its own — the buttons already fill this one).
    private var actionRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            actionButtons
            if !item.isCollection, versions.count > 1 {
                VersionMenu(
                    versions: versions,
                    selectedID: selectedVersionID,
                    note: savedVersionNote,
                    onSelect: selectVersion
                )
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.top, 16)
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

    private var actionButtons: some View {
        HStack(spacing: 10) {
            if !item.isCollection {
                Button(action: playTapped) {
                    HStack(spacing: 8) {
                        if item.isSeries && episodesState == .loading {
                            ProgressView().tint(Brand.inkOnAccent).scaleEffect(0.8)
                        } else {
                            Image(systemName: playOfflineLocked ? "wifi.slash" : "play.fill")
                                .font(.system(size: 15, weight: .bold))
                        }
                        Text(playLabel)
                            .font(theme.display(16, weight: .semibold))
                    }
                    .foregroundColor(Brand.inkOnAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: theme.buttonRadius, style: .continuous)
                            .fill(theme.accent)
                    )
                    .shadow(color: theme.accent.opacity(0.35), radius: 13, y: 6)
                    .opacity(playOfflineLocked || playDisabled ? 0.45 : 1)
                }
                .buttonStyle(CardPressStyle(enabled: !playOfflineLocked && !playDisabled))
                .disabled(playDisabled && !playOfflineLocked)
                .modifier(ShakeEffect(travel: 5, animatableData: playShakes))
                .accessibilityIdentifier("detail-play")
                .accessibilityHint(playOfflineLocked ? AppCopy.needsInternetHint : "")
            }

            if downloadRecord?.phase == nil {
                DownloadQualityMenu(
                    sizeFor: downloadSizeText,
                    onSelect: { quality in
                        Task { await store.requestDownload(item, quality: quality) }
                    }
                ) {
                    DownloadGlyph(phase: nil, size: 50, idleStyle: .flat)
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel(item.isGroup ? theme.copy.saveAll : theme.copy.save)
            } else {
                DownloadButton(
                    phase: downloadRecord?.phase,
                    progress: downloadRecord?.progress ?? 0,
                    size: 50
                ) {
                    downloadTapped()
                }
            }

            Button(action: { store.toggleFavorite(item) }) {
                Image(systemName: store.isFavorite(item) ? "heart.fill" : "heart")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(store.isFavorite(item) ? theme.accent2 : theme.dim)
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(theme.card))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(store.isFavorite(item) ? "Remove favorite" : "Add favorite")

            // Explicit watched toggle — grown-up PROFILES only (identity,
            // Kids don't get bulk-marking, and the cosmetic
            // "Grown-up look" grants nothing).
            if store.profileIsGrownUp {
                Button(action: {
                    store.setPlayed(item, played: !store.isPlayed(item), children: loadedChildren)
                }) {
                    Image(systemName: store.isPlayed(item) ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundColor(store.isPlayed(item) ? Palette.good : theme.dim)
                        .frame(width: 50, height: 50)
                        .background(Circle().fill(theme.card))
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel(store.isPlayed(item) ? theme.copy.markUnwatched : theme.copy.markWatched)
                .accessibilityIdentifier("detail-watched")
            }
        }
    }

    @ViewBuilder
    private var statusCaption: some View {
        let text: String? = {
            switch downloadRecord?.phase {
            case .done: return theme.copy.savedCaption
            case .downloading:
                let pct = min(100, max(0, Int((downloadRecord?.progress ?? 0) * 100)))
                return "\(theme.copy.saving) \(pct)%"
            case .queued: return "Waiting…"
            case .paused: return "Paused"
            case .failed: return "Couldn't save — tap to try again"
            case nil:
                // A series with some episodes saved but not all.
                let saved = item.isSeries ? store.downloadSummary(forGroup: item).saved : 0
                guard saved > 0, let total = seriesEpisodeTotal else { return nil }
                return "\(saved) of \(total) episodes saved"
            }
        }()
        if let text {
            Text(text)
                .font(theme.body(10.5, weight: .bold))
                .foregroundColor(theme.dim)
                .padding(.horizontal, PhoneMetrics.pad)
                .padding(.top, 7)
                .accessibilityIdentifier("detail-download-status")
        }
    }

    private func playTapped() {
        guard !playOfflineLocked else {
            // Same feedback as a dimmed card: soft haptic + wiggle + the
            // reason read aloud.
            Haptics.softNudge()
            withAnimation(.easeInOut(duration: 0.45)) { playShakes += 1 }
            ReadAloud.shared.speak(AppCopy.needsInternet)
            return
        }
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

    private func downloadTapped() {
        let phase = downloadRecord?.phase
        if item.isGroup, let phase, phase != .done {
            // A group's controls act on its unfinished episodes only — the
            // single-item paths below would resume nothing (the children
            // already exist) or, worse, offer to delete what is saved.
            switch phase {
            case .paused, .failed: store.resumeDownloads(forGroup: item)
            default: showGroupDownloadOptions = true
            }
            return
        }
        if phase == nil || phase == .failed {
            Task { await store.requestDownload(item) }
        } else if phase == .paused {
            // A paused download's obvious next step is to continue it —
            // cancelling stays available on the Downloads screen.
            Task { await store.resumeDownload(item) }
        } else {
            requestRemoval(item)
        }
    }

    private func downloadSizeText(_ quality: DownloadQuality) -> String? {
        guard let bytes = store.estimatedDownloadBytes(
            for: item, quality: quality, sourceSize: mediaInfo?.sizeBytes
        ) else { return nil }
        return (quality.isOriginal ? "" : "~") + ByteFormat.string(bytes)
    }

    // MARK: Remove-download confirmation (same safety net as the iPad)

    private func requestRemoval(_ target: MediaItem) {
        pendingRemoval = target
        confirmRemoval = true
        speak(removalAlertTitle)
    }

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
        return "\(target.name) will stop saving to this \(AppCopy.deviceWord)."
    }

    private var removalConfirmLabel: String {
        pendingRemovalIsSaved ? "Remove" : "Stop saving"
    }

    private var removalCancelLabel: String {
        pendingRemovalIsSaved ? "Keep it" : "Keep saving"
    }

    // MARK: Tags

    private var allTags: [String] {
        var seen = Set<String>()
        return ((item.genres ?? []) + (item.tags ?? [])).filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private var tagsView: some View {
        if !allTags.isEmpty {
            TagWrapLayout(spacing: 8) {
                ForEach(allTags, id: \.self) { tag in
                    PhoneChip(label: theme.copy.tagLabel(tag), color: Palette.chipColor(for: tag)) {
                        speak(tag)
                        let kind: GridKind = (item.genres ?? []).contains(tag) ? .genre(tag) : .tag(tag)
                        store.go(.grid(GridSpec(title: theme.copy.tagLabel(tag), kind: kind)))
                    }
                }
            }
            .padding(.horizontal, PhoneMetrics.pad)
            .padding(.top, 14)
        }
    }

    // MARK: Episodes (series)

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
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text("Episodes")
                    .font(theme.display(theme.mode == .kid ? 19 : 16, weight: .semibold))
                    .foregroundColor(theme.text)
                Spacer()
                HStack(spacing: 8) {
                    Text("Auto-save next")
                        .font(theme.body(11, weight: .bold))
                        .foregroundColor(theme.dim)
                    Toggle("", isOn: autoNextBinding)
                        .labelsHidden()
                        .tint(theme.accent)
                }
            }

            if episodesState == .loading {
                HStack(spacing: 10) {
                    ProgressView().tint(theme.accent)
                    Text(theme.copy.episodesLoading)
                        .font(theme.body(12.5, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                .padding(.vertical, 20)
            } else if episodesState == .failed {
                // Failed ≠ empty: the episode list never arrived.
                EmptyStateView(
                    icon: "wifi.exclamationmark",
                    title: theme.copy.episodesLoadFailed,
                    hint: theme.copy.loadFailedHint,
                    ctaLabel: theme.copy.tryAgain,
                    compact: true
                ) {
                    Task { await loadChildren() }
                }
            } else {
                let groups = SeasonGroup.group(store.visibleItems(episodes))
                // Multi-season series get the season chips; flat/single-
                // season libraries render exactly as before.
                if groups.count > 1 {
                    SeasonPickerRow(groups: groups, selectedID: $selectedSeasonID, compact: true) { group in
                        speak(group.label)
                    }
                }
                // Lazy: long seasons no longer build every row up front.
                LazyVStack(spacing: 14) {
                    ForEach(displayedEpisodes(in: groups)) { episode in
                        episodeRow(episode)
                    }
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.top, 18)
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

        return HStack(alignment: .center, spacing: 11) {
            Button {
                guard !locked else {
                    // Locked rows still answer: soft nudge + the reason.
                    Haptics.softNudge()
                    ReadAloud.shared.speak(AppCopy.needsInternet)
                    return
                }
                speak(episodeTitle(episode))
                store.play(episode)
            } label: {
                ItemImageView(
                    remoteURL: store.imageURL(for: episode),
                    localURL: store.localImageURL(for: episode),
                    seedText: episode.seriesName ?? episode.name,
                    aspect: Metrics.thumbAspect
                )
                .frame(width: 132)
                .overlay {
                    ZStack {
                        Circle().fill(Color.black.opacity(0.42))
                        Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 2)
                        Image(systemName: locked ? "wifi.slash" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .frame(width: 34, height: 34)
                }
                .overlay(alignment: .bottom) {
                    if let fraction = store.resumeFraction(for: episode.id), fraction > 0 {
                        KidProgressBar(fraction: fraction, height: 4)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))
            }
            .buttonStyle(CardPressStyle(enabled: !locked))
            .accessibilityLabel("Play \(episode.name)")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(episodeTitle(episode))
                        .font(theme.body(13, weight: .heavy))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                    if store.isPlayed(episode) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Palette.good)
                            .accessibilityLabel(AppCopy.watched)
                    }
                }
                if let overview = episode.overview, !overview.isEmpty {
                    Text(overview)
                        .font(theme.body(11.5, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .lineLimit(2)
                }
                if let minutes = episode.runtimeMinutes {
                    Text("\(minutes) min")
                        .font(theme.body(10.5, weight: .bold))
                        .foregroundColor(theme.dim)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            DownloadButton(
                phase: record?.phase,
                progress: record?.progress ?? 0,
                size: 38
            ) {
                if record == nil || record?.phase == .failed {
                    Task { await store.requestDownload(episode) }
                } else {
                    requestRemoval(episode)
                }
            }
        }
        .opacity(locked ? 0.45 : 1)
        // Long-press mark watched/unwatched (grown-up PROFILES — by identity).
        .markWatchedContextMenu(
            isWatched: store.isPlayed(episode),
            enabled: store.profileIsGrownUp && !locked,
            copy: theme.copy
        ) { store.setPlayed(episode, played: $0) }
    }

    // MARK: Collection members (BoxSet)

    private var collectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("In this collection")
                .font(theme.display(theme.mode == .kid ? 19 : 16, weight: .semibold))
                .foregroundColor(theme.text)

            if collectionState == .loading {
                Text(theme.copy.collectionLoading)
                    .font(theme.body(13, weight: .semibold))
                    .foregroundColor(theme.dim)
            } else if collectionState == .failed {
                EmptyStateView(
                    icon: "wifi.exclamationmark",
                    title: theme.copy.loadFailedTitle,
                    hint: theme.copy.loadFailedHint,
                    ctaLabel: theme.copy.tryAgain,
                    compact: true
                ) {
                    Task { await loadChildren() }
                }
            } else if collectionItems.isEmpty {
                // Loaded but genuinely empty — never an eternal "Loading…".
                Text(store.offline
                    ? "Connect to the internet to see what's inside."
                    : theme.copy.collectionEmpty)
                    .font(theme.body(13, weight: .semibold))
                    .foregroundColor(theme.dim)
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: PhoneMetrics.gap, alignment: .top), count: 3),
                    spacing: PhoneMetrics.gap
                ) {
                    ForEach(store.visibleItems(collectionItems)) { member in
                        PhonePosterCard(item: member, fluid: true) {
                            speak(member.name)
                            store.go(.detail(member))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.top, 18)
    }

    // MARK: Extras (SpecialFeatures — server-local bonus content)

    private var extrasSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(theme.copy.extrasRow)
                .font(theme.display(theme.mode == .kid ? 19 : 16, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.horizontal, PhoneMetrics.pad)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: PhoneMetrics.gap) {
                    ForEach(extras) { extra in
                        PhoneThumbCard(item: extra) {
                            speak(extra.name)
                            store.play(extra)
                        }
                    }
                }
                .padding(.horizontal, PhoneMetrics.pad)
            }
        }
        .padding(.top, 18)
    }

    // MARK: More like this (Similar)

    private var similarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(theme.copy.moreLikeThisRow)
                .font(theme.display(theme.mode == .kid ? 19 : 16, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.horizontal, PhoneMetrics.pad)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: PhoneMetrics.gap) {
                    ForEach(similar) { member in
                        PhonePosterCard(item: member) {
                            speak(member.name)
                            store.go(.detail(member))
                        }
                    }
                }
                .padding(.horizontal, PhoneMetrics.pad)
            }
        }
        .padding(.top, 18)
    }

    // MARK: Cast & crew (grown-up only; no navigation in v1)

    private var peopleSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(theme.copy.castAndCrewRow)
                .font(theme.display(16, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.horizontal, PhoneMetrics.pad)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(people) { person in
                        PersonTile(
                            person: person,
                            imageURL: store.personImageURL(for: person),
                            size: 64,
                            nameSize: 12.5,
                            roleSize: 11
                        )
                    }
                }
                .padding(.horizontal, PhoneMetrics.pad)
            }
        }
        .padding(.top, 18)
    }

    /// Extras, similar titles, and (grown-up-profile) cast & crew — fetched
    /// in parallel, best-effort, never blocking the main content. The
    /// people fetch is identity-gated, matching its render.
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

    /// A group's currently-loaded children — passed with a group-level mark
    /// so already-rendered episode/member lists flip coherently.
    private var loadedChildren: [MediaItem] {
        if item.isSeries { return episodes }
        if item.isCollection { return collectionItems }
        return []
    }

    private func episodeTitle(_ episode: MediaItem) -> String {
        if let index = episode.indexNumber {
            return "\(index). \(episode.name)"
        }
        return episode.name
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }

    // MARK: Loading

    /// Online: fetch from the API (failures land in the visible failed
    /// states, never a silent empty list). Offline: the store rebuilds the
    /// children from the download manifest's metadata snapshots.
    private func loadChildren() async {
        // The item's own server position feeds its Resume label too.
        store.mergeServerResume([item])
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

    /// Season picker follows the play target: the season of the episode
    /// Resume points at opens selected, so the resumed episode is never
    /// hidden behind the default first season. Only seeds an untouched
    /// picker (nil) — a user's selection is never clobbered by a refresh.
    private func seedSelectedSeason() {
        guard selectedSeasonID == nil,
              let season = seriesPlayTarget?.parentIndexNumber
        else { return }
        selectedSeasonID = SeasonGroup(season: season, episodes: []).id
    }
}
