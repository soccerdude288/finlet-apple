import SwiftUI

// MARK: - Composition root (iOS 26 fork)
// Parallel to MovieTime/App/MovieTimeApp.swift's AppComposition, minus the
// pieces the fork has not adopted yet (Spotlight indexing, background-session
// delegate). Those come back as their phases land.

@MainActor
enum FinletComposition {
    static let api = JellyfinClient()
    static let downloads = DownloadManager(api: api)
    static let nav = FinletNavigation()
    static let store: AppStore = {
        let store = AppStore(
            api: api,
            downloads: downloads,
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: PersistenceStore(),
            keychain: KeychainStore()
        )
        // Wired HERE, in the composition root, rather than from a view's
        // .task. Two separate problems, and only one of them is about
        // capture. AppStore.init installs its own showDetail pointing at the
        // AppRouter the fork does not use, so between process start and the
        // shell's first appear the hook exists but pushes into a stack no
        // view observes — a deep link arriving in that window is a silent
        // no-op, which is exactly the failure openDeepLink's comments warn
        // about. Wiring at construction closes the window; FinletNavigation
        // being a class held for the life of the process means the closure
        // captures a reference, not a View struct SwiftUI will recreate.
        store.showDetail = detailHook(nav: nav)
        return store
    }()
    static let networkMonitor = NetworkMonitor()
    /// Google Cast. The SDK integration is the 16 app's `CastManager`,
    /// compiled in verbatim — it is engine, not chrome, and re-writing a
    /// GCKSessionManager wrapper would be the same class of duplication the
    /// fork avoided with PlayerModel. Its two UI files stay behind; the fork
    /// draws its own.
    static let cast = CastManager()

    /// The hook itself, extracted so it can be asserted without standing up
    /// the composition root (which would build a real client, keychain, and
    /// persistence store just to check one closure).
    static func detailHook(nav: FinletNavigation) -> (MediaItem) -> Void {
        { [nav] item in nav.push(.detail(itemID: item.id)) }
    }
}

@main
struct FinletApp: App {
    /// Solely for `supportedInterfaceOrientationsFor` — see
    /// FinletOrientation. The 16 app's adaptor carries more (Cast, background
    /// sessions); this one carries nothing else, and should not accumulate.
    @UIApplicationDelegateAdaptor(FinletAppDelegate.self) private var appDelegate
    @StateObject private var store = FinletComposition.store
    @StateObject private var nav = FinletComposition.nav

    var body: some Scene {
        WindowGroup {
            FinletShell()
                .environmentObject(store)
                .environmentObject(nav)
        }
    }
}
