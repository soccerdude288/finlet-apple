import GameController
import SwiftUI
import simd

#if canImport(RealityKit)
import RealityKit
#endif

// The walkable store on tvOS. Shared RealityKit scene driven by Siri Remote tank
// controls through GCMicroGamepad (absolute dpad). Select parks the
// walker and opens Detail via `store.showDetail` — never `store.go`
// (FinletTV excludes AppStore+Navigation.swift).

@available(tvOS 26.0, *)
struct FinletTVStoreWalkScreen: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation

    var body: some View {
        FinletTVStoreHost(store: store, navigation: navigation)
            .ignoresSafeArea()
            .accessibilityIdentifier("store-scene")
    }
}

@available(tvOS 26.0, *)
private struct FinletTVStoreHost: UIViewControllerRepresentable {
    let store: AppStore
    let navigation: FinletTVNavigation

    func makeUIViewController(context: Context) -> GCEventViewController {
        let vc = GCEventViewController()
        vc.controllerUserInteractionEnabled = false
        let content = UIHostingController(
            rootView: FinletTVStoreContent(eventVC: vc)
                .environmentObject(store)
                .environmentObject(navigation)
                .environment(\.theme, .finletTV)
        )
        content.view.backgroundColor = .black
        vc.addChild(content)
        content.view.frame = vc.view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        vc.view.addSubview(content.view)
        content.didMove(toParent: vc)
        return vc
    }

    func updateUIViewController(_ vc: GCEventViewController, context: Context) {}
}

@available(tvOS 26.0, *)
private struct FinletTVStoreContent: View {
    weak var eventVC: GCEventViewController?
    @EnvironmentObject var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme

