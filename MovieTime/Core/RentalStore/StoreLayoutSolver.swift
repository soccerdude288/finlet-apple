import Foundation
import simd

// Layout solver.
// Pure and deterministic: identical (SectionedCatalog, seed) → byte-identical
// StoreBlueprint. Sections iterate in StoreSection.allCases walk order,
// never dictionary order; the only permitted randomness source is
// SplitMix64(seed:), which nothing draws from (there is no cosmetic jitter) —
// the seed already feeds contentHash so adding jitter later changes no
// call site.
//
// Floor plan (top view; z grows toward the front, yaw 0 faces -Z):
//
//        back wall ─ The Wall (catalog), facing +Z
//   west wall ─ walk start: Kids Corner FRONT-LEFT, run continues to back
//   east wall ─ run continues back → front
//      center ─ double-sided gondola rows (front-most first in walk order,
//               so the serpentine ends beside the catalog run)
//  front wall ─ storefront: door west, then the New Releases run,
//               the returns cart, and the checkout counter in the east
//               corner — all wall-backed so the entry aisle stays ≥1.8 m
//  front zone ─ 2.4 m open entry strip; spawn sits in the aisle facing the
//               first eye-level slot in walk order (the NR wall when present)
//
// Density ladder (bay = 1.8w × 2.2h × 0.5d — the renderer contract):
//
//   tier | entries    | shelf heights (y)        | slots/shelf | per bay
//   S    | ..60       | 0.9, 1.5                 | 2           | 4
//   M    | 61..300    | 0.9, 1.5                 | 2           | 4
//   L    | 301..1200  | 0.4, 1.2, 1.8            | 4           | 12
//   XL   | 1201..     | 0.4, 1.2, 1.8            | 4           | 12
//   ovfA | (overflow) | 0.25, 0.75, 1.25, 1.75   | 5           | 20
//   ovfB | (overflow) | 0.2, 0.6, 1.0, 1.4, 1.8  | 6           | 30
//
// Room growth caps at ~30×18 m. Overflow escalation once capped: lift the
// tier's gondola-row cap first (an S/M store grows extra gondolas before its
// shelves densify), then climb the overflow rungs; only a pathological
// library (> ~3600 titles) grows the room past the cap.
public enum StoreLayoutSolver {

    // MARK: Fixture constants

    static let bayWidth: Float = 1.8
    static let bayHeight: Float = 2.2
    static let bayDepth: Float = 0.5
    static let boxWidth: Float = 0.28
    static let boxHeight: Float = 0.4
    static let boxDepth: Float = 0.05
    /// Gap between neighboring bays along a run.
    static let wallGap: Float = 0.3
    static let pitch: Float = bayWidth + wallGap
    /// Open entry strip at the front; also the back-wall service depth
    /// (0.5 m bay + 1.9 m aisle) — every derived aisle ends up ≥ minAisle.
    static let frontZone: Float = 2.4
    static let backZone: Float = 2.4
    /// Back-wall run keeps this much of both side walls free.
    static let cornerMargin: Float = 1.2
    /// Gondola rows start this far from the side walls: 0.5 m wall bay +
    /// 1.9 m side aisle.
    static let sideAisle: Float = 2.4
    /// Row depth (two 0.5 m bays back-to-back) + 2.0 m aisle.
    static let rowPitch: Float = 3.0
    static let minAisle: Float = 1.8
    static let roomHeight: Float = 3.0
    static let maxWidth: Float = 30
    static let maxDepth: Float = 18
    static let waypointSpacing: Float = 1.2
    /// Bay waypoint sits this far off the bay face — inside every ≥1.8 m
    /// aisle and ≥1.2 m from the wall behind a wall bay.
    static let bayNodeOffset: Float = 0.7
    /// Spawn sits this far off its anchor slot: the aisle centerline for the
    /// narrowest (1.9 m) aisles, clear of the walker's 0.35 m radius.
    static let spawnOffset: Float = 0.95
    static let signOffset: Float = 0.15

    // MARK: Storefront fixtures
    // The front wall, west to east: door gap, the New Releases run, the
    // returns cart, then the checkout counter in the front-east corner —
    // the classic layout: in past the NR wall, out past the register.
    // Everything is wall-backed so the 2.4 m entry strip keeps a ≥1.8 m
    // aisle in front of it (the deepest fixture is 0.55 m).

