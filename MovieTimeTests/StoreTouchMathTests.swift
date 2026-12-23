import XCTest
import simd
@testable import MovieTime

// MARK: - Store touch math
// The pure half of StoreTouchControls: virtual-stick geometry (dead zone,
// response curve, saturation, follow re-anchor), the WalkInput mapping,
// drag-look scaling (progressive gain, vertical ratio, sign conventions),
// the look low-pass, and the tap-vs-drag predicate. No UIKit event
// synthesis — the class exposes these as static functions precisely so this
// suite can pin them.

final class StoreTouchMathTests: XCTestCase {

    private typealias Touch = StoreTouchControls

    private func assertEqual(
        _ value: SIMD2<Float>, _ expected: SIMD2<Float>,
        accuracy: Float = 1e-5, line: UInt = #line
    ) {
        XCTAssertEqual(value.x, expected.x, accuracy: accuracy, line: line)
        XCTAssertEqual(value.y, expected.y, accuracy: accuracy, line: line)
    }

    // MARK: Stick dead zone

    func testStickDeadZoneZeroesSmallOffsets() {
        assertEqual(Touch.stickValue(offset: .zero), .zero)
        assertEqual(Touch.stickValue(offset: CGVector(dx: 6, dy: -6)), .zero) // |8.49| < 10
        // The boundary itself is still dead (strictly-greater engages).
        assertEqual(Touch.stickValue(offset: CGVector(dx: 10, dy: 0)), .zero)
        assertEqual(Touch.stickValue(offset: CGVector(dx: 0, dy: -10)), .zero)
    }

    func testTapSizedWiggleProducesNoStickInput() {
        // The no-leak invariant: any touch that can still classify as a tap
        // (travel < 8pt) must sit inside the 10pt dead zone.
        XCTAssertLessThan(Touch.tapMaxTravel, Touch.stickDeadZone)
        assertEqual(Touch.stickValue(offset: CGVector(dx: 7.9, dy: 0)), .zero)
    }

    // MARK: Stick response curve

    func testStickResponsePinsEndpoints() {
        XCTAssertEqual(Touch.stickResponse(0), 0)
        XCTAssertEqual(Touch.stickResponse(1), 1, accuracy: 1e-6)
    }

    func testStickResponseIsMonotonicAndBelowIdentity() {
        // Strictly increasing (no dead flats a thumb would feel), and under
        // the identity everywhere inside (0, 1) — the precision-near-center
        // guarantee that motivates the curve.
        var previous = Touch.stickResponse(0)
        for step in 1...20 {
            let x = Float(step) / 20
            let y = Touch.stickResponse(x)
            XCTAssertGreaterThan(y, previous, "not increasing at \(x)")
            if x < 1 { XCTAssertLessThan(y, x, "not sub-linear at \(x)") }
            previous = y
        }
    }

    // MARK: Stick deflection ramp and saturation

    func testStickRampAppliesResponseCurveAtMidDeflection() {
        // Dead zone 10 → full 55 is a 45pt ramp; 32.5pt is its midpoint,
        // 0.5 linear → 0.5^1.4 through the response curve. Screen dy is
        // negated: pushing UP (dy < 0) is +y (forward).
        let half = pow(Float(0.5), Touch.stickResponseExponent)
        assertEqual(Touch.stickValue(offset: CGVector(dx: 0, dy: -32.5)), SIMD2(0, half))
        // Pulling DOWN is backward.
        assertEqual(Touch.stickValue(offset: CGVector(dx: 0, dy: 32.5)), SIMD2(0, -half))
    }

    func testStickSaturatesAtFullDeflection() {
        // The curve pins 1 → 1, so full deflection is still full speed.
        assertEqual(Touch.stickValue(offset: CGVector(dx: 0, dy: -55)), SIMD2(0, 1))
        assertEqual(Touch.stickValue(offset: CGVector(dx: -55, dy: 0)), SIMD2(-1, 0))
        // Far past full deflection still clamps to unit magnitude.
        assertEqual(Touch.stickValue(offset: CGVector(dx: 500, dy: 0)), SIMD2(1, 0))
        let diagonal = Touch.stickValue(offset: CGVector(dx: 300, dy: -400))
        XCTAssertEqual(simd_length(diagonal), 1, accuracy: 1e-5)
    }

