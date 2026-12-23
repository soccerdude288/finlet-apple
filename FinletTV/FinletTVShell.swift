import SwiftUI

struct FinletTVShell: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation

    private var showsLiveTV: Bool {
        LiveTVPolicy.isAvailable(views: store.views, profileIsGrownUp: store.profileIsGrownUp)
    }

    var body: some View {
        // System tvOS 26 TabView pill (Agreement 4) — not a hand-rolled bar.
        // Left/Right on the focused tab must move between tabs; Home used to
        // fight that with a FocusState reclaim loop (see #39).
        TabView(selection: $navigation.selection) {
            Tab(FinletTVTab.home.title, systemImage: FinletTVTab.home.symbol, value: .home) {
                NavigationStack(path: $navigation.homePath) {
                    // tvOS tabs already name the tab — no large "Home" title.
                    FinletTVHomeScreen()
                        .finletTVDestinations()
                }
            }

            Tab(FinletTVTab.browse.title, systemImage: FinletTVTab.browse.symbol, value: .browse) {
                NavigationStack(path: $navigation.browsePath) {
                    FinletTVBrowseScreen()
                        .finletTVDestinations()
                }
            }

            // Live TV: grown-ups only, by IDENTITY, and only when the server
            // offers this user a Live TV view (LiveTVPolicy). A kid never
            // gets the tab, so nothing below it is reachable for them.
            if showsLiveTV {
                Tab(FinletTVTab.liveTV.title, systemImage: FinletTVTab.liveTV.symbol, value: .liveTV) {
                    NavigationStack(path: $navigation.liveTVPath) {
                        FinletTVLiveTVScreen()
                            .finletTVDestinations()
                    }
                }
            }

            Tab(FinletTVTab.search.title, systemImage: FinletTVTab.search.symbol, value: .search) {
                NavigationStack(path: $navigation.searchPath) {
                    FinletTVSearchScreen()
                        .finletTVDestinations()
                }
            }

            Tab(FinletTVTab.saved.title, systemImage: FinletTVTab.saved.symbol, value: .saved) {
                NavigationStack(path: $navigation.savedPath) {
                    FinletTVDownloadsScreen()
                        .finletTVDestinations()
                }
            }

            Tab(FinletTVTab.settings.title, systemImage: FinletTVTab.settings.symbol, value: .settings) {
                NavigationStack(path: $navigation.settingsPath) {
                    // No navigationTitle: the tab pill already names the tab, and a
                    // large title painted over the Form's first rows (and clipped
                    // the tab bar) as the list scrolled to its default focus.
                    FinletTVSettingsScreen()
                }
            }
        }
        // The tab can vanish under a selection (profile became a kid, the
        // server dropped Live TV): never leave the selection on a tab that
        // is not there.
        .onChange(of: showsLiveTV) { _, shows in
            navigation.enforceLiveTVAvailability(shows)
        }
        .onChange(of: navigation.selection) { _, _ in
            navigation.enforceLiveTVAvailability(showsLiveTV)
        }
        .onAppear { navigation.enforceLiveTVAvailability(showsLiveTV) }
    }
}

extension View {
    func finletTVDestinations() -> some View {
        navigationDestination(for: FinletRoute.self) { route in
            switch route {
            case let .detail(itemID, _):
                FinletTVDetailScreen(itemID: itemID)
            case let .grid(title, kind):
                FinletTVGridScreen(title: title, kind: kind)
            case let .person(id, name):
                FinletTVDiscoveryScreen(source: .person(id: id), title: name)
            case let .studio(id, name):
                FinletTVDiscoveryScreen(source: .studio(id: id), title: name)
            case .settingsSection, .viewingReport, .serverConnections:
                FinletTVSettingsScreen()
            }
        }
    }
}
