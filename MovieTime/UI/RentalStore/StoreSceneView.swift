import SwiftUI
import simd

#if canImport(RealityKit)
import RealityKit
#endif

// MARK: - Scene model
// Chosen over a Binding<WalkerState>: the walker mutates at frame rate from
// the tick closure, and a Binding would funnel 60–120Hz writes through SwiftUI
// state invalidation. A reference-type model lets the render loop read/write
// walker with zero SwiftUI churn.
//
// Deliberately split: `walker` is NOT @Published (per-frame, render loop
// only); `highlightedItemID` IS @Published (changes sparsely, and 2D chrome —
// title label, reticle state — wants to observe it). Ungated: no RealityKit.

/// Shared mutable state between the app's input/walk loop and the 3D scene.
@MainActor
public final class StoreSceneModel: ObservableObject {
    /// Eye pose. The tick closure advances it; the scene reads it right after
    /// each tick to place the camera. Never drive SwiftUI layout off this.
    public var walker: WalkerState

    /// Gaze-picked box, forwarded to the renderer when it changes.
    @Published public var highlightedItemID: String?

    public init(walker: WalkerState, highlightedItemID: String? = nil) {
        self.walker = walker
        self.highlightedItemID = highlightedItemID
    }
}

// MARK: - Scene view

/// The RealityKit viewport for the rental store. Plain virtual camera — no AR.
///
/// Per-frame contract: on every SceneEvents.Update the view calls `tick(dt)`
/// FIRST (the app advances StoreWalkMath + picking and writes the model),
/// THEN applies `model.walker` to the camera and syncs the highlight — so the
/// frame being rendered always shows the state the tick just produced.
@available(iOS 26.0, tvOS 26.0, *)
public struct StoreSceneView: View {
    private let blueprint: StoreBlueprint
    private let model: StoreSceneModel
    private let tick: @MainActor (Float) -> Void
    private let onRendererReady: (@MainActor (any StoreRenderer) -> Void)?

    /// - Parameters:
    ///   - blueprint: the world to build. Changing it rebuilds the scene.
    ///   - model: shared walker/highlight state (see StoreSceneModel).
    ///   - tick: called once per rendered frame with the frame's dt in
    ///     seconds, before the camera transform is applied.
    ///   - onRendererReady: hands the app the live renderer (as the seam
    ///     protocol) once the scene exists — the hook for poster fetches
    ///     to call `setPoster` on.
    public init(
        blueprint: StoreBlueprint,
        model: StoreSceneModel,
        tick: @escaping @MainActor (Float) -> Void,
        onRendererReady: (@MainActor (any StoreRenderer) -> Void)? = nil
    ) {
        self.blueprint = blueprint
        self.model = model
        self.tick = tick
        self.onRendererReady = onRendererReady
    }

    public var body: some View {
        #if canImport(RealityKit)
        StoreRealityContainer(
            blueprint: blueprint,
            model: model,
            tick: tick,
            onRendererReady: onRendererReady
        )
        #else
        // canImport only fails on SDKs that can't build the store at all;
        // the @available gate already keeps this view unreachable there.
        Color.black
        #endif
    }
}

#if canImport(RealityKit)

/// Objects with per-view lifetime that RealityView's value-type closures
/// can't own: the builder, the camera entity, and the (must-be-retained)
/// update subscription. Held in @State so identity survives body re-evals.
@available(iOS 26.0, tvOS 26.0, *)
@MainActor
private final class StoreSceneSession {
    var builder: StoreSceneBuilder?
    var camera: PerspectiveCamera?
    var subscription: EventSubscription?
    var builtBlueprint: StoreBlueprint?
    var appliedHighlight: String?
}

@available(iOS 26.0, tvOS 26.0, *)
private struct StoreRealityContainer: View {
    let blueprint: StoreBlueprint
    let model: StoreSceneModel
    let tick: @MainActor (Float) -> Void
    let onRendererReady: (@MainActor (any StoreRenderer) -> Void)?

