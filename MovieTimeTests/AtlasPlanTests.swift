import XCTest
@testable import MovieTime

// AtlasPlan is pure math with a fixed grid, so every expectation here is an
// exact literal — no tolerances, no environment.
// This file owns the geometry.
final class AtlasPlanTests: XCTestCase {

    // MARK: Page math

    func testPagesNeededAcrossBoundaries() {
        // ceil(n/40), including both sides of every page boundary.
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 0), 0)
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 1), 1)
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 39), 1)
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 40), 1)
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 41), 2)
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 80), 2)
        XCTAssertEqual(AtlasPlan.pagesNeeded(itemCount: 5000), 125)
    }

    func testAssignmentPageCountMatchesPagesNeeded() {
        for n in [0, 1, 39, 40, 41, 80] {
            let plan = AtlasPlan.posterAssignment(itemIDs: Self.ids(n))
            XCTAssertEqual(plan.pageCount, AtlasPlan.pagesNeeded(itemCount: n))
            XCTAssertEqual(plan.cells.count, n)
        }
    }

    // MARK: UV geometry

    func testUVRectsAreExactCellsInsideUnitSquare() {
        let plan = AtlasPlan.posterAssignment(itemIDs: Self.ids(80))
        for cell in plan.cells {
            let uv = cell.uvRect
            // Exact cell size: 256/2048 × 384/2048. Both are dyadic, so Float
            // subtraction is exact and == is legitimate.
            XCTAssertEqual(uv.z - uv.x, 0.125)
            XCTAssertEqual(uv.w - uv.y, 0.1875)
            XCTAssertGreaterThanOrEqual(uv.x, 0)
            XCTAssertGreaterThanOrEqual(uv.y, 0)
            XCTAssertLessThanOrEqual(uv.z, 1)
            // Top-left V origin, cells top-aligned: 5 rows × 0.1875 = 0.9375,
            // so no cell ever reaches into the 128 px dead strip at V > 0.9375
            // (bottom of the page in this convention).
            XCTAssertLessThanOrEqual(uv.w, 0.9375)
        }
    }

    func testRowMajorFillOrder() {
        let plan = AtlasPlan.posterAssignment(itemIDs: Self.ids(41))
        // First row fills left→right along the TOP of the page (minV = 0).
        XCTAssertEqual(plan.cells[0].column, 0)
        XCTAssertEqual(plan.cells[0].row, 0)
        XCTAssertEqual(plan.cells[0].uvRect, SIMD4(0, 0, 0.125, 0.1875))
        XCTAssertEqual(plan.cells[7].column, 7)
        XCTAssertEqual(plan.cells[7].row, 0)
        // Item 8 wraps to the next row down, not the next column.
        XCTAssertEqual(plan.cells[8].column, 0)
        XCTAssertEqual(plan.cells[8].row, 1)
        XCTAssertEqual(plan.cells[8].uvRect.y, 0.1875)
        // Last slot of page 0 is bottom-right of the grid…
        XCTAssertEqual(plan.cells[39].page, 0)
        XCTAssertEqual(plan.cells[39].column, 7)
        XCTAssertEqual(plan.cells[39].row, 4)
        XCTAssertEqual(plan.cells[39].uvRect, SIMD4(0.875, 0.75, 1.0, 0.9375))
        // …and item 40 opens page 1 back at the top-left.
        XCTAssertEqual(plan.cells[40].page, 1)
        XCTAssertEqual(plan.cells[40].column, 0)
        XCTAssertEqual(plan.cells[40].row, 0)
    }

    func testCellsPreserveInputOrder() {
        let ids = ["zeta", "alpha", "mu"]
        let plan = AtlasPlan.posterAssignment(itemIDs: ids)
        // Given order is the contract — the solver already fixed shelf order,
        // and the atlas must mirror it, not re-sort.
        XCTAssertEqual(plan.cells.map(\.itemID), ids)
    }

    // MARK: Determinism

    func testAssignmentIsByteIdentical() throws {
        let ids = Self.ids(137)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let a = try encoder.encode(AtlasPlan.posterAssignment(itemIDs: ids))
        let b = try encoder.encode(AtlasPlan.posterAssignment(itemIDs: ids))
        XCTAssertEqual(a, b)
    }

    // MARK: Memory estimate

    func testEstimatedTextureBytes() {
        // One BGRA8 page: 2048 × 2048 × 4 = 16 MiB exactly.
        XCTAssertEqual(AtlasPlan.estimatedTextureBytes(pageCount: 1), 16_777_216)
        // 5000 items → 125 pages → 2 GiB if everything were resident, which is
        // exactly why it never is: the residency budget caps
        // live pages at 16 on the tvOS floor (~256 MiB base, ~340 MB with
        // mips) / 20 on iOS, with slab LOD covering evicted bays. That cap is
        // a runtime policy on real hardware — documented here, not asserted.
        XCTAssertEqual(AtlasPlan.estimatedTextureBytes(pageCount: 125), 2_097_152_000)
        // bytesPerPixel is a passthrough for compressed-format what-ifs.
        XCTAssertEqual(AtlasPlan.estimatedTextureBytes(pageCount: 1, bytesPerPixel: 1), 4_194_304)
        XCTAssertEqual(AtlasPlan.estimatedTextureBytes(pageCount: 0), 0)
    }

    // MARK: Helpers

    /// Deterministic zero-padded IDs so index→ID is self-evident in failures.
    private static func ids(_ n: Int) -> [String] {
        (0..<n).map { String(format: "item-%04d", $0) }
    }
}
