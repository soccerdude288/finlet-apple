import simd

// Shared geometry/model contract for the rental store.
// PURE Swift + simd only — no UIKit/SceneKit/RealityKit imports anywhere under
// Core/RentalStore (grep-guarded in the phase checklist). Everything here is
// value-typed and deterministic so the walk/pick/layout logic unit-tests from
// the iOS bundle and compiles into both app targets.

/// Axis-aligned box, the only collision/picking primitive.
public struct StoreBox3: Equatable, Codable {
    public var min: SIMD3<Float>
    public var max: SIMD3<Float>

    public init(min: SIMD3<Float>, max: SIMD3<Float>) {
        self.min = min
        self.max = max
    }

    public var center: SIMD3<Float> { (min + max) * 0.5 }
    public var size: SIMD3<Float> { max - min }

    public func contains(_ point: SIMD3<Float>) -> Bool {
        point.x >= min.x && point.x <= max.x
            && point.y >= min.y && point.y <= max.y
            && point.z >= min.z && point.z <= max.z
    }
}

/// One movie box on a shelf: where it sits and which library item it shows.
public struct BoxSlot: Equatable, Codable {
    public var itemID: String
    public var frame: StoreBox3
    /// Unit normal the cover faces (always into the room).
    public var facing: SIMD3<Float>

    public init(itemID: String, frame: StoreBox3, facing: SIMD3<Float>) {
        self.itemID = itemID
        self.frame = frame
        self.facing = facing
    }
}

/// The walkable world: room, solid geometry, shelved boxes, and spawn.
/// StoreLayoutSolver emits this shape for a real library.
public struct StoreLayout: Equatable, Codable {
    /// Outer walls; the walker must stay inside.
    public var roomBounds: StoreBox3
    /// Solid obstacles (shelf bays, the checkout counter…): collide-and-slide
    /// treats these plus the room walls as the world.
    public var colliders: [StoreBox3]
    public var slots: [BoxSlot]
    public var spawnPosition: SIMD3<Float>
    public var spawnYaw: Float

    public init(
        roomBounds: StoreBox3,
        colliders: [StoreBox3],
        slots: [BoxSlot],
        spawnPosition: SIMD3<Float>,
        spawnYaw: Float
    ) {
        self.roomBounds = roomBounds
        self.colliders = colliders
        self.slots = slots
        self.spawnPosition = spawnPosition
        self.spawnYaw = spawnYaw
    }
}

/// Tunables shared by walking and picking. One place, so tests and the
/// renderer agree.
public enum StoreWalkParams {
    /// Camera eye height (m) — kid-friendly sightline.
    public static let eyeHeight: Float = 1.55
    /// Collision capsule radius (m).
    public static let bodyRadius: Float = 0.35
    /// Top walking speed (m/s) at full stick deflection. Brisk — mobile-FPS
    /// pacing, not a museum shuffle (build-17 feel round).
    public static let maxSpeed: Float = 2.6
    /// Exponential smoothing time constant (s) toward a FASTER target —
    /// the start-up feel. Applied dt-independently.
    public static let velocitySmoothing: Float = 0.10
    /// Smoothing constant when slowing down/stopping. Deliberately smaller:
    /// first-party sticks stop almost immediately (lifting the thumb must
    /// not coast you past the shelf you wanted).
    public static let stopSmoothing: Float = 0.05
    /// Yaw rate (rad/s) at full turn input (a11y stepper / controllers —
    /// touch look applies drag deltas directly, not this rate).
    public static let maxYawRate: Float = 1.6
    /// Pitch clamp (rad, ±) applied by the input layer. ~55°: enough to
    /// read the top and bottom shelves up close without flip-over.
    public static let pitchLimit: Float = 0.96
    /// Camera vertical field of view (degrees). Wider than the RealityKit
    /// default — mobile-FPS convention for spatial awareness in aisles.
    public static let fovDegrees: Float = 72
    /// Gaze pick range (m) and cone half-angle (deg) for near-miss snap.
    public static let pickRange: Float = 3.5
    public static let pickConeDegrees: Float = 3.0
}

/// First-person walker state. Yaw 0 faces -Z; positive yaw turns left-hand
/// (counter-clockwise looking down +Y). Positive pitch looks UP, clamped to
/// StoreWalkParams.pitchLimit by the input layer (never by the walk step —
/// walking is yaw-planar and ignores pitch entirely). Position is the EYE
/// point (y fixed at eyeHeight).
public struct WalkerState: Equatable {
    public var position: SIMD3<Float>
    public var yaw: Float
    public var pitch: Float
    public var velocity: SIMD3<Float>

    public init(
        position: SIMD3<Float>, yaw: Float, pitch: Float = 0,
        velocity: SIMD3<Float> = .zero
    ) {
        self.position = position
        self.yaw = yaw
        self.pitch = pitch
        self.velocity = velocity
    }

    /// Unit forward vector on the XZ plane for the current yaw — the WALK
    /// direction basis. Deliberately pitch-free: tilting your head down
    /// must not walk you into the floor.
    public var forward: SIMD3<Float> {
        SIMD3(-sin(yaw), 0, -cos(yaw))
    }

    /// Unit gaze vector including pitch — what the camera shows and the
    /// reticle picks along.
    public var lookForward: SIMD3<Float> {
        SIMD3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
    }
}

/// One frame of user intent, engine-agnostic. Adapters (touch stick, game
/// controller, tvOS remote) all reduce to this.
public struct WalkInput: Equatable {
    /// x = strafe right, y = forward; magnitude clamped to 1 by the adapter.
    public var move: SIMD2<Float>
    /// Turn input in [-1, 1]; scaled by maxYawRate. Touch drag-look adapters
    /// pre-convert their point deltas into this.
    public var turn: Float

    public init(move: SIMD2<Float> = .zero, turn: Float = 0) {
        self.move = move
        self.turn = turn
    }

    public static let idle = WalkInput()
}
