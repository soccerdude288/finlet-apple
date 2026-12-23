import SwiftUI

// MARK: - Downloads screen (the offline home base)
// Renders ONLY from `store.downloadsByID` (metadata snapshots + local
// artwork/video) so it is fully usable with no network at all.

struct DownloadsScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false
    /// Measured grid width — real cell widths kill the `.adaptive` +
    /// fixed-poster ragged gutters. Seeded from the session cache
    /// so a fresh mount skips the one-frame `.adaptive` pop.
    @State private var gridWidth: CGFloat = GridWidthCache.width(for: .downloads)

    /// The single pending confirmation. One enum + ONE `.alert` — two
    /// sibling `.alert` modifiers on the same view are unreliable on iOS 16
    /// (the second can silently disable the first).
    private enum PendingConfirm: Identifiable {
        /// "Really remove this downloaded tile?"
        case remove(OfflineTile)
        /// "Stop an in-flight save?" (discards partial progress)
        case stopSaving(DownloadRecord)
        /// "Stop everything that hasn't finished?" — saved titles stay.
        case stopAll(count: Int)

        var id: String {
            switch self {
            case .remove(let tile): return "remove-\(tile.id)"
            case .stopSaving(let record): return "stop-\(record.itemID)"
            case .stopAll: return "stop-all"
            }
        }
    }

    @State private var pendingConfirm: PendingConfirm?
    /// The series whose saved episodes are showing in place of the grid.
    @State private var openSeriesID: String?
    @State private var managingRecord: DownloadRecord?
    /// Parent-unlocked management mode for kid profiles: keeps Remove/Manage
    /// controls completely off the kid grid until a grown-up unlocks them once
    /// from the header.
    @State private var managingDownloads = false

    init() {}

    // MARK: - Local data slices

    /// Every manifest record the CURRENT profile is allowed to see. Filtering
    /// happens here — at the record level — so blocked titles never render in
    /// any section, and a series tile disappears once all of its episodes are
    /// blocked (episode records carry the officialRating).
    private var allRecords: [DownloadRecord] {
        store.downloadsByID.values.filter { !store.isBlocked($0.item) }
    }

    /// Queued / downloading / paused / failed — the "Saving now" section.
    private var activeRecords: [DownloadRecord] {
        allRecords
            .filter { [.queued, .downloading, .paused, .failed].contains($0.phase) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private var doneRecords: [DownloadRecord] {
        allRecords.filter { $0.phase == .done }
    }

    /// One grid tile: a movie/video record, or a whole series collapsed
    /// from its downloaded episode records.
    private struct OfflineTile: Identifiable {
        var id: String
        var item: MediaItem
        var isSeries: Bool
        var episodeRecords: [DownloadRecord]
        var newestDate: Date
    }

    /// Episodes that share a seriesID collapse into ONE series tile; every
    /// other completed record is its own tile. Newest saves first.
    private var tiles: [OfflineTile] {
        var seriesGroups: [String: [DownloadRecord]] = [:]
        var singles: [DownloadRecord] = []
        for record in doneRecords {
            if record.item.type == .episode, let seriesID = record.seriesID ?? record.item.seriesId {
                seriesGroups[seriesID, default: []].append(record)
            } else {
                singles.append(record)
            }
        }

        var result: [OfflineTile] = singles.map { record in
            OfflineTile(
                id: record.itemID,
                item: record.item,
                isSeries: false,
                episodeRecords: [],
                newestDate: record.createdAt
            )
        }

        for (seriesID, records) in seriesGroups {
            let sorted = records.sorted(by: DownloadDisplay.episodeOrder)
            let name = sorted.compactMap(\.item.seriesName).first ?? "Series"
            let seriesItem = MediaItem(
                id: seriesID,
                name: name,
                type: .series,
                childCount: sorted.count
            )
            result.append(
                OfflineTile(
                    id: seriesID,
                    item: seriesItem,
                    isSeries: true,
                    episodeRecords: sorted,
                    newestDate: records.map(\.createdAt).max() ?? Date()
                )
            )
        }

        return result.sorted { $0.newestDate > $1.newestDate }
    }

    private var summaryLine: String {
        let bytes = ByteCountFormatter.string(fromByteCount: store.storageBytesUsed, countStyle: .file)
        return theme.copy.downloadsSummary(count: doneRecords.count, bytes: bytes)
    }

    // MARK: - Body

    private var openTile: OfflineTile? {
        guard let openSeriesID else { return nil }
        return tiles.first { $0.id == openSeriesID && $0.isSeries }
    }

    /// A kid's removals sit behind parent proof (or the already-unlocked
    /// header Manage mode).
    private func gatedRemoval(_ tile: OfflineTile) {
        if store.profileIsGrownUp || managingDownloads {
            pendingConfirm = .remove(tile)
        } else {
            store.requestParentProof(reason: theme.copy.manageDownloadsReason) {
                pendingConfirm = .remove(tile)
            }
        }
    }

    var body: some View {
        Group {
            if let tile = openTile {
                SavedEpisodesList(
                    seriesName: tile.item.name,
                    records: tile.episodeRecords,
                    compact: false,
                    canManage: store.profileIsGrownUp || managingDownloads,
                    onBack: { openSeriesID = nil },
                    onShowPage: { store.go(.detail(tile.item)) },
                    onRemoveEpisode: { record in
                        gatedRemoval(OfflineTile(
                            id: record.itemID,
                            item: record.item,
                            isSeries: false,
                            episodeRecords: [],
                            newestDate: record.createdAt
                        ))
                    },
                    onRemoveAll: { gatedRemoval(tile) }
                )
            } else {
                mainList
            }
        }
        .onDisappear { managingDownloads = false }
        .alert(
            confirmAlertTitle,
            isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ),
            presenting: pendingConfirm
        ) { confirm in
            switch confirm {
            case .remove(let tile):
                Button(theme.copy.removeConfirm, role: .destructive) {
                    store.cancelOrDelete(tile.item)
                    #if os(iOS)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    #endif
                }
                Button(theme.copy.removeCancel, role: .cancel) {}
            case .stopSaving(let record):
                Button(theme.copy.stopSavingConfirm, role: .destructive) {
                    store.cancelOrDelete(record.item)
                }
                Button(theme.copy.keepSavingConfirm, role: .cancel) {}
            case .stopAll:
                Button(theme.copy.stopAllAction, role: .destructive) {
                    store.stopAllUnfinishedDownloads()
                }
                Button(theme.copy.keepSavingConfirm, role: .cancel) {}
            }
        } message: { confirm in
            switch confirm {
            case .remove(let tile):
                Text(removeAlertMessage(for: tile))
            case .stopSaving(let record):
                Text(theme.copy.stopSavingMessage(name: DownloadDisplay.title(for: record.item)))
            case .stopAll:
                Text(theme.copy.stopAllMessage)
            }
        }
        .confirmationDialog(
            theme.copy.manageDownloadTitle,
            isPresented: Binding(
                get: { managingRecord != nil },
                set: { if !$0 { managingRecord = nil } }
            ),
            titleVisibility: .visible,
            presenting: managingRecord
        ) { record in
            if record.phase == .downloading || record.phase == .queued {
                Button(theme.copy.pauseDownloadAction) { store.pauseDownload(record.item) }
            } else if record.phase == .paused {
                Button(theme.copy.resumeDownloadAction) {
                    Task { await store.resumeDownload(record.item) }
                }
            }
            Button(record.phase == .failed ? theme.copy.removeConfirm : theme.copy.cancelDownloadAction,
                   role: .destructive) {
                if record.phase == .failed {
                    store.cancelOrDelete(record.item)
                } else {
                    pendingConfirm = .stopSaving(record)
                }
            }
        }
    }

    private var mainList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // Full-width zero-height probe for the available grid width
                // (a fixed-column LazyVGrid hugs; see GridScreen).
                Color.clear
                    .frame(height: 0)
                    .frame(maxWidth: .infinity)
                    .measureWidth($gridWidth)

                header

                if !activeRecords.isEmpty {
                    savingNowSection
                        .padding(.bottom, 34)
                }

                if doneRecords.isEmpty && activeRecords.isEmpty {
                    emptyState
                } else if !tiles.isEmpty {
                    readySection
                }
            }
            .padding(.horizontal, Metrics.contentPadding)
            .padding(.top, 30)
            .padding(.bottom, 50)
        }
        .background(theme.bg)
        // Remember the measured width so the NEXT mount renders exact
        // columns from its first frame.
        .onChange(of: gridWidth) { GridWidthCache.note($0, for: .downloads) }
        .refreshable {
            // The grid itself renders from the local manifest; a pull
            // re-probes the connection so any stale offline state catches up.
            await store.resolveConnection()
            if !store.offline { await store.refreshContent() }
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 18)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            }
        }
    }

    private var confirmAlertTitle: String {
        switch pendingConfirm {
        case .remove(let tile): return theme.copy.removeDownloadTitle(name: tile.item.name)
        case .stopSaving(let record):
            return theme.copy.stopSavingTitle(name: DownloadDisplay.title(for: record.item))
        case .stopAll(let count): return theme.copy.stopAllTitle(count: count)
        case nil: return ""
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                // Wraps at large type instead of shrinking.
                Text(theme.copy.downloadsTitle)
                    .font(theme.display(46, weight: .semibold))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !store.profileIsGrownUp && (!tiles.isEmpty || !activeRecords.isEmpty) {
                    Button {
                        if managingDownloads {
                            managingDownloads = false
                        } else {
                            store.requestParentProof(reason: theme.copy.manageDownloadsReason) {
                                managingDownloads = true
                            }
                        }
                    } label: {
                        Label(
                            managingDownloads ? "Done" : theme.copy.manageDownload,
                            systemImage: managingDownloads ? "checkmark" : "lock.fill"
                        )
                        .font(theme.display(15, weight: .semibold))
                        .foregroundColor(managingDownloads ? theme.bg : theme.dim)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(Capsule().fill(managingDownloads ? theme.accent : theme.surface))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("downloads-manage-toggle")
                }
                if store.profileIsGrownUp || store.offline {
                    OnlineStatusButton()
                }
            }
            Text(summaryLine)
                .font(theme.body(16, weight: .bold))
                .foregroundColor(theme.dim)
        }
        .padding(.bottom, 26)
    }

    // MARK: - Saving now

    private var savingNowSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                Text("Saving now")
                    .font(theme.display(22, weight: .semibold))
                    .foregroundColor(theme.text)
                Spacer()
                // With several unfinished (a whole series) the way to stop
                // them without deleting what already finished.
                if activeRecords.count > 1 && (store.profileIsGrownUp || managingDownloads) {
                    Button {
                        pendingConfirm = .stopAll(count: activeRecords.count)
                    } label: {
                        Text(theme.copy.stopAllAction)
                            .font(theme.display(16, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(theme.card))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("download-stop-all")
                }
            }
            VStack(spacing: 12) {
                ForEach(activeRecords) { record in
                    savingRow(record)
                }
            }
        }
    }

    private func savingRow(_ record: DownloadRecord) -> some View {
        HStack(alignment: .center, spacing: 16) {
            ItemImageView(
                remoteURL: store.imageURL(for: record.item),
                localURL: store.localImageURL(for: record.item),
                seedText: record.item.seriesName ?? record.item.name,
                aspect: Metrics.thumbAspect
            )
            .frame(width: 90)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(DownloadDisplay.title(for: record.item))
                        .font(theme.display(19, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(2)
                    if let subtitle = DownloadDisplay.subtitle(for: record.item) {
                        Text(subtitle)
                            .font(theme.body(14, weight: .bold))
                            .foregroundColor(theme.dim)
                            .lineLimit(1)
                    }
                }
                if record.phase == .failed {
                    Text(record.failureReason == .insufficientStorage ? theme.copy.notEnoughSpace : "Couldn't save")
                        .font(theme.body(14, weight: .bold))
                        .foregroundColor(Palette.alert)
                } else if record.phase == .paused {
                    KidProgressBar(fraction: record.progress)
                } else if record.phase == .downloading && record.progress <= 0 {
                    // Server-transcoded saves report no byte progress — show a
                    // live "Saving…" spinner instead of a frozen 0% bar.
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(theme.accent)
                        Text("Saving…")
                            .font(theme.body(14, weight: .bold))
                            .foregroundColor(theme.dim)
                    }
                } else {
                    KidProgressBar(fraction: record.progress)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if record.phase == .failed {
                retryButton(record)
            } else {
                Text(statusCaption(for: record))
                    .font(theme.display(16, weight: .semibold))
                    .foregroundColor(theme.accent)
                    .frame(minWidth: 50, alignment: .trailing)
            }

            if !store.profileIsGrownUp {
                if managingDownloads {
                    Button {
                        managingRecord = record
                    } label: {
                        Label(theme.copy.manageDownload, systemImage: "gearshape.fill")
                            .font(theme.display(16, weight: .semibold))
                            .foregroundColor(theme.bg)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 52)
                            .background(Capsule().fill(theme.accent))
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("download-manage-\(record.itemID)")
                }
            } else {
                // Preserve the grown-up row controls and their original sizes.
                if record.phase == .downloading || record.phase == .queued {
                    Button {
                        store.pauseDownload(record.item)
                    } label: {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(theme.dim)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(theme.copy.pauseDownloadAction)
                    .accessibilityIdentifier("download-pause-\(record.itemID)")
                } else if record.phase == .paused {
                    Button {
                        Task { await store.resumeDownload(record.item) }
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(theme.accent)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(theme.copy.resumeDownloadAction)
                    .accessibilityIdentifier("download-resume-\(record.itemID)")
                }

                Button(action: {
                    // Cancelling an in-flight save discards progress — always ask
                    // first (a failed record has nothing to lose, remove directly).
                    if record.phase == .failed {
                        store.cancelOrDelete(record.item)
                    } else {
                        pendingConfirm = .stopSaving(record)
                    }
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(theme.dim)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(record.phase == .failed ? "Remove" : "Cancel download")
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: Metrics.thumbRadius, style: .continuous)
                .fill(theme.card)
        )
    }

    /// Explicit, labeled retry control (≥44pt) — the old retry was an
    /// invisible row-tap gesture that VoiceOver could not discover.
    private func retryButton(_ record: DownloadRecord) -> some View {
        Button {
            if store.readAloudActive {
                ReadAloud.shared.speak("Trying again")
            }
            Task { await store.requestDownload(record.item) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .bold))
                Text("Try again")
                    .font(theme.display(16, weight: .semibold))
            }
            .foregroundColor(theme.bg)
            .padding(.horizontal, 18)
            .frame(height: 44)
            .background(Capsule().fill(theme.accent))
            .contentShape(Capsule())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Try again")
    }

    private func statusCaption(for record: DownloadRecord) -> String {
        switch record.phase {
        case .downloading:
            // No percent while progress is unknown — the row already shows
            // the indeterminate "Saving…" spinner.
            guard record.progress > 0 else { return "" }
            return "\(min(100, max(0, Int(record.progress * 100))))%"
        case .queued:
            return "Waiting…"
        case .paused:
            return theme.copy.pausedCaption
        case .failed:
            return record.failureReason == .insufficientStorage ? theme.copy.notEnoughSpace : ""
        case .done:
            return ""
        }
    }

    // MARK: - Ready to watch offline

    /// Exact columns for the measured width; `.adaptive` fallback until the
    /// first layout pass reports one (see GridScreen).
    private var gridLayout: (columns: [GridItem], cellWidth: CGFloat) {
        guard gridWidth > 0 else {
            return (
                [GridItem(.adaptive(minimum: theme.posterWidth), spacing: Metrics.gridGap, alignment: .top)],
                theme.posterWidth
            )
        }
        let layout = PosterGridLayout.columns(
            availableWidth: gridWidth, minCardWidth: theme.posterWidth, gap: Metrics.gridGap
        )
        return (
            Array(
                repeating: GridItem(.fixed(layout.cellWidth), spacing: Metrics.gridGap, alignment: .top),
                count: layout.count
            ),
            layout.cellWidth
        )
    }

    private var readySection: some View {
        let layout = gridLayout
        return VStack(alignment: .leading, spacing: 16) {
            Text("Ready to watch offline")
                .font(theme.display(22, weight: .semibold))
                .foregroundColor(theme.text)

            LazyVGrid(
                columns: layout.columns,
                alignment: .leading,
                spacing: Metrics.gridGap
            ) {
                ForEach(tiles) { tile in
                    tileView(tile, width: layout.cellWidth)
                }
            }
        }
    }

    private func tileView(_ tile: OfflineTile, width: CGFloat) -> some View {
        VStack(spacing: 10) {
            PosterCard(
                item: tile.item,
                imageURL: store.imageURL(for: tile.item),
                localImageURL: localPoster(for: tile),
                resumeFraction: tile.isSeries ? nil : store.resumeFraction(for: tile.item.id),
                downloadPhase: .done,
                downloadProgress: 1,
                width: width,
                // The tile has its own footer row; a grown-up caption would
                // extend the card and put the play chip on the title text.
                showsCaption: false
            ) {
                if store.readAloudActive {
                    ReadAloud.shared.speak(tile.item.name)
                }
                if !store.profileIsGrownUp {
                    // Same path as the former play chip: AppStore.play builds
                    // a PlayerTarget with the saved local video URL. A series
                    // tile picks among its SAVED episodes only (the shared
                    // resume / next-unplayed rule) — never a server-only one.
                    if tile.isSeries {
                        if let episode = AppStore.seriesPlayTarget(
                            in: tile.episodeRecords.map(\.item),
                            resumeFraction: { store.resumeFraction(for: $0) }
                        ) {
                            store.play(episode)
                        }
                    } else {
                        store.play(tile.item)
                    }
                } else if tile.isSeries {
                    // A grown-up's series opens its saved episodes — the show
                    // page lists every episode the server has, saved or not.
                    openSeriesID = tile.id
                } else {
                    store.go(.detail(tile.item))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if tile.isSeries {
                    Text(theme.copy.savedEpisodeCount(tile.episodeRecords.count))
                        .font(theme.body(13, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Palette.scrim(0.72)))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if store.profileIsGrownUp && !tile.isSeries {
                    Button {
                        if store.readAloudActive {
                            ReadAloud.shared.speak(theme.copy.playItem(tile.item.name))
                        }
                        store.play(tile.item)
                    } label: {
                        ZStack {
                            Circle().fill(Palette.scrim(0.72))
                            Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 2)
                            Image(systemName: "play.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                    }
                    .buttonStyle(CardPressStyle())
                    .padding(10)
                    .accessibilityLabel(theme.copy.playItem(tile.item.name))
                }
            }
            .overlay {
                if !store.profileIsGrownUp {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.6), radius: 8)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(!store.profileIsGrownUp
                                ? theme.copy.playItem(tile.item.name) : tile.item.name)

            if !store.profileIsGrownUp {
                if managingDownloads {
                    Button {
                        pendingConfirm = .remove(tile)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 14, weight: .bold))
                            Text(theme.copy.removeConfirm)
                                .font(theme.display(16, weight: .semibold))
                        }
                        .foregroundColor(Palette.alert)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Capsule().fill(theme.card))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityLabel(tile.isSeries ? "Remove all episodes" : "Remove download")
                } else if tile.isSeries {
                    Button {
                        if store.readAloudActive {
                            ReadAloud.shared.speak("\(tile.item.name) episodes")
                        }
                        openSeriesID = tile.id
                    } label: {
                        Label(theme.copy.showEpisodes, systemImage: "list.bullet")
                            .font(theme.display(16, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .frame(minWidth: 60, maxWidth: .infinity, minHeight: 60)
                            .background(Capsule().fill(theme.card))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityLabel(theme.copy.savedEpisodeCount(tile.episodeRecords.count) + " of " + tile.item.name)
                }
            } else {
            Button {
                pendingConfirm = .remove(tile)
                if store.readAloudActive {
                    ReadAloud.shared.speak(
                        tile.isSeries
                            ? "Remove all episodes of \(tile.item.name)?"
                            : "Remove \(tile.item.name)?"
                    )
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text("Remove")
                        .font(theme.display(15, weight: .semibold))
                }
                .foregroundColor(theme.dim)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(theme.card))
                .contentShape(Capsule())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(tile.isSeries ? "Remove all episodes" : "Remove download")
            }
        }
        .frame(width: width)
    }

    private func removeAlertMessage(for tile: OfflineTile) -> String {
        if tile.isSeries {
            return theme.copy.removeSeriesMessage(count: tile.episodeRecords.count)
        }
        return theme.copy.removeDownloadMessage
    }

    /// Local artwork for the tile — a collapsed series tile falls back to
    /// its first episode's saved image when no series art is cached.
    private func localPoster(for tile: OfflineTile) -> URL? {
        if let url = store.localImageURL(for: tile.item) { return url }
        if let first = tile.episodeRecords.first {
            return store.localImageURL(for: first.item)
        }
        return nil
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 22) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 96, weight: .semibold))
                .foregroundColor(theme.accent.opacity(0.8))
            Text(theme.copy.emptyDownloadsTitle)
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)
            if store.offline {
                // Browse can't load anything offline, so don't dead-end the kid
                // with a button that goes nowhere.
                Text(theme.copy.emptyDownloadsOfflineHint)
                    .font(theme.body(17, weight: .bold))
                    .foregroundColor(theme.dim)
                    .multilineTextAlignment(.center)
            } else {
                PillButton(label: theme.copy.emptyDownloadsCTA, icon: "sparkles") {
                    store.switchSection(.home)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
        .accessibilityIdentifier("downloads-empty")
        .onAppear {
            if store.readAloudActive {
                ReadAloud.shared.speak(
                    store.offline
                        ? "\(theme.copy.emptyDownloadsTitle) \(theme.copy.emptyDownloadsOfflineHint)"
                        : "\(theme.copy.emptyDownloadsTitle) Tap the big button to find something fun."
                )
            }
        }
    }
}
