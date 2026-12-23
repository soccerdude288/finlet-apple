import SwiftUI

// MARK: - PhoneGridScreen
// Grid: back pill, 26px title, 3-column poster grid, 12px gap.
// Used for library, tag/genre, and favorites results.

struct PhoneGridScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    let spec: GridSpec

    @State private var items: [MediaItem] = []
    @State private var loadState: LoadState = .loading
    /// A refresh failed while cached items are still on screen — show the
    /// additive inline chip, never the full-bleed failed state.
    @State private var refreshFailed = false

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: PhoneMetrics.gap, alignment: .top), count: 3)
    }

    private var visible: [MediaItem] {
        store.visibleItems(items)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(spec.title)
                    .font(theme.display(26, weight: theme.mode == .kid ? .semibold : .medium))
                    .foregroundColor(theme.text)
                    .padding(.horizontal, PhoneMetrics.pad)
                    .padding(.top, 58)
                    .padding(.bottom, 14)

                if loadState == .loading {
                    HStack {
                        Spacer()
                        ProgressView().tint(theme.accent).scaleEffect(1.2)
                        Spacer()
                    }
                    .padding(.vertical, 70)
                } else if loadState == .failed {
                    failedState
                } else if visible.isEmpty {
                    emptyState
                } else {
                    if refreshFailed {
                        RefreshFailedChip(compact: true) {
                            Task { await load() }
                        }
                        .padding(.horizontal, PhoneMetrics.pad)
                        .padding(.bottom, 10)
                    }
                    LazyVGrid(columns: columns, spacing: PhoneMetrics.gap) {
                        ForEach(visible) { item in
                            PhonePosterCard(item: item, fluid: true) {
                                open(item)
                            }
                        }
                    }
                    .padding(.horizontal, PhoneMetrics.pad)
                }

                Spacer(minLength: PhoneMetrics.tabBarClearance)
            }
        }
        .background(theme.bg)
        // Pinned above the ScrollView so scrolling deep into a long grid
        // never loses the back control (matches PhoneDetailScreen).
        .overlay(alignment: .topLeading) {
            PhoneBackPill { store.back() }
                .padding(.horizontal, PhoneMetrics.pad)
                .padding(.top, 10)
        }
        .refreshable { await load(policy: .reload) }
        // Keyed on the active profile so a grid left open across a profile
        // switch re-fetches under the new user instead of showing the prior
        // profile's titles.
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

    private var emptyState: some View {
        EmptyStateView(
            icon: store.offline ? "wifi.slash" : "sparkles",
            title: theme.copy.emptyGridTitle,
            hint: store.offline ? theme.copy.emptyGridOfflineHint : theme.copy.emptyGridHint,
            compact: true
        )
    }

    /// Failed ≠ empty: the query never reached the server — offer a retry.
    private var failedState: some View {
        EmptyStateView(
            icon: "wifi.exclamationmark",
            title: theme.copy.loadFailedTitle,
            hint: theme.copy.loadFailedHint,
            ctaLabel: theme.copy.tryAgain,
            compact: true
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
