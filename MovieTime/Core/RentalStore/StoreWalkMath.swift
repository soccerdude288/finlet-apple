import Foundation
import simd

// MARK: - First-person walk step
// Pure frame-step for the store walker: yaw integration,
// dt-independent velocity smoothing, and collide-and-slide against the
// StoreLayout AABBs. No engine types — the renderer only copies the
// resulting WalkerState onto its camera. Determinism is the point: the
// same input timeline must land in the same pose at 30/60/120Hz, so both
// the velocity update and the displacement use the CLOSED FORM of the
// exponential approach (which composes exactly across step splits)
// instead of a per-frame lerp (which does not).
//
// Smoothing is ASYMMETRIC (first-party stick feel): starts ease in over
// velocitySmoothing, but braking — stick release, easing off, reversal —
// uses the tighter stopSmoothing so lifting the thumb stops you at the
// shelf instead of coasting past it. The regime rule lives in the substep
// loop; pitch is input-layer state and passes through the step untouched.

public enum StoreWalkMath {

    /// Wraps any yaw into (-pi, pi]. Turn input crosses the boundary in
    /// normal play, so the state is kept canonical here rather than letting
    /// yaw grow unbounded (float precision decays, and pose snapshots stop
    /// comparing equal). forward() is periodic, so wrapping is free of
    /// visible discontinuity.
    public static func wrappedYaw(_ yaw: Float) -> Float {
        var wrapped = yaw.truncatingRemainder(dividingBy: 2 * .pi)
        if wrapped > .pi { wrapped -= 2 * .pi }
        if wrapped <= -.pi { wrapped += 2 * .pi }
        return wrapped
    }

    /// Advances the walker by one frame of `dt` seconds:
    /// yaw ← input.turn (wrapped), velocity ← exponential approach to the
    /// stick's target (`velocitySmoothing` when gaining, `stopSmoothing`
    /// when braking — rule in the loop), position ← collide-and-slide
    /// against `world.colliders` + the inside of `world.roomBounds`.
    /// y is pinned to `eyeHeight` — there is no vertical motion. Pitch is
    /// owned (and clamped) by the input layer; the step only carries it.
    public static func step(
        state: WalkerState,
        input: WalkInput,
        dt: Float,
        world: StoreLayout
    ) -> WalkerState {
        guard dt > 0, dt.isFinite else { return state }

        // Yaw first: the stick is expressed in the frame the player SEES
        // this frame, so the movement basis uses the post-turn yaw.
        let yaw = wrappedYaw(state.yaw + input.turn * StoreWalkParams.maxYawRate * dt)

        // Target velocity on the world XZ plane. Adapters already clamp
        // move to the unit disc; re-clamp so a misbehaving adapter can
        // never push past maxSpeed.
        var move = input.move
        let moveLength = simd_length(move)
        if moveLength > 1 { move /= moveLength }
        let forward = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let target = (right * move.x + forward * move.y) * StoreWalkParams.maxSpeed

        // Only boxes whose Y span overlaps the body (feet 0 to eyeHeight)
        // block the walker — overhead signage and floor slabs walk through.
        let solids = world.colliders.filter {
            $0.max.y > 0 && $0.min.y < StoreWalkParams.eyeHeight
        }

        var velocity = SIMD3<Float>(state.velocity.x, 0, state.velocity.z)
        var position = state.position

        // Substep so no single advance exceeds bodyRadius/2: the resolver
        // is positional, and a longer advance could START past a thin
        // collider's midline and get pushed out the far side (a tunnel).
        // v(t) stays on the segment between v and target whichever time
        // constant applies, so speed never exceeds max(|v|, |target|),
        // which bounds the travel.
        let travelBound = max(simd_length(velocity), simd_length(target)) * dt
        let substepCount = max(1, Int((travelBound / (StoreWalkParams.bodyRadius / 2)).rounded(.up)))
        let subDt = dt / Float(substepCount)

        for _ in 0..<substepCount {
            // Regime rule, one sign test: BRAKING iff the velocity change
            // the stick asks for opposes current motion —
            // dot(target − v, v) < 0. Covers stick release (target 0),
            // easing off, and reversal (a flipped stick brakes hard until
            // v's sign matches it again); from rest the dot is 0, so
            // starts always ease in on the softer constant. τ is re-chosen
            // per substep because v can cross the regime boundary
            // mid-frame; within a regime the closed form below composes
            // exactly across step splits, preserving dt-independence.
            let tau = simd_dot(target - velocity, velocity) < 0
                ? StoreWalkParams.stopSmoothing
                : StoreWalkParams.velocitySmoothing
            let decay = exp(-subDt / tau)
            // Closed-form advance over subDt: v(t) relaxes toward target
            // with time constant tau, and the displacement is the EXACT
            // integral of that curve — so one 1/30s step equals two 1/60s
            // steps to float precision (the dt-independence requirement).
            let deviation = velocity - target
            let delta = target * subDt + deviation * (tau * (1 - decay))
            velocity = target + deviation * decay
            position.x += delta.x
            position.z += delta.z
            resolveContacts(
                position: &position,
                velocity: &velocity,
                solids: solids,
                room: world.roomBounds
            )
        }

        return WalkerState(
            position: SIMD3(position.x, StoreWalkParams.eyeHeight, position.z),
            yaw: yaw,
            pitch: state.pitch,
            velocity: SIMD3(velocity.x, 0, velocity.z)
        )
    }