    func testStickPreservesDirection() {
        // 3-4-5 triangle at 50pt: linear deflection (50−10)/45 = 8/9 runs
        // through the response curve RADIALLY; direction (0.6, 0.8 up)
        // must survive untouched.
        let curved = pow(Float(8) / 9, Touch.stickResponseExponent)
        let value = Touch.stickValue(offset: CGVector(dx: 30, dy: -40))
        assertEqual(value, SIMD2(0.6 * curved, 0.8 * curved))
    }

    // MARK: Stick follow re-anchor

    func testCenterHoldsInsideFollowRadius() {
        let center = CGPoint(x: 100, y: 100)
        XCTAssertEqual(Touch.reanchoredCenter(center: center, touch: CGPoint(x: 100, y: 16)), center)
        // The boundary itself does not re-anchor (strictly-greater).
        XCTAssertEqual(Touch.reanchoredCenter(center: center, touch: CGPoint(x: 185, y: 100)), center)
    }

    func testCenterTrailsBeyondFollowRadius() {
        // 170pt straight out: the center is pulled to trail exactly 85pt
        // behind the finger, along the offset direction.
        XCTAssertEqual(
            Touch.reanchoredCenter(center: .zero, touch: CGPoint(x: 170, y: 0)),
            CGPoint(x: 85, y: 0)
        )
        XCTAssertEqual(
            Touch.reanchoredCenter(center: .zero, touch: CGPoint(x: 0, y: 200)),
            CGPoint(x: 0, y: 115)
        )
    }

    func testReanchoredOffsetStaysSaturated() {
        // After a follow, the offset magnitude is the 85pt follow radius —
        // still past the 55pt saturation point, so output holds at full.
        let touch = CGPoint(x: 200, y: -50)
        let center = Touch.reanchoredCenter(center: .zero, touch: touch)
        let offset = CGVector(dx: touch.x - center.x, dy: touch.y - center.y)
        XCTAssertEqual(hypot(offset.dx, offset.dy), Touch.stickFollowRadius, accuracy: 1e-9)
        XCTAssertEqual(simd_length(Touch.stickValue(offset: offset)), 1, accuracy: 1e-5)
    }

    // MARK: WalkInput mapping

    func testWalkInputMapsStickToStrafeAndForward() {
        // Dual-stick contract: x → move.x (strafe), y → move.y (forward).
        let input = Touch.walkInput(stickValue: SIMD2(0.5, 0.8))
        XCTAssertEqual(input.move, SIMD2(0.5, 0.8))
        XCTAssertEqual(input.turn, 0)
    }

    func testWalkInputNeverTurns() {
        // The stick NEVER rotates the camera — turn is reserved for the
        // a11y stepper and future controllers; all look is drag deltas.
        for x in [Float(-1), -0.3, 0, 0.7, 1] {
            XCTAssertEqual(Touch.walkInput(stickValue: SIMD2(x, 0.5)).turn, 0)
        }
        XCTAssertEqual(Touch.walkInput(stickValue: .zero), .idle)
    }

    // MARK: Progressive look gain

    func testLookGainIsUnityAtReferenceSpeed() {
        XCTAssertEqual(Touch.lookGain(speed: Touch.lookGainReferenceSpeed), 1, accuracy: 1e-6)
    }

    func testLookGainIsMonotonicInSpeed() {
        // Slower drag can never turn FASTER per point — the curve only ever
        // trades precision for reach in one direction.
        let speeds: [Float] = [0, 50, 150, 400, 500, 800, 1500, 3000, 8000]
        let gains = speeds.map(Touch.lookGain(speed:))
        for (slower, faster) in zip(gains, gains.dropFirst()) {
            XCTAssertLessThanOrEqual(slower, faster)
        }
    }