    @StateObject private var model = StoreSceneModel(
        walker: WalkerState(position: .zero, yaw: 0)
    )
    @StateObject private var remote = FinletTVStoreRemote()
    @State private var content: StoreContent?
    @State private var renderer: (any StoreRenderer)?
    @State private var posterTask: Task<Void, Never>?
    @State private var loadIssue: String?
    @FocusState private var retryFocused: Bool
    @State private var showHint = true
    /// The shelf row the gaze prefers while WALKING (rad) — fan preview.
    @State private var desiredPitch: Float = 0
    /// BROWSE mode: non-nil = the selected box while flipping through a
    /// shelf (click entered it; Menu leaves it back to walking).
    @State private var browseSelection: String?
    @State private var browseStepper = BrowseStepper()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let content {
                StoreSceneView(
                    blueprint: content.blueprint,
                    model: model,
                    tick: { dt in tick(dt: dt, layout: content.blueprint.layout) },
                    onRendererReady: { r in
                        renderer = r
                        posterTask?.cancel()
                        posterTask = content.applyPosters(to: r, api: store.api)
                    }
                )
                .ignoresSafeArea()

                reticle
                hud(content: content)
                if showHint { hint }
            } else if let loadIssue {
                VStack(spacing: 24) {
                    Text("Video Store")
                        .font(theme.display(48, weight: .bold))
                        .foregroundColor(.white)
                    Text(loadIssue)
                        .font(theme.body(25, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 32) {
                        Button("Retry") {
                            Task { await load() }
                        }
                        .focused($retryFocused)
                        .accessibilityIdentifier("store-retry")
                        Button("Leave") { leave() }
                            .accessibilityIdentifier("store-exit")
                    }
                    .buttonStyle(.borderedProminent)
                    // A focus request made in the same update that inserts
                    // the button is often dropped; this one is not.
                    .defaultFocus($retryFocused, true)
                }
                .padding(64)
            } else {
                ProgressView().tint(.white)
            }
        }
        // Reachable only in the no-controller fallback (interaction re-
        // enabled); with the remote captured, exit runs through buttonMenu.
        .onExitCommand { leave() }
        .task { await load() }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            remote.start(
                eventVC: eventVC,
                onMenu: { handleMenu() },
                onSelect: { handleSelect() }
            )
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            remote.stop()
            posterTask?.cancel()
        }
    }

    // MARK: Loop

    private func tick(dt: Float, layout: StoreLayout) {
        if let selected = browseSelection {
            tickBrowse(dt: dt, layout: layout, selected: selected)
        } else {
            tickWalk(dt: dt, layout: layout)
        }
    }

    /// WALK: tank movement + column-fan gaze preview (every shelf row in
    /// the faced column highlights; the camera pitches toward the nearest).
    /// Click hands off to BROWSE.
    private func tickWalk(dt: Float, layout: StoreLayout) {
        var walker = model.walker
        walker = StoreWalkMath.step(
            state: walker, input: remote.currentInput(), dt: dt, world: layout
        )
        let candidates = StorePicking.fanColumn(
            origin: walker.position, yaw: walker.yaw, slots: layout.slots,
            coneDegrees: 5
        )
        let choice = StorePicking.fanChoice(
            candidates: candidates, currentPitch: desiredPitch, rowBias: 0
        )
        if let choice {
            desiredPitch = choice.pitch
        } else {
            // Empty column: ease the gaze back to level.
            desiredPitch = approach(desiredPitch, 0, maxDelta: 1.2 * dt)
        }
        let clamped = max(-StoreWalkParams.pitchLimit, min(StoreWalkParams.pitchLimit, desiredPitch))
        walker.pitch = approach(walker.pitch, clamped, maxDelta: 2.4 * dt)
        model.walker = walker
        model.highlightedItemID = choice?.itemID
    }

    /// BROWSE: feet planted, the touch surface flips the selection box-to-
    /// box (up/down = shelf rows, left/right = along the shelf) and the
    /// camera aims at the selection. Click takes; Menu returns to WALK.
    private func tickBrowse(dt: Float, layout: StoreLayout, selected: String) {
        var walker = model.walker
        // Let momentum die naturally; no new movement while browsing.
        walker = StoreWalkMath.step(state: walker, input: .idle, dt: dt, world: layout)

        let raw = remote.rawDpad()
        let (dx, dy) = browseStepper.step(x: raw.x, y: raw.y)
        var current = selected
        if dy != 0, let next = StoreBrowse.neighbor(
            of: current, direction: dy > 0 ? .up : .down, slots: layout.slots
        ) {
            current = next
        }
        if dx != 0, let next = StoreBrowse.neighbor(
            of: current, direction: dx > 0 ? .right : .left, slots: layout.slots
        ) {
            current = next
        }
        if current != selected { browseSelection = current }

        if let slot = layout.slots.first(where: { $0.itemID == current }) {
            let target = StoreBrowse.aim(from: walker.position, at: slot.frame.center)
            let yawDelta = StoreWalkMath.wrappedYaw(target.yaw - walker.yaw)
            walker.yaw = StoreWalkMath.wrappedYaw(
                walker.yaw + (abs(yawDelta) <= 2.0 * dt ? yawDelta : (yawDelta > 0 ? 2.0 * dt : -2.0 * dt))
            )
            let clamped = max(-StoreWalkParams.pitchLimit, min(StoreWalkParams.pitchLimit, target.pitch))
            walker.pitch = approach(walker.pitch, clamped, maxDelta: 2.4 * dt)
        }
        model.walker = walker
        model.highlightedItemID = current
        desiredPitch = walker.pitch
    }

    /// Move `value` toward `target` by at most `maxDelta` — frame-rate-safe
    /// camera easing without overshoot.
    private func approach(_ value: Float, _ target: Float, maxDelta: Float) -> Float {
        let delta = target - value
        return abs(delta) <= maxDelta ? target : value + (delta > 0 ? maxDelta : -maxDelta)
    }

    private func load() async {
        loadIssue = nil
        content = nil
        remote.capturesInput = true
        eventVC?.controllerUserInteractionEnabled = !remote.hasPad
        guard !store.offline else {
            showLoadIssue("The store needs a connection. Check the server and try again.")
            return
        }
        guard let loaded = await StoreContent.load(store: store) else {
            showLoadIssue("The catalog couldn't load. Check the connection and try again.")
            return
        }
        guard !loaded.itemsByID.isEmpty else {
            showLoadIssue("There are no movies or shows for this profile yet.")
            return
        }
        let built = loaded.blueprint.layout
        if let parked = store.storeParkedWalker {
            model.walker = parked
        } else {
            model.walker = StoreContent.spawnWalker(for: built)
        }
        content = loaded
        if let renderer {
            posterTask?.cancel()
            posterTask = loaded.applyPosters(to: renderer, api: store.api)
        }
    }

    private func showLoadIssue(_ message: String) {
        loadIssue = message
        // Captured GC input bypasses the focus engine. Return it so the
        // buttons are operable even when a micro gamepad is attached, and
        // keep it there if the remote reconnects while this screen is up.
        remote.capturesInput = false
        eventVC?.controllerUserInteractionEnabled = true
        retryFocused = true
    }

    /// WALK + highlight → enter BROWSE on that box; BROWSE → take the movie.
    private func handleSelect() {
        if browseSelection == nil {
            guard model.highlightedItemID != nil else { return }
            browseStepper.reset()
            browseSelection = model.highlightedItemID
            return
        }
        takeSelected()
    }

    /// Menu unwinds one state: BROWSE → WALK; WALK → leave the store.
    private func handleMenu() {
        switch FinletTVStoreMenuCascade.action(browseSelection: browseSelection) {
        case .exitBrowse:
            browseSelection = nil
        case .leaveStore:
            leave()
        }
    }

    private func takeSelected() {
        guard let id = browseSelection ?? model.highlightedItemID,
              let item = content?.itemsByID[id] else { return }
        store.storeParkedWalker = model.walker
        store.showRentalStore = false
        // Park the return on FinletTVNavigation — FinletTV has no Router /
        // storeReturnRoute / store.go path (AppStore+Navigation excluded).
        navigation.beginRentalStoreHandoff(itemID: item.id)
        store.showDetail?(item)
    }

    private func leave() {
        store.storeParkedWalker = model.walker
        store.showRentalStore = false
        navigation.clearRentalStoreHandoff()
    }

    // MARK: Chrome

    private var reticle: some View {
        Circle()
            .fill(Color.white.opacity(model.highlightedItemID == nil ? 0.35 : 0.9))
            .frame(
                width: model.highlightedItemID == nil ? 10 : 16,
                height: model.highlightedItemID == nil ? 10 : 16
            )
            .animation(.easeOut(duration: 0.12), value: model.highlightedItemID != nil)
            .allowsHitTesting(false)
    }

    private func hud(content: StoreContent) -> some View {
        VStack {
            Spacer()
            if let id = model.highlightedItemID, let item = content.itemsByID[id] {
                Text(browseSelection == nil
                    ? "Click to browse this shelf"
                    : "\(item.name)  —  click to take it")
                    .font(theme.body(27, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 15)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .padding(.bottom, 60)
            }
        }
        .animation(.spring(duration: 0.25), value: model.highlightedItemID)
        .allowsHitTesting(false)
    }

    private var hint: some View {
        VStack(spacing: 6) {
            Text("Rest your thumb on the remote — up walks, sides turn")
                .font(theme.body(25, weight: .bold))
            Text("Click a shelf to browse it — then swipe between movies  •  Menu steps back")
                .font(theme.body(22, weight: .semibold))
                .opacity(0.8)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 34)
        .padding(.vertical, 20)
        .glassEffect(.regular, in: .rect(cornerRadius: 28, style: .continuous))
        .transition(.opacity)
        .allowsHitTesting(false)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 70)
        .task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            withAnimation(.easeOut(duration: 0.6)) { showHint = false }
        }
    }
}

