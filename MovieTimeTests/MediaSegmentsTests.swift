import XCTest
@testable import MovieTime

final class MediaSegmentsTests: XCTestCase {

    private func segment(
        id: String = "seg-1",
        type: MediaSegment.SegmentType = .intro,
        start: Double,
        end: Double
    ) -> MediaSegment {
        MediaSegment(
            id: id,
            type: type,
            startTicks: JellyfinTicks.ticks(fromSeconds: start),
            endTicks: JellyfinTicks.ticks(fromSeconds: end)
        )
    }

    // MARK: Parsing

    func testParsesMediaSegmentsResponse() throws {
        let json = """
        {
            "Items": [
                {"Id": "a", "ItemId": "ep1", "Type": "Intro", "StartTicks": 0, "EndTicks": 300000000},
                {"Id": "b", "ItemId": "ep1", "Type": "Outro", "StartTicks": 6000000000, "EndTicks": 6600000000},
                {"Id": "c", "ItemId": "ep1", "Type": "SomethingNew", "StartTicks": 0, "EndTicks": 1}
            ],
            "TotalRecordCount": 3
        }
        """
        let result = try JSONDecoder().decode(MediaSegmentsResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.items.count, 3)
        XCTAssertEqual(result.items[0].type, .intro)
        XCTAssertEqual(result.items[0].startSeconds, 0)
        XCTAssertEqual(result.items[0].endSeconds, 30)
        XCTAssertEqual(result.items[1].type, .outro)
        XCTAssertEqual(result.items[1].startSeconds, 600)
        // Unknown segment types decode (forward compatibility), as .unknown.
        XCTAssertEqual(result.items[2].type, .unknown)
    }

    // MARK: Active-segment lookup as the position moves

    func testActiveSegmentLookup() {
        let segments = [
            segment(id: "intro", type: .intro, start: 5, end: 35),
            segment(id: "credits", type: .outro, start: 600, end: 660),
        ]

        XCTAssertNil(MediaSegments.activeSegment(at: 0, in: segments), "before the intro")
        XCTAssertEqual(MediaSegments.activeSegment(at: 5, in: segments)?.id, "intro")
        XCTAssertEqual(MediaSegments.activeSegment(at: 20, in: segments)?.id, "intro")
        XCTAssertNil(
            MediaSegments.activeSegment(at: 34.9, in: segments),
            "nearly over — not worth showing the pill"
        )
        XCTAssertNil(MediaSegments.activeSegment(at: 35, in: segments), "past the intro")
        XCTAssertNil(MediaSegments.activeSegment(at: 300, in: segments), "mid-episode")
        XCTAssertEqual(MediaSegments.activeSegment(at: 610, in: segments)?.id, "credits")
        XCTAssertNil(MediaSegments.activeSegment(at: 660, in: segments))
    }

    func testTinySegmentsAreIgnored() {
        let blip = [segment(type: .intro, start: 10, end: 12)]
        XCTAssertNil(MediaSegments.activeSegment(at: 11, in: blip))
    }

    func testUnknownTypeSegmentsAreNotSkippable() {
        let segments = [segment(type: .unknown, start: 0, end: 60)]
        XCTAssertNil(MediaSegments.activeSegment(at: 30, in: segments))
    }

    func testRecapPreviewCommercialActLikeIntros() {
        for type in [MediaSegment.SegmentType.recap, .preview, .commercial] {
            XCTAssertEqual(MediaSegments.skipKind(for: type), .intro, "\(type)")
        }
        XCTAssertEqual(MediaSegments.skipKind(for: .intro), .intro)
        XCTAssertEqual(MediaSegments.skipKind(for: .outro), .credits)
        XCTAssertNil(MediaSegments.skipKind(for: .unknown))
    }

    // MARK: Auto-skip decision

    func testAutoSkipOnlyWhenEnabledOnlyIntrosOnlyOnce() {
        let intro = segment(id: "i", type: .intro, start: 0, end: 30)
        let credits = segment(id: "o", type: .outro, start: 600, end: 660)

        XCTAssertTrue(MediaSegments.shouldAutoSkip(intro, autoSkipEnabled: true, alreadySkipped: []))
        XCTAssertFalse(
            MediaSegments.shouldAutoSkip(intro, autoSkipEnabled: false, alreadySkipped: []),
            "setting off → show the button instead"
        )
        XCTAssertFalse(
            MediaSegments.shouldAutoSkip(intro, autoSkipEnabled: true, alreadySkipped: ["i"]),
            "seeking back into a skipped intro must not bounce the user out again"
        )
        XCTAssertFalse(
            MediaSegments.shouldAutoSkip(credits, autoSkipEnabled: true, alreadySkipped: []),
            "credits are never auto-skipped — Up Next owns that flow"
        )
    }
}