    func testLookGainClampsAtExtremes() {
        // Zero speed hits the precision floor, absurd flicks the ceiling —
        // the rails that keep the power curve from running away.
        XCTAssertEqual(Touch.lookGain(speed: 0), Touch.lookGainMin)
        XCTAssertEqual(Touch.lookGain(speed: 1e6), Touch.lookGainMax)
        for speed in [Float(10), 500, 5000] {
            let gain = Touch.lookGain(speed: speed)
            XCTAssertGreaterThanOrEqual(gain, Touch.lookGainMin)
            XCTAssertLessThanOrEqual(gain, Touch.lookGainMax)
        }
    }

    // MARK: Drag-look deltas

    func testLookDeltaSigns() {
        let reference = Touch.lookGainReferenceSpeed
        // Drag right (+dx) = look right = yaw DECREASE.
        XCTAssertLessThan(Touch.lookDeltas(pointDX: 100, pointDY: 0, speed: reference).yaw, 0)
        XCTAssertGreaterThan(Touch.lookDeltas(pointDX: -100, pointDY: 0, speed: reference).yaw, 0)
        // Drag UP (dy < 0 — screen y grows downward) = look up = pitch
        // INCREASE.
        XCTAssertGreaterThan(Touch.lookDeltas(pointDX: 0, pointDY: -100, speed: reference).pitch, 0)
        XCTAssertLessThan(Touch.lookDeltas(pointDX: 0, pointDY: 100, speed: reference).pitch, 0)
        // Axes are independent.
        XCTAssertEqual(Touch.lookDeltas(pointDX: 100, pointDY: 0, speed: reference).pitch, 0)
        XCTAssertEqual(Touch.lookDeltas(pointDX: 0, pointDY: 100, speed: reference).yaw, 0)
    }

    func testLookDeltaScalesAtReferenceSpeed() {
        // At reference speed the gain is exactly 1, so per-point rate is the
        // base sensitivity.
        let deltas = Touch.lookDeltas(pointDX: 100, pointDY: 0, speed: Touch.lookGainReferenceSpeed)
        XCTAssertEqual(deltas.yaw, -100 * Touch.lookSensitivity, accuracy: 1e-6)
    }

    func testVerticalLookRunsAtThreeQuartersOfHorizontal() {
        // Equal point travel on each axis: |pitch| = ratio · |yaw|, the
        // mobile-FPS vertical damping norm.
        for speed in [Float(50), Touch.lookGainReferenceSpeed, 4000] {
            let horizontal = Touch.lookDeltas(pointDX: 80, pointDY: 0, speed: speed).yaw
            let vertical = Touch.lookDeltas(pointDX: 0, pointDY: 80, speed: speed).pitch
            XCTAssertEqual(
                abs(vertical), abs(horizontal) * Touch.lookVerticalRatio, accuracy: 1e-6
            )
        }
    }

    func testFasterDragYieldsMoreRotationPerPoint() {
        // The progressive-sensitivity contract itself: same travel, higher
        // speed → strictly more rotation (between the clamps).
        let slow = Touch.lookDeltas(pointDX: 100, pointDY: 0, speed: 200)
        let fast = Touch.lookDeltas(pointDX: 100, pointDY: 0, speed: 2000)
        XCTAssertGreaterThan(abs(fast.yaw), abs(slow.yaw))
    }

    // MARK: Look smoothing (one-pole low-pass with terminating tail)

    func testSmoothingConservesAndNeverOvershoots() {
        let step = Touch.smoothedLookStep(pending: 0.5, dt: 1 / 60)
        // Split, not scaled: emit + carry reproduce the input exactly.
        XCTAssertEqual(step.emit + step.carry, 0.5, accuracy: 1e-7)
        // Same sign, partial emission — the filter never reverses or
        // amplifies (no overshoot possible).
        XCTAssertGreaterThan(step.emit, 0)
        XCTAssertLessThan(step.emit, 0.5)
        let negative = Touch.smoothedLookStep(pending: -0.5, dt: 1 / 60)
        XCTAssertLessThan(negative.emit, 0)
        XCTAssertEqual(negative.emit, -step.emit, accuracy: 1e-7)
    }