    static let doorWidth: Float = 2.0
    /// Breathing room between neighboring front-wall fixtures.
    static let fixtureGap: Float = 0.3
    static let checkoutWidth: Float = 2.2
    static let checkoutDepth: Float = 0.55
    static let checkoutHeight: Float = 1.0
    static let cartWidth: Float = 1.2
    static let cartDepth: Float = 0.55
    static let cartHeight: Float = 1.0

    /// New Releases wall shelving: face-out display spacing, top shelf
    /// straddling eye height so the wall anchors spawn alignment.
    static let nrRung = DensityRung(shelfHeights: [0.75, 1.35], slotsPerShelf: 3)
    /// Returns cart bins: two rows of four — capacity must cover
    /// SectionMapping.returnsCap.
    static let cartRung = DensityRung(shelfHeights: [0.32, 0.72], slotsPerShelf: 4)

    /// West edge of the New Releases run (past the corner and the door).
    static var nrRunStartX: Float { cornerMargin + doorWidth + fixtureGap }
    /// West edge of the returns cart (checkout hugs the east corner).
    static func cartMinX(width: Float) -> Float {
        width - cornerMargin - checkoutWidth - fixtureGap - cartWidth
    }
    /// New Releases bays that fit between door and cart at this width.
    static func frontCap(width: Float) -> Int {
        runCount(cartMinX(width: width) - fixtureGap - nrRunStartX)
    }

    // MARK: Density

    struct DensityRung {
        /// Ascending shelf y positions; shelf + boxHeight must stay ≤ bayHeight.
        let shelfHeights: [Float]
        let slotsPerShelf: Int
        var capacity: Int { shelfHeights.count * slotsPerShelf }

        /// Shelves fill eye-line first (|box center − eye| ascending, lower
        /// shelf on ties): every rung has a shelf whose box straddles eye
        /// height, so any non-empty store has an eye-level slot for spawn
        /// alignment — and A-titles get the eye line.
        var fillOrder: [Float] {
            shelfHeights.sorted { a, b in
                let da = abs(a + boxHeight / 2 - StoreWalkParams.eyeHeight)
                let db = abs(b + boxHeight / 2 - StoreWalkParams.eyeHeight)
                return da == db ? a < b : da < db
            }
        }
    }

    static let rungs: [DensityRung] = [
        DensityRung(shelfHeights: [0.9, 1.5], slotsPerShelf: 2),
        DensityRung(shelfHeights: [0.4, 1.2, 1.8], slotsPerShelf: 4),
        DensityRung(shelfHeights: [0.25, 0.75, 1.25, 1.75], slotsPerShelf: 5),
        DensityRung(shelfHeights: [0.2, 0.6, 1.0, 1.4, 1.8], slotsPerShelf: 6),
    ]

    /// Densest rung the planner reaches for before growing the room.
    static let maxPreferredRung = 2

    enum Tier {
        case s, m, l, xl

        static func forCount(_ n: Int) -> Tier {
            if n <= 60 { return .s }
            if n <= 300 { return .m }
            if n <= 1200 { return .l }
            return .xl
        }

        var baseSize: (width: Float, depth: Float) {
            switch self {
            case .s: return (10, 8)
            case .m: return (14, 10)
            case .l: return (22, 14)
            case .xl: return (30, 18)
            }
        }

        /// Preferred gondola-row cap; lifted (before shelves densify) when a
        /// skewed catalog outgrows the tier's walls.
        var rowCap: Int {
            switch self {
            case .s: return 0
            case .m: return 2
            case .l, .xl: return .max
            }
        }

        var rungIndices: [Int] {
            switch self {
            case .s, .m: return [0, 1, 2, 3]
            case .l, .xl: return [1, 2, 3]
            }
        }
    }

    // MARK: Solve

