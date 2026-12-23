import Foundation
import simd

// Atlas math for a poster texture pipeline that isn't wired up yet. Pure Foundation +
// simd, deterministic: identical input arrays yield byte-identical plans.
// Geometry is fixed — 2048² pages, an 8×5 grid of 256×384 cells (exact 2:3
// poster aspect, 40 posters/page). 5 rows × 384 px = 1920 < 2048, leaving a
// 128 px dead strip along the BOTTOM of every page; cells are top-aligned so
// the strip never shifts cell UVs as pages fill.

/// One item's cell in the poster atlas. `uvRect` is (minU, minV, maxU, maxV)
/// in [0, 1] with a TOP-LEFT origin (V grows downward, matching the pixel
/// grid a compositor draws into). RealityKit samples with a bottom-left
/// origin — that flip is the CONSUMER's job, not encoded here.
public struct PosterCell: Equatable, Codable {
    public var itemID: String
    public var page: Int
    public var column: Int
    public var row: Int
    public var uvRect: SIMD4<Float>

    public init(itemID: String, page: Int, column: Int, row: Int, uvRect: SIMD4<Float>) {
        self.itemID = itemID
        self.page = page
        self.column = column
        self.row = row
        self.uvRect = uvRect
    }
}

/// The full poster-page assignment: `cells` is in the SAME order as the input
/// itemIDs (the layout solver has already fixed shelf order — atlas order
/// mirrors it so shelf-adjacent posters share pages, which is what makes
/// per-bay residency work).
public struct PosterAtlasPlan: Equatable, Codable {
    public var pageCount: Int
    public var cells: [PosterCell]

    public init(pageCount: Int, cells: [PosterCell]) {
        self.pageCount = pageCount
        self.cells = cells
    }
}

public enum AtlasPlan {
    /// Page edge in pixels (square pages).
    public static let pageSizePixels = 2048
    /// Poster cell in pixels — exact 2:3, so the compositor never letterboxes.
    public static let cellWidthPixels = 256
    public static let cellHeightPixels = 384
    public static let columnsPerPage = 8
    public static let rowsPerPage = 5
    public static let cellsPerPage = columnsPerPage * rowsPerPage  // 40

    /// ceil(n / 40); 0 items → 0 pages. Must stay a pure function of the count.
    public static func pagesNeeded(itemCount: Int) -> Int {
        guard itemCount > 0 else { return 0 }
        return (itemCount + cellsPerPage - 1) / cellsPerPage
    }

    /// Assigns items to pages in GIVEN order, filling each page row-major
    /// (left→right, then top→bottom) before opening the next. Input order is
    /// the contract: the caller passes final shelf order, and this function
    /// adds no reordering of its own — same array in, byte-identical plan out.
    public static func posterAssignment(itemIDs: [String]) -> PosterAtlasPlan {
        let cellW = Float(cellWidthPixels) / Float(pageSizePixels)   // 0.125
        let cellH = Float(cellHeightPixels) / Float(pageSizePixels)  // 0.1875
        let cells = itemIDs.enumerated().map { index, itemID -> PosterCell in
            let page = index / cellsPerPage
            let slot = index % cellsPerPage
            let column = slot % columnsPerPage
            let row = slot / columnsPerPage
            let minU = Float(column) * cellW
            let minV = Float(row) * cellH
            return PosterCell(
                itemID: itemID,
                page: page,
                column: column,
                row: row,
                uvRect: SIMD4(minU, minV, minU + cellW, minV + cellH)
            )
        }
        return PosterAtlasPlan(pageCount: pagesNeeded(itemCount: itemIDs.count), cells: cells)
    }

    /// Uncompressed upload size for `pageCount` resident pages (no mip chain;
    /// consumers add ~1/3 if they mipmap). One BGRA8 page = 16 MiB — the
    /// number the residency budget (16 pages tvOS floor / 20 iOS) is priced in.
    public static func estimatedTextureBytes(pageCount: Int, bytesPerPixel: Int = 4) -> Int {
        pageCount * pageSizePixels * pageSizePixels * bytesPerPixel
    }
}
