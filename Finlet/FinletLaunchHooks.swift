import Foundation

// MARK: - FinletLaunchHooks
// The fork's half of the launch-argument contract RootView
// already implements. Until this landed the fork was the one target that could
// not be stood up in front of a mock server, so nothing in it had ever been
// looked at except by hand — which is how a screen full of placeholder rows
// stayed "verified" for as long as it did.
//
// Same argument names and same seeded identities as RootView, so
// `scripts/mock_jellyfin.py` and the existing UI-test invocations work here
// unchanged. Divergence would be worse than absence: a hook that seeds
// almost the same session is a test that passes for the wrong reason.

@MainActor
enum FinletLaunchHooks {
    /// `--mt-demo-server=<url>` seeds a ready session (server + profile +
    /// token) pointed at a mock Jellyfin server. `--mt-demo-grownup` seeds
    /// the parent profile instead of the kid.
    ///
    /// DEBUG-only in full, as in the 16 app: a release binary that writes a server record, a profile and
    /// a KEYCHAIN TOKEN from an argument is a lock whose key merely happens
    /// to be hard to reach. Debug builds are the only ones that run it, and
    /// they are the only ones that need it.
    static func applyDemoSession(store: AppStore) {
        #if !DEBUG
        return
        #else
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

        // A real sign-in is coming, so stop at the server record. See
        // `DemoSeed` for why writing the fake profile anyway is the failure
        // this branch exists to prevent.
        guard seed(hasSignInUser: signInUser != nil) == .fullSession else { return }

        let grownUp = CommandLine.arguments.contains("--mt-demo-grownup")
        let profile = grownUp
            ? JellyfinUser(id: "demo-parent", name: "Alex", hasPassword: true)
            : JellyfinUser(id: "demo-kid", name: "Maya")

        store.persistence.save(profile, key: PersistenceKeys.profile)
        store.keychain.setToken("demo-token", serverID: server.id, userID: profile.id)
        #endif
    }

    /// `--mt-demo-signin=<username>` (with optional `--mt-demo-password=<pw>`,
    /// default empty) signs in FOR REAL against whatever `--mt-demo-server`
    /// points at, by calling the same `AppStore.signIn(username:password:)`
    /// the manual sign-in sheet calls.
    ///
    /// It exists because the real server's accounts are all hidden
    /// (`/Users/Public` returns `[]`), so the picker offers manual sign-in and
    /// nothing else — and simctl cannot type into it. This hook reaches the
    /// auth PATH, not the auth SCREEN, and the difference matters: it proves
    /// the token exchange, `enterSession`, and everything downstream against a
    /// real library, and it proves NOTHING about the two text fields or the
    /// button. Those still need hands.
    ///
    /// Deliberately not a token injector. An argument that wrote a
    /// pre-obtained token into the keychain would skip the one part of this
    /// that can actually fail.
    /// How much of a session `applyDemoSession` writes.
    enum DemoSeed: Equatable {
        /// The server record only. Everything else is about to be earned by
        /// a real `signIn`.
        case serverOnly
        /// Server, profile and a fake `"demo-token"` — the mock-server shape,
        /// where nothing checks the token.
        case fullSession
    }

    /// Pure, so the rule can be pinned without a store, a keychain or a
    /// launch argument.
    ///
    /// Getting this wrong is silent in the worst way: a fake `"demo-token"`
    /// written against a REAL Jellyfin brings the app up looking signed in —
    /// a server record, a profile, a populated Home shell — and then fails
    /// every request. A screenshot of that state is nearly indistinguishable
    /// from a working one, which is why it is a rule with a test rather than
    /// an `if` in the middle of a function.
    static func seed(hasSignInUser: Bool) -> DemoSeed {
        hasSignInUser ? .serverOnly : .fullSession
    }

    static var signInUser: String? {
        CommandLine.arguments
            .first { $0.hasPrefix("--mt-demo-signin=") }
            .map { String($0.dropFirst("--mt-demo-signin=".count)) }
    }

    #if DEBUG
    /// Runs a timed traversal only on the All Shows & Movies grid.
    static var gridPerfEnabled: Bool {
        CommandLine.arguments.contains("--mt-grid-perf")
    }

    static func gridPerfLog(_ message: String) {
        NSLog("[GridPerf] %@", message)
    }
    #endif

    private static var signInPassword: String {
        CommandLine.arguments
            .first { $0.hasPrefix("--mt-demo-password=") }
            .map { String($0.dropFirst("--mt-demo-password=".count)) }
            ?? ""
    }

    /// Runs AFTER bootstrap, like the other post-bootstrap hooks: `signIn`
    /// stores its token against `activeServerID`, which bootstrap is what
    /// restores.
    static func applyDemoSignIn(store: AppStore) async {
        #if DEBUG
        guard let user = signInUser else { return }
        await store.signIn(username: user, password: signInPassword)
        #endif
    }

