#if os(iOS)
import Combine
import UIKit
import simd

// MARK: - Store touch controls
// Reduces raw touches to the engine-agnostic WalkInput contract. UIKit
// recognizers only — no RealityKit; the render loop calls drainInput(dt:) once
// per frame and this class never pushes. iOS-only by design (tvOS drives the
// same contract from GCMicroGamepad), hence the os(iOS) wrap: the file
// is a member of both targets and must vanish from the tvOS build.
//
// The touch→intent discrimination rules, in priority order:
// - A touch beginning in the LEFT 40% of the view is a candidate virtual
//   stick: the stick CENTER spawns at the touch-down point (no fixed HUD
//   position to find blind), with a 10pt dead zone, full deflection at
//   55pt, and a follow re-anchor once the finger is >85pt out.
// - A touch beginning in the RIGHT 60% is a candidate drag-look: point
//   deltas accumulate into yaw (dx) and pitch (dy) impulses the consumer
//   drains each frame.
// - ANY touch that ends within 0.25s having moved <8pt is a tap instead —
//   it selects (hit-test in the caller) and must contribute zero walk/look
//   input. The stick side gets this for free (8pt < the 10pt dead zone);
//   the look side gets it because a pan recognizer never begins without
//   ~10pt of travel, so a tap-sized touch produces no look input at all.

/// Touch input adapter for the 3D store. Owns the gesture recognizers on the
/// host view, keeps the current stick state readable for a HUD overlay, and
/// hands the per-frame tick a `WalkInput` + smoothed look deltas.
///
/// Mapping to `WalkInput` (dual-stick FPS contract): stick x → move.x
/// (strafe), stick y → move.y (forward/back); the stick NEVER turns —
/// `turn` stays 0 from touch and is reserved for the a11y stepper and
/// future controllers. ALL look comes from the right-zone drag: dx → yaw,
/// dy → pitch. Sign conventions per `WalkerState`: positive yaw is
/// counter-clockwise (left) so drag-right emits NEGATIVE yaw; positive
/// pitch is up and screen dy grows downward, so drag-up (dy < 0) emits
/// POSITIVE pitch. Pitch is NOT clamped here — that is the screen's job at
/// input application (StoreWalkParams.pitchLimit).
@MainActor
public final class StoreTouchControls: NSObject, ObservableObject, UIGestureRecognizerDelegate {

    // MARK: Tuning