    public static func solve(sectioned: SectionedCatalog, seed: UInt64) -> StoreBlueprint {
        // Walk-order view of the input; dictionary order never escapes.
        let sections: [(section: StoreSection, entries: [CatalogEntry])] =
            StoreSection.allCases.compactMap { section in
                guard let entries = sectioned.placements[section], !entries.isEmpty else {
                    return nil
                }
                return (section, entries)
            }
        let orderedEntries = sections.flatMap(\.entries)
        let contentHash = StableHash.hash(
            combining: [seed] + orderedEntries.map { StableHash.hash($0.id) })

        guard !orderedEntries.isEmpty else {
            return emptyBlueprint(contentHash: contentHash)
        }

        let tier = Tier.forCount(orderedEntries.count)
        let plan = floorPlan(tier: tier, sections: sections)
        let general = generalPositions(plan)
        let backWall = backPositions(plan)
        let frontWall = frontPositions(plan)

        var generalNext = 0
        var backNext = 0
        var frontNext = 0
        var bays: [BayPosition] = []
        var placedSections: [PlacedSection] = []
        var slots: [BoxSlot] = []
        var cartIndex: Int?
        for (section, entries) in sections {
            let rung = rung(for: section, plan: plan)
            let fillShelves = rung.fillOrder
            var mine: [BayPosition] = []
            if section == .returns {
                // The cart is a fixed fixture with SectionMapping-capped
                // contents — it always fits in one "bay".
                assert(entries.count <= rung.capacity, "returns cart overfilled")
                cartIndex = bays.count
                mine = [cartPosition(plan)]
            } else {
                let need = (entries.count + rung.capacity - 1) / rung.capacity
                // The Wall lives on the back wall, New Releases on the
                // front; only pathological catalogs overflow into the tail
                // of the general chain.
                if section == .catalog {
                    while mine.count < need, backNext < backWall.count {
                        mine.append(backWall[backNext])
                        backNext += 1
                    }
                }
                if section == .newReleases {
                    while mine.count < need, frontNext < frontWall.count {
                        mine.append(frontWall[frontNext])
                        frontNext += 1
                    }
                }
                while mine.count < need, generalNext < general.count {
                    mine.append(general[generalNext])
                    generalNext += 1
                }
                assert(mine.count == need, "floor plan under-allocated \(section)")
            }
            let firstBay = bays.count
            bays.append(contentsOf: mine)
            for (i, entry) in entries.enumerated() {
                let bay = mine[i / rung.capacity]
                let within = i % rung.capacity
                slots.append(slot(
                    entry: entry,
                    bay: bay,
                    shelfY: fillShelves[within / rung.slotsPerShelf],
                    lane: within % rung.slotsPerShelf,
                    slotsPerShelf: rung.slotsPerShelf))
            }
            placedSections.append(PlacedSection(
                section: section,
                bayIndices: Array(firstBay..<(firstBay + mine.count)),
                signPosition: signPosition(for: mine[0])))
        }

        // Storefront fixtures: the checkout counter always; the cart too if
        // the Returns section didn't already place it (an empty cart is
        // still a cart). Both are colliders + walk-graph attach points.
        let checkout = checkoutPosition(plan)
        let checkoutIndex = bays.count
        bays.append(checkout)
        let cartBay: BayPosition
        if let cartIndex {
            cartBay = bays[cartIndex]
        } else {
            cartIndex = bays.count
            cartBay = cartPosition(plan)
            bays.append(cartBay)
        }
        let doorBox = StoreBox3(
            min: SIMD3(cornerMargin, 0, plan.depth - wallGap / 2),
            max: SIMD3(cornerMargin + doorWidth, bayHeight, plan.depth))
        let fixtures = [
            PlacedFixture(
                kind: .doorway, box: doorBox,
                facing: SIMD3(0, 0, -1), colliderIndex: nil),
            PlacedFixture(
                kind: .checkoutCounter, box: checkout.box,
                facing: checkout.facing, colliderIndex: checkoutIndex),
            PlacedFixture(
                kind: .returnsCart, box: cartBay.box,
                facing: cartBay.facing, colliderIndex: cartIndex),
        ]

        // Spawn: in the aisle facing the first eye-straddling slot in walk
        // order (New Releases wall when present — the first thing you face
        // walking in the door), so the walker (and the deterministic a11y
        // stepper) reaches a highlight by walking straight.
        let eye = StoreWalkParams.eyeHeight
        let anchor = slots.first { $0.frame.min.y < eye && eye < $0.frame.max.y } ?? slots[0]
        var spawn = anchor.frame.center + anchor.facing * spawnOffset
        spawn.y = eye
        let spawnYaw = atan2(anchor.facing.x, anchor.facing.z)

        let layout = StoreLayout(
            roomBounds: StoreBox3(min: .zero, max: SIMD3(plan.width, roomHeight, plan.depth)),
            colliders: bays.map(\.box),
            slots: slots,
            spawnPosition: spawn,
            spawnYaw: spawnYaw)
        return StoreBlueprint(
            layout: layout,
            sections: placedSections,
            fixtures: fixtures,
            walkGraph: walkGraph(plan: plan, bays: bays),
            contentHash: contentHash)
    }

