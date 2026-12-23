import Foundation
import CoreGraphics

// MARK: - Trickplay (scrubbing thumbnails, Jellyfin 10.9+)
// The item dto carries `Trickplay`: mediaSourceId → tileWidth → manifest.
// Each manifest describes a grid of JPEG "tile sheets" served from
// GET /Videos/{itemId}/Trickplay/{width}/{index}.jpg — one thumbnail every
// `interval` ms, packed row-major into sheets of tileWidth × tileHeight
// thumbnails. All the index math lives here as pure functions so the
// classic off-by-one-on-the-tile-grid bug is unit-testable.

/// One trickplay resolution's manifest, as stored in the item dto.
public struct TrickplayInfo: Codable, Equatable {
    /// Width/height of ONE thumbnail in pixels.
    public var width: Int
    public var height: Int
    /// Grid dimensions of a tile sheet, in thumbnails (e.g. 10×10).
    public var tileWidth: Int
    public var tileHeight: Int
    /// Total thumbnails across all sheets.
    public var thumbnailCount: Int
    /// Milliseconds between thumbnails.
    public var interval: Int
    public var bandwidth: Int?

    enum CodingKeys: String, CodingKey {
        case width = "Width"
        case height = "Height"
        case tileWidth = "TileWidth"
        case tileHeight = "TileHeight"
        case thumbnailCount = "ThumbnailCount"
        case interval = "Interval"
        case bandwidth = "Bandwidth"
    }

    public init(
        width: Int,
        height: Int,
        tileWidth: Int,
        tileHeight: Int,
        thumbnailCount: Int,
        interval: Int,
        bandwidth: Int? = nil
    ) {
        self.width = width
        self.height = height
        self.tileWidth = tileWidth
        self.tileHeight = tileHeight
        self.thumbnailCount = thumbnailCount
        self.interval = interval
        self.bandwidth = bandwidth
    }

    /// Thumbnails per tile sheet (the grid capacity).
    public var thumbnailsPerSheet: Int { max(1, tileWidth * tileHeight) }

    /// How many sheet images exist (the last one may be partly empty).
    public var sheetCount: Int {
        guard thumbnailCount > 0 else { return 0 }
        return (thumbnailCount + thumbnailsPerSheet - 1) / thumbnailsPerSheet
    }
}

/// Where one playback position lives in the trickplay tile grid: which sheet
/// image to fetch and which rect of it to crop.
public struct TrickplayTile: Equatable {
    /// Index of the sheet image — the `{index}` path component of the URL.
    public var sheetIndex: Int
    /// Crop rect within the sheet image, in pixels.
    public var rect: CGRect

    public init(sheetIndex: Int, rect: CGRect) {
        self.sheetIndex = sheetIndex
        self.rect = rect
    }
}

public enum Trickplay {

    /// Picks the manifest to use from the item dto's Trickplay dictionary:
    /// prefer the playing media source's entry (fall back to any), then the
    /// largest tile width ≤ `maxWidth` (sharp but not wasteful), else the
    /// smallest available.
    public static func manifest(
        from trickplay: [String: [String: TrickplayInfo]]?,
        mediaSourceID: String?,
        maxWidth: Int = 480
    ) -> TrickplayInfo? {
        guard let trickplay, !trickplay.isEmpty else { return nil }
        let variants = mediaSourceID.flatMap { trickplay[$0] }
            ?? trickplay.sorted { $0.key < $1.key }.first?.value
        guard let variants, !variants.isEmpty else { return nil }
        let sorted = variants.values.sorted { $0.width < $1.width }
        return sorted.last { $0.width <= maxWidth } ?? sorted.first
    }

    /// Thumbnail index for a playback position, clamped to the valid range.
    public static func thumbnailIndex(forSeconds seconds: Double, info: TrickplayInfo) -> Int {
        guard info.thumbnailCount > 0, info.interval > 0 else { return 0 }
        let raw = Int(max(0, seconds) * 1000) / info.interval
        return min(info.thumbnailCount - 1, raw)
    }

    /// Sheet + crop rect for a playback position. Nil when the manifest is
    /// degenerate (no thumbnails or a zero-sized grid).
    public static func tile(forSeconds seconds: Double, info: TrickplayInfo) -> TrickplayTile? {
        guard info.thumbnailCount > 0, info.interval > 0,
              info.tileWidth > 0, info.tileHeight > 0,
              info.width > 0, info.height > 0
        else { return nil }
        let thumb = thumbnailIndex(forSeconds: seconds, info: info)
        let perSheet = info.thumbnailsPerSheet
        let sheet = thumb / perSheet
        let within = thumb % perSheet
        let row = within / info.tileWidth
        let column = within % info.tileWidth
        return TrickplayTile(
            sheetIndex: sheet,
            rect: CGRect(
                x: column * info.width,
                y: row * info.height,
                width: info.width,
                height: info.height
            )
        )
    }
}
