import SwiftUI

// MARK: - FinletShell
// The native app frame: a system TabView, one NavigationStack per tab.
//
// This replaces MainShell's custom rail + PhoneShell's custom tab bar + the
// bespoke route stack in one go. Everything it does for free is the point of
// the fork: adaptive tab bar / sidebar (`.sidebarAdaptable`), large titles,
// swipe-back, Escape and keyboard tab switching, correct VoiceOver ordering,
// state restoration.

/// Whether the Video Store overlay is actually on screen, as opposed to merely
/// requested. `showRentalStore` is the request; availability can lapse while it
/// is set, and the tab disable must follow the overlay, not the request.
enum FinletRentalStorePresentation {
    static func isPresented(requested: Bool, visible: Bool) -> Bool { requested && visible }

    /// A request that is no longer presentable is cleared, not left pending.
    static func shouldClose(requested: Bool, presented: Bool) -> Bool { requested && !presented }
}

struct FinletShell: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var nav: FinletNavigation
    @ObservedObject private var network = FinletComposition.networkMonitor
    @ObservedObject private var cast = FinletComposition.cast
    @Environment(\.scenePhase) private var scenePhase
    /// The zoom transition's namespace. A poster tapped on Home, in a grid
    /// or in a detail row is the `matchedTransitionSource`; the detail
    /// screen it pushes is the `.zoom` destination; both must share one
    /// namespace. It lives above every tab's NavigationStack and travels
    /// down as an Environment value so the six card sites and the one
    /// destination table need no new parameters between them.
    @Namespace private var zoomNamespace

    /// ONE look, for everyone. The 16 app resolves two: a
    /// playful kid theme (SF Rounded, pill buttons, in-art titles, a themed
    /// palette per kid) and a calmer grown-up one, switched by
    /// `store.uiMode`. The fork ships only the second, so there is a single
    /// UI to design, read and test rather than two that must both be right.
    ///
    /// This is PRESENTATION only, and the identity rule is why that is
    /// safe: every parental decision keys off `store.profileIsGrownUp` —
    /// identity — and none off `theme.mode`. Dropping the kid look removes a
    /// skin, not a rule; a kid profile is still a kid profile, still filtered
    /// by rating, still unable to reach the parental rows.
    ///
    /// There is no accent setting either: the tint comes from the system.
    /// See FinletTheme for why the tokens are semantic rather than the 16
    /// app's grown-up palette — in short, that palette assumes it paints its
    /// own dark ground, and the fork's chrome follows the device.
    private var theme: AppTheme { .finlet }

    private var rentalStoreUp: Bool {
        FinletRentalStorePresentation.isPresented(
            requested: store.showRentalStore,
            visible: FinletRentalStoreEntry.isVisible(
                hasProfile: store.profile != nil,
                enabled: store.settings.rentalStoreEnabled,
                available: store.rentalStoreAvailable,
                offline: store.offline
            )
        )
    }

    private var showsLiveTV: Bool {
        LiveTVPolicy.isAvailable(views: store.views, profileIsGrownUp: store.profileIsGrownUp)
    }

    var body: some View {
        TabView(selection: $nav.selection) {
            Tab(FinletTab.home.title, systemImage: FinletTab.home.symbol, value: .home) {
                NavigationStack(path: $nav.homePath) {
                    FinletHomeScreen()
                        .navigationTitle(FinletTab.home.title)
                        .finletDestinations()
                }
            }

            Tab(FinletTab.browse.title, systemImage: FinletTab.browse.symbol, value: .browse) {
                NavigationStack(path: $nav.browsePath) {
                    FinletBrowseScreen()
                        .navigationTitle(FinletTab.browse.title)
                        .finletDestinations()
                }
            }

            // Live TV: grown-ups only, by IDENTITY, and only when the server
            // offers this user a Live TV view (LiveTVPolicy). A kid never
            // gets the tab; the screen and the player check again.
            if showsLiveTV {
                Tab(FinletTab.liveTV.title, systemImage: FinletTab.liveTV.symbol, value: .liveTV) {
                    NavigationStack(path: $nav.liveTVPath) {
                        FinletLiveTVScreen()
                            .finletDestinations()
                    }
                }
            }

            Tab(FinletTab.downloads.title, systemImage: FinletTab.downloads.symbol, value: .downloads) {
                NavigationStack(path: $nav.downloadsPath) {
                    FinletDownloadsScreen()
                        .navigationTitle(FinletTab.downloads.title)
                        .finletDestinations()
                }
            }

            // HIG Tab bars / Search: a dedicated search tab at the trailing
            // end. `Tab(role: .search)` supplies the Search label, magnifying
            // glass, and pinned placement; `.searchable` lives on
            // FinletSearchScreen so the field does not appear on other tabs.
            Tab(value: FinletTab.search, role: .search) {
                NavigationStack(path: $nav.searchPath) {
                    FinletSearchScreen()
                        .finletDestinations()
                }
                // The field is gone after leaving the tab and
                // coming back. The search controller belongs to the
                // stack's navigation controller, so the stack is what has
                // to be rebuilt (the path lives in `nav` and survives).
                .id(nav.searchEpoch)
            }

            Tab(FinletTab.settings.title, systemImage: FinletTab.settings.symbol, value: .settings) {
                NavigationStack(path: $nav.settingsPath) {
                    FinletSettingsScreen()
                        .finletDestinations()
                }
            }
        }
        // iPad navigation: the same tabs become a system
        // sidebar on iPadOS — user-toggleable back to a tab bar, and the
        // `nav.selection` binding, the per-tab stacks, `shouldRelock` and the
        // `--mt-start` hooks all carry over untouched. On iPhone the style is
        // a no-op: same bottom tab bar, same `FinletTab` values. This is why
        // the fork does NOT hand-build a `NavigationSplitView`: that would
        // mean an idiom branch, a sidebar `List` of our own, and either one
        // shared path or selection-keyed paths — custom code standing in for
        // something TabView already does.
        .tabViewStyle(.sidebarAdaptable)
        // Offline is said once, on every tab, and leaves when the server
        // answers. Above the tabs' own bars so Home, Browse, Search,
        // Downloads and Settings all show it without each drawing its own.
        .safeAreaInset(edge: .top, spacing: 0) { FinletConnectionBanner() }
        // One predicate drives BOTH the disable and the overlay: when the
        // network drops mid-visit the overlay unmounts, and the tabs must
        // come back with it instead of staying inert under nothing.
        .disabled(rentalStoreUp)
        .onChange(of: rentalStoreUp) { _, up in
            // The store went away underneath us (offline, profile change):
            // close it explicitly so it does not pop back up on reconnect.
            if FinletRentalStorePresentation.shouldClose(requested: store.showRentalStore, presented: up) {
                store.showRentalStore = false
            }
        }
        .overlay {
            if rentalStoreUp {
                RentalStoreScreen()
                    .background(Color.black.ignoresSafeArea())
                    .transition(.opacity)
            }
        }
        // Above the tabs so sheets and covers inherit it too.
        .environment(\.theme, theme)
        .environment(\.finletZoomNamespace, zoomNamespace)
        // Hosted ONCE, above the tabs, so any screen can request proof —
        // the same shape as RootView's single ParentProofModal in the 16 app.
        .sheet(isPresented: proofPresented) {
            FinletParentProofSheet(reason: store.parentProofRequest?.reason ?? "")
        }
        // Server setup and the profile picker, in one slot above everything.
        // The picker is what finally gives `store.profile` a value, which is
        // what makes `settingsAccessGranted` — and therefore the parental
        // rows and the proof sheet above — reachable in normal use.
        .finletEntryCover()
        // The PIN-setup offer. `AppStore.enterSession` raises `showPINSetup`
        // from the profile picker, right after a grown-up's first password
        // sign-in — and `deepLinkBlockingOverlayUp` reads that flag, so a
        // raised flag with no host strands every deep link that follows.
        // Hosted here so the picker's raise has somewhere to land.
        .finletPINSetupHost()
        // Playback. Every Play button in the fork calls `store.play(item)`,
        // which sets `playerTarget`, raises the curfew panel, or reports that
        // a group had nothing playable in it — and until this line nothing
        // was watching any of the three, so all of them were silence. See
        // FinletPlayer for why the player is the system one.
        .finletPlaybackHost()
        // The fork's launch. Until this landed, NOTHING was restored: the
        // store's servers, session, settings, avatars and per-profile state
        // all load inside `bootstrap()`, and RootView is where the 16 app
        // calls it. A fork that never called it started every launch as a
        // first run — invisible while every screen was a placeholder, and
        // the reason a seeded server record did not open the picker.
        .task {
            network.start()
            // Starts discovery. Until this runs the SDK is inert and
            // `devicesAvailable` never goes true, so the cast buttons never
            // appear — the same one-line start RootView does.
            cast.start()
            // Seeding writes to persistence and the keychain, so it must
            // land BEFORE bootstrap reads them — the same ordering
            // RootView uses.
            FinletLaunchHooks.applyDemoSession(store: store)
            await store.bootstrap()
            // Before the start hooks: they open a tab or a detail, and both
            // want a session behind them.
            await FinletLaunchHooks.applyDemoSignIn(store: store)
            FinletLaunchHooks.applyStartSection(store: store, nav: nav)
            FinletLaunchHooks.applyStoreSeedHook(store: store)
            // `--mt-start=search` and `--tv-search=` are handled here because
            // FinletLaunchHooks still documents Browse as the search host;
            // the dedicated search tab needs the selection flip either way.
            applySearchLaunchHook()
            nav.enforceLiveTVAvailability(showsLiveTV)
            // `--mt-start=player[-episode]`, split out so the two hook files
            // can move independently. Last, like the section hook: it plays
            // through the store, which needs the session bootstrap has just
            // restored.
            FinletPlayerLaunchHook.applyStartPlayer(store: store)
        }
        // The fork's `relockIfLeftSettings()`. AppStore's own version reads
        // `router.routeStack`, which is the one part of the store the fork
        // does not use — so without this the grown-up window would stay open
        // for the full 300s wherever the user went, which is LOOSER than the
        // app the fork inherits from. See FinletSettingsGate.shouldRelock.
        .onChange(of: nav.selection) { _, tab in
            if tab == .search { nav.searchEpoch &+= 1 }
            if tab != .home { store.storeReturnRoute = nil }
            guard FinletSettingsGate.shouldRelock(
                arrivingAt: tab, unlocked: store.settingsUnlocked
            ) else { return }
            store.lockSettings()
        }
        // A profile switch to a kid (or a server that dropped Live TV): never
        // leave the selection on a tab that no longer exists.
        .onChange(of: showsLiveTV) { _, shows in
            nav.enforceLiveTVAvailability(shows)
        }
        .onChange(of: nav.homePath) { previous, current in
            guard case .detail(let item)? = store.storeReturnRoute else { return }
            let route = FinletRoute.detail(itemID: item.id)
            guard previous.contains(route), !current.contains(route) else { return }
            store.storeReturnRoute = nil
            if FinletRentalStoreEntry.isVisible(
                hasProfile: store.profile != nil,
                enabled: store.settings.rentalStoreEnabled,
                available: store.rentalStoreAvailable,
                offline: store.offline
            ) {
                store.showRentalStore = true
            }
        }
        // The grown-up gate never survives leaving the app, and a grown-up
        // session left in the background past the grace window re-proves
        // (PIN / password) on return. RootView has always done this; the
        // fork did not, which made it quietly LOOSER than the app it
        // inherits from — a parental rule silently not enforced, which is
        // the one direction a fork must never drift.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.noteForegrounded()
                // Coming back to the app after a while away (or from the
                // lock screen on another network): if the last answer was
                // "offline", ask again rather than show it as current.
                if store.offline {
                    Task { await store.recheckConnection() }
                }
            } else {
                store.noteBackgrounded()
            }
        }
        // The store decides what offline MEANS (fallback addresses, stored
        // tokens, fail-closed content); it just needs to be told.
        // The 16 app re-probes here too (RootView); the fork only flipped
        // the flag, which left `effectiveAddress` pointing at whatever
        // answered on the PREVIOUS network — a LAN address after leaving
        // home, or nil after an offline launch — until something else
        // happened to resolve again.
        .onReceive(network.$isOnline) { online in
            guard store.networkAvailable != online else { return }
            store.networkAvailable = online
            guard online else { return }
            Task { await store.recheckConnection() }
        }
    }

    /// Screenshot / UI-test path onto the search tab. DEBUG-only like the
    /// other `--mt-*` hooks (Agreement 7).
    private func applySearchLaunchHook() {
        #if DEBUG
        let args = CommandLine.arguments
        let wantsSearch = args.contains("--mt-start=search")
            || args.contains(where: { $0.hasPrefix("--tv-search=") })
        if wantsSearch {
            nav.selection = .search
        }
        #endif
    }

    /// Every dismissal path — Cancel, swipe-down, programmatic — lands in
    /// `cancelParentProof()`. Binding the sheet to the request with
    /// `.sheet(item:)` would instead nil it directly on a swipe, skipping the
    /// store's teardown: `onProved` would never run AND the deep link the
    /// overlay was deferring would never replay. A dismissal gesture must not
    /// be able to strand state.
    ///
    /// A successful proof clears the request itself, so the getter flips
    /// false and SwiftUI dismisses without calling the setter — no double
    /// cancel.
    private var proofPresented: Binding<Bool> {
        Binding(
            get: { store.parentProofRequest != nil },
            set: { presented in
                if !presented { store.cancelParentProof() }
            }
        )
    }
}

