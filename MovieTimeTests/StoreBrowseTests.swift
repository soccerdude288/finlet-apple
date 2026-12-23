import XCTest
import simd
@testable import MovieTime

/// BROWSE-mode navigation math (tvOS shelf flipping): viewer-relative
/// neighbor finding, camera aim, and the hysteresis stepper.
final class StoreBrowseTests: XCTestCase {

    private func slot(_ id: String, x: Float, y: Float, z: Float = 2) -> BoxSlot {
        BoxSlot(
            itemID: id,
            frame: StoreBox3(
                min: SIMD3(x - 0.14, y, z),
                max: SIMD3(x + 0.14, y + 0.4, z + 0.05)
            ),
            facing: SIMD3(0, 0, 1)
        )
    }

    /// A 2×2 shelf face: up/down move between rows, left/right along them —
    /// in VIEWER terms (boxes face +Z, so the viewer looks -Z and viewer-
    /// right is world -X).
    func testNeighborGridNavigation() {
        let slots = [
            slot("bottom-a", x: 5.0, y: 0.9),
            slot("bottom-b", x: 4.5, y: 0.9),
            slot("top-a", x: 5.0, y: 1.5),
            slot("top-b", x: 4.5, y: 1.5),
        ]
        XCTAssertEqual(StoreBrowse.neighbor(of: "bottom-a", direction: .up, slots: slots), "top-a")
        XCTAssertEqual(StoreBrowse.neighbor(of: "top-a", direction: .down, slots: slots), "bottom-a")
        // Viewer looks -Z, so viewer-right = +X: from b (x=4.5) the box to
        // the right is a (x=5.0). (First drafted mirrored — the cross
        // product cross(-facing, up) settles it.)
        XCTAssertEqual(StoreBrowse.neighbor(of: "top-b", direction: .right, slots: slots), "top-a")
        XCTAssertEqual(StoreBrowse.neighbor(of: "top-a", direction: .left, slots: slots), "top-b")
        // Edges: nothing above the top row.
        XCTAssertNil(StoreBrowse.neighbor(of: "top-a", direction: .up, slots: slots))
    }

    /// "Up" prefers the box directly above over a nearer-but-diagonal one
    /// (the lateral-drift penalty).
    func testNeighborPrefersStraightOverDiagonal() {
        let slots = [
            slot("start", x: 5.0, y: 0.9),
            slot("directly-above", x: 5.0, y: 1.5),
            slot("diagonal-closer", x: 4.7, y: 1.3),
        ]
        XCTAssertEqual(
            StoreBrowse.neighbor(of: "start", direction: .up, slots: slots),
            "directly-above"
        )
    }

    /// Different-facing slots (another aisle's back side) are never neighbors.
    func testNeighborIgnoresOtherFaces() {
        var backSide = slot("behind", x: 5.0, y: 1.5, z: 1.5)
        backSide.facing = SIMD3(0, 0, -1)
        let slots = [slot("start", x: 5.0, y: 0.9), backSide]
        XCTAssertNil(StoreBrowse.neighbor(of: "start", direction: .up, slots: slots))
    }

    /// aim() reproduces the WalkerState conventions: yaw 0 faces -Z,
    /// positive pitch up.
    func testAimConventions() {
        let eye = SIMD3<Float>(5, 1.55, 4)
        let straightAhead = StoreBrowse.aim(from: eye, at: SIMD3(5, 1.55, 2))
        XCTAssertEqual(straightAhead.yaw, 0, accuracy: 1e-5)
        XCTAssertEqual(straightAhead.pitch, 0, accuracy: 1e-5)
        let upAndLeft = StoreBrowse.aim(from: eye, at: SIMD3(6, 2.55, 2))
        XCTAssertLessThan(upAndLeft.yaw, 0, "target at world +X is to the viewer's RIGHT; turning right is negative yaw")
        XCTAssertGreaterThan(upAndLeft.pitch, 0)
    }

    /// The stepper is edge-triggered with hysteresis: crossing 0.5 emits
    /// exactly one step; holding does not repeat; re-arming needs a return
    /// inside 0.3; both axes latch independently.
    func testBrowseStepperHysteresis() {
        var stepper = BrowseStepper()
        XCTAssertEqual(stepper.step(x: 0.3, y: 0).dx, 0, "below engage threshold")
        XCTAssertEqual(stepper.step(x: 0.6, y: 0).dx, 1, "crossing engages once")
        XCTAssertEqual(stepper.step(x: 0.9, y: 0).dx, 0, "holding never repeats")
        XCTAssertEqual(stepper.step(x: 0.4, y: 0).dx, 0, "0.4 is inside the latch band")
        XCTAssertEqual(stepper.step(x: 0.2, y: 0).dx, 0, "re-armed but no crossing")
        XCTAssertEqual(stepper.step(x: -0.7, y: 0).dx, -1, "opposite direction after re-arm")
        let both = stepper.stepBoth()
        XCTAssertEqual(both, SIMD2(0, 1), "axes latch independently")
    }
}

private extension BrowseStepper {
    /// y crossing while x stays latched — helper keeping the test terse.
    mutating func stepBoth() -> SIMD2<Int> {
        let result = step(x: -0.9, y: 0.8)
        return SIMD2(result.dx, result.dy)
    }
}
