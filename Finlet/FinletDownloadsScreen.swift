import SwiftUI

// MARK: - FinletDownloadsScreen (the offline home base)
//
// Renders ONLY from `store.downloadsByID` — metadata snapshots plus the files
// saved next to them — so it is fully usable with no network at all. That is
// the same contract the 16 app's DownloadsScreen states at the top of its own
// file, and it is why this screen never reaches for `store.items` or the API.
//
// The chrome is not ported. The 16 app spends two screens (895 + 470 lines
// across iPad and iPhone) on a hand-built card list with a bespoke progress
// bar, custom 44pt icon buttons, and a poster grid; this is a `List` with
// sections, `ProgressView`, and swipe actions, which is what those were
// approximating. What IS ported, verbatim in behaviour, is every decision
// about WHEN each control appears — see FinletDownloadsLogic, where the phase
// rules live as pure functions precisely so they can be pinned by tests.
//
// Three inheritances worth naming, because getting any of them wrong is
// silent:
//
//  1. `isBlocked` filters at the RECORD level, before anything is sliced.
//     A rating-blocked title that Browse hides must not reappear here, and
//     the empty state has to be computed from the filtered set or a kid sees
//     "1 download" with nothing in the list.
//  2. Per-item delete asks for CONFIRMATION and no parent proof — that is
//     what the 16 app does. Clearing EVERYTHING is the parental verb, and it
//     lives in Settings behind `requestParentProof`, where the 16 app puts
//     it. Adding a PIN to a single delete here would be the fork inventing
//     parental policy, which is the one thing it must not do.
//  3. Pause and resume are non-destructive, so they never confirm.

