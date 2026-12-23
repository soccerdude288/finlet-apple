import XCTest
@testable import MovieTime

final class TrickplayTests: XCTestCase {

    // MARK: Manifest parsing (item dto `Trickplay` field)

    func testManifestParsesFromItemDto() throws {
        let json = """
        {
            "Id": "ep1",
            "Name": "Episode",
            "Type": "Episode",
            "Trickplay": {
                "src-1": {
                    "320": {
                        "Width": 320,
                        "Height": 180,
                        "TileWidth": 10,
                        "TileHeight": 10,
                        "ThumbnailCount": 142,
                        "Interval": 10000,
                        "Bandwidth": 1500
                    }
                }
            }
        }
        """
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        let info = try XCTUnwrap(item.trickplay?["src-1"]?["320"])
        XCTAssertEqual(info.width, 320)
        XCTAssertEqual(info.height, 180)
        XCTAssertEqual(info.tileWidth, 10)
        XCTAssertEqual(info.tileHeight, 10)
        XCTAssertEqual(info.thumbnailCount, 142)
        XCTAssertEqual(info.interval, 10000)
        XCTAssertEqual(info.bandwidth, 1500)
    }

    func testItemWithoutTrickplayParses() throws {
        let json = #"{"Id":"m1","Name":"Movie","Type":"Movie"}"#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertNil(item.trickplay)
    }

    // MARK: Manifest selection

    private func info(width: Int) -> TrickplayInfo {
        TrickplayInfo(
            width: width,
            height: width * 9 / 16,
            tileWidth: 10,
            tileHeight: 10,
            thumbnailCount: 100,
            interval: 10000
        )
    }

    func testManifestPrefersMatchingSourceAndLargestWidthUnderCap() {
        let trickplay: [String: [String: TrickplayInfo]] = [
            "src-1": ["192": info(width: 192), "320": info(width: 320), "960": info(width: 960)],
            "src-2": ["480": info(width: 480)],
        ]
        let picked = Trickplay.manifest(from: trickplay, mediaSourceID: "src-1")
        XCTAssertEqual(picked?.width, 320, "largest ≤ 480 wins; 960 is wasteful")

        let other = Trickplay.manifest(from: trickplay, mediaSourceID: "src-2")
        XCTAssertEqual(other?.width, 480)
    }

    func testManifestFallsBackWhenSourceUnknownOrOnlyLargeWidths() {
        let trickplay: [String: [String: TrickplayInfo]] = [
            "only": ["960": info(width: 960)],
        ]
        // Unknown source id → any entry; only width above the cap → smallest.
        XCTAssertEqual(Trickplay.manifest(from: trickplay, mediaSourceID: "nope")?.width, 960)
        XCTAssertEqual(Trickplay.manifest(from: trickplay, mediaSourceID: nil)?.width, 960)
        XCTAssertNil(Trickplay.manifest(from: nil, mediaSourceID: "x"))
        XCTAssertNil(Trickplay.manifest(from: [:], mediaSourceID: "x"))
    }

    // MARK: Tile math (the classic off-by-one territory)

    /// 320×180 thumbs, 4×3 grid (12 per sheet), 50 thumbs, 10s interval.
    private let grid = TrickplayInfo(
        width: 320,
        height: 180,
        tileWidth: 4,
        tileHeight: 3,
        thumbnailCount: 50,
        interval: 10_000
    )

    func testThumbnailIndexFromPosition() {
        XCTAssertEqual(Trickplay.thumbnailIndex(forSeconds: 0, info: grid), 0)
        XCTAssertEqual(Trickplay.thumbnailIndex(forSeconds: 9.999, info: grid), 0)
        XCTAssertEqual(Trickplay.thumbnailIndex(forSeconds: 10, info: grid), 1)
        XCTAssertEqual(Trickplay.thumbnailIndex(forSeconds: 125, info: grid), 12)
        // Clamped: positions past the end use the last thumbnail…
        XCTAssertEqual(Trickplay.thumbnailIndex(forSeconds: 9_999, info: grid), 49)
        // …and negative positions the first.
        XCTAssertEqual(Trickplay.thumbnailIndex(forSeconds: -5, info: grid), 0)
    }