    /// Per-section shelving density: display rungs for the feature
    /// fixtures, the floor plan's rung for the aisles.
    private static func rung(for section: StoreSection, plan: FloorPlan) -> DensityRung {
        switch section {
        case .newReleases: return nrRung
        case .returns: return cartRung
        default: return plan.rung
        }
    }

    // MARK: Floor-plan sizing

    private struct FloorPlan {
        var width: Float
        var depth: Float
        var rows: Int
        var wallCap: Int
        var rowCapPerSide: Int
        var backCap: Int
        var frontCap: Int
        var rung: DensityRung
    }

    /// Bays that fit along a run of the given free length.
    private static func runCount(_ length: Float) -> Int {
        max(0, Int(((length + wallGap + 0.001) / pitch).rounded(.down)))
    }

    /// Gondola rows that fit between the back and front zones.
    private static func maxRows(depth: Float) -> Int {
        let free = depth - backZone - frontZone - 2 * bayDepth
        guard free >= -0.001 else { return 0 }
        return Int(((free + 0.001) / rowPitch).rounded(.down)) + 1
    }

    /// Bays each pool must provide. Returns is absent — the cart is a fixed
    /// fixture, and SectionMapping caps its entries at the cart's capacity.
    private static func bayNeeds(
        sections: [(section: StoreSection, entries: [CatalogEntry])],
        rung: DensityRung
    ) -> (catalog: Int, newReleases: Int, other: Int) {
        var catalog = 0
        var newReleases = 0
        var other = 0
        for (section, entries) in sections {
            switch section {
            case .returns:
                continue
            case .newReleases:
                newReleases += (entries.count + nrRung.capacity - 1) / nrRung.capacity
            case .catalog:
                catalog += (entries.count + rung.capacity - 1) / rung.capacity
            default:
                other += (entries.count + rung.capacity - 1) / rung.capacity
            }
        }
        return (catalog, newReleases, other)
    }

    /// Deterministic candidate dims from the tier's base to the cap,
    /// alternating growth so the room keeps a store-ish aspect.
    private static func dimsSchedule(tier: Tier) -> [(width: Float, depth: Float)] {
        var width = tier.baseSize.width
        var depth = tier.baseSize.depth
        var out: [(width: Float, depth: Float)] = [(width, depth)]
        while width < maxWidth - 0.01 || depth < maxDepth - 0.01 {
            if depth < maxDepth - 0.01, depth <= width * 0.62 || width >= maxWidth - 0.01 {
                depth = min(depth + pitch, maxDepth)
            } else {
                width = min(width + pitch, maxWidth)
            }
            out.append((width, depth))
        }
        return out
    }

    private static func tryFit(
        width: Float,
        depth: Float,
        rowStageCap: Int,
        needs: (catalog: Int, newReleases: Int, other: Int),
        rung: DensityRung
    ) -> FloorPlan? {
        let wallCap = runCount(depth - frontZone - backZone)
        let backCap = runCount(width - 2 * cornerMargin)
        let front = frontCap(width: width)
        let rowSide = runCount(width - 2 * sideAisle)
        // The Wall is ALWAYS the back wall: width must grow until the whole
        // catalog fits there; only a width already at the cap may spill
        // catalog bays into the general chain.
        if needs.catalog > backCap, width < maxWidth - 0.01 { return nil }
        // Same rule for New Releases on the front wall. (At maxWidth the
        // front run holds 60 face-out slots — more than the SectionMapping
        // cap — so the overflow term below is a formality.)
        if needs.newReleases > front, width < maxWidth - 0.01 { return nil }
        let catalogOverflow = max(0, needs.catalog - backCap)
        let nrOverflow = max(0, needs.newReleases - front)
        let generalNeed = needs.other + catalogOverflow + nrOverflow
        let deficit = generalNeed - 2 * wallCap
        let rows: Int
        if deficit <= 0 || rowSide == 0 {
            rows = 0
        } else {
            rows = min(
                (deficit + 2 * rowSide - 1) / (2 * rowSide),
                rowStageCap,
                maxRows(depth: depth))
        }
        guard 2 * wallCap + rows * 2 * rowSide >= generalNeed else { return nil }
        return FloorPlan(
            width: width, depth: depth, rows: rows,
            wallCap: wallCap, rowCapPerSide: rowSide, backCap: backCap,
            frontCap: front, rung: rung)
    }

