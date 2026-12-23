import Foundation
import Combine

// MARK: - AppRouter
// The iOS 16 app's navigation stack, lifted out of AppStore. It owns the stack and the parked per-section stacks; it owns NO policy.
//
// Why it lives apart: the iOS 26 fork replaces this whole machine with
// `NavigationStack(path:)`, so it must be possible to build an AppStore that has no
// route stack at all. AppStore keeps a router instance, but the `store.go(…)` /
// `store.routeStack` API surface lives in `AppStore+Navigation.swift`, which the fork
// excludes from its target sources.
//
// The host wires policy in through the hooks below. The load-bearing one is
// `onNavigated`: the parental settings gate relocks whenever navigation leaves the
// settings surface, and that invariant must hold on EVERY stack mutation — including
// the de-duped no-op push. See AppStore.relockIfLeftSettings().

@MainActor
public final class AppRouter: ObservableObject {

    /// Stack-depth ceiling: a kid bouncing tag → grid → detail → tag …
    /// forever must not accumulate unbounded screens. When the cap is hit
    /// the OLDEST pushed route falls off (the section root at index 0 always
    /// survives, so Back still bottoms out at the section).
    public static let maxRouteDepth = 8

    @Published public private(set) var routeStack: [Route] = [.home]

    /// How the stack last changed — drives the shells' transition choice
    /// (horizontal slide for push/pop, instant swap for section switches).
    @Published public private(set) var lastNavMotion: NavMotion = .section

    /// Where each section's stack was left when the user tabbed away, keyed
    /// by the section root. Switching back restores it, so a Browse → grid →
    /// detail trail survives a trip to Home and back.
    private var savedSectionStacks: [String: [Route]] = [:]

    // MARK: Host hooks (policy lives on AppStore, not here)

    /// Fired after EVERY stack mutation, including the de-duped no-op push.
    /// Carries the settings-relock invariant.
    public var onNavigated: (() -> Void)?
    /// Fired when `back()` pops a route, AFTER the relock. The host decides
    /// whether that route was a rental-store hand-off worth returning to.
    public var onPopped: ((Route) -> Void)?
    /// Fired at the TOP of an explicit section switch — the user chose to go
    /// somewhere else, which abandons any pending store hand-off.
    public var onSectionSwitch: (() -> Void)?
    /// Fired by `resetForNewSession()` so the host can drop the per-section
    /// UI state it hoisted out of the views.
    public var onSessionReset: (() -> Void)?

    public init() {}

    public var current: Route { routeStack.last ?? .home }

    // MARK: Section mapping

    /// Which nav section a route belongs to. Public so the shells derive
    /// their rail/tab highlight from the stack ROOT with the same rule (a
    /// grid opened from Search highlights Search, not Browse), and so tests
    /// can pin the mapping.
    public static func sectionKey(_ route: Route) -> String {
        switch route {
        case .home: return "home"
        case .browse: return "browse"
        case .search: return "search"
        case .downloads: return "downloads"
        case .settings: return "settings"
        // Never a stack root in practice — grouped with Browse, where the
        // rail highlights them.
        case .grid, .detail: return "browse"
        }
    }

    // MARK: Mutations

    public func go(_ route: Route) {
        // De-dupe: pushing the route that's already on top (double-tapping a
        // card mid-transition) must not stack a second copy. The settings
        // relock invariant ("every navigation re-checks the unlock window")
        // still holds even on the no-op path.
        guard route != routeStack.last else {
            onNavigated?()
            return
        }
        lastNavMotion = .push
        routeStack.append(route)
        if routeStack.count > Self.maxRouteDepth {
            routeStack.remove(at: 1)
        }
        onNavigated?()
    }

    public func back() {
        guard routeStack.count > 1 else { return }
        lastNavMotion = .pop
        let popped = routeStack.removeLast()
        onNavigated?()
        onPopped?(popped)
    }

    /// The single door for direct stack RESETS (auth failure, sign-out,
    /// session entry, foreground age-out). Writing `routeStack` directly
    /// would leave `lastNavMotion` stale — Home must never slide in with a
    /// leftover `.push` motion from the session that just ended.
    public func setStack(_ stack: [Route], motion: NavMotion = .section) {
        lastNavMotion = motion
        routeStack = stack
    }

    /// Nav-rail / tab-bar section switch. Re-tapping the section you're in
    /// pops it to its root (the standard tab gesture); switching away parks
    /// the stack so the section is exactly as you left it when you return.
    /// `restoring: false` jumps straight to the section root regardless —
    /// the tvOS Menu button's "toward Home" step is a back gesture and must
    /// never land forward on a parked detail screen.
    public func switchSection(_ route: Route, restoring: Bool = true) {
        defer { onNavigated?() }
        // Explicit section navigation abandons a pending store hand-off
        // return — the user chose to go somewhere else.
        onSectionSwitch?()
        lastNavMotion = .section
        let target = Self.sectionKey(route)
        if let root = routeStack.first, Self.sectionKey(root) == target {
            savedSectionStacks[target] = nil
            routeStack = [route]
            return
        }
        if let root = routeStack.first {
            savedSectionStacks[Self.sectionKey(root)] = routeStack
        }
        if restoring {
            routeStack = savedSectionStacks[target] ?? [route]
        } else {
            savedSectionStacks[target] = nil
            routeStack = [route]
        }
    }

    /// Session boundaries (sign-out, profile switch, auth failure) drop all
    /// parked stacks and land on Home — the next user starts fresh, not
    /// where the previous one left off.
    public func resetForNewSession() {
        savedSectionStacks = [:]
        onSessionReset?()
        setStack([.home])
    }
}
