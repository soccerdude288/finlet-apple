import SwiftUI

@MainActor
final class FinletTVNavigation: ObservableObject {
    @Published var selection: FinletTVTab = .home
    @Published var homePath: [FinletRoute] = []
    @Published var browsePath: [FinletRoute] = []
    @Published var liveTVPath: [FinletRoute] = []
    @Published var searchPath: [FinletRoute] = []
    @Published var savedPath: [FinletRoute] = []
    @Published var settingsPath: [FinletRoute] = []

    /// Item id to re-focus after popping detail. Cleared only on session reset.
    @Published var focusRestoreID: String?

    /// Detail opened from the 3D rental store. Popping that item re-raises
    /// `showRentalStore` (local stand-in for AppStore's `router.onPopped` /
    /// `storeReturnRoute` — FinletTV excludes AppStore+Navigation).
    private(set) var rentalStoreReturnItemID: String?

    func push(_ route: FinletRoute) {
        switch selection {
        case .home: homePath.append(route)
        case .browse: browsePath.append(route)
        case .liveTV: liveTVPath.append(route)
        case .search: searchPath.append(route)
        case .saved: savedPath.append(route)
        case .settings: settingsPath.append(route)
        }
    }

    /// Opens detail on the active tab, remembering which card to restore.
    func openDetail(itemID: String, rememberingFocus: Bool = true) {
        if rememberingFocus {
            focusRestoreID = itemID
        }
        push(.detail(itemID: itemID))
    }

    /// A person's page on the active tab. Callers are grown-up only
    /// today (cast rows, grown-up Search); the page itself lists through the
    /// kid-filtered `fetchPersonItems` regardless.
    func openPerson(id: String, name: String) {
        push(.person(id: id, name: name))
    }

    /// A studio's page on the active tab.
    func openStudio(id: String, name: String) {
        push(.studio(id: id, name: name))
    }

    /// Deep links and `showDetail` land on Home, matching Top Shelf behaviour.
    func openDetailOnHome(itemID: String) {
        selection = .home
        if homePath.last != .detail(itemID: itemID) {
            homePath.append(.detail(itemID: itemID))
        }
    }

    /// Park the aisle return before `store.showDetail` pushes Home detail.
    func beginRentalStoreHandoff(itemID: String) {
        rentalStoreReturnItemID = itemID
    }

    func clearRentalStoreHandoff() {
        rentalStoreReturnItemID = nil
    }

    /// When a path shrinks past the store-handed detail, the caller should
    /// re-raise the store overlay (pose lives in `storeParkedWalker`).
    func consumeRentalStoreReturnIfNeeded(
        previous: [FinletRoute],
        current: [FinletRoute]
    ) -> Bool {
        guard let id = rentalStoreReturnItemID else { return false }
        guard Self.pathContainsDetail(itemID: id, in: previous),
              !Self.pathContainsDetail(itemID: id, in: current)
        else { return false }
        rentalStoreReturnItemID = nil
        return true
    }

    static func pathContainsDetail(itemID: String, in path: [FinletRoute]) -> Bool {
        path.contains { route in
            if case .detail(let id, _) = route { return id == itemID }
            return false
        }
    }

    func resetForNewSession() {
        homePath = []
        browsePath = []
        liveTVPath = []
        searchPath = []
        savedPath = []
        settingsPath = []
        focusRestoreID = nil
        rentalStoreReturnItemID = nil
        selection = .home
    }
}

enum FinletTVTab: Hashable {
    case home, browse, liveTV, search, saved, settings

    var title: String {
        switch self {
        case .home: return "Home"
        case .browse: return "Browse"
        case .liveTV: return "Live TV"
        case .search: return "Search"
        case .saved: return "Saved"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .browse: return "square.grid.2x2"
        case .liveTV: return "tv"
        case .search: return "magnifyingglass"
        case .saved: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }
}
