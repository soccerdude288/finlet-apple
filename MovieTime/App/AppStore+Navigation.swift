import Foundation

// MARK: - AppStore navigation surface (iOS 16 app only)
// Thin forwarders from AppStore onto its AppRouter. This file is deliberately
// separate and is EXCLUDED from the iOS 26 fork's target sources (the way
// `Phone/**` is excluded from tvOS today) — the fork drives SwiftUI's own
// `NavigationStack(path:)` and must not inherit this API.
//
// Keeping the surface identical is what lets the 16 app's screens and the
// existing test suite (~96 call sites across AppStoreTests / PhoneTabsTests)
// carry on untouched through the extraction.

public extension AppStore {

    /// See `AppRouter.maxRouteDepth`.
    static var maxRouteDepth: Int { AppRouter.maxRouteDepth }

    /// See `AppRouter.sectionKey(_:)`.
    static func sectionKey(_ route: Route) -> String { AppRouter.sectionKey(route) }

    var routeStack: [Route] { router.routeStack }

    var current: Route { router.current }

    var lastNavMotion: NavMotion { router.lastNavMotion }

    func go(_ route: Route) { router.go(route) }

    func back() { router.back() }

    func switchSection(_ route: Route, restoring: Bool = true) {
        router.switchSection(route, restoring: restoring)
    }
}