    /// Stick offsets inside this radius (pt) produce no movement. Larger
    /// than the tap travel bound (8pt) on purpose: a tap can never leak
    /// stick input.
    public nonisolated static let stickDeadZone: CGFloat = 10
    /// Offset (pt) at which the stick saturates to |value| = 1.
    public nonisolated static let stickFullDeflection: CGFloat = 55
    /// Beyond this offset (pt) the stick center is dragged along behind the
    /// finger (a "follow" stick), so a long swipe doesn't strand the center
    /// where reversing direction would need the whole swipe undone.
    public nonisolated static let stickFollowRadius: CGFloat = 85
    /// Tap classification bounds: ended within this long, moved less than
    /// this far.
    public nonisolated static let tapMaxDuration: TimeInterval = 0.25
    public nonisolated static let tapMaxTravel: CGFloat = 8
    /// Stick response exponent: normalized deflection is raised to this
    /// power (radially — direction untouched). >1 flattens the curve near
    /// center so half-deflection walks at ~38% speed — the precision creep
    /// for lining up on a shelf — while the rim still hits full speed.
    /// 1.4 sits between linear (twitchy at low speed) and the squared curve
    /// console shooters use for AIM sticks, which overdoes it for movement.
    public nonisolated static let stickResponseExponent: Float = 1.4
    /// Base drag-look sensitivity (radians per POINT of drag) at the
    /// reference drag speed. 0.0065 rad/pt ≈ a full 390pt screen-width
    /// swipe turning ~145°; with the fast-flick gain below, a hard flick
    /// reaches the mobile-FPS "one swipe ≈ 180°" norm without making slow
    /// aiming twitchy.
    public nonisolated static let lookSensitivity: Float = 0.0065
    /// Vertical look sensitivity as a fraction of horizontal. 0.75 is the
    /// long-standing mobile/console FPS default: pitch has ~±55° of travel
    /// vs yaw's 360°, so equal per-point rates make vertical feel skittish.
    public nonisolated static let lookVerticalRatio: Float = 0.75
    /// Progressive look sensitivity: the per-point rate is scaled by
    /// (speed / reference)^exponent, clamped to [min, max]. Speed comes
    /// from the recognizer's pt/s velocity — a rate, not a per-event delta,
    /// so the curve is identical at 60Hz and 120Hz touch delivery. Slow
    /// drags (~100 pt/s) land near the 0.6 floor for fine reticle work;
    /// flicks (2000+ pt/s) approach the 1.6 ceiling for a fast look-behind
    /// — the same accel scheme CoD Mobile/Fortnite ship as default. The
    /// gentle 0.2 exponent keeps the transition imperceptible; the clamps
    /// are safety rails, not the shape.
    public nonisolated static let lookGainReferenceSpeed: Float = 500
    public nonisolated static let lookGainExponent: Float = 0.2
    public nonisolated static let lookGainMin: Float = 0.6
    public nonisolated static let lookGainMax: Float = 1.6
    /// One-pole low-pass time constant (s) on the drained look deltas.
    /// 40ms: long enough that 120Hz touch-sample jitter never reaches the
    /// camera, short enough (~2–3 frames to 63%) that the lag is below
    /// perception. Total rotation is conserved — the filter re-times
    /// deltas, it never eats them.
    public nonisolated static let lookSmoothingTau: Float = 0.04
    /// Residual smaller than this (rad, ~0.03° — sub-pixel at 72° FOV) is
    /// flushed whole so the exponential tail terminates: the camera is
    /// EXACTLY still within ~⅓s of the finger stopping, never micro-drifts.
    public nonisolated static let lookFlushEpsilon: Float = 0.0005
    /// Fraction of the view width owned by the stick zone (left side).
    public nonisolated static let stickZoneFraction: CGFloat = 0.4

    // MARK: Public state

    /// Quick-tap callback (select). Location is the touch-DOWN point in the
    /// host view's coordinates — that is what the user aimed at, not the
    /// (up to 8pt away) lift point.
    public var onTap: ((CGPoint) -> Void)?

    /// Where the virtual stick center currently sits (nil = no stick touch).
    /// @Published so the SwiftUI joystick visual tracks the thumb live —
    /// touch-rate updates on two small values, not per-render-frame churn.
    @Published public private(set) var stickCenter: CGPoint?
    /// Finger offset from `stickCenter`, raw points (dead zone NOT applied —
    /// the HUD wants the honest thumb position; `drainInput` applies it).
    @Published public private(set) var stickOffset: CGVector = .zero

    // MARK: Private state

    private weak var hostView: UIView?
    private var stickPan: UIPanGestureRecognizer?
    private var lookPan: UIPanGestureRecognizer?
    private var stickTap: UITapGestureRecognizer?
    private var lookTap: UITapGestureRecognizer?
    /// Touch-down bookkeeping for the tap predicate, keyed per recognizer
    /// (UITapGestureRecognizer exposes neither duration nor travel).
    private var tapStarts: [ObjectIdentifier: (location: CGPoint, timestamp: TimeInterval)] = [:]
    /// Look deltas accumulated since the last drain (radians), already
    /// sensitivity-scaled. drainInput emits these through the low-pass;
    /// whatever the filter holds back stays here as the carry.
    private var pendingYawDelta: Float = 0
    private var pendingPitchDelta: Float = 0

    // MARK: Attach