/// Menu cascade for the store: BROWSE → WALK → leave. Pure so FinletTVTests
/// can pin "Menu always progresses" without driving a remote.
enum FinletTVStoreMenuCascade {
    enum Action: Equatable {
        case exitBrowse
        case leaveStore
    }

    static func action(browseSelection: String?) -> Action {
        browseSelection != nil ? .exitBrowse : .leaveStore
    }
}

/// Dead-remote safety: if no GCMicroGamepad attaches, hand the remote back
/// to the focus engine so `.onExitCommand` / Menu can still leave.
enum FinletTVStoreRemoteFallback {
    static let timeoutNanoseconds: UInt64 = 2_000_000_000

    static func shouldEnableUserInteraction(padAttached: Bool) -> Bool {
        !padAttached
    }
}

@MainActor
final class FinletTVStoreRemoteFallbackTimer {
    private var task: Task<Void, Never>?
    private var generation = 0

    func start(
        timeoutNanoseconds: UInt64 = FinletTVStoreRemoteFallback.timeoutNanoseconds,
        shouldEnable: @escaping () -> Bool,
        onEnable: @escaping () -> Void
    ) {
        stop()
        let currentGeneration = generation
        task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.generation == currentGeneration else { return }
            self.task = nil
            if shouldEnable() { onEnable() }
        }
    }

    func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
    }
}