    private static func floorPlan(
        tier: Tier,
        sections: [(section: StoreSection, entries: [CatalogEntry])]
    ) -> FloorPlan {
        let schedule = dimsSchedule(tier: tier)
        let rowStages = tier.rowCap == .max ? [Int.max] : [tier.rowCap, Int.max]
        // Fill a room before growing it: at each size, try the sparsest rung
        // first and densify up to `maxPreferredRung`. The old order grew the
        // room all the way to its cap before adding a shelf, so a 180-title
        // library became a 27 m hall of two-by-two bays — bare shelving and
        // empty floor. The densest rung stays a last resort because its
        // boxes touch the board above.
        for stageCap in rowStages {
            for dims in schedule {
                for rungIndex in tier.rungIndices where rungIndex <= maxPreferredRung {
                    let rung = rungs[rungIndex]
                    if let plan = tryFit(
                        width: dims.width, depth: dims.depth,
                        rowStageCap: stageCap,
                        needs: bayNeeds(sections: sections, rung: rung), rung: rung) {
                        return plan
                    }
                }
            }
        }
        for rungIndex in tier.rungIndices where rungIndex > maxPreferredRung {
            let rung = rungs[rungIndex]
            let needs = bayNeeds(sections: sections, rung: rung)
            for stageCap in rowStages {
                for dims in schedule {
                    if let plan = tryFit(
                        width: dims.width, depth: dims.depth,
                        rowStageCap: stageCap, needs: needs, rung: rung) {
                        return plan
                    }
                }
            }
        }
        // Pathological overflow (> ~3600 titles): max density, uncapped depth.
        let rung = rungs[tier.rungIndices.last!]
        let needs = bayNeeds(sections: sections, rung: rung)
        var depth = maxDepth
        while true {
            depth += rowPitch
            if let plan = tryFit(
                width: maxWidth, depth: depth,
                rowStageCap: .max, needs: needs, rung: rung) {
                return plan
            }
        }
    }

    // MARK: Bay positions

    private struct BayPosition {
        var box: StoreBox3
        /// Unit ±X/±Z normal of the shelf face.
        var facing: SIMD3<Float>
        /// Walk direction along the run — slot order follows it.
        var lateral: SIMD3<Float>
    }

    /// The serpentine general chain, in walk order: west wall front → back
    /// (Kids Corner is always the front-left cluster), east wall back →
    /// front, then gondola rows front-most first (+Z face west → east, −Z
    /// face east → west). Sections consume it contiguously.
    private static func generalPositions(_ plan: FloorPlan) -> [BayPosition] {
        var out: [BayPosition] = []
        for i in 0..<plan.wallCap {
            let zMax = plan.depth - frontZone - Float(i) * pitch
            out.append(BayPosition(
                box: StoreBox3(
                    min: SIMD3(0, 0, zMax - bayWidth),
                    max: SIMD3(bayDepth, bayHeight, zMax)),
                facing: SIMD3(1, 0, 0),
                lateral: SIMD3(0, 0, -1)))
        }
        for i in 0..<plan.wallCap {
            let zMin = backZone + Float(i) * pitch
            out.append(BayPosition(
                box: StoreBox3(
                    min: SIMD3(plan.width - bayDepth, 0, zMin),
                    max: SIMD3(plan.width, bayHeight, zMin + bayWidth)),
                facing: SIMD3(-1, 0, 0),
                lateral: SIMD3(0, 0, 1)))
        }
        for row in stride(from: plan.rows - 1, through: 0, by: -1) {
            let zBack = backZone + Float(row) * rowPitch
            for j in 0..<plan.rowCapPerSide {
                let x0 = sideAisle + Float(j) * pitch
                out.append(BayPosition(
                    box: StoreBox3(
                        min: SIMD3(x0, 0, zBack + bayDepth),
                        max: SIMD3(x0 + bayWidth, bayHeight, zBack + 2 * bayDepth)),
                    facing: SIMD3(0, 0, 1),
                    lateral: SIMD3(1, 0, 0)))
            }
            for j in stride(from: plan.rowCapPerSide - 1, through: 0, by: -1) {
                let x0 = sideAisle + Float(j) * pitch
                out.append(BayPosition(
                    box: StoreBox3(
                        min: SIMD3(x0, 0, zBack),
                        max: SIMD3(x0 + bayWidth, bayHeight, zBack + bayDepth)),
                    facing: SIMD3(0, 0, -1),
                    lateral: SIMD3(-1, 0, 0)))
            }
        }
        return out
    }

