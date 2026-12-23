import XCTest
import simd
@testable import MovieTime

// Solver determinism + geometric invariants. Everything here is
// deterministic by construction: fixed synthetic catalogs, fixed seeds,
// no Date(), no unseeded randomness.
final class StoreLayoutTests: XCTestCase {

    // MARK: Fixtures

    private func makeEntry(_ i: Int) -> CatalogEntry {
        CatalogEntry(
            id: String(format: "item-%04d", i),
            title: "Movie \(i)",
            sortTitle: String(format: "MOVIE %04d", i),
            genres: [],
            ratingRank: nil,
            premiereYear: 1990 + (i % 20),
            isFavorite: false,
            blurHash: nil,
            primaryImageTag: nil)
    }

    /// Deterministic family-library skew: kids, action, comedy, drama, and
    /// the catalog wall are double-weighted; entries cycle through the
    /// pattern so sections stay unequal (like a real library) with no
    /// randomness. Entry arrays are already in "final shelf order" per the
    /// SectionedCatalog contract; the solver must preserve exactly that order.
    private let sectionPattern: [StoreSection] = [
        .kids, .kids, .action, .action, .comedy, .comedy, .horror, .sciFiFantasy,
        .thriller, .romance, .drama, .drama, .documentary, .classics, .catalog, .catalog,
    ]

    private func makeCatalog(_ n: Int) -> SectionedCatalog {
        var placements: [StoreSection: [CatalogEntry]] = [:]
        for i in 0..<n {
            placements[sectionPattern[i % sectionPattern.count], default: []]
                .append(makeEntry(i))
        }
        return SectionedCatalog(placements: placements, merged: [:])
    }

    /// The solver's contractual input order: allCases walk order, then the
    /// section's array order.
    private func walkOrderedIDs(_ catalog: SectionedCatalog) -> [String] {
        StoreSection.allCases.flatMap { (catalog.placements[$0] ?? []).map(\.id) }
    }

    // MARK: Pure checkers

    private func strictlyOverlaps(_ a: StoreBox3, _ b: StoreBox3) -> Bool {
        a.min.x < b.max.x && b.min.x < a.max.x
            && a.min.y < b.max.y && b.min.y < a.max.y
            && a.min.z < b.max.z && b.min.z < a.max.z
    }

    private func isInside(_ box: StoreBox3, room: StoreBox3, epsilon: Float = 1e-4) -> Bool {
        box.min.x >= room.min.x - epsilon && box.max.x <= room.max.x + epsilon
            && box.min.y >= room.min.y - epsilon && box.max.y <= room.max.y + epsilon
            && box.min.z >= room.min.z - epsilon && box.max.z <= room.max.z + epsilon
    }

    private func rayHits(_ box: StoreBox3, origin: SIMD3<Float>, direction: SIMD3<Float>) -> Bool {
        var tMin: Float = 0
        var tMax: Float = 1000
        for axis in 0..<3 {
            let o = origin[axis]
            let d = direction[axis]
            if abs(d) < 1e-6 {
                if o < box.min[axis] || o > box.max[axis] { return false }
            } else {
                let t1 = (box.min[axis] - o) / d
                let t2 = (box.max[axis] - o) / d
                tMin = max(tMin, min(t1, t2))
                tMax = min(tMax, max(t1, t2))
            }
        }
        return tMin <= tMax
    }

    private func isConnected(_ graph: WalkGraph) -> Bool {
        guard !graph.nodes.isEmpty else { return false }
        var adjacency = [[Int]](repeating: [], count: graph.nodes.count)
        for edge in graph.edges {
            adjacency[edge.a].append(edge.b)
            adjacency[edge.b].append(edge.a)
        }
        var seen = [Bool](repeating: false, count: graph.nodes.count)
        var queue = [0]
        seen[0] = true
        var head = 0
        while head < queue.count {
            let n = queue[head]
            head += 1
            for m in adjacency[n] where !seen[m] {
                seen[m] = true
                queue.append(m)
            }
        }
        return !seen.contains(false)
    }

    /// Per-collider facing, recovered from a slot proud of the bay face
    /// (every emitted bay holds at least one slot).
    private func bayFacings(_ layout: StoreLayout) -> [SIMD3<Float>?] {
        var facings: [SIMD3<Float>?] = Array(repeating: nil, count: layout.colliders.count)
        for slot in layout.slots {
            let probe = slot.frame.center
                - slot.facing * (StoreLayoutSolver.boxDepth / 2 + StoreLayoutSolver.bayDepth / 2)
            for (i, bay) in layout.colliders.enumerated() where bay.contains(probe) {
                facings[i] = slot.facing
                break
            }
        }
        return facings
    }

