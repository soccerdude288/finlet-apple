import XCTest
import simd
@testable import MovieTime

// MARK: - Gaze picking
// Ray-vs-AABB slab hits and the two-pass gaze pick: direct hits always beat
// cone snaps, cone snaps go to the smallest angular miss. All geometry below
// looks down -Z from the origin so distances read directly off the z values.

final class StorePickingTests: XCTestCase {

    private let origin = SIMD3<Float>(0, 0, 0)
    private let forward = SIMD3<Float>(0, 0, -1)

    /// A cube slot around `center`. The default half-size is big enough for
    /// the -Z ray to pierce an on-axis box; near-miss slots pass a tiny half
    /// so only the cone pass can reach them.
    private func slot(_ id: String, center: SIMD3<Float>, half: Float = 0.15) -> BoxSlot {
        BoxSlot(
            itemID: id,
            frame: StoreBox3(
                min: center - SIMD3(repeating: half),
                max: center + SIMD3(repeating: half)
            ),
            facing: SIMD3(0, 0, 1)
        )
    }

    // MARK: rayHit

    func testRayHitEntryDistanceAndNormalization() {
        let box = StoreBox3(min: SIMD3(-0.15, -0.15, -2.15), max: SIMD3(0.15, 0.15, -1.85))
        XCTAssertEqual(rayHitOrFail(direction: SIMD3(0, 0, -1), box: box), 1.85, accuracy: 1e-5)
        // Unnormalized direction reports the same DISTANCE, not a parameter
        // in caller units.
        XCTAssertEqual(rayHitOrFail(direction: SIMD3(0, 0, -3), box: box), 1.85, accuracy: 1e-5)
    }

    func testRayHitMissAndDegenerateDirection() {
        let box = StoreBox3(min: SIMD3(0.85, -0.15, -2.15), max: SIMD3(1.15, 0.15, -1.85))
        XCTAssertNil(StorePicking.rayHit(origin: origin, direction: forward, box: box))
        XCTAssertNil(StorePicking.rayHit(origin: origin, direction: .zero, box: box))
    }

    func testRayHitBoxBehindOriginIsNil() {
        let box = StoreBox3(min: SIMD3(-0.15, -0.15, 1.85), max: SIMD3(0.15, 0.15, 2.15))
        XCTAssertNil(StorePicking.rayHit(origin: origin, direction: forward, box: box))
    }

    func testRayHitFromInsideTheBoxIsZero() {
        let box = StoreBox3(min: SIMD3(repeating: -1), max: SIMD3(repeating: 1))
        XCTAssertEqual(rayHitOrFail(direction: forward, box: box), 0)
    }

    func testRayHitZeroSizeBoxNeverCrashes() {
        // min == max makes every slab zero-width; the parallel x/y axes hit
        // the explicit containment branch instead of dividing 0 by 0.
        let onRay = StoreBox3(min: SIMD3(0, 0, -2), max: SIMD3(0, 0, -2))
        XCTAssertEqual(rayHitOrFail(direction: forward, box: onRay), 2, accuracy: 1e-6)
        let offRay = StoreBox3(min: SIMD3(0.5, 0, -2), max: SIMD3(0.5, 0, -2))
        XCTAssertNil(StorePicking.rayHit(origin: origin, direction: forward, box: offRay))
    }

    // MARK: gazePick — direct hits

    func testDirectHitBeatsConeCandidates() {
        // The cone candidate is much closer and well inside 3°, but the ray
        // actually pierces "direct" — precision must never lose to the snap.
        let slots = [
            slot("direct", center: SIMD3(0, 0, -3)),
            slot("coneNear", center: SIMD3(0.04, 0, -1), half: 0.005), // ~2.3° off
        ]
        XCTAssertEqual(StorePicking.gazePick(origin: origin, forward: forward, slots: slots), "direct")
    }

    func testNearHitBeatsFarHitOnTheSameRay() {
        let slots = [
            slot("far", center: SIMD3(0, 0, -3)),
            slot("near", center: SIMD3(0, 0, -1.5)),
        ]
        XCTAssertEqual(StorePicking.gazePick(origin: origin, forward: forward, slots: slots), "near")
    }

    // MARK: gazePick — cone snap

    func testConeSnapPicksTheAngularlyClosestNearMiss() {
        // Neither box is pierced; "wide" is nearer in meters but "tight" is
        // nearer in angle (~0.9° vs ~2.9°), and angle wins the cone pass.
        let slots = [
            slot("wide", center: SIMD3(0.05, 0, -1), half: 0.005),
            slot("tight", center: SIMD3(0.03, 0, -2), half: 0.005),
        ]
        XCTAssertEqual(StorePicking.gazePick(origin: origin, forward: forward, slots: slots), "tight")
    }

    func testConeSnapAngleTieBreaksToTheNearerSlot() {
        // "twice" is exactly 2x "once" component-wise (power-of-two values),
        // so the float cosine computes bit-identically for both — a true
        // angular tie, resolved by center distance.
        let slots = [
            slot("twice", center: SIMD3(0.0625, 0, -2), half: 0.005),
            slot("once", center: SIMD3(0.03125, 0, -1), half: 0.005),
        ]
        XCTAssertEqual(StorePicking.gazePick(origin: origin, forward: forward, slots: slots), "once")
    }

    // MARK: gazePick — range and behind-camera exclusion

