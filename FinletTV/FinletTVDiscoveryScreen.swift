import SwiftUI

// MARK: - Person and studio pages

/// Which list a discovery page shows.
enum FinletTVDiscoverySource: Hashable {
    case person(id: String)
    case studio(id: String)
}

/// A person's or a studio's titles. The list comes from
/// `fetchPersonItems` / `fetchStudioItems`, which are already kid-filtered,
/// and draws through `FinletTVPosterGrid`, which filters again. Reached from
/// cast tiles and grown-up Search; a kid has no way here today, and would
/// see only their own visible titles if they did.
struct FinletTVDiscoveryScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let source: FinletTVDiscoverySource
    let title: String

    @State private var gridState = FinletTVGridState()

    private var visible: [MediaItem] {
        store.visibleItems(gridState.items(for: store.profile?.id))
    }

    var body: some View {
        content
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
            .task(id: store.profile?.id) { await load() }
            .onChange(of: store.profile?.id) { _, profileID in
                if gridState.profileID != profileID {
                    gridState.activate(profileID: profileID)
                }
            }
            .background(theme.bg.ignoresSafeArea())
    }

    @ViewBuilder private var content: some View {
        switch gridState.phase {
        case .loading where visible.isEmpty:
            VStack(spacing: 40) {
                header
                ProgressView().controlSize(.large)
            }
            .padding(80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case .failed:
            ContentUnavailableView {
                Label(theme.copy.loadFailedTitle, systemImage: "wifi.exclamationmark")
            } description: {
                Text(theme.copy.loadFailedHint)
            } actions: {
                Button(theme.copy.tryAgain) { Task { await load(policy: .reload) } }
                    .buttonStyle(.borderedProminent)
            }
        default:
            if visible.isEmpty {
                ContentUnavailableView(
                    "Nothing to Show",
                    systemImage: symbol,
                    description: Text(store.offline
                        ? "Reconnect to see everything from \(title)."
                        : "Nothing from \(title) is in your library.")
                )
            } else {
                FinletTVPosterGrid(items: visible, widthKind: .grid, header: AnyView(header))
            }
        }
    }

    private var symbol: String {
        switch source {
        case .person: return "person.crop.circle"
        case .studio: return "building.2"
        }
    }

    private var subtitle: String {
        let count = visible.count
        guard count > 0 else { return "" }
        return count == 1 ? "1 title" : "\(count) titles"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 40) {
            switch source {
            case let .person(id):
                ItemImageView(
                    remoteURL: store.offline ? nil : store.api.imageURL(itemID: id, kind: .primary, tag: nil, maxWidth: 400),
                    localURL: nil,
                    seedText: title,
                    aspect: 1
                )
                .frame(width: 200, height: 200)
                .clipShape(Circle())
                .accessibilityHidden(true)
            case .studio:
                Image(systemName: symbol)
                    .font(.system(size: 72))
                    .foregroundStyle(theme.dim)
                    .frame(width: 160, height: 160)
                    .background(.regularMaterial, in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(theme.dim)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func load(policy: CachePolicy = .useCache) async {
        guard let profileID = store.profile?.id,
              let requestID = gridState.begin(profileID: profileID) else { return }
        let result: Result<[MediaItem], QueryError>
        switch source {
        case let .person(id): result = await store.fetchPersonItems(personID: id, policy: policy)
        case let .studio(id): result = await store.fetchStudioItems(studioID: id, policy: policy)
        }
        guard !Task.isCancelled else { return }
        let visibleItems = (try? result.get()).map(store.visibleItems) ?? []
        gridState.finish(
            result,
            visibleItems: visibleItems,
            profileID: profileID,
            requestID: requestID,
            currentProfileID: store.profile?.id
        )
    }
}