    func testSmoothingIdleAndZeroDtCases() {
        // Nothing pending → nothing emitted (a still finger is a still
        // camera), and dt = 0 holds everything (no divide-by-zero, no leak).
        XCTAssertEqual(Touch.smoothedLookStep(pending: 0, dt: 1 / 60).emit, 0)
        XCTAssertEqual(Touch.smoothedLookStep(pending: 0, dt: 1 / 60).carry, 0)
        let held = Touch.smoothedLookStep(pending: 0.3, dt: 0)
        XCTAssertEqual(held.emit, 0)
        XCTAssertEqual(held.carry, 0.3)
    }

    func testImpulseDrainsFullyWithNoResidual() {
        // A one-shot impulse (finger flicks, then stops) must reach the
        // camera IN FULL and terminate at exactly zero carry — the flush
        // epsilon ends the exponential tail within ~20 frames at 60Hz.
        var carry: Float = 0.5
        var emitted: Float = 0
        var frames = 0
        var previousEmit = Float.greatestFiniteMagnitude
        while carry != 0 {
            let step = Touch.smoothedLookStep(pending: carry, dt: 1 / 60)
            XCTAssertGreaterThan(step.emit, 0)
            if step.carry != 0 {
                // Monotonically decaying emissions: no oscillation, no
                // overshoot.
                XCTAssertLessThanOrEqual(step.emit, previousEmit)
                previousEmit = step.emit
            } else {
                // The terminating flush emits its whole (sub-perceptual)
                // remainder in one go — bounded by the flush threshold
                // scaled back through one filter step.
                XCTAssertLessThan(step.emit, 2 * Touch.lookFlushEpsilon)
            }
            emitted += step.emit
            carry = step.carry
            frames += 1
            XCTAssertLessThanOrEqual(frames, 25, "tail failed to terminate")
        }
        XCTAssertEqual(emitted, 0.5, accuracy: 1e-6) // nothing eaten
        XCTAssertEqual(carry, 0) // EXACT zero, not an asymptote
    }

    func testSmoothingIsFrameRateIndependent() {
        // Two 120Hz steps must equal one 60Hz step (exact exponential
        // form): frame rate re-times the emission, never reshapes it.
        // Pending is large enough that the flush epsilon stays out of play.
        let whole = Touch.smoothedLookStep(pending: 1, dt: 1 / 60)
        let half = Touch.smoothedLookStep(pending: 1, dt: 1 / 120)
        let second = Touch.smoothedLookStep(pending: half.carry, dt: 1 / 120)
        XCTAssertEqual(half.emit + second.emit, whole.emit, accuracy: 1e-6)
        XCTAssertEqual(second.carry, whole.carry, accuracy: 1e-6)
    }

    // MARK: Zone split

    func testStickZoneIsLeftFortyPercent() {
        // Width 390 → boundary at 156; the boundary itself is look zone.
        XCTAssertTrue(Touch.isInStickZone(CGPoint(x: 0, y: 300), viewWidth: 390))
        XCTAssertTrue(Touch.isInStickZone(CGPoint(x: 155.9, y: 10), viewWidth: 390))
        XCTAssertFalse(Touch.isInStickZone(CGPoint(x: 156, y: 300), viewWidth: 390))
        XCTAssertFalse(Touch.isInStickZone(CGPoint(x: 389, y: 300), viewWidth: 390))
    }

    // MARK: Tap-vs-drag classification

    func testTapClassificationBoundaries() {
        XCTAssertTrue(Touch.isTap(duration: 0.1, travel: 0))
        XCTAssertTrue(Touch.isTap(duration: 0.24, travel: 7.9))
        // "Ends WITHIN 0.25s" — the duration boundary is inclusive…
        XCTAssertTrue(Touch.isTap(duration: 0.25, travel: 0))
        XCTAssertFalse(Touch.isTap(duration: 0.26, travel: 0)) // held too long
        // …but "moved <8pt" is exclusive: 8pt of travel is a drag.
        XCTAssertFalse(Touch.isTap(duration: 0.1, travel: 8))
        XCTAssertFalse(Touch.isTap(duration: 0.3, travel: 12)) // both out
    }
}
