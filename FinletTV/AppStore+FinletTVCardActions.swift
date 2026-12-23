import SwiftUI

// MARK: - Card long-press actions
//
// The writes behind the Grid's card context menu. Both go through the
// store's existing optimistic paths (`toggleFavorite`, `setPlayed`), which
// flip locally first and sync to the server best-effort. These wrappers
// make each action set an explicit state, so a menu built a moment ago
// cannot flip an item the wrong way if the state changed underneath it.

enum FinletTVCardAction: Equatable {
    case markWatched, markUnwatched, addFavorite, removeFavorite
}

extension AppStore {
    /// What a card's menu offers. Watched state is grown-up only, as
    /// everywhere else (`setPlayed` refuses a kid); favorites are for
    /// everyone. People have no menu.
    func finletTVCardActions(for item: MediaItem) -> [FinletTVCardAction] {
        guard item.type != .person else { return [] }
        var actions: [FinletTVCardAction] = []
        if profileIsGrownUp {
            actions.append(isPlayed(item) ? .markUnwatched : .markWatched)
        }
        actions.append(isFavorite(item) ? .removeFavorite : .addFavorite)
        return actions
    }

    /// Sets the favorite state; a no-op when it already matches.
    func finletTVSetFavorite(_ item: MediaItem, _ favorite: Bool) {
        guard isFavorite(item) != favorite else { return }
        toggleFavorite(item)
    }

    /// Sets the watched state; a no-op for a kid or when it already matches.
    func finletTVSetWatched(_ item: MediaItem, _ watched: Bool) {
        guard profileIsGrownUp, isPlayed(item) != watched else { return }
        setPlayed(item, played: watched)
    }

    func finletTVPerform(_ action: FinletTVCardAction, on item: MediaItem) {
        switch action {
        case .markWatched: finletTVSetWatched(item, true)
        case .markUnwatched: finletTVSetWatched(item, false)
        case .addFavorite: finletTVSetFavorite(item, true)
        case .removeFavorite: finletTVSetFavorite(item, false)
        }
    }
}

/// The long-press menu on a Grid card: native `.contextMenu` content.
struct FinletTVCardMenu: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    let item: MediaItem

    var body: some View {
        ForEach(store.finletTVCardActions(for: item), id: \.self) { action in
            Button {
                store.finletTVPerform(action, on: item)
            } label: {
                label(for: action)
            }
        }
    }

    private func label(for action: FinletTVCardAction) -> Label<Text, Image> {
        switch action {
        case .markWatched: return Label(theme.copy.markWatched, systemImage: "checkmark.circle")
        case .markUnwatched: return Label(theme.copy.markUnwatched, systemImage: "minus.circle")
        case .addFavorite: return Label("Add to Favorites", systemImage: "heart")
        case .removeFavorite: return Label("Remove from Favorites", systemImage: "heart.slash")
        }
    }
}