    @State private var session = StoreSceneSession()

    /// Frames longer than this (app suspension, debugger pause) step the
    /// walker as one worst-case-but-sane frame instead of one giant teleport
    /// through geometry.
    private static let maxDT: Float = 0.1

    var body: some View {
        RealityView { content in
            // Virtual (non-AR) camera: without this the platform default may
            // ignore camera entities in favor of an AR/orbit camera.
            content.camera = .virtual
            // Hard polygon edges against the bright ceiling were a large
            // part of the old low-fi look; MSAA is cheap at this geometry
            // count.
            content.renderingEffects.antialiasing = .multisample4X
            StorePostProcess.configure(&content)

            let builder = StoreSceneBuilder()
            builder.build(blueprint: blueprint)
            content.add(builder.root)

            let camera = PerspectiveCamera()
            // Wider-than-default vertical FOV (StoreWalkParams.fovDegrees):
            // mobile-FPS aisle awareness. PerspectiveCameraComponent's
            // `fieldOfViewInDegrees` is the vertical angle on this SDK.
            camera.camera.fieldOfViewInDegrees = StoreWalkParams.fovDegrees
            camera.transform = Self.cameraTransform(for: model.walker)
            content.add(camera)

            session.builder = builder
            session.camera = camera
            session.builtBlueprint = blueprint

            // SceneEvents.Update replaces SCNSceneRendererDelegate:
            // drive the walk simulation off the render clock. The
            // handler isn't @MainActor-typed but RealityKit delivers it on
            // main, so assumeIsolated bridges to our MainActor state.
            let session = session
            let tick = tick
            let model = model
            session.subscription = content.subscribe(to: SceneEvents.Update.self) { event in
                let dt = min(Float(event.deltaTime), Self.maxDT)
                MainActor.assumeIsolated {
                    tick(dt)
                    session.camera?.transform = Self.cameraTransform(for: model.walker)
                    // Poll-and-diff instead of observation: cheapest possible
                    // per-frame check, and it keeps highlight application on
                    // the same clock as the camera.
                    if session.appliedHighlight != model.highlightedItemID {
                        session.appliedHighlight = model.highlightedItemID
                        session.builder?.setHighlight(itemID: model.highlightedItemID)
                    }
                }
            }

            onRendererReady?(builder)
        } update: { _ in
            // Blueprint is value-typed and Equatable; a changed blueprint
            // means a different world (the solver ran again), so rebuild wholesale.
            if session.builtBlueprint != blueprint {
                session.builtBlueprint = blueprint
                session.builder?.build(blueprint: blueprint)
                session.appliedHighlight = nil
            }
        }
        .ignoresSafeArea()
    }

    /// WalkerState → camera pose. Position is already the eye point (y fixed
    /// at eyeHeight upstream). Rotation composes yaw-then-pitch: quat(yaw, +Y)
    /// * quat(pitch, +X), i.e. pitch tilts about the camera's own (yawed)
    /// right axis — the FPS gimbal order that keeps the horizon level.
    ///
    /// Sign check against WalkerState.lookForward: cameras look down -Z.
    /// Pitch about +X first: (0,0,-1) → (0, sin p, -cos p) — positive pitch
    /// raises the gaze (looks UP). Then yaw about +Y:
    /// → (-sin y·cos p, sin p, -cos y·cos p) = lookForward exactly, so both
    /// angles map through with no sign flips. Pitch arrives pre-clamped to
    /// ±StoreWalkParams.pitchLimit by the input layer; no clamping here.
    private static func cameraTransform(for walker: WalkerState) -> Transform {
        let yaw = simd_quatf(angle: walker.yaw, axis: SIMD3<Float>(0, 1, 0))
        let pitch = simd_quatf(angle: walker.pitch, axis: SIMD3<Float>(1, 0, 0))
        return Transform(
            scale: .one,
            rotation: yaw * pitch,
            translation: walker.position
        )
    }
}

#endif
