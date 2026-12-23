import SwiftUI
import Combine
import CoreSpotlight

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var network = AppComposition.networkMonitor
    @ObservedObject private var cast = AppComposition.cast
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Mode-aware token resolution: kid profiles get the chosen kid theme,
    /// grown-up profiles (or a forced override) get the grown-up palette.
    private var theme: AppTheme {
        AppTheme.resolve(
            mode: store.uiMode,
            kidThemeName: store.settings.themeName,
            grownUpAccent: store.settings.grownUpAccent
        )
    }

    /// Compact width gets the phone tab-bar experience; regular
    /// width keeps the iPad rail shell. Routed by SIZE CLASS (not device
    /// idiom) so a future compact iPad window gets the right shell; the
    /// idiom is only the fallback for the brief nil window at launch —
    /// never flash the wrong shell (see ShellLayout.resolve).
    private var isPhone: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    /// The shell must be fully inert while a full-screen overlay owns the
    /// screen — including the profile picker (its password/PIN gates would
    /// otherwise share the keyboard with a live keypad underneath) and the
    /// curfew wind-down panel (hardware keyboard shortcuts must go dead
    /// under it).
    private var shellBlocked: Bool {
        store.showPINSetup
            || store.parentProofRequest != nil
            || store.showProfilePicker
            || store.showCurfewPanel
            // The rental store is a takeover: EdgeSwipeBack and every other
            // shell gesture must go dead beneath it (the store has its own
            // explicit exit button).
            || store.showRentalStore
    }

    /// iPhone may rotate to landscape exactly while the custom player is up.
    /// Casting replaces it with the portrait remote, so the gate closes then.
    private func syncOrientationGate(target: PlayerTarget?) {
        OrientationGate.setPlayerActive(target != nil && cast.session == nil)
    }

    /// UI-test hook: behave as if the network is gone (offline mode E2E).
    static let forceOffline = CommandLine.arguments.contains("--mt-force-offline")

    /// UI-test/screenshot hook: `--mt-demo-server=<url>` seeds a ready
    /// session (server + profile + token) pointed at a mock Jellyfin server
    /// so chrome can be verified without real credentials. Pass
    /// `--mt-demo-grownup` to seed the parent profile instead of the kid.
    /// DEBUG-only: a release binary must never write a session and a token
    /// from a launch argument.
    private func applyDemoSessionHook() {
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
        let grownUp = CommandLine.arguments.contains("--mt-demo-grownup")
        let profile = grownUp
            ? JellyfinUser(id: "demo-parent", name: "Alex", hasPassword: true)
            : JellyfinUser(id: "demo-kid", name: "Maya")
        store.persistence.save([server], key: PersistenceKeys.servers)
        store.persistence.save(server.id, key: PersistenceKeys.activeServerID)
        store.persistence.save(profile, key: PersistenceKeys.profile)
        store.keychain.setToken("demo-token", serverID: server.id, userID: profile.id)
        #endif
    }

    /// UI-test hook: `--mt-ui-mode=<kid|grownup>` pins the presentation mode
    /// via the persisted appearance override, so E2E runs are deterministic
    /// regardless of whether the test account reads as a grown-up
    /// (isGrownUp = hasPassword on real servers). Persists like the user
    /// flipping the Appearance setting, so offline relaunches keep it.
    private func applyUIModeHook() {
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-ui-mode=") })?
            .split(separator: "=").last
        else { return }
        switch raw {
        case "kid": store.settings.uiModeOverride = .kid
        case "grownup": store.settings.uiModeOverride = .grownup
        default: break
        }
    }

    #if DEBUG
    /// UI-test hook: `--mt-set-pin=<4 digits>` seeds the parent PIN for the
    /// active server so the PIN gate is UI-testable. DEBUG-only — never an
    /// auth shortcut in release builds.
    private func applySetPINHook() {
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-set-pin=") })?
            .split(separator: "=").last
        else { return }
        store.setParentPIN(String(raw))
    }
    #endif

    /// UI-test hook: `--mt-store-seed=<n>` pins the rental-store layout seed.
    private func applyStoreSeedHook() {
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-store-seed=") })?
            .split(separator: "=").last
        else { return }
        store.storeLayoutSeedOverride = UInt64(raw)
    }

    /// UI-test hook: jump straight to a section after bootstrap, e.g.
    /// `--mt-start=browse` (home/browse/search/downloads/settings).
    private func applyStartSectionHook() {
        guard let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-start=") })?
            .split(separator: "=").last
        else { return }
        let route: Route?
        switch raw {
        case "home": route = .home
        case "browse": route = .browse
        case "search": route = .search
        case "downloads": route = .downloads
        case "settings": route = .settings
        case "picker":
            route = nil
            store.showProfilePicker = true
        case "detail":
            // Screenshot verification: open the first series (or any first
            // item) from the loaded home rows.
            route = nil
            let candidates = store.homeRows.filter { $0.kind != .keepWatching }.flatMap(\.items)
            if let item = candidates.first(where: { $0.isSeries }) ?? candidates.first {
                store.go(.detail(item))
            }
        case "player":
            // Screenshot verification: play the first playable item.
            route = nil
            let candidates = store.homeRows.filter { $0.kind != .keepWatching }.flatMap(\.items)
            if let item = candidates.first(where: { !$0.isGroup }) {
                store.play(item)
            }
        case "player-episode":
            // Autoplay verification: play the first episode on Home (Keep
            // Watching) so the next-episode chain can be observed.
            route = nil
            if let episode = store.homeRows.flatMap(\.items).first(where: { $0.type == .episode }) {
                store.play(episode)
            }
        case "store":
            // Rental-store UI tests: opt in AND enter in one step. On an OS
            // below the RealityKit floor this is a no-op — exactly what the
            // gating test asserts.
            route = nil
            if store.rentalStoreAvailable {
                store.settings.rentalStoreEnabled = true
                store.showRentalStore = true
            }
        default: route = nil
        }
        if let route { store.switchSection(route) }
    }

    var body: some View {
        ZStack {
            theme.bg.ignoresSafeArea()

            if !store.servers.isEmpty && store.profile != nil {
                Group {
                    if isPhone {
                        PhoneShell()
                    } else {
                        MainShell()
                    }
                }
                // Keep the shell inert (touch + VoiceOver + keyboard
                // shortcuts) under the PIN modals AND the profile picker —
                // a locked Settings screen's gate keypad must not keep its
                // hardware digit/Return shortcuts live beneath the picker's
                // own gates.
                .disabled(shellBlocked)
                .accessibilityHidden(shellBlocked)
            }

            if (store.profile == nil && !store.servers.isEmpty && !store.showServerSetup)
                || store.showProfilePicker {
                Group {
                    if isPhone {
                        PhoneProfilesScreen()
                    } else {
                        ProfilePickerScreen()
                    }
                }
                // Full-screen overlay: VoiceOver must not reach the shell
                // beneath it.
                .accessibilityAddTraits(.isModal)
                .transition(.opacity)
            }

            if store.servers.isEmpty || store.showServerSetup {
                Group {
                    if isPhone {
                        PhoneServerSetupScreen()
                    } else {
                        ServerSetupScreen()
                    }
                }
                // Full-screen overlay: VoiceOver must not reach the layers
                // beneath it.
                .accessibilityAddTraits(.isModal)
                .transition(.opacity)
            }

            // Experimental 3D rental store — a takeover like the player,
            // mounted BELOW it so Play-from-store keeps the store parked
            // underneath the video. Double-gated: the availability check
            // means the overlay can never mount on an OS the renderer
            // doesn't exist on, even if state restoration flips the flag.
            if store.showRentalStore && store.rentalStoreAvailable {
                RentalStoreScreen()
                    .transition(.opacity)
                    .zIndex(5)
            }

            if let target = store.playerTarget {
                // Every iPad profile gets the native player (AirPlay, PiP);
                // a kid's differences are applied inside it, by identity.
                // The phone always uses the custom player in
                // both modes: overlaying our own
                // chrome on AVPlayerViewController's never-hiding-in-sync
                // controls reads as broken on a portrait phone.
                Group {
                    if cast.session != nil || cast.interrupted != nil {
                        // A cast session is active: Play routes to the TV —
                        // the overlay becomes the remote control. It also
                        // stays mounted through a session LOSS with a live
                        // position, so its "Continue on this device?" alert
                        // can run before the local player takes over.
                        CastRemoteScreen(target: target)
                    } else if !isPhone {
                        NativePlayerScreen(target: target)
                    } else {
                        PlayerScreen(target: target)
                    }
                }
                // Keyed by item: next-episode autoplay swaps the target and
                // must get a fresh player (a @StateObject engine per episode).
                .id(target.item.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }

            // Avatar picker sits above everything — it can be raised from
            // the profile picker or the command-center popover.
            if let avatarUser = store.avatarPickerUser {
                AvatarPickerModal(user: avatarUser)
                    .transition(.opacity)
                    .zIndex(20)
            }

            // Bedtime curfew wind-down panel — raised when play() lands
            // outside a kid's allowed watch window. Below the parent-proof
            // modal so its "Let them watch anyway" gate renders on top.
            if store.showCurfewPanel {
                CurfewPanel()
                    .transition(.opacity)
                    .zIndex(22)
            }

            // Parent proof (PIN when set, else the math gate) in front of
            // destructive / parental-config actions — hosted once, here,
            // so any screen can request it.
            if store.parentProofRequest != nil {
                ParentProofModal()
                    .transition(.opacity)
                    .zIndex(25)
            }

            // Offered right after a grown-up authenticated with their
            // password on a device with no parent PIN yet.
            if store.showPINSetup {
                PinSetupModal()
                    .transition(.opacity)
                    .zIndex(30)
            }
        }
        // "Save all" (and friends) failing silently is a broken promise —
        // surface download-request failures wherever they happen.
        .alert(
            store.downloadError ?? "",
            isPresented: Binding(
                get: { store.downloadError != nil },
                set: { if !$0 { store.downloadError = nil } }
            )
        ) {
            Button(theme.copy.ok, role: .cancel) {}
        }
        .animation(.easeInOut(duration: 0.25), value: store.avatarPickerUser)
        .animation(.easeInOut(duration: 0.25), value: store.showPINSetup)
        .animation(.easeInOut(duration: 0.25), value: store.parentProofRequest)
        .animation(.easeInOut(duration: 0.25), value: store.showCurfewPanel)
        .onChange(of: store.playerTarget) { target in
            // Never read a title aloud over the start of the video.
            if target != nil {
                ReadAloud.shared.stop()
            }
            // A pending "continue on this device?" offer is only valid for
            // the item it was raised for — clearing/changing the target
            // makes it stale, and stale `interrupted` state would mount the
            // cast remote screen over the next LOCAL playback.
            cast.notePlayerTargetChanged(target)
            syncOrientationGate(target: target)
        }
        // Casting swaps PlayerScreen for the portrait remote — close the gate.
        .onChange(of: cast.session != nil) { _ in
            syncOrientationGate(target: store.playerTarget)
        }
        .animation(.easeInOut(duration: 0.35), value: store.playerTarget)
        .animation(.easeInOut(duration: 0.35), value: store.showServerSetup)
        .animation(.easeInOut(duration: 0.35), value: store.showProfilePicker)
        .environment(\.theme, theme)
        // Immersion is scoped to PLAYBACK: while browsing, the status bar
        // (clock/battery) and home indicator stay visible — hiding system
        // chrome app-wide made the whole app feel like a takeover (iPhone
        // m9, iPad 17). Only the full-screen player earns the clean canvas.
        .statusBarHidden(store.playerTarget != nil || store.showRentalStore)
        .persistentSystemOverlays(
            store.playerTarget != nil || store.showRentalStore ? .hidden : .automatic
        )
        .animation(.easeInOut(duration: 0.35), value: store.showRentalStore)
        .task {
            applyDemoSessionHook()
            if RootView.forceOffline {
                store.networkAvailable = false
            } else {
                network.start()
            }
            AppComposition.downloads.onItemCompleted = { record in
                Task { @MainActor in
                    // Completion is invisible unless you're staring at the
                    // badge — announce it for VoiceOver users.
                    Announce.post(
                        AppCopy(mode: AppComposition.store.uiMode)
                            .downloadFinished(name: record.item.name)
                    )
                    await AppComposition.store.handleDownloadCompleted(record)
                }
            }
            AppComposition.downloads.onItemFailed = { record in
                Task { @MainActor in
                    AppComposition.store.handleDownloadFailed(record)
                    Announce.post(
                        AppCopy(mode: AppComposition.store.uiMode)
                            .downloadFailed(name: record.item.name)
                    )
                }
            }
            ReadAloud.shared.enabled = store.readAloudActive
            cast.start()
            await store.bootstrap()
            #if DEBUG
            applySetPINHook()
            #endif
            applyUIModeHook()
            applyStoreSeedHook()
            applyStartSectionHook()
        }
        .onReceive(network.$isOnline) { online in
            guard !RootView.forceOffline else { return }
            guard store.networkAvailable != online else { return }
            store.networkAvailable = online
            Task {
                await store.resolveConnection()
                // Leave downloads-only mode as soon as the server is back,
                // without the kid having to navigate away or pull-to-refresh.
                if store.profile != nil {
                    await store.refreshContent()
                }
            }
        }
        // finlet:// deep links (widget taps, App Intents, tests). Routed
        // through the store's stash/replay path — a link can never bypass
        // profile selection or the rating guards.
        .onOpenURL { url in
            Task { await store.openDeepLink(url) }
        }
        // A tapped Spotlight result: its unique identifier IS the deep link
        // (see SpotlightIndexPlan.deepLink), replayed through the same
        // guarded path as every other entry.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let raw = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                  let url = URL(string: raw)
            else { return }
            Task { await store.openDeepLink(url) }
        }
        .onChange(of: scenePhase) { phase in
            // The grown-up gate never survives leaving the app, and a
            // grown-up session left in the background past the grace window
            // re-proves (PIN / password) on return.
            if phase == .active {
                store.noteForegrounded()
            } else {
                store.noteBackgrounded()
            }
        }
        .onReceive(store.$settings.combineLatest(store.$profile)) { settings, profile in
            // Computed from the published (new) values, not store.* — the
            // publishers fire on willSet. Grown-up mode silences read-aloud.
            let mode = UIMode.resolve(
                override: settings.uiModeOverride,
                profileIsGrownUp: profile?.isGrownUp == true
            )
            ReadAloud.shared.enabled = settings.readAloud && mode == .kid
        }
    }
}
