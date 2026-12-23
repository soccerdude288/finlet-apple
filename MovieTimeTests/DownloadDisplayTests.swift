import XCTest
@testable import MovieTime

final class DownloadDisplayTests: XCTestCase {

    private func episode(
        _ name: String, series: String? = "Bluey", season: Int? = 1, index: Int? = 5
    ) -> MediaItem {
        MediaItem(
            id: UUID().uuidString, name: name, type: .episode,
            seriesName: series, indexNumber: index, parentIndexNumber: season
        )
    }

    func testEpisodeLeadsWithItsOwnTitleNotTheSeries() {
        let item = episode("The Sleepover")
        XCTAssertEqual(DownloadDisplay.title(for: item), "The Sleepover")
        XCTAssertEqual(DownloadDisplay.subtitle(for: item), "Bluey · S1 · E5")
    }

    func testMovieIsJustItsName() {
        let movie = MediaItem(id: "m", name: "Moana", type: .movie)
        XCTAssertEqual(DownloadDisplay.title(for: movie), "Moana")
        XCTAssertNil(DownloadDisplay.subtitle(for: movie))
    }

    func testUntitledEpisodeFallsBackToItsNumberNotABlankRow() {
        XCTAssertEqual(DownloadDisplay.title(for: episode("  ", index: 7)), "Episode 7")
        XCTAssertEqual(DownloadDisplay.title(for: episode("", index: nil)), "Bluey")
    }

    func testEpisodeCodeHandlesMissingSeasonAndSpecials() {
        XCTAssertEqual(DownloadDisplay.episodeCode(for: episode("x", season: 2, index: 3)), "S2 · E3")
        XCTAssertEqual(DownloadDisplay.episodeCode(for: episode("x", season: nil, index: 3)), "E3")
        XCTAssertEqual(DownloadDisplay.episodeCode(for: episode("x", season: 0, index: 1)), "Special 1")
        XCTAssertNil(DownloadDisplay.episodeCode(for: episode("x", index: nil)))
    }

    func testSubtitleDropsMissingPieces() {
        XCTAssertEqual(DownloadDisplay.subtitle(for: episode("x", series: nil)), "S1 · E5")
        XCTAssertEqual(DownloadDisplay.subtitle(for: episode("x", series: "Bluey", index: nil)), "Bluey")
    }

    func testDetailLineJoinsCodeRuntimeAndSize() {
        var item = episode("x", season: 1, index: 2)
        item.runTimeTicks = 7 * 60 * 10_000_000
        XCTAssertEqual(DownloadDisplay.detailLine(for: item, bytes: nil), "S1 · E2 · 7 min")
        XCTAssertTrue(DownloadDisplay.detailLine(for: item, bytes: 120_000_000).hasPrefix("S1 · E2 · 7 min · "))
    }

    func testEpisodeOrderIsSeasonThenEpisodeNotEpisodeAlone() {
        func record(_ season: Int?, _ index: Int?, _ name: String = "x") -> DownloadRecord {
            let item = episode(name, season: season, index: index)
            return DownloadRecord(itemID: item.id, phase: .done, item: item)
        }
        let s2e1 = record(2, 1), s1e9 = record(1, 9), s1e2 = record(1, 2), loose = record(nil, nil)
        let sorted = [s2e1, loose, s1e9, s1e2].sorted(by: DownloadDisplay.episodeOrder)
        XCTAssertEqual(sorted.map(\.itemID), [s1e2, s1e9, s2e1, loose].map(\.itemID))
    }

    func testGroupSummaryCountsEachPhase() {
        func record(_ phase: DownloadPhase) -> DownloadRecord {
            let item = episode("x")
            return DownloadRecord(itemID: item.id, phase: phase, item: item)
        }
        let summary = GroupDownloadSummary(records: [
            record(.done), record(.done), record(.queued), record(.downloading),
            record(.paused), record(.failed),
        ])
        XCTAssertEqual(summary, GroupDownloadSummary(saved: 2, inFlight: 2, paused: 1, failed: 1))
        XCTAssertEqual(summary.unfinished, 4)
    }
}
