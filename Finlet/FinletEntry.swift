import SwiftUI

// MARK: - FinletEntryStage
// Which full-screen entry surface, if any, stands in front of the shell.
//
// The 16 app spreads this across two overlapping conditions in RootView
// (lines 206 and 221). Reproducing them as one pure function keeps the two
// covers mutually exclusive by construction — SwiftUI cannot present two at
// once, and the ordering is not arbitrary: **server setup outranks the
// picker**, because `beginAddServer()` raises `showServerSetup` while a
// profile is still active and the picker would otherwise stay on top of it.
//
// Empty `servers` alone is NOT setup: that is the pre-bootstrap window.
// Bootstrap raises `showServerSetup` when persistence truly has nothing.

enum FinletEntryStage: Identifiable {
    case serverSetup
    case profilePicker

    var id: Int {
        switch self {
        case .serverSetup: return 0
        case .profilePicker: return 1
        }
    }

    /// The whole rule, in one testable place.
    ///
    /// - `showServerSetup` → setup, even with a session running (that is
    ///   "change servers"). Bootstrap itself raises this flag on a true
    ///   first run once it has checked persistence — see below.
    /// - A server but no profile → the picker, because the shell behind it
    ///   would have nobody to load content for.
    /// - `showProfilePicker` → the picker on request ("switch profile").
    /// - Empty servers with the flag still down → **nil**, not setup. Before
    ///   `bootstrap()` finishes, `servers` is always empty and the flag is
    ///   false; treating that as setup flashed "Find your server" (with
    ///   Cancel, once the records landed) over every configured launch.
    ///   Bootstrap sets `showServerSetup` when there is truly nothing saved.
    static func stage(
        hasServers: Bool,
        hasProfile: Bool,
        showServerSetup: Bool,
        showProfilePicker: Bool
    ) -> FinletEntryStage? {
        if showServerSetup { return .serverSetup }
        if !hasServers { return nil }
        if !hasProfile || showProfilePicker { return .profilePicker }
        return nil
    }
}

// MARK: - Hosting

extension View {
    /// Mounts the entry surfaces above the shell. One slot, so the two can
    /// never race each other onto the screen.
    func finletEntryCover() -> some View {
        modifier(FinletEntryHost())
    }
}

private struct FinletEntryHost: ViewModifier {
    @EnvironmentObject private var store: AppStore

    func body(content: Content) -> some View {
        // ONE presentation, switching inside. The obvious spelling —
        // `.fullScreenCover(item: stageBinding)` — is wrong here, and it fails
        // in the most ordinary case there is: at launch there are no servers
        // yet, so the cover mounts as `.serverSetup`; a moment later
        // `bootstrap()` loads the saved server and the stage becomes
        // `.profilePicker`. SwiftUI does NOT exchange the content of a
        // presented cover when the item's identity changes — it stays on the
        // stale screen, so a returning family lands on "Find your server" with
        // a server already configured. Presenting on a Bool and reading the
        // stage INSIDE the closure re-renders in place instead.
        content.fullScreenCover(isPresented: presented) {
            switch stage {
            case .serverSetup:
                FinletServerSetupScreen()
            case .profilePicker:
                FinletProfilePicker()
            case nil:
                // Unreachable while `presented` is true, and cheaper than
                // forcing the closure to unwrap an optional it cannot see.
                Color.clear
            }
        }
    }

    private var stage: FinletEntryStage? {
        FinletEntryStage.stage(
            hasServers: !store.servers.isEmpty,
            hasProfile: store.profile != nil,
            showServerSetup: store.showServerSetup,
            showProfilePicker: store.showProfilePicker
        )
    }

    private var presented: Binding<Bool> {
        Binding(
            get: { stage != nil },
            set: { isPresented in
                // A cover cannot be swipe-dismissed, so this only runs when
                // something else drove the state. Clearing both request flags
                // keeps the binding honest; the derived conditions (no server
                // / no profile) are not this view's to clear — they end when
                // the store gets a server or a session.
                guard !isPresented else { return }
                store.showServerSetup = false
                store.showProfilePicker = false
            }
        )
    }
}
