import SwiftUI

// MARK: - MainShell
// The app frame after profile selection: a left navigation rail plus the
// content area that switches on `store.current`. Section taps replace the
// route stack (`switchSection`); pushes within a section (`go`) animate the
// content with a fade/slide-up.

struct MainShell: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showProfileGate = false

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                railView
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.bg)
            }
            // Inert (touch, VoiceOver, AND keyboard shortcuts — a locked
            // Settings screen's gate keypad must not stay live) while the
            // profile gate is up; the modal above owns the screen.
            .disabled(showProfileGate)
            .accessibilityHidden(showProfileGate)

            // Kids Mode lock: a grown-up check before the profile picker.
            if showProfileGate {
                MathGateModal(
                    subtitle: "Solve this to switch profiles",
                    onUnlocked: {
                        showProfileGate = false
                        store.showProfilePicker = true
                    },
                    onCancel: { showProfileGate = false }
                )
                .zIndex(10)
            }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.25),
            value: showProfileGate
        )
        .background(theme.bg.ignoresSafeArea())
        #if os(iOS)
        .background(keyCommands)
        #endif
    }

    #if os(iOS)
    // MARK: Hardware keyboard (iPad)
    // Hidden zero-size buttons carry the shortcuts: iOS 16 has no
    // .onKeyPress (iOS 17+), and Button + .keyboardShortcut is the
    // supported way to register key equivalents. Centralized HERE (one
    // Escape handler) instead of on each back affordance — MainShell keeps
    // the previous route layer mounted beneath the top one, and two live
    // buttons sharing .cancelAction would make Escape ambiguous.

    /// Shortcuts go quiet whenever an overlay owns the screen (player,
    /// profile picker, avatar picker, server setup — ⌘1–4/⌘F must not fire
    /// while typing an address — and the profile gate); the PIN modals
    /// disable the whole shell from RootView, which disables these too.
    private var keyCommandsActive: Bool {
        store.playerTarget == nil
            && !store.showProfilePicker
            && !store.showServerSetup
            && store.avatarPickerUser == nil
            && !showProfileGate
    }

    @ViewBuilder private var keyCommands: some View {
        if keyCommandsActive {
            ZStack {
                // Escape pops (the keyboard twin of the back affordances).
                if store.routeStack.count > 1 {
                    Button("") { store.back() }
                        .keyboardShortcut(.cancelAction)
                }
                // ⌘F jumps to the Search ROOT and focuses the field.
                // restoring: false — restoring a parked stack could land
                // with a detail on top, focusing the invisible under-layer's
                // search field.
                Button("") {
                    store.switchSection(.search, restoring: false)
                    store.pendingSearchFocus = true
                }
                .keyboardShortcut("f", modifiers: .command)
                // ⌘1–4 switch rail sections.
                ForEach(Array(RailSection.allCases.enumerated()), id: \.element.rawValue) { index, section in
                    Button("") { store.switchSection(section.route) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
    #endif

    // MARK: Content area

    /// Animating off the top route's key covers all three stack mutations:
    /// push (new top), pop (top changes), and section switch (top changes).
    private var topRouteKey: String { store.current.stackKey }

    /// Pushes/pops slide from the trailing edge (drill-down motion);
    /// section (rail) switches are lateral moves and swap instantly.
    private var screenTransition: AnyTransition {
        if reduceMotion { return .opacity }
        switch store.lastNavMotion {
        case .push, .pop:
            return .move(edge: .trailing).combined(with: .opacity)
        case .section:
            return .identity
        }
    }

    private var navAnimation: Animation? {
        store.lastNavMotion == .section ? nil : .easeOut(duration: 0.3)
    }

    /// Render the top of the route stack plus ONE screen beneath it. The
    /// layer below stays mounted (hidden and non-interactive) so its scroll
    /// position and loaded items survive a round-trip into a detail screen;
    /// anything deeper unmounts — an unbounded stack of live screens is a
    /// memory leak, and state worth keeping deeper down is hoisted into
    /// AppStore (per-section search state, resume points).
    private var content: some View {
        // Identity comes from the route alone (stackKey + occurrence count,
        // see RouteLayer) — the depth-cap trim shifts indices, and an
        // index-keyed ForEach would remount both surviving layers.
        let layers = store.routeStack.routeLayers
        return ZStack {
            ForEach(layers.suffix(2)) { layer in
                let isTop = layer.index == layers.count - 1
                screen(for: layer.route)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(isTop)
                    .accessibilityHidden(!isTop)
                    .transition(screenTransition)
                    .zIndex(Double(layer.index))
            }
        }
        .animation(navAnimation, value: topRouteKey)
        .clipped()
        .modifier(EdgeSwipeBack())
    }

    @ViewBuilder
    private func screen(for route: Route) -> some View {
        switch route {
        case .home:
            HomeScreen()
        case .browse:
            BrowseScreen()
        case .search:
            SearchScreen()
        case .downloads:
            DownloadsScreen()
        case .grid(let spec):
            GridScreen(spec: spec)
        case .detail(let item):
            DetailScreen(item: item)
        case .settings:
            SettingsScreen()
        }
    }

    // MARK: Rail

    private enum RailSection: String, CaseIterable {
        case home, browse, search, downloads

        /// Mode-aware display label (kid iPad says "Saved"/"Browse"; the
        /// grown-up rail reads "Downloads"/"Library").
        func label(copy: AppCopy) -> String {
            switch self {
            case .home: return "Home"
            case .browse: return copy.browse
            case .search: return "Search"
            case .downloads: return copy.saved
            }
        }

        /// STABLE UI-test identifier — decoupled from the display label so
        /// mode-aware copy can't break `rail-Downloads` & friends.
        var identifier: String {
            switch self {
            case .home: return "rail-Home"
            case .browse: return "rail-Browse"
            case .search: return "rail-Search"
            case .downloads: return "rail-Downloads"
            }
        }

        var icon: String {
            switch self {
            case .home: return "house"
            case .browse: return "square.grid.2x2"
            case .search: return "magnifyingglass"
            case .downloads: return "arrow.down.to.line"
            }
        }

        var route: Route {
            switch self {
            case .home: return .home
            case .browse: return .browse
            case .search: return .search
            case .downloads: return .downloads
            }
        }
    }

    /// Which rail section is active — derived from the stack ROOT (same rule
    /// as PhoneTabs), never the top: a pushed Detail keeps its origin section
    /// lit instead of blanking the rail, and a grid opened from Search
    /// highlights Search, not Browse.
    private var activeSection: RailSection? {
        RailSection(rawValue: AppStore.sectionKey(store.routeStack.first ?? .home))
    }

    private var railView: some View {
        VStack(spacing: 6) {
            appIconButton
                .padding(.bottom, 16)

            ForEach(RailSection.allCases, id: \.rawValue) { section in
                railItem(
                    icon: section.icon,
                    label: section.label(copy: theme.copy),
                    identifier: section.identifier,
                    isActive: activeSection == section
                ) {
                    speak(section.label(copy: theme.copy))
                    store.switchSection(section.route)
                }
            }

            Spacer(minLength: 0)

            railItem(
                icon: theme.copy.settingsIcon,
                label: theme.copy.settings,
                identifier: "rail-\(theme.copy.settings)",
                isActive: store.routeStack.first == .settings
            ) {
                speak(theme.copy.settings)
                store.switchSection(.settings)
            }

            profileButton
                .padding(.top, 12)
        }
        .padding(.vertical, 22)
        .frame(width: 100)
        .frame(maxHeight: .infinity)
        .background(theme.rail.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            theme.hairline.frame(width: 1).ignoresSafeArea()
        }
    }

    private var appIconButton: some View {
        Button {
            store.switchSection(.home)
        } label: {
            FinMarkTile(
                variant: theme.mode == .grownup ? .grownUp : .sunset,
                size: 52,
                cornerRadius: 16
            )
            .shadow(color: .black.opacity(0.35), radius: 11, y: 8)
            .kidRailHitArea(theme.mode == .kid)
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel("Finlet home")
    }

    /// Rail icon glyph follows Dynamic Type — capped at 1.6× so
    /// the fixed-width rail survives AX sizes.
    @ScaledMetric(relativeTo: .body) private var railIconScale: CGFloat = 1

    private func railItem(
        icon: String,
        label: String,
        identifier: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 24 * min(railIconScale, 1.6), weight: isActive ? .semibold : .medium))
                Text(label)
                    .font(theme.display(11, weight: .medium))
            }
            .foregroundColor(isActive ? theme.accent : theme.dim)
            .frame(width: 88)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(isActive ? theme.railActive : Color.clear)
            )
            // Kid: the whole 88 pt tile takes the tap, not just the glyph
            // and word (an unlit tile's clear fill isn't hittable).
            .kidRailHitArea(theme.mode == .kid)
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    private var profileButton: some View {
        Button {
            store.authError = nil
            if store.kidsModeLocked && !store.settingsUnlocked {
                showProfileGate = true
            } else {
                store.showProfilePicker = true
            }
        } label: {
            Group {
                if let profile = store.profile {
                    ProfileAvatar(
                        name: profile.name,
                        index: store.users.firstIndex(where: { $0.id == profile.id }) ?? 0,
                        locked: store.isProfileLocked(profile.id),
                        size: 48,
                        character: store.avatarCharacter(for: profile.id),
                        art: store.avatarArt(for: profile.id),
                        imageURL: store.serverAvatarURL(for: profile, maxWidth: 120)
                    )
                } else {
                    Circle()
                        .fill(theme.card)
                        .frame(width: 48, height: 48)
                        .overlay(
                            Image(systemName: "person.fill")
                                .foregroundColor(theme.dim)
                        )
                }
            }
            .kidRailHitArea(theme.mode == .kid)
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel("Switch profile")
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}

private extension View {
    /// Kid rail: at least a 60 pt square (the whole tile, where wider)
    /// takes the tap; the drawn glyph keeps its size. Grown-up: unchanged.
    @ViewBuilder
    func kidRailHitArea(_ enabled: Bool) -> some View {
        if enabled {
            frame(minWidth: 60, minHeight: 60).contentShape(Rectangle())
        } else {
            self
        }
    }
}

// MARK: - Leading-edge swipe-back
// A rightward drag that starts in a thin strip along the content area's
// leading edge pops the stack, matching the system back gesture. The drag
// lives on that strip alone, and only while there is a screen to go back
// to. It used to be a simultaneous DragGesture on the whole content area,
// which put an ancestor drag recognizer on every touch the scroll views
// saw; on older iPadOS that can stop them scrolling at all. Nothing
// tappable sits in the strip (see zoneWidth).
// iOS-only: this file also compiles into the tvOS target (which navigates
// with the remote), and DragGesture doesn't exist there. Internal, not
// private — PhoneShell shares this exact gesture.
struct EdgeSwipeBack: ViewModifier {
    @EnvironmentObject private var store: AppStore

    /// Width of the leading-edge strip that owns the swipe. It must stay
    /// narrower than the nearest back control's inset: iPad Detail's sits
    /// 24pt in, the phone's back buttons 16pt (PhoneShell passes 14).
    var zoneWidth: CGFloat

    init(zoneWidth: CGFloat = 20) {
        self.zoneWidth = zoneWidth
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content.overlay(alignment: .leading) {
            if store.routeStack.count > 1 {
                Color.clear
                    .frame(width: zoneWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 25, coordinateSpace: .local)
                            .onEnded { value in
                                guard store.routeStack.count > 1,
                                      value.translation.width > 70,
                                      abs(value.translation.height) < value.translation.width
                                else { return }
                                store.back()
                            }
                    )
                    .accessibilityHidden(true)
            }
        }
        #else
        content
        #endif
    }
}