/// Siri Remote → WalkInput. Absolute dpad polling (thumb position on the
/// touch surface), a generous dead zone, and tank mapping: y = walk,
/// x = turn (WalkInput.turn scales StoreWalkParams.maxYawRate).
@available(tvOS 26.0, *)
@MainActor
private final class FinletTVStoreRemote: NSObject, ObservableObject {
    /// Thumb positions inside this radius are "resting", not steering — the
    /// surface reports a value the moment the thumb lands anywhere.
    private static let deadZone: Float = 0.18
    /// Turn input is softened relative to walk (full-edge thumb = 60% of
    /// maxYawRate) — whipping the aisle around at full rate feels frantic
    /// on a TV across the room.
    private static let turnScale: Float = 0.6

    private var pad: GCMicroGamepad?
    var hasPad: Bool { pad != nil }
    /// False while the load-issue screen is up: its Retry/Leave buttons need
    /// the focus engine, so a late `attach` (the remote waking or
    /// reconnecting) must not take input away from them.
    var capturesInput = true
    private var onMenu: (() -> Void)?
    private var onSelect: (() -> Void)?

    private var observers: [NSObjectProtocol] = []
    private weak var eventVC: GCEventViewController?
    private let fallbackTimer = FinletTVStoreRemoteFallbackTimer()

    func start(
        eventVC: GCEventViewController?,
        onMenu: @escaping () -> Void,
        onSelect: @escaping () -> Void
    ) {
        stop()
        self.eventVC = eventVC
        self.onMenu = onMenu
        self.onSelect = onSelect
        observers.append(NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main
        ) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.attach(controller) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect, object: nil, queue: .main
        ) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.detach(controller) }
        })
        GCController.controllers().forEach(attach)
        // Dead-remote safety net: no controller within 2s → hand the remote
        // back to the focus engine so Menu/.onExitCommand still works.
        fallbackTimer.start(
            shouldEnable: { [weak self] in
                guard let self else { return false }
                return FinletTVStoreRemoteFallback.shouldEnableUserInteraction(
                    padAttached: self.pad != nil
                )
            },
            onEnable: { [weak self] in
                self?.eventVC?.controllerUserInteractionEnabled = true
            }
        )
    }

    func stop() {
        fallbackTimer.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        pad?.buttonA.pressedChangedHandler = nil
        pad?.buttonMenu.pressedChangedHandler = nil
        pad = nil
        eventVC = nil
        onMenu = nil
        onSelect = nil
    }

    private func attach(_ controller: GCController) {
        guard let micro = controller.microGamepad else { return }
        pad = micro
        if capturesInput { eventVC?.controllerUserInteractionEnabled = false }
        // Absolute values: the thumb's resting position IS the input —
        // boring, documented, identical on both Siri Remote generations.
        micro.reportsAbsoluteDpadValues = true
        micro.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            DispatchQueue.main.async { self?.onSelect?() }
        }
        micro.buttonMenu.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            DispatchQueue.main.async { self?.onMenu?() }
        }
    }

    private func detach(_ controller: GCController) {
        guard let micro = controller.microGamepad, micro === pad else { return }
        micro.buttonA.pressedChangedHandler = nil
        micro.buttonMenu.pressedChangedHandler = nil
        pad = nil
        eventVC?.controllerUserInteractionEnabled = true
    }

    /// Raw thumb position for BROWSE-mode stepping (no dead zone — the
    /// BrowseStepper has its own hysteresis thresholds).
    func rawDpad() -> SIMD2<Float> {
        guard let pad else { return .zero }
        return SIMD2(pad.dpad.xAxis.value, pad.dpad.yAxis.value)
    }

    /// Polled once per render tick.
    func currentInput() -> WalkInput {
        guard let pad else { return .idle }
        let x = pad.dpad.xAxis.value
        let y = pad.dpad.yAxis.value
        let magnitude = (x * x + y * y).squareRoot()
        guard magnitude > Self.deadZone else { return .idle }
        // Rescale so the dead-zone edge is 0 and the surface edge is 1.
        let scale = min(1, (magnitude - Self.deadZone) / (1 - Self.deadZone)) / magnitude
        return WalkInput(
            move: SIMD2(0, y * scale),
            turn: -x * scale * Self.turnScale
        )
    }
}