    func testBeyondRangeExcludedInBothModes() {
        // Direct: on-ray box whose near face is past pickRange (3.5m).
        let directFar = [slot("direct", center: SIMD3(0, 0, -4))]
        XCTAssertNil(StorePicking.gazePick(origin: origin, forward: forward, slots: directFar))
        // Cone: near-miss whose CENTER is past pickRange.
        let coneFar = [slot("cone", center: SIMD3(0.05, 0, -4), half: 0.005)]
        XCTAssertNil(StorePicking.gazePick(origin: origin, forward: forward, slots: coneFar))
    }

    func testBehindCameraNeverMatches() {
        let slots = [
            slot("behindOnAxis", center: SIMD3(0, 0, 2)),
            slot("behindOffAxis", center: SIMD3(0.04, 0, 1), half: 0.005),
        ]
        XCTAssertNil(StorePicking.gazePick(origin: origin, forward: forward, slots: slots))
    }

    func testRangeBoundaryIsInclusive() {
        // Range checks are <= (documented in StorePicking): a slot exactly AT
        // the boundary still picks, in both modes.
        // Direct: near face exactly at z = -pickRange → hit distance == 3.5.
        let boundary = BoxSlot(
            itemID: "edge",
            frame: StoreBox3(
                min: SIMD3(-0.15, -0.15, -3.7),
                max: SIMD3(0.15, 0.15, -StoreWalkParams.pickRange)
            ),
            facing: SIMD3(0, 0, 1)
        )
        XCTAssertEqual(StorePicking.gazePick(origin: origin, forward: forward, slots: [boundary]), "edge")
        // Cone: 3-4-5 triangle puts the center at EXACTLY distance 5 in
        // float; a 40° cone admits its ~36.9° angle.
        let exact = [slot("hypotenuse", center: SIMD3(3, 0, -4), half: 0.005)]
        XCTAssertEqual(
            StorePicking.gazePick(origin: origin, forward: forward, slots: exact, range: 5, coneDegrees: 40),
            "hypotenuse"
        )
    }

    func testEmptyAndDegenerateInputsReturnNil() {
        XCTAssertNil(StorePicking.gazePick(origin: origin, forward: forward, slots: []))
        XCTAssertNil(StorePicking.gazePick(
            origin: origin, forward: .zero, slots: [slot("any", center: SIMD3(0, 0, -2))]
        ))
    }

    // MARK: helpers

    private func rayHitOrFail(
        direction: SIMD3<Float>,
        box: StoreBox3,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Float {
        guard let t = StorePicking.rayHit(origin: origin, direction: direction, box: box) else {
            XCTFail("expected a hit", file: file, line: line)
            return .nan
        }
        return t
    }
}

// MARK: - Column fan (tvOS pitch-free picking)

extension StorePickingTests {
    private func slot(_ id: String, x: Float, y: Float, z: Float) -> BoxSlot {
        BoxSlot(
            itemID: id,
            frame: StoreBox3(
                min: SIMD3(x - 0.14, y, z),
                max: SIMD3(x + 0.14, y + 0.4, z + 0.05)
            ),
            facing: SIMD3(0, 0, 1)
        )
    }

    /// A two-row column dead ahead: both rows are candidates regardless of
    /// vertical angle, sorted bottom-first, with sane pitches.
    func testFanColumnFindsAllRowsSortedByPitch() {
        let origin = SIMD3<Float>(5, 1.55, 4)
        let slots = [
            slot("top", x: 5, y: 1.5, z: 2),
            slot("bottom", x: 5, y: 0.9, z: 2),
            slot("offside", x: 7, y: 1.5, z: 2), // far outside the cone
        ]
        let fan = StorePicking.fanColumn(origin: origin, yaw: 0, slots: slots, coneDegrees: 5)
        XCTAssertEqual(fan.map(\.itemID), ["bottom", "top"])
        XCTAssertLessThan(fan[0].pitch, 0, "bottom shelf is below eye height")
        XCTAssertGreaterThan(fan[1].pitch, 0, "top shelf is above eye height")
    }

    func testFanColumnExcludesBehindAndBeyondRange() {
        let origin = SIMD3<Float>(5, 1.55, 4)
        let behind = slot("behind", x: 5, y: 1.5, z: 6)
        let far = slot("far", x: 5, y: 1.5, z: -20)
        XCTAssertTrue(StorePicking.fanColumn(
            origin: origin, yaw: 0, slots: [behind, far], coneDegrees: 5
        ).isEmpty)
    }

    /// fanChoice: picks nearest-by-pitch, steps rows with bias, clamps at
    /// the column's ends, and returns nil for an empty column.
    func testFanChoiceNearestSteppingAndClamping() {
        let column = [
            StorePicking.FanCandidate(itemID: "low", pitch: -0.3, distance: 2),
            StorePicking.FanCandidate(itemID: "high", pitch: 0.2, distance: 2),
        ]
        XCTAssertEqual(
            StorePicking.fanChoice(candidates: column, currentPitch: 0.1, rowBias: 0)?.itemID,
            "high"
        )
        XCTAssertEqual(
            StorePicking.fanChoice(candidates: column, currentPitch: 0.1, rowBias: -1)?.itemID,
            "low"
        )
        XCTAssertEqual(
            StorePicking.fanChoice(candidates: column, currentPitch: 0.2, rowBias: 5)?.itemID,
            "high", "bias clamps to the column's top"
        )
        XCTAssertNil(StorePicking.fanChoice(candidates: [], currentPitch: 0, rowBias: 0))
    }
}
