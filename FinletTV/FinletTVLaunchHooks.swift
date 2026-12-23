import Foundation

@MainActor
enum FinletTVLaunchHooks {
    private static var didApplyReset = false

    static func applyReset() {
        #if DEBUG
        guard !didApplyReset, CommandLine.arguments.contains("--mt-reset") else { return }
        didApplyReset = true
        let fm = FileManager.default
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? fm.removeItem(at: appSupport.appendingPathComponent("State"))
            try? fm.removeItem(at: appSupport.appendingPathComponent("Downloads"))
        }
        // ImageLoader keeps its own URLCache on disk under Caches. Clear its
        // contents without removing the directory used by live URLCache instances.
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            clearCaches(in: caches, urlCache: .shared)
        } else {
            URLCache.shared.removeAllCachedResponses()
        }
        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        KeychainStore().removeAllData()
        #endif
    }

    #if DEBUG
    static func clearCaches(in directory: URL, urlCache: URLCache) {
        urlCache.removeAllCachedResponses()
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for item in contents {
            try? FileManager.default.removeItem(at: item)
        }
    }
    #endif

    static func applyDemoSession(store: AppStore) {
        #if DEBUG
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-demo-server=") })?
            .dropFirst("--mt-demo-server=".count),
            let url = URL(string: String(raw))
        else { return }

        let address = ServerAddress(label: "Local", url: url, type: AppStore.addressType(for: url))
        let server = ServerRecord(
            id: "demo-server",
            name: "Living Room Server",
            addresses: [address],
            activeAddressID: address.id
        )
        store.persistence.save([server], key: PersistenceKeys.servers)
        store.persistence.save(server.id, key: PersistenceKeys.activeServerID)

        guard signInUser == nil else { return }
        let grownUp = CommandLine.arguments.contains("--mt-demo-grownup")
        let profile = grownUp
            ? JellyfinUser(id: "demo-parent", name: "Alex", hasPassword: true)
            : JellyfinUser(id: "demo-kid", name: "Maya")
        store.persistence.save(profile, key: PersistenceKeys.profile)
        // A seeded grown-up would otherwise meet `bootstrap`'s cold-launch
        // re-proof (the password gate, which simctl cannot type into).
        // `rememberGrownUps` is the store's own opt-in that waives exactly
        // that check; seeded to disk, because bootstrap loads settings
        // from there. Kid seeds keep the default.
        if grownUp {
            store.persistence.save(AppSettings(rememberGrownUps: true), key: PersistenceKeys.settings)
        }
        store.keychain.setToken("demo-token", serverID: server.id, userID: profile.id)
        #endif
    }

    static func applyDemoSignIn(store: AppStore) async {
        #if DEBUG
        guard let user = signInUser else { return }
        await store.signIn(username: user, password: signInPassword)
        #endif
    }

    static func applyStartSection(navigation: FinletTVNavigation, store: AppStore) {
        #if DEBUG
        guard let value = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-start=") })?
            .dropFirst("--mt-start=".count)
        else { return }
        if let tab = tab(forStartToken: String(value)) {
            navigation.selection = tab
            return
        }
        switch value {
        case "grid":
            navigation.selection = .browse
            navigation.browsePath = [.grid(title: "All Shows & Movies", kind: .everything)]
        case "detail":
            navigation.selection = .home
            let detailID = CommandLine.arguments
                .first(where: { $0.hasPrefix("--mt-detail-item=") })
                .map { String($0.dropFirst("--mt-detail-item=".count)) }
                ?? "movie-001"
            navigation.homePath = [.detail(itemID: detailID)]
        case "store":
            applyStoreStart(store: store, navigation: navigation)
        default: break
        }
        #endif
    }

    /// Maps `--mt-start=` tokens that land on a tab. `detail` / `store` are
    /// handled separately (they also mutate path / overlay).
    static func tab(forStartToken token: String) -> FinletTVTab? {
        switch token {
        case "home": return .home
        case "browse": return .browse
        case "livetv": return .liveTV
        case "search": return .search
        case "downloads", "saved": return .saved
        case "settings": return .settings
        default: return nil
        }
    }

    /// Rental-store UI tests: opt in AND enter in one step. No-op below the
    /// RealityKit floor (gate). Extracted so FinletTVTests can call it
    /// without injecting argv.
    static func applyStoreStart(store: AppStore, navigation: FinletTVNavigation) {
        navigation.selection = .home
        guard store.rentalStoreAvailable else { return }
        store.settings.rentalStoreEnabled = true
        store.showRentalStore = true
    }

    /// UI-test hook: `--mt-store-seed=<n>` pins the rental-store layout seed.
    static func applyStoreSeedHook(store: AppStore) {
        #if DEBUG
        if let seed = parseStoreSeed(from: CommandLine.arguments) {
            store.storeLayoutSeedOverride = seed
        }
        #endif
    }

    /// UI-test hook: `--mt-search-query=<text>` seeds the Search tab's query
    /// once, because typing into the tvOS keyboard from XCUITest is flaky.
    private static var didApplySearchQuery = false

    static func takeSearchQuery() -> String? {
        #if DEBUG
        guard !didApplySearchQuery,
              let raw = CommandLine.arguments.first(where: { $0.hasPrefix("--mt-search-query=") })
        else { return nil }
        didApplySearchQuery = true
        return String(raw.dropFirst("--mt-search-query=".count))
        #else
        return nil
        #endif
    }

    static func parseStoreSeed(from arguments: [String]) -> UInt64? {
        guard let raw = arguments
            .first(where: { $0.hasPrefix("--mt-store-seed=") })?
            .split(separator: "=").last
        else { return nil }
        return UInt64(raw)
    }

    /// Exercises `AppStore.openDeepLink` after a session exists — same path as
    /// `onOpenURL` / Top Shelf, without the Simulator's "Open in Finlet?" alert
    /// that blocks `simctl openurl` automation on this tvOS 26 sim.
    static func applyDeepLink(store: AppStore) async {
        #if DEBUG
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-deeplink=") })?
            .dropFirst("--mt-deeplink=".count),
              let url = URL(string: String(raw))
        else { return }
        for _ in 0..<40 {
            if store.profile != nil, !store.offline { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        await store.openDeepLink(url)
        #endif
    }

    #if DEBUG
    static var gridPerfEnabled: Bool {
        CommandLine.arguments.contains("--mt-grid-perf")
    }

    static func gridPerfLog(_ message: String) {
        NSLog("[GridPerf] %@", message)
    }

    private static var signInUser: String? {
        CommandLine.arguments
            .first { $0.hasPrefix("--mt-demo-signin=") }
            .map { String($0.dropFirst("--mt-demo-signin=".count)) }
    }

    private static var signInPassword: String {
        CommandLine.arguments
            .first { $0.hasPrefix("--mt-demo-password=") }
            .map { String($0.dropFirst("--mt-demo-password=".count)) }
            ?? ""
    }
    #endif
}
