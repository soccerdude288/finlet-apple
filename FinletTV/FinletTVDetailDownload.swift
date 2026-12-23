import SwiftUI

// MARK: - Detail Save control (tvOS 26)
// Rebuild of the download half of FinletDetailActions / TVDetailScreen Save
// pill — not an un-exclude of the iOS file. Quality via SwiftUI `Menu`
// (unlocked on tvOS 26). Destructive cancel/delete confirms first.

struct FinletTVDetailDownloadControl: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let item: MediaItem
    let mediaInfo: VideoMediaInfo?
    /// Visible children a whole-series / box-set save would queue, for the
    /// confirmation's count. Nil when not known yet.
    var groupCount: Int? = nil
    let onRequestRemoval: (MediaItem) -> Void

    /// A whole-group save waiting on its confirmation: one stray
    /// Select must never queue 130 episodes. `.some(nil)` is a retry with
    /// the default quality.
    @State private var pendingGroupSave: DownloadQuality??

    private var record: DownloadRecord? { store.downloadState(for: item) }

    private var offeredQualities: [DownloadQuality] {
        AppStore.offeredDownloadQualities(
            runtimeTicks: item.runTimeTicks,
            sourceSize: mediaInfo?.sizeBytes
        )
    }

    var body: some View {
        if record?.phase == nil {
            Menu {
                ForEach(offeredQualities, id: \.self) { quality in
                    Button {
                        if item.isGroup {
                            pendingGroupSave = .some(quality)
                        } else {
                            Task { await store.requestDownload(item, quality: quality) }
                        }
                    } label: {
                        if let size = downloadSizeText(quality) {
                            Text("\(quality.displayName) · \(size)")
                        } else {
                            Text(quality.displayName)
                        }
                    }
                }
                if let note = AppStore.onlyOriginalNote(offered: offeredQualities) {
                    Button {} label: { Text(note) }
                        .disabled(true)
                }
            } label: {
                Label(caption, systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel(item.isGroup ? theme.copy.saveAll : theme.copy.save)
            .accessibilityIdentifier("detail-save")
            .modifier(confirmation)
        } else {
            Button(action: downloadTapped) {
                Label(caption, systemImage: glyphName)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel(caption)
            .accessibilityIdentifier("detail-save")
            .modifier(confirmation)
        }
    }

    private var confirmation: FinletTVSaveAllConfirmation {
        let copy = FinletTVDetailLogic.saveAllConfirmation(for: item, count: groupCount)
        return FinletTVSaveAllConfirmation(
            pending: $pendingGroupSave,
            title: copy.title,
            message: copy.message
        ) { quality in
            Task {
                if let quality {
                    await store.requestDownload(item, quality: quality)
                } else {
                    await store.requestDownload(item)
                }
            }
        }
    }

    var caption: String {
        FinletDownloadsLogic.detailCaption(
            phase: record?.phase,
            progress: record?.progress ?? 0,
            isGroup: item.isGroup,
            save: theme.copy.save,
            saveAll: theme.copy.saveAll,
            savedShort: theme.copy.savedShort,
            tryAgain: theme.copy.tryAgain
        )
    }

    private var glyphName: String {
        switch record?.phase {
        case .downloading: return "arrow.down.circle"
        case .queued: return "clock"
        case .paused: return "play.circle"
        case .failed: return "arrow.clockwise"
        case .done: return "checkmark.circle.fill"
        case nil: return "arrow.down.circle"
        }
    }

    private func downloadTapped() {
        switch record?.phase {
        case nil, .failed:
            if item.isGroup {
                pendingGroupSave = .some(nil)
            } else {
                Task { await store.requestDownload(item) }
            }
        case .paused:
            Task { await store.resumeDownload(item) }
        default:
            onRequestRemoval(item)
        }
    }

    private func downloadSizeText(_ quality: DownloadQuality) -> String? {
        guard let bytes = store.estimatedDownloadBytes(
            for: item, quality: quality, sourceSize: mediaInfo?.sizeBytes
        ) else { return nil }
        return (quality.isOriginal ? "" : "~") + ByteFormat.string(bytes)
    }
}

/// "Save all 130 episodes?" before a whole group is queued. Cancel is the
/// default (focused) action, so a second stray Select backs out.
struct FinletTVSaveAllConfirmation: ViewModifier {
    @Binding var pending: DownloadQuality??
    let title: String
    let message: String
    let onConfirm: (DownloadQuality?) -> Void

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            )
        ) {
            // No `.cancel` role on purpose: tvOS moves a cancel-role button
            // to the end and focuses the first one, which would make Save
            // All the default. First in order, Cancel takes focus.
            Button("Cancel") { pending = nil }
                .accessibilityIdentifier("detail-save-all-cancel")
            Button("Save All") {
                if let choice = pending { onConfirm(choice) }
                pending = nil
            }
            .accessibilityIdentifier("detail-save-all-confirm")
        } message: {
            Text(message)
        }
    }
}

/// Copy for the detail cancel/delete confirmation — same branches as
/// `FinletDetailRemoval.make`, kept local so FinletTV does not pull the
/// excluded iOS detail-actions file.
struct FinletTVDetailRemoval: Equatable {
    let target: MediaItem
    let title: String
    let message: String
    let confirmLabel: String
    let cancelLabel: String

    static func make(
        target: MediaItem,
        savedChildren: Int,
        isSaved: Bool
    ) -> FinletTVDetailRemoval {
        let removesFiles = target.isGroup ? savedChildren > 0 : isSaved
        let title: String
        if target.isGroup {
            let noun = target.isSeries ? "episode" : "video"
            if savedChildren == 1 {
                title = "Remove the saved \(noun)?"
            } else if savedChildren > 1 {
                title = "Remove all \(savedChildren) saved \(noun)s?"
            } else {
                title = "Stop saving these \(noun)s?"
            }
        } else {
            title = removesFiles ? "Remove this saved video?" : "Stop saving this video?"
        }
        return FinletTVDetailRemoval(
            target: target,
            title: title,
            message: removesFiles
                ? "\(target.name) won't be here to watch without the internet."
                : "\(target.name) will stop saving to this device.",
            confirmLabel: removesFiles ? "Remove" : "Stop saving",
            cancelLabel: removesFiles ? "Keep it" : "Keep saving"
        )
    }
}
