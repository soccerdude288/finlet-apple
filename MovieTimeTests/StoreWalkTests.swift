import XCTest
import simd
@testable import MovieTime

// MARK: - Store walk math
// Determinism and collision guarantees for StoreWalkMath.step: the same
// walk lands in the same place at 30/60/120Hz (under BOTH smoothing
// constants), the body circle never ends up inside a collider or outside
// the room, sliding keeps tangential progress, idle input brakes on
// stopSmoothing (quick stop), diagonals clamp to maxSpeed, and thin boxes
// cannot be tunneled even in a single huge step. The braking-regime rule
// (τ = stopSmoothing iff dot(target − v, v) < 0) is pinned analytically
// so it cannot drift. All pure and deterministic.

final class StoreWalkTests: XCTestCase {

    private let eye = StoreWalkParams.eyeHeight
    private let radius = StoreWalkParams.bodyRadius
    private let forwardInput = WalkInput(move: SIMD2(0, 1))

    // MARK: Helpers

    private func layout(
        room: StoreBox3 = StoreBox3(min: SIMD3(-10, 0, -10), max: SIMD3(10, 3, 10)),
        colliders: [StoreBox3] = []
    ) -> StoreLayout {
        StoreLayout(
            roomBounds: room,
            colliders: colliders,
            slots: [],
            spawnPosition: SIMD3(0, StoreWalkParams.eyeHeight, 0),
            spawnYaw: 0
        )
    }

    /// Runs fixed-rate steps for `seconds`, invoking `onStep` after each
    /// one so tests can assert invariants along the whole path, not just
    /// at the end.
    private func simulate(
        from state: WalkerState,
        input: WalkInput,
        hz: Int,
        seconds: Float,
        world: StoreLayout,
        onStep: ((WalkerState) -> Void)? = nil
    ) -> WalkerState {
        let dt = 1 / Float(hz)
        var current = state
        for _ in 0..<Int((seconds * Float(hz)).rounded()) {
            current = StoreWalkMath.step(state: current, input: input, dt: dt, world: world)
            onStep?(current)
        }
        return current
    }

    /// Yaw that points `forward` along the given XZ direction
    /// (forward = (-sin yaw, -cos yaw)).
    private func yawFacing(_ direction: SIMD2<Float>) -> Float {
        atan2(-direction.x, -direction.y)
    }

    /// Distance from the walker's center to a box's XZ rectangle — the
    /// quantity the body-circle collision keeps >= bodyRadius.
    private func xzClearance(_ position: SIMD3<Float>, _ box: StoreBox3) -> Float {
        let closest = SIMD2<Float>(
            min(max(position.x, box.min.x), box.max.x),
            min(max(position.z, box.min.z), box.max.z)
        )
        return simd_length(SIMD2(position.x, position.z) - closest)
    }

    // MARK: dt-independence

    func testForwardWalkIsDtIndependentAcrossFrameRates() {
        let world = layout()
        let start = WalkerState(position: SIMD3(0, eye, 8), yaw: 0)
        let p30 = simulate(from: start, input: forwardInput, hz: 30, seconds: 2, world: world).position
        let p60 = simulate(from: start, input: forwardInput, hz: 60, seconds: 2, world: world).position
        let p120 = simulate(from: start, input: forwardInput, hz: 120, seconds: 2, world: world).position

        // Sanity: it actually walked (yaw 0 faces -Z) and stayed on axis.
        XCTAssertLessThan(p60.z, 5)
        XCTAssertEqual(p60.x, 0, accuracy: 1e-4)
        XCTAssertEqual(p60.y, eye)

        // Spec budget is 2cm; the closed-form integrator should be far
        // tighter, so also pin a millimeter bound to catch regressions to
        // per-frame lerping.
        XCTAssertEqual(simd_length(p30 - p60), 0, accuracy: 0.02)
        XCTAssertEqual(simd_length(p60 - p120), 0, accuracy: 0.02)
        XCTAssertEqual(simd_length(p30 - p120), 0, accuracy: 1e-3)
    }