    // MARK: Collide-and-slide

    /// Positional resolver for the body circle: pushes the walker out of
    /// every overlapping XZ rectangle along the shortest separation and
    /// kills only the INWARD normal component of velocity, so tangential
    /// motion (sliding along walls, rounding corners) survives. Runs a few
    /// passes to a fixpoint so wall+wall corners and abutting boxes settle
    /// instead of jittering between single-box fixes.
    private static func resolveContacts(
        position: inout SIMD3<Float>,
        velocity: inout SIMD3<Float>,
        solids: [StoreBox3],
        room: StoreBox3
    ) {
        let r = StoreWalkParams.bodyRadius
        for _ in 0..<4 {
            var corrected = false

            // Room walls push INWARD — the walker lives inside this box.
            if position.x < room.min.x + r {
                position.x = room.min.x + r
                if velocity.x < 0 { velocity.x = 0 }
                corrected = true
            }
            if position.x > room.max.x - r {
                position.x = room.max.x - r
                if velocity.x > 0 { velocity.x = 0 }
                corrected = true
            }
            if position.z < room.min.z + r {
                position.z = room.min.z + r
                if velocity.z < 0 { velocity.z = 0 }
                corrected = true
            }
            if position.z > room.max.z - r {
                position.z = room.max.z - r
                if velocity.z > 0 { velocity.z = 0 }
                corrected = true
            }

            for box in solids {
                let closest = SIMD2<Float>(
                    min(max(position.x, box.min.x), box.max.x),
                    min(max(position.z, box.min.z), box.max.z)
                )
                let offset = SIMD2<Float>(position.x, position.z) - closest
                let distanceSq = simd_length_squared(offset)
                guard distanceSq < r * r else { continue }
                corrected = true

                let normal: SIMD2<Float>
                let depth: Float
                if distanceSq > 1e-12 {
                    // Outside the rect: the closest-point direction IS the
                    // contact normal — faces give axis normals, corners give
                    // the diagonal, so sliding around a corner is smooth.
                    let distance = sqrt(distanceSq)
                    normal = offset / distance
                    depth = r - distance
                } else {
                    // Center inside the rect. Substepping should prevent
                    // this; kept as a safety net that escapes through the
                    // nearest face rather than exploding.
                    let escapes: [(depth: Float, normal: SIMD2<Float>)] = [
                        (position.x - box.min.x + r, SIMD2(-1, 0)),
                        (box.max.x - position.x + r, SIMD2(1, 0)),
                        (position.z - box.min.z + r, SIMD2(0, -1)),
                        (box.max.z - position.z + r, SIMD2(0, 1)),
                    ]
                    let nearest = escapes.min { $0.depth < $1.depth }!
                    normal = nearest.normal
                    depth = nearest.depth
                }

                position.x += normal.x * depth
                position.z += normal.y * depth
                let inward = velocity.x * normal.x + velocity.z * normal.y
                if inward < 0 {
                    velocity.x -= normal.x * inward
                    velocity.z -= normal.y * inward
                }
            }

            if !corrected { break }
        }
    }
}
