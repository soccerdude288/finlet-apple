import SwiftUI
import Combine

// MARK: - Composition root
// The MovieTime app only. Finlet and FinletTV have their own entry points.

@MainActor
enum AppComposition {
    static let api = JellyfinClient()
    static let downloads = DownloadManager(api: api)
    static let store: AppStore = {
        let store = AppStore(
            api: api,
            downloads: downloads,
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: PersistenceStore(),
            keychain: KeychainStore()
        )
        // Device-search indexing (iOS only; tvOS has no CoreSpotlight and
        // its composition root injects nothing).
        store.spotlight = CoreSpotlightIndexer()
        return store
    }()
    static let networkMonitor = NetworkMonitor()
    /// Google Cast session owner. Constructed eagerly (cheap), but the Cast
    /// context itself starts lazily from RootView's launch task.
    static let cast = CastManager()
}

// UIApplicationDelegate: wires up the background URL session completion
// handler so the OS knows we've processed the session's events. iOS-only
// because tvOS does not support background URLSession with launch events.
#if os(iOS)
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadManager.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        Task { @MainActor in
            AppComposition.downloads.backgroundCompletionHandler = completionHandler
        }
    }

    // iPhone is portrait-only (per the plist) except while the custom player
    // is on screen — then the device can rotate to landscape for full-bleed
    // video. iPad keeps its plist-declared landscape-only behavior.
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return .landscape }
        return OrientationGate.playerIsOnScreen ? .allButUpsideDown : .portrait
    }
}

/// Tracks whether the custom player is on screen so the AppDelegate can allow
/// landscape on iPhone. RootView derives it from `store.playerTarget` — NOT
/// from the player view's onAppear/onDisappear, because next-episode autoplay
/// replaces one keyed PlayerScreen with another and the incoming view's
/// onAppear fires before the outgoing view's onDisappear, which would leave
/// the gate closed mid-episode. No-ops on iPad, which never rotates.
@MainActor
enum OrientationGate {
    private(set) static var playerIsOnScreen = false

    static func setPlayerActive(_ active: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              active != playerIsOnScreen else { return }
        playerIsOnScreen = active
        if !active {
            // Snap back upright — the shell behind the player is portrait-only.
            activeScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
        refreshSupportedOrientations()
    }

    private static func refreshSupportedOrientations() {
        activeScene?.keyWindow?.rootViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}
#endif

@main
struct MovieTimeApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        // UI-test hook: wipe all persisted state for a clean-slate launch.
        if CommandLine.arguments.contains("--mt-reset") {
            let fm = FileManager.default
            if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                try? fm.removeItem(at: appSupport.appendingPathComponent("State"))
                try? fm.removeItem(at: appSupport.appendingPathComponent("Downloads"))
            }
            if let bundleID = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
            // Wipe the Keychain blob namespace too (parent PIN, gate
            // lockout, "not now" flags) so UI-test runs are hermetic.
            // Tokens are untouched — sign-out flows under test cover those.
            KeychainStore().removeAllData()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(AppComposition.store)
                .preferredColorScheme(.dark)
        }
    }
}
