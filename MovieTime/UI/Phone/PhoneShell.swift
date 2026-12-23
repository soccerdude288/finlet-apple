import SwiftUI

// MARK: - PhoneShell
// The iPhone app frame after profile selection: full-bleed content that
// switches on `store.current`, plus the bottom tab bar (floating pill in kid
// mode, flat edge-to-edge bar in grown-up mode). Tab taps reset the stack;
// pushes (detail, grids) keep the bar visible. The Grown-ups tab is math-
// gated for kid profiles.

struct PhoneShell: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showGate = false

    var body: some View {
        ZStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.bg.ignoresSafeArea())
                // Inert (touch, VoiceOver, keyboard shortcuts — a locked
                // Settings screen's gate keypad must not stay live) while
                // the grown-up gate modal owns the screen.
                .disabled(showGate)
                .accessibilityHidden(showGate)

            tabBarOverlay

            if showGate {
                MathGateModal(
                    subtitle: "Solve this to open the grown-up area",
                    onUnlocked: {
                        showGate = false
                        store.switchSection(.settings)
                    },
                    onCancel: { showGate = false }
                )
                .zIndex(10)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showGate)
        .background(theme.bg.ignoresSafeArea())
    }

    // MARK: Content

    private var topRouteKey: String { store.current.stackKey }

    /// Drill-down pushes/pops slide horizontally from the trailing edge —
    /// the platform's "deeper into the hierarchy" motion. Section (tab)
    /// switches are lateral moves and swap instantly.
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
        // Leading-edge swipe-back — the shared modifier MainShell uses.
        .modifier(EdgeSwipeBack(zoneWidth: 14))
    }

    @ViewBuilder
    private func screen(for route: Route) -> some View {
        switch route {
        case .home:
            PhoneHomeScreen()
        case .browse, .search:
            // Phone search lives inside Browse (no separate search tab).
            PhoneBrowseScreen()
        case .downloads:
            PhoneDownloadsScreen()
        case .grid(let spec):
            PhoneGridScreen(spec: spec)
        case .detail(let item):
            PhoneDetailScreen(item: item)
        case .settings:
            PhoneSettingsScreen()
        }
    }

    // MARK: Tab bar

    private var activeTab: PhoneTab {
        PhoneTab.tab(forRoot: store.routeStack.first)
    }

    private var tabBarOverlay: some View {
        VStack {
            Spacer(minLength: 0)
            if theme.mode == .kid {
                kidBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
            } else {
                grownBar
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    /// Kid style: floating pill — inset 12, height 66, radius 24, blurred
    /// rail at 88%, hairline, deep shadow; the active tab gets a rail-active
    /// pill behind icon + label.
    private var kidBar: some View {
        HStack(spacing: 0) {
            ForEach(PhoneTab.allCases, id: \.rawValue) { tab in
                tabButton(tab, kid: true)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 66)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(theme.rail.opacity(0.88))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 17, y: 10)
    }

    /// Grown-up style: flat edge-to-edge bar, hairline top border, smaller
    /// icons and labels, bottom safe-area padding baked in (≈78 total).
    private var grownBar: some View {
        HStack(spacing: 0) {
            ForEach(PhoneTab.allCases, id: \.rawValue) { tab in
                tabButton(tab, kid: false)
            }
        }
        .frame(height: 60)
        .padding(.bottom, 18)
        .background(
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Rectangle().fill(theme.rail.opacity(0.92)))
        )
        .overlay(alignment: .top) {
            theme.hairline.frame(height: 1)
        }
    }

    /// Tab icon glyphs follow Dynamic Type — capped at 1.5× so the
    /// fixed-height bar survives AX sizes.
    @ScaledMetric(relativeTo: .body) private var tabIconScale: CGFloat = 1

    private func tabButton(_ tab: PhoneTab, kid: Bool) -> some View {
        let active = activeTab == tab
        let label = tab.label(copy: theme.copy)
        return Button {
            select(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon(copy: theme.copy))
                    .font(.system(size: (kid ? 22 : 20) * min(tabIconScale, 1.5), weight: active ? .semibold : .medium))
                Text(label)
                    .font(kid ? theme.display(11, weight: .semibold) : theme.body(10, weight: .semibold))
            }
            .foregroundColor(active ? theme.accent : theme.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if kid && active {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(theme.railActive)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier("tab-\(label)")
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    private func select(_ tab: PhoneTab) {
        // Identity-based gating: a grown-up PROFILE opens settings directly;
        // everyone else (including a kid profile wearing the "Grown-up look"
        // override) goes through the math gate.
        if tab == .grownups, !store.settingsAccessGranted {
            showGate = true
            return
        }
        speak(tab.label(copy: theme.copy))
        store.switchSection(tab.route)
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}
