import SwiftUI

/// The series page's season picker and episode rail.
///
/// - One picker: a row of season chips, the chosen one drawn prominent and
///   carrying the selected trait. The old duplicate season Menu is gone.
/// - The rail opens on the episode Play would start (`seriesTarget`) when
///   it is in the season on screen, so Down from Play lands on it.
/// - The rail is full-bleed with the 80 pt inset as content margin and
///   clipping off, so a focused card at either edge lifts without being cut.
/// - Cards lead with the episode ("6. Stumpfest"), not the show's name.
///
/// Kid filter: everything shown comes from `store.visibleItems(episodes)`.
struct FinletTVDetailEpisodesSection: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let series: MediaItem
    let episodes: [MediaItem]
    let state: LoadState
    let seriesTarget: MediaItem?
    @Binding var selectedSeasonID: String?
    let sidePadding: CGFloat
    let onRetry: () -> Void
    let onOpen: (MediaItem) -> Void
    let onPlay: (MediaItem) -> Void

    @State private var railPosition: String?
    @FocusState private var focusedEpisodeID: String?
    @FocusState private var focusedSeasonID: String?

    private var groups: [SeasonGroup] {
        SeasonGroup.group(store.visibleItems(episodes))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Episodes")
                .font(.title3.weight(.semibold))
                .foregroundStyle(theme.text)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, sidePadding)

            if groups.count > 1 {
                seasonPicker
            }

            content
        }
    }

    private var seasonPicker: some View {
        let selected = SeasonGroup.selected(in: groups, id: selectedSeasonID)?.id
        return ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(groups) { group in
                    let isSelected = group.id == selected
                    Button {
                        selectedSeasonID = group.id
                    } label: {
                        // Unfocused, tvOS draws prominent and bordered
                        // buttons alike, so the mark is in the label.
                        if isSelected {
                            Label(group.label, systemImage: "checkmark")
                                .fontWeight(.bold)
                        } else {
                            Text(group.label)
                        }
                    }
                    .modifier(SeasonChipStyle(isSelected: isSelected))
                    .focused($focusedSeasonID, equals: group.id)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("detail-season-\(group.id)")
                }
            }
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .contentMargins(.horizontal, sidePadding, for: .scrollContent)
        // Down from Play (or Up from the rail) enters on the chosen season,
        // not whichever chip is geometrically nearest. `defaultFocus` alone
        // doesn't steer directional entry on tvOS, so redirect on entry;
        // moves between chips (old value non-nil) are left alone.
        .onChange(of: focusedSeasonID) { old, new in
            if old == nil, let new, let selected, new != selected {
                focusedSeasonID = selected
            }
        }
        .focusSection()
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            HStack(spacing: 12) {
                ProgressView()
                Text(AppCopy(mode: store.uiMode).episodesLoading)
            }
            .padding(.vertical, 24)
            .padding(.horizontal, sidePadding)
        case .failed:
            ContentUnavailableView {
                Label(AppCopy(mode: store.uiMode).episodesLoadFailed, systemImage: "wifi.exclamationmark")
            } description: {
                Text(AppCopy(mode: store.uiMode).loadFailedHint)
            } actions: {
                Button(AppCopy(mode: store.uiMode).tryAgain, action: onRetry)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, sidePadding)
        case .empty, .loaded:
            if groups.isEmpty {
                Text(store.offline ? "Connect to the internet to see the episodes." : "No episodes here yet.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, sidePadding)
            } else {
                rail(displayedEpisodes(in: groups))
            }
        }
    }

    private func rail(_ shown: [MediaItem]) -> some View {
        let anchor = FinletTVDetailLogic.railAnchor(displayed: shown, seriesTarget: seriesTarget)
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 36) {
                ForEach(shown) { episode in
                    episodeCard(episode)
                        .frame(width: theme.thumbWidth, alignment: .top)
                        .focused($focusedEpisodeID, equals: episode.id)
                        .id(episode.id)
                }
            }
            .scrollTargetLayout()
            // Room for the focus lift above and the caption shift below.
            .padding(.vertical, 24)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .contentMargins(.horizontal, sidePadding, for: .scrollContent)
        .scrollPosition(id: $railPosition, anchor: .leading)
        .defaultFocus($focusedEpisodeID, anchor?.id)
        // Entering the rail from above lands on the episode Play would
        // start, not the card that happens to sit under the chip;
        // moves along the rail are left alone.
        .onChange(of: focusedEpisodeID) { old, new in
            if old == nil, let new, let target = anchor?.id, new != target {
                focusedEpisodeID = target
            }
        }
        .focusSection()
        .onAppear { railPosition = anchor?.id }
        .onChange(of: anchor?.id) { _, id in railPosition = id }
        .accessibilityIdentifier("detail-episode-rail")
    }

    private func episodeCard(_ episode: MediaItem) -> some View {
        ThumbCard(
            item: episode,
            imageURL: store.thumbImageURL(for: episode),
            localImageURL: store.localThumbImageURL(for: episode),
            resumeFraction: store.resumeFraction(for: episode.id),
            downloadPhase: store.downloadState(for: episode)?.phase,
            downloadProgress: store.downloadState(for: episode)?.progress ?? 0,
            isDimmed: store.offline && store.downloadState(for: episode)?.phase != .done,
            isWatched: store.isPlayed(episode),
            leadsWithEpisode: true,
            usesDynamicTypeCaption: true,
            onTap: { onPlay(episode) },
            onToggleWatched: store.profileIsGrownUp ? { store.setPlayed(episode, played: $0) } : nil
        )
        .accessibilityIdentifier("detail-episode-\(episode.id)")
        .contextMenu {
            Button {
                onOpen(episode)
            } label: {
                Label("Details", systemImage: "info.circle")
            }
            Button {
                onPlay(episode)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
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
    }

    private func displayedEpisodes(in groups: [SeasonGroup]) -> [MediaItem] {
        guard groups.count > 1 else { return groups.first?.episodes ?? [] }
        return SeasonGroup.selected(in: groups, id: selectedSeasonID)?.episodes ?? []
    }
}

/// The chosen season reads as chosen: a checkmark and bold label, plus the
/// prominent style while focused.
private struct SeasonChipStyle: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        if isSelected {
            content
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        } else {
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
    }
}