enum FinletTab: Hashable {
    case home, browse, liveTV, downloads, search, settings

    var title: String {
        switch self {
        case .home: return "Home"
        case .browse: return "Browse"
        case .liveTV: return "Live TV"
        case .downloads: return "Downloads"
        case .search: return "Search"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .browse: return "square.grid.2x2"
        case .liveTV: return "tv"
        case .downloads: return "arrow.down.circle"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - Shared destination table

extension View {
    /// One destination table for every stack, so a route pushed from any tab
    /// resolves the same way.
    func finletDestinations() -> some View {
        navigationDestination(for: FinletRoute.self) { route in
            switch route {
            case let .detail(itemID, rowKey):
                // Zoom only when the push named a row — Downloads, deep
                // links, and Go-to-series carry no key and keep the plain
                // push. The source id is rowKey/itemID so two live cards
                // for the same title (overlapping Home rows, two tabs)
                // cannot collide in the shared namespace.
                if let rowKey {
                    FinletDetailScreen(itemID: itemID)
                        .finletZoomDestination(
                            sourceID: FinletRoute.zoomSourceID(itemID: itemID, rowKey: rowKey)
                        )
                } else {
                    FinletDetailScreen(itemID: itemID)
                }
            case let .grid(title, kind):
                FinletGridScreen(title: title, kind: kind)
            case let .settingsSection(section):
                FinletSettingsSectionScreen(section: section)
            case let .viewingReport(userID):
                FinletViewingReportScreen(userID: userID)
            case .serverConnections:
                FinletServerConnectionsScreen()
            case .person, .studio:
                // Person and studio pages are FinletTV-only so far;
                // nothing on iOS pushes these routes yet.
                ContentUnavailableView("Not Available", systemImage: "person.crop.rectangle")
            }
        }
    }
}

// MARK: - Zoom transition plumbing

/// `Namespace.ID` cannot be constructed, so the value is optional: `nil`
/// means no namespace was published above this view and the two modifiers
/// below become no-ops rather than anything that could trap.
private struct FinletZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var finletZoomNamespace: Namespace.ID? {
        get { self[FinletZoomNamespaceKey.self] }
        set { self[FinletZoomNamespaceKey.self] = newValue }
    }
}

extension View {
    /// Marks a card as the origin of the zoom into `FinletRoute.detail(id)`.
    /// `cornerRadius` matches the card's artwork so the expanding frame
    /// starts with the same shape the poster is drawn in.
    func finletZoomSource(id: String, cornerRadius: CGFloat) -> some View {
        modifier(FinletZoomSourceModifier(sourceID: id, cornerRadius: cornerRadius))
    }

    /// Makes a pushed screen zoom out of the source that carries the same
    /// id, when one is on screen.
    func finletZoomDestination(sourceID: String) -> some View {
        modifier(FinletZoomDestinationModifier(sourceID: sourceID))
    }
}

private struct FinletZoomSourceModifier: ViewModifier {
    let sourceID: String
    let cornerRadius: CGFloat
    @Environment(\.finletZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: sourceID, in: namespace) { source in
                source.clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}

private struct FinletZoomDestinationModifier: ViewModifier {
    let sourceID: String
    @Environment(\.finletZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            content
        }
    }
}

// MARK: - Steady header

extension View {
    /// Draws a scrolled screen's header plate in the navigation bar instead
    /// of leaving it to the scroll view's own edge effect. Apply it to the
    /// screen's vertical `ScrollView`.
    ///
    /// The zoom out of a detail screen shrinks this screen and lets it grow
    /// back. The edge effect is part of the scroll view, so it is sized for
    /// the shrunken screen and only measured again when the zoom has fully
    /// ended: for about a second it stopped short, with posters showing
    /// behind the title. The bar itself is never scaled.
    func finletSteadyHeader() -> some View {
        modifier(FinletSteadyHeader())
    }
}

private struct FinletSteadyHeader: ViewModifier {
    /// Content has scrolled under the bar. At rest the header stays clear.
    @State private var isCovering = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 1
            } action: { _, covering in
                isCovering = covering
            }
            .scrollEdgeEffectHidden(true, for: .top)
            .toolbarBackground(.regularMaterial, for: .navigationBar)
            .toolbarBackgroundVisibility(isCovering ? .visible : .hidden, for: .navigationBar)
    }
}
