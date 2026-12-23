import SwiftUI

// MARK: - PhoneDownloadsScreen ("Saved on this iPhone" / "Downloads")
// Saved: title + summary line, "Saving now" card rows with live
// progress, a 3-column grid of completed downloads with a trash chip per
// tile, and a friendly empty state. Renders ONLY from the download manifest
// so it works fully offline.

struct PhoneDownloadsScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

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

    // MARK: Data slices (parental filtering happens at the record level)

    private var allRecords: [DownloadRecord] {
        store.downloadsByID.values.filter { !store.isBlocked($0.item) }
    }

    private var activeRecords: [DownloadRecord] {
        allRecords
            .filter { [.queued, .downloading, .paused, .failed].contains($0.phase) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private var doneRecords: [DownloadRecord] {
        allRecords.filter { $0.phase == .done }
    }

    struct OfflineTile: Identifiable {
        var id: String
        var item: MediaItem
        var isSeries: Bool
        var episodeRecords: [DownloadRecord]
        var newestDate: Date
    }

    /// Episodes sharing a seriesID collapse into ONE series tile; everything
    /// else is its own tile. Newest saves first.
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
            result.append(OfflineTile(
                id: seriesID,
                item: MediaItem(id: seriesID, name: name, type: .series, childCount: sorted.count),
                isSeries: true,
                episodeRecords: sorted,
                newestDate: records.map(\.createdAt).max() ?? Date()
            ))
        }

        return result.sorted { $0.newestDate > $1.newestDate }
    }

    private var summaryLine: String {
        theme.copy.downloadsSummary(count: doneRecords.count, bytes: store.storageUsedText)
    }

    // MARK: Body

    private var openTile: OfflineTile? {
        guard let openSeriesID else { return nil }
        return tiles.first { $0.id == openSeriesID && $0.isSeries }
    }

    var body: some View {
        Group {
            if let tile = openTile {
                SavedEpisodesList(
                    seriesName: tile.item.name,
                    records: tile.episodeRecords,
                    compact: true,
                    onBack: { openSeriesID = nil },
                    onShowPage: { store.go(.detail(tile.item)) },
                    onRemoveEpisode: { record in
                        pendingConfirm = .remove(episodeTile(for: record))
                    },
                    onRemoveAll: { pendingConfirm = .remove(tile) }
                )
            } else {
                mainList
            }
        }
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
    }

    /// A one-episode "tile" so removing a single saved episode rides the same
    /// confirmation (and `cancelOrDelete`) as removing a movie.
    private func episodeTile(for record: DownloadRecord) -> OfflineTile {
        OfflineTile(
            id: record.itemID,
            item: record.item,
            isSeries: false,
            episodeRecords: [],
            newestDate: record.createdAt
        )
    }

    private var mainList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                header

                if !activeRecords.isEmpty {
                    savingNowSection
                        .padding(.bottom, 18)
                }

                if doneRecords.isEmpty && activeRecords.isEmpty {
                    emptyState
                } else if !tiles.isEmpty {
                    readySection
                }

                Spacer(minLength: PhoneMetrics.tabBarClearance)
            }
        }
        .background(theme.bg)
        .refreshable {
            // The grid itself renders from the local manifest; a pull
            // re-probes the connection so the online pill and any stale
            // offline state catch up.
            await store.resolveConnection()
            if !store.offline { await store.refreshContent() }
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

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                // Wraps at large type instead of shrinking.
                Text(theme.copy.downloadsTitle)
                    .font(theme.display(24, weight: theme.mode == .kid ? .semibold : .medium))
                    .foregroundColor(theme.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                OnlineStatusButton(compact: true)
            }
            Text(summaryLine)
                .font(theme.body(12, weight: .bold))
                .foregroundColor(theme.dim)
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.top, 10)
        .padding(.bottom, 16)
    }

    // MARK: Saving now

    private var savingNowSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                sectionTitle("Saving now")
                Spacer(minLength: 8)
                // One row has its own X; with several (a whole series) the
                // way to stop them without deleting what already finished.
                if activeRecords.count > 1 {
                    Button {
                        pendingConfirm = .stopAll(count: activeRecords.count)
                    } label: {
                        Text(theme.copy.stopAllAction)
                            .font(theme.body(12.5, weight: .heavy))
                            .foregroundColor(theme.accent)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("download-stop-all")
                }
            }
            VStack(spacing: 9) {
                ForEach(activeRecords) { record in
                    savingRow(record)
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
    }

    private func savingRow(_ record: DownloadRecord) -> some View {
        HStack(alignment: .center, spacing: 11) {
            ItemImageView(
                remoteURL: store.imageURL(for: record.item),
                localURL: store.localImageURL(for: record.item),
                seedText: record.item.seriesName ?? record.item.name,
                aspect: PhoneMetrics.posterAspect
            )
            .frame(width: 40, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(DownloadDisplay.title(for: record.item))
                        .font(theme.body(13.5, weight: .heavy))
                        .foregroundColor(theme.text)
                        .lineLimit(2)
                    if let subtitle = DownloadDisplay.subtitle(for: record.item) {
                        Text(subtitle)
                            .font(theme.body(11, weight: .bold))
                            .foregroundColor(theme.dim)
                            .lineLimit(1)
                    }
                }
                if record.phase == .failed {
                    Text(record.failureReason == .insufficientStorage ? theme.copy.notEnoughSpace : "Couldn't save")
                        .font(theme.body(11.5, weight: .bold))
                        .foregroundColor(Palette.alert)
                } else if record.phase == .paused {
                    KidProgressBar(fraction: record.progress, height: 5)
                } else if record.phase == .downloading && record.progress <= 0 {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(theme.accent)
                            .scaleEffect(0.8)
                        Text(theme.copy.saving)
                            .font(theme.body(11.5, weight: .bold))
                            .foregroundColor(theme.dim)
                    }
                } else {
                    KidProgressBar(fraction: record.progress, height: 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if record.phase == .failed {
                Button {
                    Task { await store.requestDownload(record.item) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(theme.bg)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(theme.accent))
                        // ≥44pt hit target around the 30pt visual.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel("Try again")
            } else {
                Text(statusCaption(for: record))
                    .font(theme.body(11, weight: .heavy))
                    .foregroundColor(theme.dim)
                    .frame(minWidth: 32, alignment: .trailing)
            }

            // Pause/resume — non-destructive, so no confirmation (unlike
            // the X below, which discards progress and always asks).
            if record.phase == .downloading || record.phase == .queued {
                Button {
                    store.pauseDownload(record.item)
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(theme.dim)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(theme.surface))
                        // ≥44pt hit target around the 30pt visual.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel(theme.copy.pauseDownloadAction)
                .accessibilityIdentifier("download-pause-\(record.itemID)")
            } else if record.phase == .paused {
                Button {
                    Task { await store.resumeDownload(record.item) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(theme.bg)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(theme.accent))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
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
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(theme.dim)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(theme.surface))
                    // ≥44pt hit target around the 30pt visual.
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(record.phase == .failed ? "Remove" : "Cancel download")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(theme.card)
        )
    }

    private func statusCaption(for record: DownloadRecord) -> String {
        switch record.phase {
        case .downloading:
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

    // MARK: Completed grid

    private func sectionTitle(_ text: String) -> some View {
        Group {
            if theme.mode == .kid {
                Text(text)
                    .font(theme.display(17, weight: .semibold))
                    .foregroundColor(theme.text)
            } else {
                Text(text.uppercased())
                    .font(theme.body(13, weight: .semibold))
                    .tracking(1)
                    .foregroundColor(theme.dim)
            }
        }
    }

    private var readySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(theme.mode == .kid ? "Ready to watch offline" : "On this \(AppCopy.deviceWord)")

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: PhoneMetrics.gap, alignment: .top), count: 3),
                spacing: PhoneMetrics.gap
            ) {
                ForEach(tiles) { tile in
                    tileView(tile)
                }
            }
        }
        .padding(.horizontal, PhoneMetrics.pad)
    }

    private func tileView(_ tile: OfflineTile) -> some View {
        ZStack(alignment: .topLeading) {
            // Tapping a tile opens DETAIL for everything — a movie tile
            // that jumped straight into playback broke the "tap = learn
            // more" rule the rest of the app teaches (iPhone m1). The
            // explicit play chip below is the "just watch it" affordance.
            // showsCaption: false — the play chip anchors to the card frame;
            // a grown-up caption row would put it on the title text.
            PhonePosterCard(item: tile.item, fluid: true, showsCaption: false) {
                if store.readAloudActive {
                    ReadAloud.shared.speak(tile.item.name)
                }
                // A series opens its list of saved episodes — the page for
                // the whole show lists every episode the server has, saved
                // or not. Movies still open their page.
                if tile.isSeries {
                    openSeriesID = tile.id
                } else {
                    store.go(.detail(tile.item))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if tile.isSeries {
                    Text(theme.copy.savedEpisodeCount(tile.episodeRecords.count))
                        .font(theme.body(10.5, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Palette.scrim(0.72)))
                        .padding(7)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !tile.isSeries {
                    Button {
                        if store.readAloudActive {
                            ReadAloud.shared.speak(theme.copy.playItem(tile.item.name))
                        }
                        store.play(tile.item)
                    } label: {
                        ZStack {
                            Circle().fill(Palette.scrim(0.72))
                            Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1.5)
                            Image(systemName: "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .frame(width: 34, height: 34)
                        // ≥44pt hit target without growing the chip.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityLabel(theme.copy.playItem(tile.item.name))
                }
            }

            // Trash chip (28, top-left) — always asks before deleting.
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
                Image(systemName: "trash.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Palette.scrim(0.72)))
                    // ≥44pt hit target around the 28pt chip.
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(tile.isSeries ? "Remove all episodes" : "Remove download")
        }
    }

    private func removeAlertMessage(for tile: OfflineTile) -> String {
        if tile.isSeries {
            return theme.copy.removeSeriesMessage(count: tile.episodeRecords.count)
        }
        return theme.copy.removeDownloadMessage
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 52, weight: .semibold))
                .foregroundColor(theme.accent.opacity(0.8))
            Text(theme.copy.emptyDownloadsTitle)
                .font(theme.display(17, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.top, 4)
            Text(store.offline ? theme.copy.emptyDownloadsOfflineHint : theme.copy.emptyDownloadsHint)
                .font(theme.body(12.5, weight: .semibold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 46)
        .accessibilityIdentifier("downloads-empty")
    }
}