    func testBrakingIsDtIndependentAcrossFrameRates() {
        // The forward-walk test exercises velocitySmoothing; this one pins
        // the OTHER constant. Idle from full speed is braking the whole
        // way (v decays toward 0 without crossing a regime boundary), so
        // the closed form must land every frame rate on the same coast
        // point: v0·stopSmoothing.
        let world = layout()
        let start = WalkerState(
            position: SIMD3(0, eye, 0), yaw: 0,
            velocity: SIMD3(StoreWalkParams.maxSpeed, 0, 0)
        )
        let p30 = simulate(from: start, input: .idle, hz: 30, seconds: 1, world: world).position
        let p60 = simulate(from: start, input: .idle, hz: 60, seconds: 1, world: world).position
        let p120 = simulate(from: start, input: .idle, hz: 120, seconds: 1, world: world).position
        XCTAssertEqual(p60.x, StoreWalkParams.maxSpeed * StoreWalkParams.stopSmoothing, accuracy: 1e-3)
        XCTAssertEqual(simd_length(p30 - p60), 0, accuracy: 5e-4)
        XCTAssertEqual(simd_length(p60 - p120), 0, accuracy: 5e-4)
        XCTAssertEqual(simd_length(p30 - p120), 0, accuracy: 5e-4)
    }

    // MARK: Never penetrate

    func testWalkingIntoColliderFromManyAnglesNeverPenetrates() {
        let box = StoreBox3(min: SIMD3(-1, 0, -1), max: SIMD3(1, 2, 1))
        let world = layout(colliders: [box])
        for i in 0..<24 {
            let angle = Float(i) / 24 * 2 * .pi
            let start = SIMD3<Float>(3 * cos(angle), eye, 3 * sin(angle))
            let state = WalkerState(position: start, yaw: yawFacing(SIMD2(-start.x, -start.z)))
            let final = simulate(from: state, input: forwardInput, hz: 60, seconds: 3, world: world) { stepped in
                XCTAssertGreaterThanOrEqual(
                    self.xzClearance(stepped.position, box), self.radius - 1e-3,
                    "penetrated collider mid-walk at angle index \(i)"
                )
            }
            XCTAssertGreaterThanOrEqual(
                xzClearance(final.position, box), radius - 1e-3,
                "penetrated collider at angle index \(i)"
            )
            XCTAssertEqual(final.position.y, eye)
        }
    }

    func testWalkingIntoRoomWallsFromManyAnglesStaysInside() {
        let room = StoreBox3(min: SIMD3(-3, 0, -3), max: SIMD3(3, 3, 3))
        let world = layout(room: room)
        let assertInside: (WalkerState, Int) -> Void = { state, i in
            XCTAssertGreaterThanOrEqual(state.position.x, room.min.x + self.radius - 1e-3, "wall breach, angle \(i)")
            XCTAssertLessThanOrEqual(state.position.x, room.max.x - self.radius + 1e-3, "wall breach, angle \(i)")
            XCTAssertGreaterThanOrEqual(state.position.z, room.min.z + self.radius - 1e-3, "wall breach, angle \(i)")
            XCTAssertLessThanOrEqual(state.position.z, room.max.z - self.radius + 1e-3, "wall breach, angle \(i)")
        }
        for i in 0..<24 {
            let angle = Float(i) / 24 * 2 * .pi
            let state = WalkerState(
                position: SIMD3(0, eye, 0),
                yaw: yawFacing(SIMD2(cos(angle), sin(angle)))
            )
            let final = simulate(from: state, input: forwardInput, hz: 60, seconds: 3, world: world) { stepped in
                assertInside(stepped, i)
            }
            assertInside(final, i)
        }
    }

    // MARK: Wall slide