    /// The Wall: back-wall run, west → east.
    private static func backPositions(_ plan: FloorPlan) -> [BayPosition] {
        (0..<plan.backCap).map { j in
            let x0 = cornerMargin + Float(j) * pitch
            return BayPosition(
                box: StoreBox3(
                    min: SIMD3(x0, 0, 0),
                    max: SIMD3(x0 + bayWidth, bayHeight, bayDepth)),
                facing: SIMD3(0, 0, 1),
                lateral: SIMD3(1, 0, 0))
        }
    }

    /// New Releases: front-wall run between the door and the returns cart,
    /// west → east — the newest title sits nearest the door.
    private static func frontPositions(_ plan: FloorPlan) -> [BayPosition] {
        (0..<plan.frontCap).map { j in
            let x0 = nrRunStartX + Float(j) * pitch
            return BayPosition(
                box: StoreBox3(
                    min: SIMD3(x0, 0, plan.depth - bayDepth),
                    max: SIMD3(x0 + bayWidth, bayHeight, plan.depth)),
                facing: SIMD3(0, 0, -1),
                lateral: SIMD3(1, 0, 0))
        }
    }

    /// The returns cart, wall-backed between the NR run and checkout.
    private static func cartPosition(_ plan: FloorPlan) -> BayPosition {
        let x0 = cartMinX(width: plan.width)
        return BayPosition(
            box: StoreBox3(
                min: SIMD3(x0, 0, plan.depth - cartDepth),
                max: SIMD3(x0 + cartWidth, cartHeight, plan.depth)),
            facing: SIMD3(0, 0, -1),
            lateral: SIMD3(1, 0, 0))
    }

    /// The checkout counter in the front-east corner.
    private static func checkoutPosition(_ plan: FloorPlan) -> BayPosition {
        let x0 = plan.width - cornerMargin - checkoutWidth
        return BayPosition(
            box: StoreBox3(
                min: SIMD3(x0, 0, plan.depth - checkoutDepth),
                max: SIMD3(x0 + checkoutWidth, checkoutHeight, plan.depth)),
            facing: SIMD3(0, 0, -1),
            lateral: SIMD3(1, 0, 0))
    }

    // MARK: Slots & signage

    private static func slot(
        entry: CatalogEntry,
        bay: BayPosition,
        shelfY: Float,
        lane: Int,
        slotsPerShelf: Int
    ) -> BoxSlot {
        // Lane spacing and face offset come from the bay's own dims, so the
        // cart and NR display units shelve with the same math as the aisles.
        let unitWidth = abs(simd_dot(bay.box.size, bay.lateral))
        let unitDepth = abs(simd_dot(bay.box.size, bay.facing))
        let along = (Float(lane) + 0.5) * unitWidth / Float(slotsPerShelf)
        var center = bay.box.center
            + bay.facing * (unitDepth / 2 + boxDepth / 2)
            + bay.lateral * (along - unitWidth / 2)
        center.y = shelfY + boxHeight / 2
        let half = simd_abs(bay.facing) * (boxDepth / 2)
            + simd_abs(bay.lateral) * (boxWidth / 2)
            + SIMD3<Float>(0, boxHeight / 2, 0)
        return BoxSlot(
            itemID: entry.id,
            frame: StoreBox3(min: center - half, max: center + half),
            facing: bay.facing)
    }

    private static func signPosition(for bay: BayPosition) -> SIMD3<Float> {
        let unitDepth = abs(simd_dot(bay.box.size, bay.facing))
        var position = bay.box.center + bay.facing * (unitDepth / 2 + signOffset)
        position.y = bayHeight
        return position
    }

    // MARK: Walk graph

