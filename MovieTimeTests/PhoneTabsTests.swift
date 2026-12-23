import XCTest
@testable import MovieTime

// MARK: - iPhone tab bar routing

final class PhoneTabsTests: XCTestCase {

    // MARK: Tab → root route

    func testTabRoutes() {
        XCTAssertEqual(PhoneTab.home.route, .home)
        XCTAssertEqual(PhoneTab.browse.route, .browse)
        XCTAssertEqual(PhoneTab.saved.route, .downloads)
        XCTAssertEqual(PhoneTab.grownups.route, .settings)
    }

    // MARK: Root route → active tab

    func testActiveTabFollowsStackRoot() {
        XCTAssertEqual(PhoneTab.tab(forRoot: .home), .home)
        XCTAssertEqual(PhoneTab.tab(forRoot: .browse), .browse)
        // Phone search lives inside Browse — no separate tab.
        XCTAssertEqual(PhoneTab.tab(forRoot: .search), .browse)
        XCTAssertEqual(PhoneTab.tab(forRoot: .downloads), .saved)
        XCTAssertEqual(PhoneTab.tab(forRoot: .settings), .grownups)
        // Grids belong to the browse family.
        XCTAssertEqual(
            PhoneTab.tab(forRoot: .grid(GridSpec(title: "Adventure", kind: .genre("Adventure")))),
            .browse
        )
        XCTAssertEqual(PhoneTab.tab(forRoot: nil), .home)
    }

    /// Pushing a detail keeps the originating tab highlighted, because the
    /// active tab derives from the stack's ROOT route, not the top.
    func testPushedDetailKeepsOriginTabActive() async {
        let store = await makeStore()
        let item = MediaItem(id: "m1", name: "The Sleepy Dragon", type: .movie)

        await MainActor.run {
            store.switchSection(.browse)
            store.go(.grid(GridSpec(title: "Adventure", kind: .genre("Adventure"))))
            store.go(.detail(item))
        }
        let rootAfterBrowsePushes = await MainActor.run { () -> Route? in store.routeStack.first }
        XCTAssertEqual(PhoneTab.tab(forRoot: rootAfterBrowsePushes), .browse)

        await MainActor.run {
            store.switchSection(.home)
            store.go(.detail(item))
        }
        let rootAfterHomePush = await MainActor.run { () -> Route? in store.routeStack.first }
        XCTAssertEqual(PhoneTab.tab(forRoot: rootAfterHomePush), .home)
    }

    /// Switching tabs resets the stack to a single root route.
    func testSwitchSectionResetsStack() async {
        let store = await makeStore()
        let item = MediaItem(id: "m1", name: "The Sleepy Dragon", type: .movie)

        await MainActor.run {
            store.go(.detail(item))
            store.switchSection(PhoneTab.saved.route)
        }
        let stack = await MainActor.run { store.routeStack }
        XCTAssertEqual(stack, [.downloads])
    }

    // MARK: Labels & icons follow the mode's copy

    func testTabLabelsPerMode() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)

        XCTAssertEqual(PhoneTab.saved.label(copy: kid), "Saved")
        XCTAssertEqual(PhoneTab.saved.label(copy: grown), "Downloads")
        XCTAssertEqual(PhoneTab.grownups.label(copy: kid), "Grown-ups")
        XCTAssertEqual(PhoneTab.grownups.label(copy: grown), "Settings")
        XCTAssertEqual(PhoneTab.browse.label(copy: kid), "Browse")
        XCTAssertEqual(PhoneTab.browse.label(copy: grown), "Library")

        // Lock for kids, gear for the parent.
        XCTAssertEqual(PhoneTab.grownups.icon(copy: kid), "lock")
        XCTAssertEqual(PhoneTab.grownups.icon(copy: grown), "gearshape")
    }

    // MARK: Helpers

    @MainActor
    private func makeStore() -> AppStore {
        let api = JellyfinClient()
        return AppStore(
            api: api,
            downloads: DownloadManager(api: api),
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("PhoneTabsTests-\(UUID().uuidString)", isDirectory: true)),
            keychain: KeychainStore(useUserDefaults: true)
        )
    }
}