    /// `--mt-start=<home|browse|grid|downloads|settings|settings-about|
    /// settings-parental|settings-viewing>` opens a tab directly, so a
    /// screenshot run lands on the screen under test rather than needing
    /// taps to get there.
    ///
    /// The fork's subset of the 16 app's contract: no `search` (Browse holds
    /// it here), and no `picker` until it has a reason to be reachable by
    /// argument. `player` / `player-episode` ARE implemented, in
    /// FinletPlayerLaunchHook — same argument, its own file. Names that DO
    /// exist mean the same thing they mean there.
    ///
    /// `detail` and `detail-series` landed 2026-09-07, when the reason
    /// arrived: the detail screen is the fork's most complex view and simctl
    /// can launch and screenshot but cannot tap, so it had never been looked
    /// at. Two names because a movie and a series are genuinely different
    /// screens here — only the series draws a season picker and an episode
    /// list, which is the half most likely to be wrong.
    ///
    /// `settings-parental`, `settings-rows[:<userID>]` and
    /// `settings-viewing[:<userID>]` landed 2026-09-17 with the per-kid
    /// parental rows, on the same reasoning: the rows, the editor and the
    /// report are pushes deep, and nothing else could look at them. Bare
    /// `settings-viewing` is the all-profiles report; with an id (the
    /// mock's kid is `demo-kid`) it is that kid's. `settings-rows` opens
    /// Parental Controls and hands the kid to `demoCurationUser`, because
    /// the editor is a sheet raised by a `@State` on that screen rather
    /// than a route.
    ///
    /// Runs after bootstrap, unlike the demo seed — the tab it opens has to
    /// be pushed onto paths the shell is already observing.
    /// DEBUG-only in full, for the same reason as the seed above: it opens
    /// the grown-up gate so a screenshot run lands on the unlocked screen,
    /// and a gate opener has no business in a build a tester installs.
    static func applyStartSection(store: AppStore, nav: FinletNavigation) {
        #if DEBUG
        guard let value = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-start=") })?
            .dropFirst("--mt-start=".count)
        else { return }

        // `detail:<itemID>` — the name, then an optional argument after a
        // colon. Added when the fork was first pointed at the REAL server,
        // where the mock's seeded ids do not exist and every library has
        // different ones. The bare `detail` still means the mock's movie, so
        // the mock runs keep working unchanged.
        let parts = value.split(separator: ":", maxSplits: 1)
        let raw = String(parts[0])
        let argument = parts.count > 1 ? String(parts[1]) : nil

        switch raw {
        case "home": nav.selection = .home
        case "browse": nav.selection = .browse
        case "grid":
            nav.selection = .browse
            nav.browsePath = [.grid(title: "All Shows & Movies", kind: .everything)]
        case "downloads": nav.selection = .downloads
        // Grown-up only: FinletShell's enforceLiveTVAvailability sends a kid
        // (or a server without Live TV) straight back to Home.
        case "livetv": nav.selection = .liveTV
        case "store":
            nav.selection = .home
            if store.profile != nil, store.rentalStoreAvailable, !store.offline {
                store.settings.rentalStoreEnabled = true
                store.showRentalStore = true
            }
        // Pushed onto Home's stack, and onto `nav` rather than through
        // `store.showDetail`, for the same reason the settings case pushes
        // directly: this runs after bootstrap, so the path it appends to is
        // one the shell is already observing. The ids are the mock server's,
        // matching FinletPlayerLaunchHook — one mock serves every hook.
        case "detail":
            nav.selection = .home
            nav.homePath = [.detail(itemID: argument ?? FinletPlayerLaunchHook.movieID)]
        case "detail-series":
            nav.selection = .home
            nav.homePath = [.detail(itemID: argument ?? FinletPlayerLaunchHook.seriesID)]
        case "settings", "settings-about":
            nav.selection = .settings
            store.openGate()
            if raw == "settings-about" {
                nav.settingsPath = [.settingsSection(.about)]
            }
        // The parental screens are behind a proof as well as the gate;
        // `openGate()` alone lands the run on the unlocked rows, and with no
        // PIN set the gate window is also what `requestParentProof` accepts,
        // so the pushed editor and report open without a prompt.
        case "settings-parental", "settings-rows", "settings-viewing":
            nav.selection = .settings
            store.openGate()
            if raw == "settings-viewing" {
                nav.settingsPath = [.settingsSection(.parental), .viewingReport(userID: argument)]
            } else {
                nav.settingsPath = [.settingsSection(.parental)]
            }
        default: break
        }
        #endif
    }

    static func applyStoreSeedHook(store: AppStore) {
        #if DEBUG
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-store-seed=") })?
            .dropFirst("--mt-store-seed=".count),
            let seed = UInt64(raw)
        else { return }
        store.storeLayoutSeedOverride = seed
        #endif
    }

    /// The kid whose row-curation sheet `--mt-start=settings-rows[:<userID>]`
    /// asks for, or nil. Read once by the Parental Controls screen on
    /// appear; the sheet itself is ordinary from there on. DEBUG-only like
    /// the rest of this file — in a tester build it is always nil.
    static func demoCurationUser(store: AppStore) -> JellyfinUser? {
        #if DEBUG
        guard let value = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-start=settings-rows") })?
            .dropFirst("--mt-start=settings-rows".count)
        else { return nil }
        let id = value.hasPrefix(":") ? String(value.dropFirst()) : "demo-kid"
        return store.users.first { $0.id == id }
        #else
        return nil
        #endif
    }
}