    func testSlidingAlongWallAt45DegreesKeepsTangentialProgress() {
        let room = StoreBox3(min: SIMD3(-10, 0, -5), max: SIMD3(10, 3, 5))
        let world = layout(room: room)
        // Heading exactly between -X and -Z: the min-Z wall takes the
        // normal component and the walker should keep sliding along -X at
        // ~maxSpeed·cos45 (ideal tangential travel ≈ 5.5m over 3s).
        let state = WalkerState(position: SIMD3(8, eye, -4), yaw: yawFacing(SIMD2(-1, -1)))
        let final = simulate(from: state, input: forwardInput, hz: 60, seconds: 3, world: world)
        XCTAssertEqual(final.position.z, room.min.z + radius, accuracy: 1e-2)
        XCTAssertLessThan(final.position.x, 3.5, "wall contact must not eat tangential motion")
        XCTAssertGreaterThanOrEqual(final.position.z, room.min.z + radius - 1e-3)
    }

    // MARK: Strafe / diagonal basis

    func testDiagonalInputClampsToMaxSpeedNotRootTwo() {
        // Stick corner: move (1,1) has magnitude √2 and must renormalize to
        // the unit disc — diagonal walking at maxSpeed·√2 is the classic
        // FPS bug. Terminal speed and the analytic travel distance
        // (maxSpeed·(t − τ(1−e^(−t/τ))) ≈ 4.94m) both discriminate: the
        // buggy version would read 3.68 m/s and ~6.99m.
        let world = layout()
        let start = WalkerState(position: SIMD3(0, eye, 8), yaw: 0)
        let final = simulate(from: start, input: WalkInput(move: SIMD2(1, 1)), hz: 60, seconds: 2, world: world)
        XCTAssertEqual(simd_length(final.velocity), StoreWalkParams.maxSpeed, accuracy: 1e-2)
        let travel = simd_length(final.position - start.position)
        let expected = StoreWalkParams.maxSpeed
            * (2 - StoreWalkParams.velocitySmoothing * (1 - exp(-2 / StoreWalkParams.velocitySmoothing)))
        XCTAssertEqual(travel, expected, accuracy: 1e-2)
        // Basis check: yaw 0 has right = +X, forward = -Z, so the diagonal
        // splits evenly between +X and -Z.
        XCTAssertEqual(final.position.x, -(final.position.z - 8), accuracy: 1e-3)
    }

    func testPartialDeflectionScalesSpeedAnalog() {
        // Magnitudes INSIDE the unit disc pass through unnormalized —
        // half stick walks at half speed (analog gradation, not a boolean).
        let world = layout()
        let start = WalkerState(position: SIMD3(0, eye, 8), yaw: 0)
        let final = simulate(from: start, input: WalkInput(move: SIMD2(0, 0.5)), hz: 60, seconds: 1, world: world)
        XCTAssertEqual(simd_length(final.velocity), StoreWalkParams.maxSpeed * 0.5, accuracy: 1e-2)
    }

    func testStrafeComponentSlidesAlongWall() {
        // Forward pinned against the min-Z wall while the strafe component
        // carries the walker sideways: x must follow the pure-accel curve
        // for a target of maxSpeed/√2 as if the wall weren't there — the
        // resolver may only eat the normal component.
        let room = StoreBox3(min: SIMD3(-10, 0, -5), max: SIMD3(10, 3, 5))
        let world = layout(room: room)
        let start = WalkerState(position: SIMD3(-8, eye, -5 + radius), yaw: 0)
        let final = simulate(from: start, input: WalkInput(move: SIMD2(1, 1)), hz: 60, seconds: 3, world: world) { stepped in
            XCTAssertGreaterThanOrEqual(stepped.position.z, room.min.z + self.radius - 1e-3)
        }
        XCTAssertEqual(final.position.z, room.min.z + radius, accuracy: 1e-2)
        let tangentialTarget = StoreWalkParams.maxSpeed / Float(2).squareRoot()
        let expected = tangentialTarget
            * (3 - StoreWalkParams.velocitySmoothing * (1 - exp(-3 / StoreWalkParams.velocitySmoothing)))
        XCTAssertEqual(final.position.x - start.position.x, expected, accuracy: 1e-2)
    }

    // MARK: Braking-regime rule

