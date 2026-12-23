import SwiftUI

// MARK: - FinletNavigation
// The per-tab navigation paths, held in an object with a STABLE identity.
//
// They were briefly `@State` on FinletShell, with `showDetail` wired in a
// `.task` that captured the view struct. That is the wrong shape: the closure
// outlives any particular body evaluation, and a deep link arriving later
// would be writing paths through a captured copy of a struct SwiftUI has
// since recreated. A deep-link push that silently does nothing is exactly the
// failure the 16 app's openDeepLink comments warn about, so the paths live
// here instead and the closure captures a class reference.

@MainActor
final class FinletNavigation: ObservableObject {
    @Published var selection: FinletTab = .home
    @Published var homePath: [FinletRoute] = []
    @Published var browsePath: [FinletRoute] = []
    @Published var downloadsPath: [FinletRoute] = []
    @Published var liveTVPath: [FinletRoute] = []
    @Published var searchPath: [FinletRoute] = []
    @Published var settingsPath: [FinletRoute] = []

    /// Search state that outlives the search screen's own view identity. On
    /// iOS 27 the system's search field does not come back after a trip to
    /// another tab, and the one thing known to bring it back is a fresh
    /// screen (see `FinletShell`'s `.id(nav.searchEpoch)`). A fresh screen
    /// would forget what was typed, so the query and scope live here.
    @Published var searchQuery = ""
    @Published var searchScope: FinletSearchScope = .all
    /// Bumped each time the search tab is entered, rebuilding the stack (and
    /// its `.searchable` host).
    @Published var searchEpoch = 0

    /// Pushes onto the ACTIVE tab's stack, so a link opened from Home pushes
    /// onto Home rather than teleporting the selection somewhere else.
    func push(_ route: FinletRoute) {
        switch selection {
        case .home: homePath.append(route)
        case .browse: browsePath.append(route)
        case .downloads: downloadsPath.append(route)
        case .liveTV: liveTVPath.append(route)
        case .search: searchPath.append(route)
        case .settings: settingsPath.append(route)
        }
    }

    /// Session boundaries drop every parked path — the twin of
    /// AppRouter.resetForNewSession() on the 16 app.
    func resetForNewSession() {
        homePath = []
        browsePath = []
        downloadsPath = []
        liveTVPath = []
        searchPath = []
        settingsPath = []
        selection = .home
    }
}

// MARK: - Live TV gate

extension FinletNavigation {
    /// Live TV is grown-up only by identity. If the tab is not offered (a kid
    /// profile, or a server without Live TV) the selection may never rest on
    /// it — not from a launch hook, a stale selection, or a profile switch —
    /// and its stack is dropped. The twin of FinletTVNavigation's.
    func enforceLiveTVAvailability(_ available: Bool) {
        guard !available else { return }
        if selection == .liveTV { selection = .home }
        if !liveTVPath.isEmpty { liveTVPath = [] }
    }
}