    // MARK: Seeded utilities

    func testSplitMix64ReferenceVectors() {
        // Vigna's reference implementation, seed 0.
        var rng = SplitMix64(seed: 0)
        XCTAssertEqual(rng.next(), 0xe220_a839_7b1d_cdaf)
        XCTAssertEqual(rng.next(), 0x6e78_9e6a_a1b9_65f4)
        XCTAssertEqual(rng.next(), 0x06c4_5d18_8009_454f)

        var a = SplitMix64(seed: 1234)
        var b = SplitMix64(seed: 1234)
        XCTAssertEqual((0..<10).map { _ in a.next() }, (0..<10).map { _ in b.next() })

        var c = SplitMix64(seed: 1235)
        var d = SplitMix64(seed: 1234)
        XCTAssertNotEqual(c.next(), d.next())
    }

    func testStableHashFNV1aReferenceVectors() {
        XCTAssertEqual(StableHash.hash(""), 0xcbf2_9ce4_8422_2325)
        XCTAssertEqual(StableHash.hash("a"), 0xaf63_dc4c_8601_ec8c)
        XCTAssertEqual(StableHash.hash("hello"), 0xa430_d846_80aa_bd0b)
    }

    func testStableHashCombiningIsOrderSensitive() {
        XCTAssertEqual(StableHash.hash(combining: []), StableHash.hash(""))
        XCTAssertEqual(StableHash.hash(combining: [1, 2]), StableHash.hash(combining: [1, 2]))
        XCTAssertNotEqual(StableHash.hash(combining: [1, 2]), StableHash.hash(combining: [2, 1]))
        XCTAssertNotEqual(StableHash.hash(combining: [1]), StableHash.hash(combining: [1, 0]))
    }

    // MARK: Determinism

    func testSolveIsDeterministic() {
        let catalog = makeCatalog(137)
        let first = StoreLayoutSolver.solve(sectioned: catalog, seed: 42)
        let second = StoreLayoutSolver.solve(sectioned: catalog, seed: 42)
        XCTAssertEqual(first, second)
    }

    func testSolveIgnoresDictionaryInsertionOrder() {
        // Same placements built with opposite insertion histories: any leak
        // of Dictionary iteration order into the output would diverge here.
        let forward = makeCatalog(137).placements
        var reversed: [StoreSection: [CatalogEntry]] = [:]
        for section in StoreSection.allCases.reversed() {
            reversed[section] = forward[section]
        }
        let a = StoreLayoutSolver.solve(
            sectioned: SectionedCatalog(placements: forward, merged: [:]), seed: 7)
        let b = StoreLayoutSolver.solve(
            sectioned: SectionedCatalog(placements: reversed, merged: [:]), seed: 7)
        XCTAssertEqual(a, b)
    }

    func testSeedOnlyAffectsContentHash() {
        // There is no cosmetic jitter: different seeds must change the hash
        // and nothing else.
        let catalog = makeCatalog(60)
        let a = StoreLayoutSolver.solve(sectioned: catalog, seed: 1)
        let b = StoreLayoutSolver.solve(sectioned: catalog, seed: 2)
        XCTAssertNotEqual(a.contentHash, b.contentHash)
        XCTAssertEqual(a.layout, b.layout)
        XCTAssertEqual(a.sections, b.sections)
        XCTAssertEqual(a.walkGraph, b.walkGraph)
    }

    func testContentHashFormula() {
        let catalog = makeCatalog(12)
        let seed: UInt64 = 99
        let blueprint = StoreLayoutSolver.solve(sectioned: catalog, seed: seed)
        let expected = StableHash.hash(
            combining: [seed] + walkOrderedIDs(catalog).map { StableHash.hash($0) })
        XCTAssertEqual(blueprint.contentHash, expected)
    }

    // MARK: Scaling invariants

    private let scalingCounts = [0, 1, 12, 60, 61, 137, 400, 1200, 3000]

    func testEveryEntryGetsExactlyOneSlotInWalkOrder() {
        for n in scalingCounts {
            let catalog = makeCatalog(n)
            let blueprint = StoreLayoutSolver.solve(sectioned: catalog, seed: 5)
            XCTAssertEqual(
                blueprint.layout.slots.map(\.itemID), walkOrderedIDs(catalog),
                "n=\(n): slot order must equal walk-ordered input")
        }
    }

