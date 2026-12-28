import XCTest
@testable import MovieTime

final class ChaptersTests: XCTestCase {

    // MARK: Parsing (item dto `Chapters` field)

    func testChaptersParseFromItemDto() throws {
        let json = """
        {
            "Id": "m1",
            "Name": "Movie",
            "Type": "Movie",
            "Chapters": [
                {"Name": "Opening", "StartPositionTicks": 0, "ImageIndex": 0},
                {"Name": "The Journey", "StartPositionTicks": 3000000000},
                {"Name": "Finale", "StartPositionTicks": 12000000000, "ImageIndex": 2}
            ]
        }
        """
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        let chapters = try XCTUnwrap(item.chapters)
        XCTAssertEqual(chapters.count, 3)
        XCTAssertEqual(chapters[0].name, "Opening")
        XCTAssertEqual(chapters[1].startSeconds, 300)
        XCTAssertEqual(chapters[2].imageIndex, 2)
    }

    // MARK: Markers

    func testMarkersSortAndNameFallback() {
        let markers = Chapters.markers(from: [
            ChapterInfo(name: "Late", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 100)),
            ChapterInfo(name: nil, startPositionTicks: 0),
            ChapterInfo(name: "", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 50)),
        ])
        XCTAssertEqual(markers.map(\.startSeconds), [0, 50, 100])
        XCTAssertEqual(
            markers.map(\.name), ["Chapter 1", "Chapter 2", "Late"],
            "fallback names number by chronological position, not dto order"
        )
    }

    func testBlankNamesFallBackToo() {
        let markers = Chapters.markers(from: [
            ChapterInfo(name: "   ", startPositionTicks: 0),
            ChapterInfo(name: " Finale ", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 50)),
        ])
        XCTAssertEqual(
            markers.map(\.name), ["Chapter 1", " Finale "],
            "a whitespace-only name is no name; a real name is kept as is"
        )
    }

    func testNoOrSingleChapterYieldsNoMarkers() {
        XCTAssertEqual(Chapters.markers(from: nil), [])
        XCTAssertEqual(Chapters.markers(from: []), [])
        XCTAssertEqual(
            Chapters.markers(from: [ChapterInfo(name: "All of it", startPositionTicks: 0)]),
            [],
            "a single chapter at 0:00 marks nothing"
        )
    }

    // MARK: Scrubber ticks

    func testTickMarkersSkipTrackEdges() {
        let markers = Chapters.markers(from: [
            ChapterInfo(name: "Opening", startPositionTicks: 0),
            ChapterInfo(name: "Middle", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 60)),
            ChapterInfo(name: "At the end", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 120)),
        ])
        XCTAssertEqual(
            Chapters.tickMarkers(markers, duration: 120).map(\.name), ["Middle"],
            "starts in the first second and at/past the end get no tick"
        )
        XCTAssertEqual(Chapters.tickMarkers(markers, duration: 0), [], "unknown duration draws nothing")
        XCTAssertEqual(Chapters.tickMarkers(markers, duration: 121).map(\.name), ["Middle", "At the end"])
    }

    // MARK: Nearest-chapter lookup

    func testCurrentChapterAtPosition() {
        let markers = Chapters.markers(from: [
            ChapterInfo(name: "One", startPositionTicks: 0),
            ChapterInfo(name: "Two", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 120)),
            ChapterInfo(name: "Three", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 480)),
        ])
        XCTAssertEqual(Chapters.current(at: 0, in: markers)?.name, "One")
        XCTAssertEqual(Chapters.current(at: 119.9, in: markers)?.name, "One")
        XCTAssertEqual(Chapters.current(at: 120, in: markers)?.name, "Two")
        XCTAssertEqual(Chapters.current(at: 9_999, in: markers)?.name, "Three")
        XCTAssertNil(Chapters.current(at: 10, in: []))
    }
}