    /// Installs the recognizers on `view`. Call once from the scene
    /// container; calling again moves the recognizers to the new view.
    public func attach(to view: UIView) {
        detach()
        hostView = view
        // Walk + look are two simultaneous fingers; without this the view
        // delivers only the first touch and the right thumb goes dead.
        view.isMultipleTouchEnabled = true

        let stickPan = UIPanGestureRecognizer(target: self, action: #selector(handleStickPan))
        let lookPan = UIPanGestureRecognizer(target: self, action: #selector(handleLookPan))
        for pan in [stickPan, lookPan] {
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            view.addGestureRecognizer(pan)
        }
        // TWO zone-split tap recognizers, not one: a tap recognizer that
        // fails (because its touch became a drag) ignores every new touch
        // until the failed touch lifts — a single recognizer would go dead
        // for taps while the stick thumb is held down. Splitting by zone
        // keeps the common case alive: walk with the left thumb, tap a box
        // with the right.
        let stickTap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        let lookTap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        for tap in [stickTap, lookTap] {
            tap.delegate = self
            view.addGestureRecognizer(tap)
        }
        self.stickPan = stickPan
        self.lookPan = lookPan
        self.stickTap = stickTap
        self.lookTap = lookTap
    }

    /// Removes the recognizers and resets all input state.
    public func detach() {
        for recognizer in [stickPan, lookPan, stickTap, lookTap].compactMap({ $0 }) {
            recognizer.view?.removeGestureRecognizer(recognizer)
        }
        stickPan = nil
        lookPan = nil
        stickTap = nil
        lookTap = nil
        hostView = nil
        stickCenter = nil
        stickOffset = .zero
        pendingYawDelta = 0
        pendingPitchDelta = 0
        tapStarts.removeAll()
    }

    // MARK: Per-frame consumption

    /// Called once per render tick with the frame dt (s): the current
    /// stick-derived `WalkInput` plus the low-passed share of the look
    /// deltas accumulated since the last drain. The consumer adds
    /// `yawDelta` to `walker.yaw` and `pitchDelta` to `walker.pitch`
    /// (clamping pitch to ±StoreWalkParams.pitchLimit there) and feeds
    /// `input` to the walk step. The un-emitted remainder carries to next
    /// frame and decays to exactly zero (see `smoothedLookStep`), so a
    /// lifted finger means a still camera.
    public func drainInput(dt: Float) -> (input: WalkInput, yawDelta: Float, pitchDelta: Float) {
        let yaw = Self.smoothedLookStep(pending: pendingYawDelta, dt: dt)
        let pitch = Self.smoothedLookStep(pending: pendingPitchDelta, dt: dt)
        pendingYawDelta = yaw.carry
        pendingPitchDelta = pitch.carry
        return (
            Self.walkInput(stickValue: Self.stickValue(offset: stickOffset)),
            yaw.emit,
            pitch.emit
        )
    }

    // MARK: Pure math (static so StoreTouchMathTests can pin it without
    // synthesizing UIKit events)

    /// Whether a touch-down point is in the stick zone (left 40%); the
    /// complement is the look zone.
    public nonisolated static func isInStickZone(_ location: CGPoint, viewWidth: CGFloat) -> Bool {
        location.x < viewWidth * stickZoneFraction
    }

    /// Movement response curve on normalized deflection [0, 1] → [0, 1].
    /// Power law (`stickResponseExponent`), so it is monotonic, pins both
    /// endpoints, and stays below the identity everywhere between — extra
    /// resolution at low speed, none stolen from the rim.
    public nonisolated static func stickResponse(_ deflection: Float) -> Float {
        pow(max(0, deflection), stickResponseExponent)
    }

    /// Raw screen-space stick offset → stick value. Output is in STICK
    /// space: x right, y UP (screen y grows downward, so pushing the thumb
    /// up means dy < 0 → value.y > 0 → forward). Dead zone maps to zero,
    /// deflection ramps to |value| = 1 at `stickFullDeflection` through
    /// `stickResponse` and clamps there; the curve applies to the RADIAL
    /// magnitude only, so direction is preserved throughout.
    public nonisolated static func stickValue(offset: CGVector) -> SIMD2<Float> {
        let magnitude = hypot(offset.dx, offset.dy)
        guard magnitude > stickDeadZone else { return .zero }
        let linear = min(1, (magnitude - stickDeadZone) / (stickFullDeflection - stickDeadZone))
        let scale = stickResponse(Float(linear)) / Float(magnitude)
        return SIMD2(Float(offset.dx) * scale, Float(-offset.dy) * scale)
    }

    /// Follow re-anchor: while the finger stays within `stickFollowRadius`
    /// of the center the center holds still; beyond it the center is pulled
    /// along the offset direction so it trails exactly `stickFollowRadius`
    /// behind the finger. Output stays saturated (85 > 55) and a direction
    /// reversal bites after a bounded backtrack instead of the whole swipe.
    public nonisolated static func reanchoredCenter(center: CGPoint, touch: CGPoint) -> CGPoint {
        let dx = touch.x - center.x
        let dy = touch.y - center.y
        let magnitude = hypot(dx, dy)
        guard magnitude > stickFollowRadius else { return center }
        let trail = stickFollowRadius / magnitude
        return CGPoint(x: touch.x - dx * trail, y: touch.y - dy * trail)
    }

    /// Stick value → WalkInput. Dual-stick contract: x → move.x (strafe),
    /// y → move.y (forward/back), turn ALWAYS 0 — the touch stick never
    /// rotates the camera; `turn` remains for the a11y stepper and future
    /// controllers.
    public nonisolated static func walkInput(stickValue value: SIMD2<Float>) -> WalkInput {
        WalkInput(move: value, turn: 0)
    }

    /// Progressive-sensitivity multiplier for a drag moving at `speed`
    /// (pt/s, from the recognizer's velocity — event-rate independent).
    /// Unity at the reference speed; power-law toward the clamps.
    public nonisolated static func lookGain(speed: Float) -> Float {
        let raw = pow(max(0, speed) / lookGainReferenceSpeed, lookGainExponent)
        return min(lookGainMax, max(lookGainMin, raw))
    }

    /// Screen-space drag delta (pt) + current drag speed (pt/s) → look
    /// deltas (radians). Both axes share one gain (computed from the 2D
    /// speed, so a diagonal flick doesn't shear); vertical runs at
    /// `lookVerticalRatio`. Signs: drag right (+dx) = look right = yaw
    /// DECREASE; drag up (dy < 0, screen y is down) = look up = pitch
    /// INCREASE.
    public nonisolated static func lookDeltas(
        pointDX: CGFloat, pointDY: CGFloat, speed: Float
    ) -> (yaw: Float, pitch: Float) {
        let rate = lookSensitivity * lookGain(speed: speed)
        return (
            yaw: Float(-pointDX) * rate,
            pitch: Float(-pointDY) * rate * lookVerticalRatio
        )
    }

    /// One frame of the look low-pass: splits an accumulated delta into the
    /// part to emit now and the carry for next frame. Exact one-pole step
    /// (alpha = 1 − e^(−dt/τ)) so behavior is identical at any frame rate;
    /// emit and carry share `pending`'s sign and sum to it exactly (no
    /// overshoot, nothing lost). A carry below `lookFlushEpsilon` is
    /// emitted whole so the tail terminates in finite frames instead of
    /// asymptoting — the full-drain guarantee.
    public nonisolated static func smoothedLookStep(
        pending: Float, dt: Float
    ) -> (emit: Float, carry: Float) {
        guard pending != 0, dt > 0 else { return (0, pending) }
        let alpha = 1 - exp(-dt / lookSmoothingTau)
        var emit = pending * alpha
        var carry = pending - emit
        if abs(carry) < lookFlushEpsilon {
            emit = pending
            carry = 0
        }
        return (emit, carry)
    }

    /// The tap-vs-drag predicate: down-to-up within `tapMaxDuration` AND
    /// total travel under `tapMaxTravel`. This is the authority — the UIKit
    /// tap recognizer's own slop and (nonexistent) duration limit are
    /// looser, so its recognitions are re-checked against this.
    public nonisolated static func isTap(duration: TimeInterval, travel: CGFloat) -> Bool {
        duration <= tapMaxDuration && travel < tapMaxTravel
    }

    // MARK: Gesture handlers

    @objc private func handleStickPan(_ recognizer: UIPanGestureRecognizer) {
        guard let view = hostView else { return }
        let location = recognizer.location(in: view)
        switch recognizer.state {
        case .began:
            // A pan only begins after the system's ~10pt slop, but the
            // stick must spawn at the touch-DOWN point: recover it as
            // location minus the accumulated translation. The recognition
            // delay itself is invisible — that travel sits inside the dead
            // zone anyway.
            let translation = recognizer.translation(in: view)
            stickCenter = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            updateStick(touch: location)
        case .changed:
            updateStick(touch: location)
        default:
            stickCenter = nil
            stickOffset = .zero
        }
    }

    private func updateStick(touch: CGPoint) {
        guard let center = stickCenter else { return }
        let anchored = Self.reanchoredCenter(center: center, touch: touch)
        stickCenter = anchored
        stickOffset = CGVector(dx: touch.x - anchored.x, dy: touch.y - anchored.y)
    }

    @objc private func handleLookPan(_ recognizer: UIPanGestureRecognizer) {
        guard let view = hostView else { return }
        switch recognizer.state {
        case .began, .changed:
            // translation at .began already contains the pre-recognition
            // slop travel, so no look input is lost to the threshold.
            // Reset-to-zero each sample keeps the deltas incremental.
            // velocity is UIKit's smoothed pt/s estimate — the event-rate-
            // independent speed the progressive gain wants.
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            let deltas = Self.lookDeltas(
                pointDX: translation.x,
                pointDY: translation.y,
                speed: Float(hypot(velocity.x, velocity.y))
            )
            pendingYawDelta += deltas.yaw
            pendingPitchDelta += deltas.pitch
            recognizer.setTranslation(.zero, in: view)
        default:
            break
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard let view = hostView, recognizer.state == .ended else { return }
        let key = ObjectIdentifier(recognizer)
        defer { tapStarts[key] = nil }
        guard let start = tapStarts[key] else { return }
        let location = recognizer.location(in: view)
        // Touch timestamps are on the systemUptime clock.
        let duration = ProcessInfo.processInfo.systemUptime - start.timestamp
        let travel = hypot(location.x - start.location.x, location.y - start.location.y)
        guard Self.isTap(duration: duration, travel: travel) else { return }
        onTap?(start.location)
    }

    // MARK: UIGestureRecognizerDelegate

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        guard let view = hostView else { return false }
        let location = touch.location(in: view)
        let inStickZone = Self.isInStickZone(location, viewWidth: view.bounds.width)
        switch gestureRecognizer {
        case let pan where pan === stickPan:
            return inStickZone
        case let pan where pan === lookPan:
            return !inStickZone
        case let tap where tap === stickTap || tap === lookTap:
            guard (tap === stickTap) == inStickZone else { return false }
            // Record touch-down here — the only hook that sees it — so the
            // handler can evaluate the isTap predicate on touch-up.
            tapStarts[ObjectIdentifier(tap)] = (location, touch.timestamp)
            return true
        default:
            return true
        }
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        // Allowed together: walk + look (two thumbs), and each pan with the
        // OPPOSITE zone's tap — otherwise an active stick pan would block a
        // select tap on the right half (UIKit exclusivity spans touches).
        // Same-zone tap/pan stay exclusive on purpose: the pan beginning is
        // exactly what forces that touch's tap to fail, so a drag can never
        // double as a select.
        isPair(gestureRecognizer, other, stickPan, lookPan)
            || isPair(gestureRecognizer, other, stickPan, lookTap)
            || isPair(gestureRecognizer, other, lookPan, stickTap)
    }

    private nonisolated func isPair(
        _ a: UIGestureRecognizer, _ b: UIGestureRecognizer,
        _ x: UIGestureRecognizer?, _ y: UIGestureRecognizer?
    ) -> Bool {
        (a === x && b === y) || (a === y && b === x)
    }
}
#endif
