import SwiftUI

// MARK: - GridScreen
// One uniform poster grid used for library, tag/genre, and favorites results.

struct GridScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    let spec: GridSpec

    @State private var items: [MediaItem] = []
    @State private var loadState: LoadState = .loading
    /// A refresh failed while cached items are still on screen — show the
    /// additive inline chip, never the full-bleed failed state.
    @State private var refreshFailed = false
    /// Measured grid width — real cell widths kill the `.adaptive` +
    /// fixed-poster ragged gutters. Seeded from the session cache
    /// so a fresh mount skips the one-frame `.adaptive` pop.
    @State private var gridWidth: CGFloat = GridWidthCache.width(for: .grid)

    /// Exact columns for the measured width; until the first layout pass
    /// reports a width, fall back to `.adaptive` with the token width
    /// (yesterday's behavior) so nothing flashes at a wrong size.
    private var gridLayout: (columns: [GridItem], cellWidth: CGFloat?) {
        guard gridWidth > 0 else {
            return ([GridItem(.adaptive(minimum: theme.posterWidth), spacing: Metrics.gridGap)], nil)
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

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // Full-width zero-height probe: reports the AVAILABLE width
                // (a fixed-column LazyVGrid hugs its content, so measuring
                // the grid itself would lock the first computed width in).
                Color.clear
                    .frame(height: 0)
                    .frame(maxWidth: .infinity)
                    .measureWidth($gridWidth)

                Text(spec.title)
                    .font(theme.display(46, weight: .semibold))
                    .foregroundColor(theme.text)
                    .padding(.top, 74)
                    .padding(.bottom, 24)

                if loadState == .loading {
                    loadingView
                } else if loadState == .failed {
                    failedState
                } else if visible.isEmpty {
                    emptyState
                } else {
                    if refreshFailed {
                        RefreshFailedChip {
                            Task { await load() }
                        }
                        .padding(.bottom, 14)
                    }
                    let layout = gridLayout
                    LazyVGrid(columns: layout.columns, spacing: Metrics.gridGap) {
                        ForEach(visible) { item in
                            PosterCard(
                                item: item,
                                imageURL: store.imageURL(for: item, maxWidth: store.cardImageWidth(points: layout.cellWidth ?? theme.posterWidth)),
                                localImageURL: store.localImageURL(for: item),
                                resumeFraction: store.resumeFraction(for: item.id),
                                downloadPhase: store.downloadState(for: item)?.phase,
                                downloadProgress: store.downloadState(for: item)?.progress ?? 0,
                                isDimmed: store.offline && store.downloadState(for: item)?.phase != .done,
                                isWatched: store.isPlayed(item),
                                width: layout.cellWidth,
                                onTap: { open(item) },
                                // Identity-gated: only grown-up
                                // PROFILES get the mark-watched menu.
                                onToggleWatched: store.profileIsGrownUp
                                    ? { store.setPlayed(item, played: $0) }
                                    : nil
                            )
                        }
                    }
                }

                Spacer(minLength: 40)
            }
            .padding(.horizontal, Metrics.contentPadding)
            .padding(.top, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.bg)
        // Remember the measured width so the NEXT grid mounts at the exact
        // columns from its first frame.
        .onChange(of: gridWidth) { GridWidthCache.note($0, for: .grid) }
        // Pinned above the ScrollView so scrolling deep into a long grid
        // never loses the back control (matches DetailScreen's treatment).
        .overlay(alignment: .topLeading) {
            BackPill { store.back() }
                .padding(.horizontal, Metrics.contentPadding)
                .padding(.top, 26)
        }
        .refreshable { await load(policy: .reload) }
        // Keyed on the active profile so a grid left open across a profile
        // switch re-fetches under the new user (whose Jellyfin policy may show
        // a different set of titles) instead of showing the prior profile's.
        .task(id: store.profile?.id) { await load() }
    }

    private func load(policy: CachePolicy = .useCache) async {
        if items.isEmpty { loadState = .loading }
        refreshFailed = false
        let result = await store.fetchItems(for: spec, policy: policy)
        switch result {
        case .success(let fetched):
            items = fetched
            loadState = fetched.isEmpty ? .empty : .loaded
        case .failure:
            // Full-bleed failed ONLY with nothing cached to render; a failed
            // REFRESH keeps the grid and adds the inline chip instead.
            loadState = items.isEmpty ? .failed : .loaded
            refreshFailed = !items.isEmpty
        }
    }

    private var visible: [MediaItem] {
        store.visibleItems(items)
    }

    private var loadingView: some View {
        HStack {
            Spacer()
            ProgressView()
                .progressViewStyle(.circular)
                .tint(theme.accent)
                .scaleEffect(1.4)
            Spacer()
        }
        .padding(.vertical, 90)
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: store.offline ? "wifi.slash" : "sparkles",
            title: theme.copy.emptyGridTitle,
            hint: store.offline ? theme.copy.emptyGridOfflineHint : theme.copy.emptyGridHint
        )
    }

    /// Failed ≠ empty: the query never reached the server — say so and
    /// offer a retry instead of pretending the shelf is bare.
    private var failedState: some View {
        EmptyStateView(
            icon: "wifi.exclamationmark",
            title: theme.copy.loadFailedTitle,
            hint: theme.copy.loadFailedHint,
            ctaLabel: theme.copy.tryAgain
        ) {
            Task { await load() }
        }
    }

    private func open(_ item: MediaItem) {
        if store.readAloudActive {
            ReadAloud.shared.speak(item.name)
        }
        store.go(.detail(item))
    }
}