    func testNoBayOverlapsAndEverythingInsideRoom() {
        for n in scalingCounts {
            let layout = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5).layout
            let bays = layout.colliders
            for i in 0..<bays.count {
                XCTAssertTrue(
                    isInside(bays[i], room: layout.roomBounds),
                    "n=\(n): bay \(i) outside room")
                for j in (i + 1)..<bays.count {
                    XCTAssertFalse(
                        strictlyOverlaps(bays[i], bays[j]),
                        "n=\(n): bays \(i) and \(j) overlap")
                }
            }
            for slot in layout.slots {
                XCTAssertTrue(
                    isInside(slot.frame, room: layout.roomBounds),
                    "n=\(n): slot \(slot.itemID) outside room")
            }
        }
    }

    func testFacingBayFrontsKeepTheAisleFloor() {
        for n in scalingCounts where n > 0 {
            let blueprint = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5)
            let layout = blueprint.layout
            let fixtureIndices = Set(blueprint.fixtures.compactMap(\.colliderIndex))
            let facings = bayFacings(layout)
            let bays = layout.colliders
            for i in 0..<bays.count {
                guard let fi = facings[i] else {
                    // Fixture colliders (checkout, an empty cart) hold no
                    // slots; every true bay must have one.
                    XCTAssertTrue(
                        fixtureIndices.contains(i),
                        "n=\(n): bay \(i) has no slot to recover facing from")
                    continue
                }
                for j in (i + 1)..<bays.count {
                    guard let fj = facings[j], simd_length(fi + fj) < 1e-4 else { continue }
                    // Opposite facings: measure the front-to-front gap along
                    // the facing axis when the bays overlap laterally.
                    let axis = abs(fi.x) > 0.5 ? 0 : 2
                    let lateral = axis == 0 ? 2 : 0
                    let lateralOverlap = bays[i].min[lateral] < bays[j].max[lateral]
                        && bays[j].min[lateral] < bays[i].max[lateral]
                    guard lateralOverlap else { continue }
                    let frontI = fi[axis] > 0 ? bays[i].max[axis] : bays[i].min[axis]
                    let frontJ = fj[axis] > 0 ? bays[j].max[axis] : bays[j].min[axis]
                    let gap = fi[axis] > 0 ? frontJ - frontI : frontI - frontJ
                    guard gap > 0 else { continue }  // back-to-back, not facing
                    XCTAssertGreaterThanOrEqual(
                        gap, StoreLayoutSolver.minAisle - 1e-3,
                        "n=\(n): aisle between bays \(i) and \(j) too narrow")
                }
            }
        }
    }

    func testSpawnIsInsideRoomAlignedWithAnEyeLevelSlot() {
        let eye = StoreWalkParams.eyeHeight
        for n in scalingCounts where n > 0 {
            let layout = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5).layout
            let spawn = layout.spawnPosition
            XCTAssertTrue(layout.roomBounds.contains(spawn), "n=\(n): spawn outside room")
            for collider in layout.colliders {
                XCTAssertFalse(collider.contains(spawn), "n=\(n): spawn inside a bay")
            }
            // The straight-walk invariant: the horizontal gaze ray from spawn
            // must reach a slot that straddles eye height.
            let forward = SIMD3<Float>(-sin(layout.spawnYaw), 0, -cos(layout.spawnYaw))
            let aligned = layout.slots.contains { slot in
                slot.frame.min.y < eye && eye < slot.frame.max.y
                    && rayHits(slot.frame, origin: spawn, direction: forward)
            }
            XCTAssertTrue(aligned, "n=\(n): no eye-level slot on the spawn gaze ray")
        }
    }

    func testWalkGraphIsConnected() {
        for n in scalingCounts where n > 0 {
            let graph = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5).walkGraph
            for edge in graph.edges {
                XCTAssertTrue(edge.a >= 0 && edge.a < graph.nodes.count)
                XCTAssertTrue(edge.b >= 0 && edge.b < graph.nodes.count)
            }
            XCTAssertTrue(isConnected(graph), "n=\(n): walk graph not connected")
        }
    }

    func testBayCountIsMonotoneOverEntryCount() {
        var previous = -1
        for n in scalingCounts {
            let count = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5)
                .layout.colliders.count
            XCTAssertGreaterThanOrEqual(count, previous, "n=\(n): bay count regressed")
            previous = count
        }
    }

    /// The planner fills a room before growing it: a mid-size family
    /// library shelves densely in a room under the size cap, rather than
    /// spreading two-by-two bays across the largest hall (the pre-2026-10
    /// order produced a 27 m store of bare shelving for ~180 titles).
    func testMidSizeLibraryDensifiesBeforeGrowingTheRoom() {
        let layout = StoreLayoutSolver.solve(sectioned: makeCatalog(180), seed: 5).layout
        let room = layout.roomBounds.size
        print("n=180 room \(room.x) x \(room.z) m, \(layout.colliders.count) colliders")
        XCTAssertLessThan(room.x, StoreLayoutSolver.maxWidth - 0.01, "room grew to the width cap")
        XCTAssertLessThan(room.z, StoreLayoutSolver.maxDepth - 0.01, "room grew to the depth cap")
        let shelfHeights = Set(layout.slots.map { ($0.frame.min.y * 100).rounded() })
        XCTAssertGreaterThanOrEqual(shelfHeights.count, 3, "still on the sparse two-shelf rung")
    }

    // MARK: Sections

    func testPlacedSectionsPartitionTheBays() {
        for n in [12, 137, 1200] {
            let blueprint = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5)
            var claimed = Set<Int>()
            for placed in blueprint.sections {
                XCTAssertFalse(placed.bayIndices.isEmpty)
                for index in placed.bayIndices {
                    XCTAssertTrue(claimed.insert(index).inserted, "bay \(index) claimed twice")
                }
                // Sign hangs at the top of the first bay, proud of its face.
                let first = blueprint.layout.colliders[placed.bayIndices[0]]
                XCTAssertEqual(placed.signPosition.y, StoreLayoutSolver.bayHeight, accuracy: 1e-4)
                XCTAssertLessThan(
                    simd_length(placed.signPosition - SIMD3(
                        first.center.x, StoreLayoutSolver.bayHeight, first.center.z)),
                    1.0)
            }
            // Sections plus the storefront fixtures account for every
            // collider (the cart may be claimed by both — Returns' bay IS
            // the cart fixture).
            let fixtureIndices = Set(blueprint.fixtures.compactMap(\.colliderIndex))
            XCTAssertEqual(
                claimed.union(fixtureIndices), Set(0..<blueprint.layout.colliders.count))
            // Walk order matches the taxonomy order.
            let order = blueprint.sections.map(\.section)
            XCTAssertEqual(order, StoreSection.allCases.filter(order.contains))
        }
    }

    func testKidsCornerFrontLeftAndCatalogOnBackWall() {
        for n in [60, 400, 1200] {
            let blueprint = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5)
            let room = blueprint.layout.roomBounds
            let kids = blueprint.sections.first { $0.section == .kids }
            let firstKidsBay = blueprint.layout.colliders[kids!.bayIndices[0]]
            XCTAssertEqual(firstKidsBay.min.x, 0, accuracy: 1e-4, "kids not on the west wall")
            XCTAssertGreaterThan(
                firstKidsBay.center.z, room.max.z / 2,
                "kids cluster not in the front half")
            let catalog = blueprint.sections.first { $0.section == .catalog }
            for index in catalog!.bayIndices {
                XCTAssertEqual(
                    blueprint.layout.colliders[index].min.z, 0, accuracy: 1e-4,
                    "catalog bay off the back wall")
            }
        }
    }

    // MARK: Storefront fixtures & feature shelves

    /// A catalog with all three feature shelves stocked plus regular aisles.
    private func makeFeatureCatalog(_ n: Int) -> SectionedCatalog {
        var catalog = makeCatalog(n)
        catalog.placements[.newReleases] = (0..<10).map { makeEntry(10_000 + $0) }
        catalog.placements[.returns] = (0..<6).map { makeEntry(20_000 + $0) }
        catalog.placements[.staffPicks] = (0..<8).map { makeEntry(30_000 + $0) }
        return catalog
    }

    func testStorefrontFixturesAlwaysPresent() {
        for n in [1, 137, 1200] {
            let blueprint = StoreLayoutSolver.solve(sectioned: makeCatalog(n), seed: 5)
            let room = blueprint.layout.roomBounds
            let kinds = blueprint.fixtures.map(\.kind)
            XCTAssertEqual(
                Set(kinds), [.doorway, .checkoutCounter, .returnsCart],
                "n=\(n): missing storefront fixtures")
            XCTAssertEqual(kinds.count, 3, "n=\(n): duplicate fixtures")
            for fixture in blueprint.fixtures {
                // Everything storefront hugs the front wall.
                XCTAssertEqual(fixture.box.max.z, room.max.z, accuracy: 1e-3)
                if let index = fixture.colliderIndex {
                    XCTAssertEqual(blueprint.layout.colliders[index], fixture.box)
                } else {
                    XCTAssertEqual(fixture.kind, .doorway)
                }
            }
        }
    }

    func testFeatureShelvesGetTheirFixtures() throws {
        let blueprint = StoreLayoutSolver.solve(sectioned: makeFeatureCatalog(137), seed: 5)
        let room = blueprint.layout.roomBounds

        // New Releases bays line the front wall between door and cart.
        let nr = try XCTUnwrap(blueprint.sections.first { $0.section == .newReleases })
        let door = try XCTUnwrap(blueprint.fixtures.first { $0.kind == .doorway })
        let cart = try XCTUnwrap(blueprint.fixtures.first { $0.kind == .returnsCart })
        for index in nr.bayIndices {
            let bay = blueprint.layout.colliders[index]
            XCTAssertEqual(bay.max.z, room.max.z, accuracy: 1e-3, "NR bay off the front wall")
            XCTAssertGreaterThan(bay.min.x, door.box.max.x, "NR bay overlaps the door")
            XCTAssertLessThan(bay.max.x, cart.box.min.x, "NR bay overlaps the cart")
        }

        // Returns' bay IS the cart fixture, and its slots sit at the cart.
        let returns = try XCTUnwrap(blueprint.sections.first { $0.section == .returns })
        XCTAssertEqual(returns.bayIndices, [cart.colliderIndex])
        let returnIDs = Set((0..<6).map { makeEntry(20_000 + $0).id })
        for slot in blueprint.layout.slots where returnIDs.contains(slot.itemID) {
            XCTAssertLessThan(abs(slot.frame.center.x - cart.box.center.x), 1.0)
            XCTAssertGreaterThan(slot.frame.center.z, room.max.z - 2)
        }

        // Staff Picks lives in the general chain with a sign like any aisle.
        XCTAssertNotNil(blueprint.sections.first { $0.section == .staffPicks })
    }

    func testSpawnFacesTheNewReleasesWall() throws {
        let blueprint = StoreLayoutSolver.solve(sectioned: makeFeatureCatalog(137), seed: 5)
        let layout = blueprint.layout
        // Slot order leads with New Releases, and its display rung puts an
        // eye-straddling shelf first — so spawn anchors on the NR wall,
        // in the entry strip, facing the front wall.
        let eye = StoreWalkParams.eyeHeight
        XCTAssertEqual(layout.slots[0].itemID, "item-10000", "NR slots must lead")
        XCTAssertLessThan(layout.slots[0].frame.min.y, eye)
        XCTAssertGreaterThan(layout.slots[0].frame.max.y, eye)
        XCTAssertGreaterThan(
            layout.spawnPosition.z, layout.roomBounds.max.z - StoreLayoutSolver.frontZone,
            "spawn not in the entry strip")
        for collider in layout.colliders {
            XCTAssertFalse(collider.contains(layout.spawnPosition), "spawn inside a fixture")
        }
    }

    func testFeatureCatalogKeepsCoreInvariants() {
        for n in [12, 137, 1200] {
            let catalog = makeFeatureCatalog(n)
            let blueprint = StoreLayoutSolver.solve(sectioned: catalog, seed: 5)
            XCTAssertEqual(
                blueprint.layout.slots.map(\.itemID), walkOrderedIDs(catalog),
                "n=\(n): slot order must equal walk-ordered input")
            let bays = blueprint.layout.colliders
            for i in 0..<bays.count {
                XCTAssertTrue(isInside(bays[i], room: blueprint.layout.roomBounds))
                for j in (i + 1)..<bays.count {
                    XCTAssertFalse(
                        strictlyOverlaps(bays[i], bays[j]),
                        "n=\(n): bays \(i) and \(j) overlap")
                }
            }
            XCTAssertTrue(isConnected(blueprint.walkGraph), "n=\(n): walk graph not connected")
        }
    }

    // MARK: Degenerate input

    func testEmptyStoreIsValidAndDoesNotCrash() {
        let empty = SectionedCatalog(placements: [:], merged: [:])
        let blueprint = StoreLayoutSolver.solve(sectioned: empty, seed: 11)
        XCTAssertTrue(blueprint.layout.slots.isEmpty)
        XCTAssertTrue(blueprint.layout.colliders.isEmpty)
        XCTAssertTrue(blueprint.sections.isEmpty)
        XCTAssertTrue(blueprint.layout.roomBounds.contains(blueprint.layout.spawnPosition))
        XCTAssertTrue(isConnected(blueprint.walkGraph))
        XCTAssertEqual(blueprint.contentHash, StableHash.hash(combining: [11]))
        // Sections whose arrays are empty count as absent, too.
        let explicitlyEmpty = SectionedCatalog(placements: [.kids: []], merged: [:])
        XCTAssertEqual(
            StoreLayoutSolver.solve(sectioned: explicitlyEmpty, seed: 11), blueprint)
    }
}