    /// Aisle centerlines: one vertical aisle inside each side wall, one
    /// horizontal corridor along the back aisle, between each gondola pair,
    /// and along the front zone. Node order is fixed by construction order
    /// (west aisle front → back, corridors back → front each west → east,
    /// east aisle back → front, then bay nodes in bay walk order); junctions
    /// dedupe by quantized position, so iteration never touches dictionary
    /// order.
    private static func walkGraph(plan: FloorPlan, bays: [BayPosition]) -> WalkGraph {
        var builder = GraphBuilder()
        let y = StoreWalkParams.eyeHeight
        let westX = bayDepth + (sideAisle - bayDepth) / 2
        let eastX = plan.width - westX
        var corridorZs: [Float] = [bayDepth + (backZone - bayDepth) / 2]
        for row in 0..<max(0, plan.rows - 1) {
            corridorZs.append(backZone + Float(row) * rowPitch + 2 * bayDepth + 1.0)
        }
        corridorZs.append(plan.depth - frontZone / 2)

        builder.polyline(corridorZs.reversed().map { SIMD3(westX, y, $0) })
        for z in corridorZs {
            builder.polyline([SIMD3(westX, y, z), SIMD3(eastX, y, z)])
        }
        builder.polyline(corridorZs.map { SIMD3(eastX, y, $0) })

        let aisleNodeCount = builder.nodes.count
        for bay in bays {
            var point = bay.box.center + bay.facing * (bayDepth / 2 + bayNodeOffset)
            point.y = y
            builder.attach(point, toNearestOf: aisleNodeCount)
        }
        return WalkGraph(nodes: builder.nodes, edges: builder.edges)
    }

    private struct GraphBuilder {
        var nodes: [SIMD3<Float>] = []
        var edges: [WalkEdge] = []
        // Lookup only — insertion order (the nodes array) is the output order.
        private var index: [Key: Int] = [:]

        private struct Key: Hashable {
            let x: Int
            let z: Int
        }

        private mutating func node(_ point: SIMD3<Float>) -> Int {
            let key = Key(x: Int((point.x * 1000).rounded()), z: Int((point.z * 1000).rounded()))
            if let existing = index[key] { return existing }
            nodes.append(point)
            index[key] = nodes.count - 1
            return nodes.count - 1
        }

        /// Chains the anchor points, subdividing each segment to keep
        /// consecutive waypoints ≤ waypointSpacing apart.
        mutating func polyline(_ points: [SIMD3<Float>]) {
            guard var previous = points.first.map({ node($0) }) else { return }
            for i in 1..<points.count {
                let a = points[i - 1]
                let b = points[i]
                let steps = max(1, Int((simd_length(b - a) / waypointSpacing).rounded(.up)))
                for step in 1...steps {
                    let next = node(a + (b - a) * (Float(step) / Float(steps)))
                    if next != previous { edges.append(WalkEdge(a: previous, b: next)) }
                    previous = next
                }
            }
        }

        /// Bay node → nearest aisle node (ties keep the lowest index).
        mutating func attach(_ point: SIMD3<Float>, toNearestOf count: Int) {
            let added = node(point)
            var best = 0
            var bestDistance = Float.greatestFiniteMagnitude
            for i in 0..<count {
                let distance = simd_length_squared(nodes[i] - point)
                if distance < bestDistance {
                    best = i
                    bestDistance = distance
                }
            }
            if added != best { edges.append(WalkEdge(a: added, b: best)) }
        }
    }

    // MARK: Empty store

    /// Degenerate but valid: a small empty room the walker can stand in.
    private static func emptyBlueprint(contentHash: UInt64) -> StoreBlueprint {
        let plan = FloorPlan(
            width: 6, depth: 5, rows: 0,
            wallCap: 0, rowCapPerSide: 0, backCap: 0, frontCap: 0, rung: rungs[0])
        let layout = StoreLayout(
            roomBounds: StoreBox3(min: .zero, max: SIMD3(plan.width, roomHeight, plan.depth)),
            colliders: [],
            slots: [],
            spawnPosition: SIMD3(plan.width / 2, StoreWalkParams.eyeHeight, plan.depth - frontZone / 2),
            spawnYaw: 0)
        return StoreBlueprint(
            layout: layout,
            sections: [],
            walkGraph: walkGraph(plan: plan, bays: []),
            contentHash: contentHash)
    }
}