    func testReversalBrakesOnStopSmoothingUntilSignMatches() {
        // Full forward, stick slammed to full back: target opposes v, so
        // dot(target − v, v) < 0 and the step must brake on stopSmoothing.
        // One 1/60s step is a single substep, so the closed form gives the
        // exact expected velocity — and cleanly separates the two
        // constants (−1.126 vs −1.802 m/s).
        let world = layout()
        let v0 = StoreWalkParams.maxSpeed
        let back = WalkInput(move: SIMD2(0, -1))
        let dt: Float = 1 / 60

        let reversing = WalkerState(position: SIMD3(0, eye, 0), yaw: 0, velocity: SIMD3(0, 0, -v0))
        let braked = StoreWalkMath.step(state: reversing, input: back, dt: dt, world: world)
        let brakeExpected = v0 + (-v0 - v0) * exp(-dt / StoreWalkParams.stopSmoothing)
        XCTAssertEqual(braked.velocity.z, brakeExpected, accuracy: 1e-3)

        // Once v points WITH the (backward) target but slower, the change
        // is a gain: dot(target − v, v) > 0, back on velocitySmoothing.
        let recovering = WalkerState(position: SIMD3(0, eye, 0), yaw: 0, velocity: SIMD3(0, 0, 1))
        let gained = StoreWalkMath.step(state: recovering, input: back, dt: dt, world: world)
        let gainExpected = v0 + (1 - v0) * exp(-dt / StoreWalkParams.velocitySmoothing)
        XCTAssertEqual(gained.velocity.z, gainExpected, accuracy: 1e-3)
    }

    // MARK: Pitch passthrough

    func testStepCarriesPitchUntouched() {
        // Pitch belongs to the input layer (clamped there to pitchLimit);
        // the walk step must neither move nor clamp it — even a value past
        // the limit passes through, proving no hidden clamp in walk math.
        let world = layout()
        let state = WalkerState(position: SIMD3(0, eye, 0), yaw: 0, pitch: 1.2)
        let stepped = StoreWalkMath.step(state: state, input: forwardInput, dt: 1 / 60, world: world)
        XCTAssertEqual(stepped.pitch, 1.2)
    }

    // MARK: Idle decay / quick stop

    func testIdleInputDecaysVelocityToRest() {
        let world = layout()
        let state = WalkerState(position: SIMD3(0, eye, 0), yaw: 0, velocity: SIMD3(1.8, 0, 0))
        let final = simulate(from: state, input: .idle, hz: 60, seconds: 1, world: world)
        XCTAssertLessThan(simd_length(final.velocity), 0.01)
        // Idle input is pure braking (dot(0 − v, v) < 0), so the coast
        // distance is v0·stopSmoothing — pins both the regime choice and
        // the analytic displacement integral, not just "it slowed down".
        XCTAssertEqual(final.position.x, 1.8 * StoreWalkParams.stopSmoothing, accuracy: 1e-3)
        XCTAssertEqual(final.position.z, 0, accuracy: 1e-4)
    }

    func testQuickStopFromFullSpeedMeetsAnalyticBound() {
        let world = layout()
        // Full sprint, thumb lifted. Pure exponential braking gives
        // speed(t) = maxSpeed·e^(−t/stopSmoothing) — at 0.25s that is
        // 2.6·e^−5 ≈ 0.018 m/s, far under the 0.15 m/s feel budget.
        let state = WalkerState(
            position: SIMD3(0, eye, 5),
            yaw: 0,
            velocity: SIMD3(0, 0, -StoreWalkParams.maxSpeed)
        )
        let final = simulate(from: state, input: .idle, hz: 60, seconds: 0.25, world: world)
        let analytic = StoreWalkParams.maxSpeed * exp(-0.25 / StoreWalkParams.stopSmoothing)
        XCTAssertEqual(simd_length(final.velocity), analytic, accuracy: 1e-3)
        XCTAssertLessThan(simd_length(final.velocity), 0.15, "stop must feel immediate (< 0.15 m/s in 0.25s)")
        // Total coast ≈ maxSpeed·stopSmoothing = 13cm — you stop AT the
        // shelf, not past it.
        let coast = StoreWalkParams.maxSpeed * StoreWalkParams.stopSmoothing
            * (1 - exp(-0.25 / StoreWalkParams.stopSmoothing))
        XCTAssertEqual(5 - final.position.z, coast, accuracy: 1e-3)
    }

