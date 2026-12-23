import simd

// Gray-box store: one room, three shelf bays, twelve boxes. Hardcoded. The
// real store comes from StoreLayoutSolver, which emits the same StoreLayout
// shape; tests still use this one because it is small and fixed.

extension StoreLayout {
    /// A 10×6 m room with three bays against the north wall. Fills up to 12
    /// slots from `itemIDs` (fewer items → fewer boxes, same room).
    public static func p1GrayBox(itemIDs: [String]) -> StoreLayout {
        let room = StoreBox3(min: SIMD3(0, 0, 0), max: SIMD3(10, 3, 6))

        // Three bays along z = 0, gap between them, standing on the floor.
        let bayWidth: Float = 1.8
        let bayHeight: Float = 2.2
        let bayDepth: Float = 0.5
        let gap: Float = 1.0
        let totalWidth = bayWidth * 3 + gap * 2
        let firstX = (room.size.x - totalWidth) / 2
        let bays: [StoreBox3] = (0..<3).map { i in
            let x = firstX + Float(i) * (bayWidth + gap)
            return StoreBox3(
                min: SIMD3(x, 0, 0),
                max: SIMD3(x + bayWidth, bayHeight, bayDepth)
            )
        }

        // Two shelf rows per bay, two face-out boxes per row. Boxes sit just
        // proud of the bay front so the cover face never z-fights the bay.
        let boxWidth: Float = 0.28
        let boxHeight: Float = 0.4
        let boxDepth: Float = 0.05
        let shelfHeights: [Float] = [0.9, 1.5]
        var slots: [BoxSlot] = []
        var remaining = itemIDs[...]
        outer: for bay in bays {
            for shelfY in shelfHeights {
                for lane in 0..<2 {
                    guard let itemID = remaining.popFirst() else { break outer }
                    let laneX = bay.min.x + bayWidth * (lane == 0 ? 0.28 : 0.72)
                    slots.append(BoxSlot(
                        itemID: itemID,
                        frame: StoreBox3(
                            min: SIMD3(laneX - boxWidth / 2, shelfY, bay.max.z),
                            max: SIMD3(laneX + boxWidth / 2, shelfY + boxHeight, bay.max.z + boxDepth)
                        ),
                        facing: SIMD3(0, 0, 1)
                    ))
                }
            }
        }

        // Spawn facing the bays (yaw 0 faces -Z, toward z = 0), laterally
        // aligned with an eye-height box: the gaze ray is horizontal, so a
        // walk-in visitor (and the deterministic a11y/UI-test walker, which
        // can only step and 23°-turn) must be able to reach a highlight by
        // walking straight forward.
        let eyeLevelSlot = slots.first {
            $0.frame.min.y < StoreWalkParams.eyeHeight
                && StoreWalkParams.eyeHeight < $0.frame.max.y
        }
        return StoreLayout(
            roomBounds: room,
            colliders: bays,
            slots: slots,
            spawnPosition: SIMD3(
                eyeLevelSlot?.frame.center.x ?? room.size.x / 2,
                StoreWalkParams.eyeHeight,
                4.5
            ),
            spawnYaw: 0
        )
    }
}
