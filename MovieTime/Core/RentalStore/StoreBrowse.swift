import simd

// BROWSE mode (the middle state of WALK → BROWSE → INSPECT, tvOS-first):
// clicking a faced shelf enters a focused sub-state where discrete input
// moves the selection box-to-box — up/down between shelf rows, left/right
// along them — and the camera aims at the selection. Pure math here; the
// TV screen owns the state machine and the remote plumbing.

public enum BrowseDirection: Equatable {
    case up, down, left, right
}

public enum StoreBrowse {

    /// The viewer stands in front of a box that FACES `facing`, looking
    /// along -facing; screen-right = cross(-facing, up). Facing +Z → the
    /// viewer looks -Z ("north") and right is +X ("east").
    public static func viewerRight(facing: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(facing.z, 0, -facing.x)
    }

    /// The neighboring slot in a viewer-relative direction: same shelf face
    /// (facing within ~25°), within reach, smallest step with a lateral-
    /// drift penalty so "up" lands on the box above, not one above-and-over.
    public static func neighbor(
        of currentID: String,
        direction: BrowseDirection,
        slots: [BoxSlot],
        maxDistance: Float = 4.0
    ) -> String? {
        guard let current = slots.first(where: { $0.itemID == currentID }) else { return nil }
        let directionVector: SIMD3<Float>
        switch direction {
        case .up: directionVector = SIMD3(0, 1, 0)
        case .down: directionVector = SIMD3(0, -1, 0)
        case .right: directionVector = viewerRight(facing: current.facing)
        case .left: directionVector = -viewerRight(facing: current.facing)
        }
        var best: (id: String, score: Float)?
        for slot in slots where slot.itemID != currentID {
            guard simd_dot(slot.facing, current.facing) > 0.9 else { continue }
            let offset = slot.frame.center - current.frame.center
            guard simd_length(offset) <= maxDistance else { continue }
            let along = simd_dot(offset, directionVector)
            guard along > 0.05 else { continue }
            let lateral = simd_length(offset - along * directionVector)
            let score = along + lateral * 2
            if best == nil || score < best!.score {
                best = (slot.itemID, score)
            }
        }
        return best?.id
    }

    /// Camera yaw/pitch that centers `point` from `eye` (yaw 0 faces -Z,
    /// positive pitch up — the WalkerState conventions).
    public static func aim(from eye: SIMD3<Float>, at point: SIMD3<Float>) -> (yaw: Float, pitch: Float) {
        let offset = point - eye
        let flat = (offset.x * offset.x + offset.z * offset.z).squareRoot()
        return (atan2(-offset.x, -offset.z), atan2(offset.y, flat))
    }
}

/// Edge-triggered stepper over a continuous touch surface: crossing ±0.5
/// emits one step; the axis re-arms only after returning inside ±0.3
/// (hysteresis, so a resting thumb never machine-guns steps). One latch per
/// axis; a swipe is one step, a held edge is one step until released.
public struct BrowseStepper: Equatable {
    private var latchedX = 0
    private var latchedY = 0

    public init() {}

    /// Feed the raw dpad values each frame; returns the steps to take.
    public mutating func step(x: Float, y: Float) -> (dx: Int, dy: Int) {
        // Static helper: a mutating method taking &self.property would
        // overlap with its own implicit &self (exclusivity violation).
        let dx = Self.axisStep(value: x, latched: &latchedX)
        let dy = Self.axisStep(value: y, latched: &latchedY)
        return (dx, dy)
    }

    public mutating func reset() {
        latchedX = 0
        latchedY = 0
    }

    private static func axisStep(value: Float, latched: inout Int) -> Int {
        if latched == 0 {
            if value > 0.5 { latched = 1; return 1 }
            if value < -0.5 { latched = -1; return -1 }
        } else if abs(value) < 0.3 {
            latched = 0
        }
        return 0
    }
}