    // MARK: Yaw wrapping

    func testWrappedYawTable() {
        XCTAssertEqual(StoreWalkMath.wrappedYaw(0), 0)
        XCTAssertEqual(StoreWalkMath.wrappedYaw(.pi), .pi)
        // -pi maps to +pi: the range is half-open, (-pi, pi].
        XCTAssertEqual(StoreWalkMath.wrappedYaw(-.pi), .pi, accuracy: 1e-6)
        XCTAssertEqual(StoreWalkMath.wrappedYaw(3 * .pi / 2), -.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(StoreWalkMath.wrappedYaw(-3 * .pi / 2), .pi / 2, accuracy: 1e-6)
        XCTAssertEqual(StoreWalkMath.wrappedYaw(5 * .pi), .pi, accuracy: 1e-5)
        // -5pi is exactly ON the boundary; Float rounding decides which
        // side it lands, so accept either representation of +-pi as long
        // as the result is in range.
        let boundary = StoreWalkMath.wrappedYaw(-5 * .pi)
        XCTAssertEqual(abs(boundary), .pi, accuracy: 1e-5)
        XCTAssertTrue(boundary > -.pi && boundary <= .pi)
    }

    func testStepWrapsYawAcrossPiBoundary() {
        let world = layout()
        let state = WalkerState(position: SIMD3(0, eye, 0), yaw: 3.1)
        // Full left turn for 0.1s: 3.1 + 1.6·0.1 = 3.26 crosses +pi and
        // must come out just past -pi, not keep growing.
        let stepped = StoreWalkMath.step(state: state, input: WalkInput(turn: 1), dt: 0.1, world: world)
        let expected = 3.1 + StoreWalkParams.maxYawRate * 0.1 - 2 * Float.pi
        XCTAssertEqual(stepped.yaw, expected, accuracy: 1e-5)
        XCTAssertTrue(stepped.yaw > -.pi && stepped.yaw <= .pi)
    }

    // MARK: Substepping / tunneling

    func testHalfSecondStepDoesNotTunnelThroughThinCollider() {
        // 5cm-thin wall; at full speed a naive 0.5s advance (0.9m) would
        // land the center past the far face, where single-shot resolution
        // would push it out the WRONG side. Substepping must stop it on
        // the near face instead.
        let wall = StoreBox3(min: SIMD3(-2, 0, -1.05), max: SIMD3(2, 2, -1.0))
        let world = layout(colliders: [wall])
        let state = WalkerState(
            position: SIMD3(0, eye, -0.4),
            yaw: 0,
            velocity: SIMD3(0, 0, -StoreWalkParams.maxSpeed)
        )
        let stepped = StoreWalkMath.step(state: state, input: forwardInput, dt: 0.5, world: world)
        XCTAssertGreaterThanOrEqual(stepped.position.z, wall.max.z + radius - 1e-3)
        XCTAssertGreaterThanOrEqual(xzClearance(stepped.position, wall), radius - 1e-3)
    }

    // MARK: Y-overlap filter

    func testColliderAboveHeadDoesNotBlock() {
        // Overhead signage: its Y span starts above eyeHeight, so the
        // walker passes straight underneath.
        let sign = StoreBox3(min: SIMD3(-2, 2.0, -2.2), max: SIMD3(2, 2.5, -1.8))
        let world = layout(colliders: [sign])
        let state = WalkerState(position: SIMD3(0, eye, 0), yaw: 0)
        let final = simulate(from: state, input: forwardInput, hz: 60, seconds: 3, world: world)
        XCTAssertLessThan(final.position.z, -3)
        XCTAssertEqual(final.position.y, eye)
        XCTAssertEqual(final.velocity.y, 0)
    }
}