struct FinletDownloadsScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let copy = FinletCopy()

    /// One pending confirmation at a time, and ONE `.confirmationDialog`
    /// modifier driven by it. The 16 app learned this the hard way with
    /// sibling `.alert`s; the same shape avoids re-learning it.
    private enum PendingConfirm: Identifiable {
        /// Discards partial progress on an in-flight or paused save.
        case stopSaving(DownloadRecord)
        /// Deletes a completed download's file.
        case removeDownload(DownloadRecord)

        var id: String {
            switch self {
            case .stopSaving(let record): return "stop-\(record.itemID)"
            case .removeDownload(let record): return "remove-\(record.itemID)"
            }
        }

        var record: DownloadRecord {
            switch self {
            case .stopSaving(let record), .removeDownload(let record): return record
            }
        }
    }

    @State private var pendingConfirm: PendingConfirm?

    // MARK: Local slices

    /// Every manifest record this profile is allowed to see. Filtering
    /// happens HERE, once, so no section below can leak a blocked title.
    private var visibleRecords: [DownloadRecord] {
        store.downloadsByID.values.filter { !store.isBlocked($0.item) }
    }

    private var slices: FinletDownloadsLogic.Slices {
        FinletDownloadsLogic.slice(visibleRecords)
    }

    var body: some View {
        let slices = slices

        Group {
            if slices.isEmpty {
                FinletEmptyState {
                    ContentUnavailableView(
                        copy.downloadsScreenEmptyTitle,
                        systemImage: "arrow.down.circle",
                        description: Text(copy.emptyDownloadsHint)
                    )
                }
            } else {
                List {
                    if !slices.active.isEmpty {
                        Section(copy.downloadsActiveSection) {
                            ForEach(slices.active) { record in
                                activeRow(record)
                            }
                        }
                    }

                    if !slices.done.isEmpty {
                        Section(copy.downloadsDoneSection) {
                            ForEach(slices.done) { record in
                                doneRow(record)
                            }
                        }
                    }

                    storageSection
                }
            }
        }
        // The list renders from the local manifest, so a pull cannot fetch
        // anything — what it CAN do is re-probe the connection, which is how
        // a stale "Offline" clears itself without a relaunch. Same reason the
        // 16 app attaches one here.
        .refreshable {
            await store.recheckConnection()
        }
        .confirmationDialog(
            confirmTitle,
            isPresented: confirmPresented,
            titleVisibility: .visible,
            presenting: pendingConfirm
        ) { confirm in
            switch confirm {
            case .stopSaving(let record):
                Button(copy.stopSavingAction, role: .destructive) {
                    store.cancelOrDelete(record.item)
                }
            case .removeDownload(let record):
                Button(copy.deleteDownloadAction, role: .destructive) {
                    store.cancelOrDelete(record.item)
                }
            }
        } message: { confirm in
            switch confirm {
            case .stopSaving:
                Text(copy.stopSavingPartialMessage)
            case .removeDownload:
                Text(copy.downloadAgainOfflineMessage)
            }
        }
        #if DEBUG
        // Screenshot seam only — see FinletDownloadsDemo. A release build
        // has no such argument and this call does not compile into it.
        .task { FinletDownloadsDemo.applyIfRequested(store: store) }
        #endif
    }

    // MARK: Rows

    /// Queued / downloading / paused / failed.
    ///
    /// NOT a `NavigationLink`: there is nothing to watch yet, and a row that
    /// pushes on tap cannot also hold the pause button reliably. Done rows
    /// below are links, which is the distinction that earns the difference.
    @ViewBuilder private func activeRow(_ record: DownloadRecord) -> some View {
        rowLayout {
            thumbnail(record)

            VStack(alignment: .leading, spacing: 6) {
                Text(FinletDownloadsLogic.title(for: record.item))
                    .lineLimit(titleLineLimit)

                if FinletDownloadsLogic.showsProgressBar(record) {
                    ProgressView(value: record.progress)
                        .progressViewStyle(.linear)
                }

                HStack(spacing: 6) {
                    // A server-transcoded save reports no byte progress at
                    // all, so a determinate bar would sit frozen at 0 and
                    // read as a stall. The spinner is the honest control for
                    // "working, length unknown".
                    if FinletDownloadsLogic.isIndeterminate(record) {
                        ProgressView().controlSize(.small)
                    }
                    statusIcon(for: record)
                        .foregroundStyle(record.phase == .failed ? Color.red : Color.secondary)
                        .accessibilityHidden(true)
                    Text(FinletDownloadsLogic.statusCaption(for: record))
                        .font(.footnote)
                        .foregroundStyle(record.phase == .failed ? Color.red : Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingControl(record)
        }
        .swipeActions(edge: .trailing) {
            // A failed record has no partial progress worth protecting, so
            // it goes straight out — the same call the 16 app's X makes.
            if FinletDownloadsLogic.deletesWithoutConfirmation(record) {
                Button(copy.removeAction, role: .destructive) {
                    store.cancelOrDelete(record.item)
                }
            } else {
                Button(copy.stopAction, role: .destructive) {
                    pendingConfirm = .stopSaving(record)
                }
            }
        }
    }

    /// The one control that changes with phase. Borderless so the row still
    /// reads as a row, and `.buttonStyle(.borderless)` is also what stops a
    /// `List` from treating the whole row as the button's tap target.
    @ViewBuilder private func trailingControl(_ record: DownloadRecord) -> some View {
        if FinletDownloadsLogic.canRetry(record) {
            Button(copy.tryAgainTitleCase) {
                Task { await store.requestDownload(record.item) }
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("download-retry-\(record.itemID)")
        } else if FinletDownloadsLogic.canPause(record) {
            Button {
                store.pauseDownload(record.item)
            } label: {
                Image(systemName: "pause.circle")
                    .imageScale(.large)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copy.pause)
            .accessibilityIdentifier("download-pause-\(record.itemID)")
        } else if FinletDownloadsLogic.canResume(record) {
            Button {
                Task { await store.resumeDownload(record.item) }
            } label: {
                Image(systemName: "play.circle")
                    .imageScale(.large)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copy.resume)
            .accessibilityIdentifier("download-resume-\(record.itemID)")
        }
    }

    /// Completed. Tapping opens detail rather than playing — "tap = learn
    /// more" is the rule the rest of the app teaches, and the 16 app fixed a
    /// bug by making its tiles obey it.
    private func doneRow(_ record: DownloadRecord) -> some View {
        NavigationLink(value: FinletRoute.detail(itemID: record.item.id)) {
            rowLayout {
                thumbnail(record)
                VStack(alignment: .leading, spacing: 2) {
                    Text(FinletDownloadsLogic.title(for: record.item))
                        .lineLimit(titleLineLimit)
                    if let caption = FinletDownloadsLogic.sizeCaption(for: record) {
                        Text(caption)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button(copy.deleteAction, role: .destructive) {
                pendingConfirm = .removeDownload(record)
            }
        }
    }

    /// Thumbnail beside the text with the control trailing — or, at
    /// accessibility type sizes, one column. A `List` row is the one place
    /// that CAN reflow, and beside a 76pt thumb and a "Try Again" that is
    /// itself 150pt wide at AX5, the title had a few characters per line.
    private var rowLayout: AnyLayout {
        FinletDownloadsLogic.rowStacks(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    private var titleLineLimit: Int? {
        FinletDownloadsLogic.titleLineLimit(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    /// The kept artwork component, not new chrome: `ItemImageView` already
    /// prefers the locally saved image, which is the only one that exists
    /// with no network — exactly the case this screen is for.
    private func thumbnail(_ record: DownloadRecord) -> some View {
        ItemImageView(
            remoteURL: store.imageURL(for: record.item),
            localURL: store.localImageURL(for: record.item),
            seedText: record.item.seriesName ?? record.item.name,
            aspect: Metrics.thumbAspect
        )
        .frame(width: 76)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func statusIcon(for record: DownloadRecord) -> some View {
        let image = Image(systemName: statusIconName(for: record))
            .contentTransition(.symbolEffect(.replace))
        if record.phase == .downloading {
            image.symbolEffect(.pulse, value: progressPulseValue(for: record))
        } else {
            image
        }
    }

    private func statusIconName(for record: DownloadRecord) -> String {
        switch record.phase {
        case .queued: return "clock"
        case .downloading: return "arrow.down.circle"
        case .paused: return "pause.circle"
        case .failed: return "exclamationmark.circle"
        case .done: return "checkmark.circle.fill"
        }
    }

    private func progressPulseValue(for record: DownloadRecord) -> Int {
        return min(100, max(0, Int((record.progress * 20).rounded(.down))))
    }

    // MARK: Storage

    /// Read-only, and deliberately so. Clearing everything is the parental
    /// verb and it lives in Settings › Downloads behind `requestParentProof`,
    /// which is where the 16 app keeps it.
    ///
    /// Wi-Fi Only is stated here rather than offered here. The setting is one
    /// tap away and a second live toggle would be two switches for one value;
    /// what this screen owes the reader is the TRUE rule, which is narrower
    /// than the setting's name suggests: Core applies the policy per task at
    /// enqueue time via `URLRequest.allowsCellularAccess`, so a change takes
    /// effect on the next download and a task continued from resume data
    /// keeps the policy it was created with.
    @ViewBuilder private var storageSection: some View {
        Section {
            LabeledContent(copy.storageUsed, value: storageUsedText)
            LabeledContent(copy.wifiOnly, value: store.settings.wifiOnly ? copy.on : copy.off)
        } footer: {
            Text(
                store.settings.wifiOnly
                    ? copy.downloadsWifiOnlyOnFooter
                    : copy.downloadsWifiOnlyOffFooter
            )
        }
    }

    private var storageUsedText: String {
        ByteCountFormatter.string(fromByteCount: store.storageBytesUsed, countStyle: .file)
    }

    // MARK: Confirmation plumbing

    private var confirmTitle: String {
        guard let pendingConfirm else { return "" }
        switch pendingConfirm {
        case .stopSaving(let record):
            return copy.stopSavingTitle(name: FinletDownloadsLogic.title(for: record.item))
        case .removeDownload(let record):
            return copy.deleteDownloadTitle(name: FinletDownloadsLogic.title(for: record.item))
        }
    }

    private var confirmPresented: Binding<Bool> {
        Binding(
            get: { pendingConfirm != nil },
            set: { if !$0 { pendingConfirm = nil } }
        )
    }
}
