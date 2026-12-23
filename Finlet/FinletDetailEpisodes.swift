import SwiftUI

// MARK: - FinletDetailEpisodes
// The season picker and the episode list — the half of a series detail that
// makes it a series detail.
//
// Two things here are inherited rather than re-decided. `SeasonGroup` does
// the bucketing and the ordering (numbered seasons, then Specials, then
// episodes with no season data), and `store.visibleItems` does the rating
// and offline filtering. Neither is re-implemented, and the list is never
// drawn from the raw array: an episode a parent excluded must not appear
// because this screen forgot to ask.
//
// What IS new is where a tap goes. The 16 app plays an episode straight from
// this row. The fork pushes the episode's own detail instead, and plays from
// there — because an episode is a full item here (its own artwork, synopsis,
// download, favourite, watched) and because "reach an episode" is the thing
// a series screen has to be able to do. Play stays one tap away at the top
// of the series, where `seriesPlayTarget` already points it at the right
// episode, and one tap away in the row's context menu.

struct FinletDetailEpisodesSection: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var nav: FinletNavigation

    let series: MediaItem
    let episodes: [MediaItem]
    let state: LoadState
    @Binding var selectedSeasonID: String?
    let onRetry: () -> Void
    let onRequestRemoval: (MediaItem) -> Void

    /// Rating- and offline-filtered, then bucketed. Never `episodes`.
    private var groups: [SeasonGroup] {
        SeasonGroup.group(store.visibleItems(episodes))
    }

    /// Auto-save is a low-stakes playback preference, not restricted
    /// content, so it applies directly — no proof, no identity gate. That is
    /// parity, not laxness: the 16 app binds it directly too, and tightening
    /// a rule the app it inherits from does not enforce is still a fork
    /// inventing parental policy.
    ///
    /// It displays the EFFECTIVE state (the per-series switch, off unless
    /// turned on) so it never lies about what the download hook will actually
    /// do; flipping it writes that same per-series switch.
    private var autoNextBinding: Binding<Bool> {
        Binding(
            get: { store.autoDownloadNextEnabled(forSeries: series.id) },
            set: { store.setAutoSaveNext(seriesID: series.id, on: $0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Episodes")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            Toggle("Auto-save next episodes", isOn: autoNextBinding)
                .font(.subheadline)

            content
        }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            HStack(spacing: 10) {
                ProgressView()
                Text(AppCopy(mode: store.uiMode).episodesLoading)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 20)

        case .failed:
            // Failed is not empty: the list never arrived, and saying
            // "no episodes" would be a lie with a retry hidden behind it.
            ContentUnavailableView {
                Label(AppCopy(mode: store.uiMode).episodesLoadFailed, systemImage: "wifi.exclamationmark")
            } description: {
                Text(AppCopy(mode: store.uiMode).loadFailedHint)
            } actions: {
                Button(AppCopy(mode: store.uiMode).tryAgain, action: onRetry)
                    .buttonStyle(.borderedProminent)
            }

        case .empty, .loaded:
            let groups = self.groups
            if groups.isEmpty {
                Text(store.offline
                    ? "Connect to the internet to see the episodes."
                    : "No episodes here yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                if groups.count > 1 {
                    seasonPicker(groups)
                }
                LazyVStack(spacing: 10) {
                    ForEach(displayedEpisodes(in: groups)) { episode in
                        FinletDetailEpisodeRow(
                            episode: episode,
                            onOpen: { open(episode) },
                            onPlay: { play(episode) },
                            onRequestRemoval: onRequestRemoval
                        )
                    }
                }
            }
        }
    }

    /// A `Picker` in menu style, which is the drop-down Apple's own TV app
    /// puts on a season list — in place of the 16 app's `SeasonPickerRow` of
    /// hand-drawn chips.
    private func seasonPicker(_ groups: [SeasonGroup]) -> some View {
        Picker("Season", selection: seasonSelection(groups)) {
            ForEach(groups) { group in
                Text(group.label).tag(group.id)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .accessibilityIdentifier("season-picker")
    }

    /// `selectedSeasonID` is optional so that "untouched" stays
    /// distinguishable from "chose the first season" — that is what lets the
    /// resume seed run exactly once. A `Picker` cannot express that, so the
    /// binding resolves nil to whichever group `SeasonGroup.selected` would
    /// have shown anyway.
    private func seasonSelection(_ groups: [SeasonGroup]) -> Binding<String> {
        Binding(
            get: { SeasonGroup.selected(in: groups, id: selectedSeasonID)?.id ?? "" },
            set: { selectedSeasonID = $0 }
        )
    }

    private func displayedEpisodes(in groups: [SeasonGroup]) -> [MediaItem] {
        guard groups.count > 1 else { return groups.first?.episodes ?? [] }
        return SeasonGroup.selected(in: groups, id: selectedSeasonID)?.episodes ?? []
    }

    private func open(_ episode: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(episode.name) }
        nav.push(.detail(itemID: episode.id))
    }

    private func play(_ episode: MediaItem) {
        if store.readAloudActive { ReadAloud.shared.speak(episode.name) }
        store.play(episode)
    }
}

// MARK: - One episode

struct FinletDetailEpisodeRow: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let episode: MediaItem
    let onOpen: () -> Void
    let onPlay: () -> Void
    let onRequestRemoval: (MediaItem) -> Void

    private var record: DownloadRecord? { store.downloadsByID[episode.id] }

    /// Offline and not saved: nothing to open and nothing to play.
    private var locked: Bool { store.offline && record?.phase != .done }

    private var title: String {
        guard let index = episode.indexNumber else { return episode.name }
        return "\(index). \(episode.name)"
    }

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    /// Artwork beside the text, with the download control on the trailing
    /// edge — or, at accessibility type sizes, everything in one column.
    /// Beside a 132pt still and a 44pt control, a 50pt headline had about
    /// four characters per line on a phone; stacked, the words get the row's
    /// full width.
    private var stacks: Bool {
        FinletEpisodeRowLayout.stacks(isAccessibilitySize: isAccessibilitySize)
    }

    private var rowLayout: AnyLayout {
        stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
    }

    var body: some View {
        rowLayout {
            Button(action: onOpen) {
                rowLayout {
                    artwork
                    text
                    if !stacks { Spacer(minLength: 0) }
                }
                // The stacked column would otherwise hug its widest line and
                // leave the tap target short of the row's edge.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked)

            downloadButton
                .padding(.top, 2)
        }
        .opacity(locked ? 0.45 : 1)
        .contextMenu {
            Button {
                onPlay()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .disabled(locked)

            // Identity, not presentation (and the shared helper the cards
            // use enforces the same rule from the other side).
            if store.profileIsGrownUp {
                Button {
                    store.setPlayed(episode, played: !store.isPlayed(episode))
                } label: {
                    Label(
                        store.isPlayed(episode) ? theme.copy.markUnwatched : theme.copy.markWatched,
                        systemImage: store.isPlayed(episode) ? "minus.circle" : "checkmark.circle"
                    )
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var artwork: some View {
        ItemImageView(
            remoteURL: store.imageURL(for: episode),
            localURL: store.localImageURL(for: episode),
            seedText: episode.seriesName ?? episode.name,
            aspect: Metrics.thumbAspect,
            blurHash: episode.primaryBlurHash
        )
        .frame(width: 132)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottom) {
            if let fraction = store.resumeFraction(for: episode.id), fraction > 0 {
                KidProgressBar(fraction: fraction, height: 3)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
            }
        }
        .overlay(alignment: .topLeading) {
            if locked {
                Image(systemName: "wifi.slash")
                    .font(.caption)
                    .padding(5)
            }
        }
        .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.headline)
                    .lineLimit(FinletEpisodeRowLayout.titleLineLimit(
                        isAccessibilitySize: isAccessibilitySize
                    ))
                if store.isPlayed(episode) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(AppCopy.watched)
                }
            }
            if let overview = episode.overview, !overview.isEmpty {
                Text(overview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(FinletEpisodeRowLayout.overviewLineLimit(
                        isAccessibilitySize: isAccessibilitySize
                    ))
            }
            if let minutes = episode.runtimeMinutes {
                Text("\(minutes) min")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
    }

    /// The row's own copy of the download state machine, minus the quality
    /// menu: the 16 app's episode rows take the default quality on a first
    /// tap too, and a per-episode menu inside a list is a lot of chrome for
    /// a choice almost nobody makes per episode.
    private var downloadButton: some View {
        Button {
            switch record?.phase {
            case nil, .failed:
                Task { await store.requestDownload(episode) }
            case .paused:
                Task { await store.resumeDownload(episode) }
            default:
                onRequestRemoval(episode)
            }
        } label: {
            switch record?.phase {
            case .downloading:
                ProgressView(value: min(1, max(0, record?.progress ?? 0)))
                    .progressViewStyle(.circular)
            case .queued:
                Image(systemName: "clock")
            case .paused:
                Image(systemName: "play.circle")
            case .failed:
                Image(systemName: "arrow.clockwise")
            case .done:
                Image(systemName: "checkmark.circle.fill")
            case nil:
                Image(systemName: "arrow.down.circle")
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(record?.phase == .done ? theme.copy.savedShort : theme.copy.save)
    }
}

// MARK: - Row layout at accessibility type sizes

/// The episode row's Dynamic Type decisions, off the view so they can be
/// pinned: the same shape as `synopsisLineLimit`, which exists because a
/// clamp with no way past it is unreachable text at accessibility sizes.
enum FinletEpisodeRowLayout {
    /// Artwork, text and the download control stack into one column.
    static func stacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }

    /// Two lines is the list's rhythm; at accessibility sizes the title is
    /// the row's whole point and reads in full.
    static func titleLineLimit(isAccessibilitySize: Bool) -> Int? {
        isAccessibilitySize ? nil : 2
    }

    /// Still a preview — the episode's own detail carries the full text one
    /// tap away — but two lines of 40pt hold a fragment, not a sentence.
    static func overviewLineLimit(isAccessibilitySize: Bool) -> Int {
        isAccessibilitySize ? 4 : 2
    }
}
