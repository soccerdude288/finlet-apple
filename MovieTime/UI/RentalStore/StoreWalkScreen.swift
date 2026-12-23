#if os(iOS)
import SwiftUI
import simd

// Walkable store (iOS/iPadOS), stocked from the real library.
// Composes four modules — StoreWalkMath (movement), StorePicking
// (gaze), StoreSceneBuilder/StoreSceneView (RealityKit), StoreTouchControls
// (virtual stick + drag-look + taps) — around AppStore for items, posters,
// and the detail handoff. tvOS has its own host in FinletTV.

@available(iOS 26.0, *)
struct StoreWalkScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    @StateObject private var model = StoreSceneModel(
        walker: WalkerState(position: .zero, yaw: 0)
    )
    @State private var blueprint: StoreBlueprint?
    @State private var itemsByID: [String: MediaItem] = [:]
    @StateObject private var controls = StoreTouchControls()
    @State private var renderer: (any StoreRenderer)?
    @State private var posterTask: Task<Void, Never>?
    @State private var loadFailed = false
    @State private var showGestureHint = true
    // Class holder so the generators survive view-struct re-inits; @State
    // guarantees one instance per screen identity, never one per frame.
    @State private var haptics = StoreHaptics()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let blueprint {
                StoreSceneView(
                    blueprint: blueprint,
                    model: model,
                    tick: { dt in tick(dt: dt, layout: blueprint.layout) },
                    onRendererReady: { r in
                        renderer = r
                        posterTask?.cancel()
                        posterTask = StoreContent(blueprint: blueprint, itemsByID: itemsByID)
                            .applyPosters(to: r, api: store.api)
                    }
                )
                .ignoresSafeArea()
                // Identifier on the LEAF, not a container (container
                // ids propagate and clobber children).
                .accessibilityIdentifier("store-scene")

                TouchCaptureView(controls: controls)
                    .ignoresSafeArea()

                joystickOverlay
                reticle
                hud
                if showGestureHint { gestureHint }
            } else if loadFailed {
                VStack(spacing: 12) {
                    Text("The store couldn't open.")
                        .font(theme.body(17, weight: .bold))
                        .foregroundColor(theme.text)
                    Text("Check the connection and try again.")
                        .font(theme.body(14, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
            } else {
                ProgressView().tint(.white)
            }

            exitButton
        }
        .accessibilityAddTraits(.isModal)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .task { await load() }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            // Tap = select whatever the gaze reticle is on.
            controls.onTap = { _ in selectHighlighted() }
            haptics.prepare()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            posterTask?.cancel()
        }
    }

    // MARK: Frame tick (runs on the RealityKit update thread via MainActor)

    private func tick(dt: Float, layout: StoreLayout) {
        let (input, yawDelta, pitchDelta) = controls.drainInput(dt: dt)
        var walker = model.walker
        walker.yaw = StoreWalkMath.wrappedYaw(walker.yaw + yawDelta)
        // Pitch clamps HERE, at input application — walk math never sees it.
        walker.pitch = min(
            StoreWalkParams.pitchLimit,
            max(-StoreWalkParams.pitchLimit, walker.pitch + pitchDelta)
        )
        walker = StoreWalkMath.step(state: walker, input: input, dt: dt, world: layout)
        model.walker = walker
        // Pick along the GAZE (pitch included) so looking up at a top shelf
        // actually highlights the top shelf.
        setHighlight(StorePicking.gazePick(
            origin: walker.position,
            forward: walker.lookForward,
            slots: layout.slots
        ))
    }

    /// Single choke point for highlight changes so the selection tick fires
    /// identically from the analog tick and the a11y nudges.
    private func setHighlight(_ id: String?) {
        if id != nil, id != model.highlightedItemID { haptics.highlightTick() }
        model.highlightedItemID = id
    }

    // MARK: Data

    private func load() async {
        guard let content = await StoreContent.load(store: store) else {
            loadFailed = true
            return
        }
        itemsByID = content.itemsByID
        let built = content.blueprint.layout
        // Re-entry from a detail handoff returns you to the same spot.
        if let parked = store.storeParkedWalker {
            model.walker = parked
        } else {
            model.walker = StoreContent.spawnWalker(for: built)
        }
        blueprint = content.blueprint
        if let renderer {
            posterTask?.cancel()
            posterTask = content.applyPosters(to: renderer, api: store.api)
        }
    }

    // MARK: Selection

    private func selectHighlighted() {
        guard let id = model.highlightedItemID, let item = itemsByID[id] else { return }
        haptics.selected()
        store.storeParkedWalker = model.walker
        store.storeReturnRoute = .detail(item)
        store.showRentalStore = false
        // AppStore installs a router-backed default; the native fork replaces
        // it with its NavigationStack handoff.
        store.showDetail?(item)
    }

    // MARK: Chrome

    /// The visible virtual joystick, mobile-FPS style: a resting base
    /// bottom-left as the affordance; touch anywhere on the left half and
    /// the base snaps under the thumb (the dynamic-spawn behavior the input
    /// layer already had — this just makes it VISIBLE). Purely cosmetic —
    /// input runs through StoreTouchControls' recognizers underneath.
    private var joystickOverlay: some View {
        GeometryReader { geo in
            let rest = CGPoint(x: 100, y: geo.size.height - 130)
            let active = controls.stickCenter != nil
            let center = controls.stickCenter ?? rest
            let raw = active ? controls.stickOffset : .zero
            let magnitude = max(1, hypot(raw.dx, raw.dy))
            let clampScale = min(1, StoreTouchControls.stickFullDeflection / magnitude)
            ZStack {
                Circle()
                    .strokeBorder(Color.white.opacity(active ? 0.5 : 0.25), lineWidth: 2)
                    .background(Circle().fill(Color.white.opacity(active ? 0.10 : 0.05)))
                    .frame(width: 116, height: 116)
                    .position(center)
                Circle()
                    .fill(Color.white.opacity(active ? 0.65 : 0.28))
                    .frame(width: 52, height: 52)
                    // Puck swells under the thumb — the standard mobile-FPS
                    // "stick is live" cue.
                    .scaleEffect(active ? 1.15 : 1)
                    .position(
                        x: center.x + raw.dx * clampScale,
                        y: center.y + raw.dy * clampScale
                    )
            }
            .animation(.easeOut(duration: 0.15), value: active)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    /// First-entry gesture hint; fades out on its own. The store should
    /// feel like every other first-person game.
    private var gestureHint: some View {
        VStack(spacing: 6) {
            Text("Left side: walk   •   Right side: look")
                .font(theme.body(15, weight: .bold))
            Text("Tap a movie to take it off the shelf")
                .font(theme.body(13, weight: .semibold))
                .opacity(0.8)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
        .transition(.opacity)
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            withAnimation(.easeOut(duration: 0.6)) { showGestureHint = false }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 44)
    }

    private var reticle: some View {
        Circle()
            .fill(Color.white.opacity(model.highlightedItemID == nil ? 0.35 : 0.9))
            .frame(width: model.highlightedItemID == nil ? 6 : 10, height: model.highlightedItemID == nil ? 6 : 10)
            .animation(.easeOut(duration: 0.12), value: model.highlightedItemID != nil)
            .allowsHitTesting(false)
    }

    private var exitButton: some View {
        VStack {
            HStack {
                Button {
                    store.storeParkedWalker = model.walker
                    store.showRentalStore = false
                } label: {
                    Label("Leave", systemImage: "xmark")
                        .font(theme.body(15, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
                .accessibilityIdentifier("store-exit")
                .accessibilityLabel("Leave the store")
                Spacer()
            }
            Spacer()
        }
        .padding(24)
    }

    /// On-screen chrome + the accessibility walker. The joystick + drag-look
    /// are the PRIMARY controls; the stepper buttons exist for VoiceOver and
    /// the deterministic UI tests, so they live small in the top-right
    /// corner instead of reading as the main control scheme (build-15
    /// feedback: prominent buttons made walking feel clunky).
    private var hud: some View {
        ZStack {
            VStack {
                HStack {
                    Spacer()
                    GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        hudButton("store-turn-left", symbol: "arrow.turn.up.left", label: "Turn left") {
                            nudge(turn: 1)
                        }
                        hudButton("store-move-forward", symbol: "arrow.up", label: "Step forward") {
                            nudge(move: SIMD2(0, 1))
                        }
                        hudButton("store-turn-right", symbol: "arrow.turn.up.right", label: "Turn right") {
                            nudge(turn: -1)
                        }
                        hudButton("store-look-up", symbol: "chevron.up", label: "Look up") {
                            nudgePitch(0.2)
                        }
                        hudButton("store-look-down", symbol: "chevron.down", label: "Look down") {
                            nudgePitch(-0.2)
                        }
                    }
                    }
                    .opacity(0.8)
                }
                Spacer()
            }
            .padding(24)

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    if let id = model.highlightedItemID, let item = itemsByID[id] {
                        Button(action: selectHighlighted) {
                            Text("Take \(item.name)")
                                .font(theme.body(14, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)
                                .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .accessibilityIdentifier("store-select")
                        .accessibilityLabel("Take \(item.name) to its page")
                        // Pop in like a game prompt, not a toolbar button.
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(
                    .spring(response: 0.25, dampingFraction: 0.75),
                    value: model.highlightedItemID
                )
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Discrete step used by the a11y buttons: a fixed quarter-second of
    /// full input through the SAME math the analog path uses.
    private func nudge(move: SIMD2<Float> = .zero, turn: Float = 0) {
        guard let layout = blueprint?.layout else { return }
        var walker = model.walker
        for _ in 0..<15 {
            walker = StoreWalkMath.step(
                state: walker,
                input: WalkInput(move: move, turn: turn),
                dt: 1.0 / 60.0,
                world: layout
            )
        }
        walker.velocity = .zero
        model.walker = walker
        setHighlight(StorePicking.gazePick(
            origin: walker.position, forward: walker.lookForward, slots: layout.slots
        ))
    }

    /// Discrete pitch step for VoiceOver shelf browsing — same clamp the
    /// analog look path applies.
    private func nudgePitch(_ delta: Float) {
        guard let layout = blueprint?.layout else { return }
        var walker = model.walker
        walker.pitch = min(
            StoreWalkParams.pitchLimit,
            max(-StoreWalkParams.pitchLimit, walker.pitch + delta)
        )
        model.walker = walker
        setHighlight(StorePicking.gazePick(
            origin: walker.position, forward: walker.lookForward, slots: layout.slots
        ))
    }

    private func hudButton(
        _ identifier: String, symbol: String, label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
    }
}

/// Transparent layer owning the UIKit recognizers — attaching them to our own
/// view (above the RealityView) sidesteps SwiftUI/representable gesture
/// arbitration entirely.
@available(iOS 26.0, *)
private struct TouchCaptureView: UIViewRepresentable {
    let controls: StoreTouchControls

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        controls.attach(to: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Reference-typed haptics so the generators are created once per screen and
/// stay warm across the RealityKit tick — value-typed views must never own
/// them directly.
@available(iOS 26.0, *)
private final class StoreHaptics {
    private let selection = UISelectionFeedbackGenerator()
    private let impact = UIImpactFeedbackGenerator(style: .medium)
    /// 80ms floor between selection ticks: sweeping a full shelf reads as
    /// discrete box-to-box detents, not a continuous buzz.
    private static let minTickInterval: CFTimeInterval = 0.08
    private var lastTickTime: CFTimeInterval = -.greatestFiniteMagnitude

    func prepare() {
        selection.prepare()
        impact.prepare()
    }

    /// Reticle moved onto a (different) box.
    func highlightTick() {
        let now = CACurrentMediaTime()
        guard now - lastTickTime >= Self.minTickInterval else { return }
        lastTickTime = now
        selection.selectionChanged()
        selection.prepare()
    }

    /// Box taken off the shelf.
    func selected() {
        impact.impactOccurred()
        impact.prepare()
    }
}
#endif
