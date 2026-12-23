import SwiftUI

// MARK: - Saved / Downloads (FinletTV)
// Offline home base from `store.downloadsByID` + `isBlocked`, matching
// `TVDownloadsScreen`. Chrome uses `.buttonStyle(.card)` / `theme.bg`.

struct FinletTVDownloadsScreen: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme

    @State private var pendingCancel: DownloadRecord?

    private var visibleRecords: [DownloadRecord] {
        store.downloadsByID.values.filter { !store.isBlocked($0.item) }
    }

    private var slices: FinletDownloadsLogic.Slices {
        FinletDownloadsLogic.slice(visibleRecords)
    }

    private var tiles: [FinletDownloadsLogic.OfflineTile] {
        FinletDownloadsLogic.offlineTiles(from: slices.done)
    }

    private var summaryLine: String {
        let bytes = ByteCountFormatter.string(fromByteCount: store.storageBytesUsed, countStyle: .file)
        return theme.copy.downloadsSummary(count: slices.done.count, bytes: bytes)
    }

    private var columns: [GridItem] {
        [GridItem(
            .adaptive(minimum: theme.posterWidth),
            spacing: 36,
            alignment: .top
        )]
    }

    var body: some View {
        let slices = slices
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 24) {
                    Text(theme.copy.downloadsTitle)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(theme.text)
                    Text(summaryLine)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(theme.dim)
                }
                .padding(.horizontal, 72)
                .padding(.bottom, 16)

                if !slices.active.isEmpty {
                    FinletTVRow(title: "Saving now", items: slices.active.map(\.item)) { item in
                        if let record = slices.active.first(where: { $0.itemID == item.id }) {
                            savingCard(record)
                        }
                    }
                }

                if slices.isEmpty {
                    emptyState
                } else if !tiles.isEmpty {
                    readySection
                }

                Spacer(minLength: 60)
            }
            .padding(.top, 24)
        }
        .background(theme.bg.ignoresSafeArea())
        .alert(
            cancelAlertTitle,
            isPresented: Binding(
                get: { pendingCancel != nil },
                set: { if !$0 { pendingCancel = nil } }
            ),
            presenting: pendingCancel
        ) { record in
            Button(theme.copy.stopSavingConfirm, role: .destructive) {
                store.cancelOrDelete(record.item)
            }
            Button(theme.copy.keepSavingConfirm, role: .cancel) {}
        } message: { record in
            Text(theme.copy.stopSavingMessage(name: record.item.name))
        }
    }

    private var cancelAlertTitle: String {
        guard let record = pendingCancel else { return "Stop saving?" }
        return theme.copy.stopSavingTitle(name: record.item.name)
    }

    @ViewBuilder private func savingCard(_ record: DownloadRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PosterCard(
                item: record.item,
                imageURL: store.imageURL(for: record.item),
                localImageURL: store.localImageURL(for: record.item),
                resumeFraction: 0,
                downloadPhase: record.phase,
                downloadProgress: record.progress,
                isDimmed: false,
                isWatched: false,
                usesDynamicTypeCaption: true,
                onTap: {
                    if record.phase == .failed {
                        Task { await store.requestDownload(record.item) }
                    } else {
                        pendingCancel = record
                    }
                },
                onToggleWatched: nil
            )
            .buttonStyle(.card)

            Text(savingCaption(for: record))
                .font(.caption.weight(.bold))
                .foregroundStyle(record.phase == .failed ? Color.red : theme.accent)
                .frame(width: theme.posterWidth, alignment: .leading)

            if FinletDownloadsLogic.canPause(record) {
                Button {
                    store.pauseDownload(record.item)
                } label: {
                    Label(theme.copy.pauseDownloadAction, systemImage: "pause.fill")
                }
                .buttonStyle(.bordered)
            } else if FinletDownloadsLogic.canResume(record) {
                Button {
                    Task { await store.resumeDownload(record.item) }
                } label: {
                    Label(theme.copy.resumeDownloadAction, systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var readySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(theme.mode == .kid ? "Ready to watch offline" : "On this Apple TV")
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 72)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 36) {
                ForEach(tiles) { tile in
                    PosterCard(
                        item: tile.item,
                        imageURL: store.imageURL(for: tile.localPosterItem),
                        localImageURL: store.localImageURL(for: tile.localPosterItem),
                        resumeFraction: 0,
                        downloadPhase: .done,
                        downloadProgress: 1,
                        isDimmed: false,
                        isWatched: false,
                        usesDynamicTypeCaption: true,
                        onTap: {
                            if tile.isSeries {
                                navigation.openDetail(itemID: tile.item.id, rememberingFocus: true)
                            } else {
                                store.play(tile.item)
                            }
                        },
                        onToggleWatched: nil
                    )
                    .buttonStyle(.card)
                }
            }
            .padding(.horizontal, 72)
            .padding(.vertical, 12)
            .focusSection()

            Text("Select a title to play it — manage or remove its download from its page.")
                .font(.headline)
                .foregroundStyle(theme.dim)
                .padding(.horizontal, 72)
        }
        .padding(.top, 10)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(theme.copy.emptyDownloadsTitle, systemImage: "arrow.down.circle.fill")
        } description: {
            Text(store.offline ? theme.copy.emptyDownloadsOfflineHint : theme.copy.emptyDownloadsHint)
        } actions: {
            if !store.offline {
                Button(theme.copy.emptyDownloadsCTA) {
                    navigation.selection = .home
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 90)
    }

    /// Shared status text plus the TV SELECT hint the iOS list does not need
    /// (it has explicit cancel / retry buttons).
    private func savingCaption(for record: DownloadRecord) -> String {
        let base = FinletDownloadsLogic.statusCaption(for: record)
        switch record.phase {
        case .downloading:
            guard record.progress > 0 else { return base }
            return "\(base) · select to cancel"
        case .queued:
            return "\(base) · select to cancel"
        case .failed:
            return "\(base) · select to retry"
        case .paused, .done:
            return base
        }
    }
}
