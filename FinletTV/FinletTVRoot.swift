import SwiftUI

struct FinletTVRoot: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @ObservedObject private var network = FinletTVComposition.networkMonitor
    @Environment(\.scenePhase) private var scenePhase
    @State private var bootstrapped = false

    /// A system dismissal (nothing else handled Menu) still closes through
    /// the store; the screen's `onDisappear` tears the engine down and files
    /// the final progress report.
    private var playerPresented: Binding<Bool> {
        Binding(
            get: { store.playerTarget != nil },
            set: { presented in
                if !presented, store.playerTarget != nil { store.closePlayer() }
            }
        )
    }

    var body: some View {
        Group {
            if store.servers.isEmpty || store.showServerSetup {
                FinletTVServerSetupScreen()
            } else if store.profile == nil || store.showProfilePicker {
                FinletTVProfilePicker()
            } else {
                // Session shell + overlays. The player is a full-screen cover
                // above all of this, so Play-from-detail-over-store still
                // stacks above a parked aisle.
                ZStack {
                    FinletTVShell()
                        .disabled(store.showRentalStore || store.showCurfewPanel)

                    if store.showRentalStore && store.rentalStoreAvailable {
                        FinletTVStoreWalkScreen()
                            .transition(.opacity)
                            .zIndex(5)
                    }

                    // Curfew above the player (zIndex 12) — same contract as
                    // RootView. `play()` tears the player down before raising
                    // the panel today; stacking still matches the 16 app.
                    if store.showCurfewPanel {
                        FinletTVCurfewGatePanel()
                            .transition(.opacity)
                            .zIndex(12)
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: store.showRentalStore)
                .animation(.easeInOut(duration: 0.3), value: store.showCurfewPanel)
                // Playback is PRESENTED, not layered into the ZStack. An
                // embedded AVPlayerViewController does not own the Menu
                // button, so Menu fell through and tvOS quit the app; and a
                // disabled shell lost its focus, so leaving the player landed
                // nowhere. A cover owns Menu, and tvOS restores focus to the
                // card or button that started playback when it dismisses.
                // Keyed by item so next-episode autoplay gets a fresh engine.
                .fullScreenCover(isPresented: playerPresented) {
                    if let target = store.playerTarget {
                        FinletTVPlayerScreen(target: target)
                            .id(target.item.id)
                    }
                }
            }
        }
        .environment(\.theme, .finletTV)
        // Hosted ONCE, above everything, so any screen can request proof —
        // the shape of RootView's single ParentProofModal in the 16 app.
        // Root rather than the shell because the curfew panel and the
        // profile picker replace the shell and still need it.
        .finletTVParentProofHost()
        // The PIN-setup offer. `AppStore.enterSession` raises `showPINSetup`
        // from the profile picker after a grown-up's first password sign-in,
        // and `deepLinkBlockingOverlayUp` reads the flag — a raised flag
        // with no host strands every deep link that follows.
        .finletTVPINSetupHost()
        // The third outcome of Play: a series or box set whose Play finds no
        // playable child sets `downloadError` and returns. Without an alert
        // a hero Play is a dead button.
        .alert(
            store.downloadError ?? "",
            isPresented: Binding(
                get: { store.downloadError != nil },
                set: { if !$0 { store.downloadError = nil } }
            )
        ) {
            Button(AppCopy(mode: .grownup).ok, role: .cancel) {}
        }
        .task {
            guard !bootstrapped else { return }
            bootstrapped = true
            network.start()
            // Completion announces + auto-next; failure announces only —
            // same callbacks as RootView.
            FinletTVDownloadHooks.install(
                downloads: FinletTVComposition.downloads,
                store: store
            )
            FinletTVLaunchHooks.applyDemoSession(store: store)
            FinletTVLaunchHooks.applyStoreSeedHook(store: store)
            FinletTVPerf.mark("bootstrap.start")
            await store.bootstrap()
            FinletTVPerf.mark("bootstrap.done")
            await FinletTVLaunchHooks.applyDemoSignIn(store: store)
            FinletTVPerf.mark("signin.done")
            FinletTVLaunchHooks.applyStartSection(navigation: navigation, store: store)
            FinletTVPlayerLaunchHook.applyStartPlayer(store: store)
        }
        // The TV fork's `relockIfLeftSettings()`: AppStore's own reads the
        // 16 app's `router`, which this target does not use, so without
        // this the grown-up window would stay open on every tab for the
        // full 300s — LOOSER than the app this inherits from.
        .onChange(of: navigation.selection) { _, tab in
            // Leaving Home abandons a store→detail errand (16-app
            // router.onSectionSwitch clears storeReturnRoute).
            if tab != .home {
                navigation.clearRentalStoreHandoff()
            }
            guard FinletTVSettingsGate.shouldRelock(
                arrivingAt: tab, unlocked: store.settingsUnlocked
            ) else { return }
            store.lockSettings()
        }
        // Back-to-aisle: popping the detail the store pushed re-raises the
        // overlay; pose restores via storeParkedWalker inside the walk screen.
        // Gate matches the Home entry card so a stale handoff cannot raise
        // the store for a kid / offline / toggle-off session.
        .onChange(of: navigation.homePath) { previous, current in
            let returnID = navigation.rentalStoreReturnItemID
            let reraise = FinletTVRootHandoff.shouldReraise(
                previous: previous,
                current: current,
                returnItemID: returnID,
                enabled: store.settings.rentalStoreEnabled,
                available: store.rentalStoreAvailable,
                offline: store.offline
            )
            // Consume on any completed pop so a gated-out re-raise does not
            // leave a stale id for a later path change.
            _ = navigation.consumeRentalStoreReturnIfNeeded(
                previous: previous, current: current
            )
            if reraise {
                store.showRentalStore = true
            }
        }
        // Profile switch / picker: wipe tab stacks and store hand-off so a
        // previous session cannot re-raise the rental store for the next user.
        .onChange(of: store.profile?.id) { _, _ in
            navigation.resetForNewSession()
        }
        .onChange(of: store.showProfilePicker) { _, showing in
            if showing { navigation.resetForNewSession() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                store.noteForegrounded()
            } else {
                store.noteBackgrounded()
            }
        }
        .onReceive(network.$isOnline) { online in
            guard store.networkAvailable != online else { return }
            store.networkAvailable = online
        }
    }
}
