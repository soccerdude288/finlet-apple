import SwiftUI

@MainActor
enum FinletTVComposition {
    static let api = JellyfinClient()
    static let downloads = DownloadManager(api: api)
    static let navigation = FinletTVNavigation()
    static let keychain = KeychainStore()
    static let store: AppStore = {
        FinletTVLaunchHooks.applyReset()
        // tvOS purges Application Support under storage pressure, so the
        // critical config is mirrored into the Keychain (which survives).
        let persistence = PersistenceStore(
            durable: keychain,
            durableKeys: PersistenceKeys.durable,
            durableKeyPrefixes: PersistenceKeys.durablePrefixes
        )
        persistence.backfillDurableMirror()
        let store = AppStore(
            api: api,
            downloads: downloads,
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: persistence,
            keychain: keychain
        )
        // Deep links and Top Shelf land on Home, never the active tab.
        store.showDetail = { [navigation] item in
            navigation.openDetailOnHome(itemID: item.id)
        }
        return store
    }()
    static let networkMonitor = NetworkMonitor()
}

@main
struct FinletTVApp: App {
    @StateObject private var store = FinletTVComposition.store
    @StateObject private var navigation = FinletTVComposition.navigation

    init() {
        FinletTVPerf.mark("app.init")
    }

    var body: some Scene {
        WindowGroup {
            FinletTVRoot()
                .environmentObject(store)
                .environmentObject(navigation)
                .onOpenURL { url in
                    Task { await store.openDeepLink(url) }
                }
                .task {
                    await FinletTVLaunchHooks.applyDeepLink(store: store)
                }
        }
    }
}
