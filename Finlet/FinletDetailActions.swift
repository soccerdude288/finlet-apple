import SwiftUI

// MARK: - FinletDetailActions
// The detail screen's verbs — Play / Resume, download, favourite, and (for a
// grown-up PROFILE) mark watched — plus the copy for the remove-download
// confirmation.
//
// Every control the 16 app draws for this row already compiles into the
// Finlet target: PillButton, DownloadButton, DownloadGlyph,
// DownloadQualityMenu. Reusing them was the short path and is deliberately
// not taken. PillButton becomes `.borderedProminent` + `.controlSize`, and
// DownloadButton keeps its state machine while its chrome becomes a standard
// bordered button with a ProgressView. So the STATE is still `store.downloadState(for:)` — the
// same phases, the same branches, the same store calls — and only the
// drawing is standard.

struct FinletDetailActionRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let item: MediaItem
    let playLabel: String
    /// A series whose play target has not resolved yet — see
    /// FinletDetailScreen for why that disables rather than no-ops.
    let playDisabled: Bool
    /// Offline with nothing saved: there is genuinely nothing to play.
    let playOfflineLocked: Bool
    /// Children already on screen, handed to `setPlayed` so an episode or
    /// member list flips coherently with its parent instead of going stale.
    let loadedChildren: [MediaItem]
    /// Source size behind the download-size estimates; nil hides them.
    let mediaInfo: VideoMediaInfo?
    /// 2D / 3D … for a title stored as several files. Empty hides the picker.
    let versions: [MediaVersion]
    let onSelectVersion: (String) -> Void
    let onPlay: () -> Void
    let onRequestRemoval: (MediaItem) -> Void

    private var record: DownloadRecord? { store.downloadState(for: item) }

    /// Only the tiers that would actually produce a smaller file. See
    /// `AppStore.offeredDownloadQualities` — for a source already below a
    /// tier's ceiling, that tier IS Original, and listing it three times with
    /// invented sizes is worse than not listing it.
    private var offeredQualities: [DownloadQuality] {
        AppStore.offeredDownloadQualities(
            runtimeTicks: item.runTimeTicks,
            sourceSize: mediaInfo?.sizeBytes
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // A collection has no media of its own — playing happens from
            // the member cards below.
            if !item.isCollection {
                playButton
                if versions.count > 1 {
                    versionPicker
                }
            }
            // Leading, at their natural size, rather than three controls
            // stretched across the width: the row grows from two buttons to
            // three the moment a grown-up profile is active, and a stretched
            // row would re-lay-out the whole screen when it does.
            //
            // At accessibility type sizes the captions outgrow one row, so
            // the same controls fall through to a column of icon-beside-
            // caption rows rather than squeezing or truncating the state
            // text. No Spacer inside
            // the candidates: a greedy child would make the row's ideal
            // width meaningless to ViewThatFits.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    actionControls(inline: false)
                }
                VStack(alignment: .leading, spacing: 10) {
                    actionControls(inline: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func actionControls(inline: Bool) -> some View {
        downloadControl(inline: inline)
        favoriteControl(inline: inline)
        // Identity, never presentation: only a grown-up PROFILE gets
        // the watched control. The fork ships one look, so there is
        // no "grown-up look" left to confuse it with — which is
        // exactly why the check must stay on the profile.
        if store.profileIsGrownUp {
            watchedControl(inline: inline)
        }
    }

    // MARK: Play

    private var playButton: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onPlay) {
                Label(playLabel, systemImage: playOfflineLocked ? "wifi.slash" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(playDisabled || playOfflineLocked)
            .accessibilityIdentifier("detail-play")
            .accessibilityHint(playOfflineLocked ? AppCopy.needsInternetHint : "")

            // The 16 app answers a locked Play with a wiggle and a spoken
            // line, because a dimmed button explains nothing to a reader. A
            // disabled system button explains nothing either, so the reason
            // is written where it can be read instead of performed.
            if playOfflineLocked {
                Text(AppCopy.needsInternetHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        // Same readable column as the synopsis — on iPad, an unconstrained
        // `.borderedProminent` stretched Play to ~1180pt while secondary
        // actions huddled left.
        .frame(maxWidth: 360, alignment: .leading)
    }

    // MARK: Version

    /// Selection as the picker sees it: the stored choice when the server
    /// still lists it, else the primary — the version Play will actually use.
    private var selectedVersionID: String {
        let stored = store.preferredMediaSourceID(for: item)
        if let stored, versions.contains(where: { $0.id == stored }) { return stored }
        return versions.first?.id ?? ""
    }

    private var versionPicker: some View {
        let selected = versions.first { $0.id == selectedVersionID }
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Version") {
                Picker("Version", selection: Binding(
                    get: { selectedVersionID },
                    set: { onSelectVersion($0) }
                )) {
                    ForEach(versions) { version in
                        Text(version.label).tag(version.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("detail-version")
            }
            if let detail = selected?.detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let note = savedVersionNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
    }

    /// A saved copy is one version. Say which when it is not the one picked,
    /// so a Play that streams instead of using the download is explained.
    private var savedVersionNote: String? {
        MediaVersions.savedCopyNote(
            hasSavedCopy: record?.phase == .done,
            savedSourceID: record?.mediaSourceID,
            selectedSourceID: selectedVersionID,
            itemID: item.id,
            versions: versions
        )
    }

    // MARK: Download

    @ViewBuilder private func downloadControl(inline: Bool) -> some View {
        if record?.phase == nil {
            // Nothing saved yet — the quality choice, with sizes, is the one
            // part of this row that is genuinely a menu.
            FinletDetailAction(caption: downloadCaption, inline: inline) {
                Menu {
                    ForEach(offeredQualities, id: \.self) { quality in
                        Button {
                            Task { await store.requestDownload(item, quality: quality) }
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
                    Image(systemName: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(item.isGroup ? theme.copy.saveAll : theme.copy.save)
            }
        } else {
            FinletDetailAction(caption: downloadCaption, inline: inline) {
                Button(action: downloadTapped) {
                    downloadGlyph
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel(downloadCaption)
            }
        }
    }

    /// The phases, unchanged — only their drawing is standard now. A
    /// determinate `ProgressView` is the platform's own answer to the ring
    /// the 16 app hand-draws from the same one number.
    @ViewBuilder private var downloadGlyph: some View {
        switch record?.phase {
        case .downloading:
            ProgressView(value: min(1, max(0, record?.progress ?? 0)))
                .progressViewStyle(.circular)
        case .queued:
            Image(systemName: "clock")
        case .paused:
            // The glyph shows what the TAP does, not what the state is: a
            // paused download's obvious next step is to continue it.
            Image(systemName: "play.circle")
        case .failed:
            Image(systemName: "arrow.clockwise")
        case .done:
            Image(systemName: "checkmark.circle.fill")
        case nil:
            Image(systemName: "arrow.down.circle")
        }
    }

    private var downloadCaption: String {
        switch record?.phase {
        case .done: return theme.copy.savedShort
        case .downloading:
            let percent = min(100, max(0, Int((record?.progress ?? 0) * 100)))
            return "\(percent)%"
        case .queued: return "Waiting"
        case .paused: return "Paused"
        case .failed: return theme.copy.tryAgain
        case nil: return item.isGroup ? theme.copy.saveAll : theme.copy.save
        }
    }

    /// The same branches the 16 app takes: a first tap or a retry downloads,
    /// a paused download continues, anything else removes and therefore asks
    /// first.
    private func downloadTapped() {
        switch record?.phase {
        case nil, .failed:
            Task { await store.requestDownload(item) }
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

    // MARK: Favourite / watched

    private func favoriteControl(inline: Bool) -> some View {
        let isFavorite = store.isFavorite(item)
        return FinletDetailAction(caption: "Favorite", inline: inline) {
            Button {
                store.toggleFavorite(item)
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isFavorite)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel(isFavorite ? "Remove favorite" : "Add favorite")
            .accessibilityAddTraits(isFavorite ? [.isSelected] : [])
        }
    }

    private func watchedControl(inline: Bool) -> some View {
        let isPlayed = store.isPlayed(item)
        return FinletDetailAction(caption: isPlayed ? AppCopy.watched : "Not watched", inline: inline) {
            Button {
                store.setPlayed(item, played: !isPlayed, children: loadedChildren)
            } label: {
                Image(systemName: isPlayed ? "checkmark.circle.fill" : "checkmark.circle")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: isPlayed)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel(isPlayed ? theme.copy.markUnwatched : theme.copy.markWatched)
            .accessibilityIdentifier("detail-watched")
        }
    }
}

// MARK: - One captioned action

/// An icon button with a caption under it — or, `inline`, beside it, which
/// is the shape the row falls through to once the captions outgrow one
/// line. The caption is what carries the download state — "Downloaded",
/// "42%", "Paused" — which the 16 app puts on its own line of `theme.body`
/// text beneath the whole row.
private struct FinletDetailAction<Control: View>: View {
    let caption: String
    let inline: Bool
    @ViewBuilder let control: Control

    var body: some View {
        if inline {
            HStack(spacing: 10) {
                control
                captionText
            }
        } else {
            VStack(spacing: 5) {
                control
                captionText
                    .multilineTextAlignment(.center)
            }
            // At least wide enough for "Not watched" to sit under a 44pt
            // control without pushing its neighbour around as the phase
            // changes underneath it. A minimum rather than a fixed width:
            // the caption is state the reader needs, so under large type it
            // takes the room it needs instead of scaling or clipping.
            .frame(minWidth: 84)
        }
    }

    private var captionText: some View {
        Text(caption)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            // The button beside it already says all of this to VoiceOver;
            // reading it twice is noise.
            .accessibilityHidden(true)
    }
}

// MARK: - Remove-download confirmation

/// One stray tap on an inviting "Downloaded" checkmark must never silently
/// delete a download — for a series it would wipe every saved episode — so
/// anything past "not downloaded" asks first.
///
/// The 16 app spreads this across four computed properties on the view and
/// raises an `.alert`. The COPY is the safety net and is inherited verbatim;
/// the chrome becomes a `.confirmationDialog`, which is what the
/// fork uses for every destructive tap. Bundling it into a
/// value also means the strings can be asserted without standing up a view.
struct FinletDetailRemoval: Equatable {
    let target: MediaItem
    let title: String
    let message: String
    let confirmLabel: String
    let cancelLabel: String

    /// - Parameters:
    ///   - savedChildren: completed child downloads, for a group target.
    ///   - isSaved: the target itself is a completed download.
    static func make(
        target: MediaItem,
        savedChildren: Int,
        isSaved: Bool
    ) -> FinletDetailRemoval {
        // A group with nothing finished yet is a *stop saving*, not a
        // delete — which is the difference the two verbs below carry.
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
        return FinletDetailRemoval(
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