    func testFirstTileOfFirstSheet() {
        let tile = Trickplay.tile(forSeconds: 0, info: grid)
        XCTAssertEqual(tile, TrickplayTile(
            sheetIndex: 0,
            rect: CGRect(x: 0, y: 0, width: 320, height: 180)
        ))
    }

    func testRowMajorWalkWithinASheet() {
        // Thumb 5 (50–60s): row 1, column 1 of sheet 0.
        let tile = Trickplay.tile(forSeconds: 55, info: grid)
        XCTAssertEqual(tile?.sheetIndex, 0)
        XCTAssertEqual(tile?.rect, CGRect(x: 320, y: 180, width: 320, height: 180))
    }

    func testLastTileOfASheetThenFirstOfNext() {
        // Thumb 11 = last cell of sheet 0 (row 2, col 3).
        let last = Trickplay.tile(forSeconds: 110, info: grid)
        XCTAssertEqual(last?.sheetIndex, 0)
        XCTAssertEqual(last?.rect, CGRect(x: 960, y: 360, width: 320, height: 180))

        // Thumb 12 = first cell of sheet 1 — NOT cell 12 of sheet 0.
        let next = Trickplay.tile(forSeconds: 120, info: grid)
        XCTAssertEqual(next?.sheetIndex, 1)
        XCTAssertEqual(next?.rect, CGRect(x: 0, y: 0, width: 320, height: 180))
    }

    func testLastThumbnailLandsInPartialFinalSheet() {
        // Thumb 49: sheet 4 (49 / 12), cell 1 within it (49 % 12 = 1).
        let tile = Trickplay.tile(forSeconds: 490, info: grid)
        XCTAssertEqual(tile?.sheetIndex, 4)
        XCTAssertEqual(tile?.rect, CGRect(x: 320, y: 0, width: 320, height: 180))

        // Way past the end clamps to the same final thumbnail.
        XCTAssertEqual(Trickplay.tile(forSeconds: 99_999, info: grid), tile)
    }

    func testSheetCount() {
        XCTAssertEqual(grid.sheetCount, 5) // 50 thumbs / 12 per sheet → 5 sheets
        XCTAssertEqual(info(width: 320).sheetCount, 1) // 100 thumbs, 100 per sheet
        var empty = grid
        empty.thumbnailCount = 0
        XCTAssertEqual(empty.sheetCount, 0)
        var exact = grid
        exact.thumbnailCount = 48 // exactly 4 sheets — no phantom 5th
        XCTAssertEqual(exact.sheetCount, 4)
    }

    func testDegenerateManifestsYieldNoTile() {
        var zeroThumbs = grid
        zeroThumbs.thumbnailCount = 0
        XCTAssertNil(Trickplay.tile(forSeconds: 10, info: zeroThumbs))

        var zeroInterval = grid
        zeroInterval.interval = 0
        XCTAssertNil(Trickplay.tile(forSeconds: 10, info: zeroInterval))

        var zeroGrid = grid
        zeroGrid.tileWidth = 0
        XCTAssertNil(Trickplay.tile(forSeconds: 10, info: zeroGrid))
    }

    func testSingleColumnGrid() {
        // 1×5 grid: every thumb advances one ROW, sheet flips every 5.
        let column = TrickplayInfo(
            width: 100, height: 56, tileWidth: 1, tileHeight: 5,
            thumbnailCount: 12, interval: 1000
        )
        let third = Trickplay.tile(forSeconds: 3, info: column)
        XCTAssertEqual(third?.sheetIndex, 0)
        XCTAssertEqual(third?.rect, CGRect(x: 0, y: 3 * 56, width: 100, height: 56))

        let sixth = Trickplay.tile(forSeconds: 5, info: column)
        XCTAssertEqual(sixth?.sheetIndex, 1)
        XCTAssertEqual(sixth?.rect, CGRect(x: 0, y: 0, width: 100, height: 56))
    }
}
