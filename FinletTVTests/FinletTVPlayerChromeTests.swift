import XCTest
@testable import FinletTV

// MARK: - Player chrome text
//
// `FinletTVPlayerChrome.episodeLine` feeds both AVKit's subtitle and the Up
// Next panel. They once showed `S0E1` in one and `S0E2` in the other after
// the detail screen had already learned to say "Specials"; one formatter is
// how the three stop drifting, and these pin what it says.

final class FinletTVPlayerChromeTests: XCTestCase {

    /// Season 0 is Jellyfin's Specials bucket and must never
    /// print as `S0E…`. The words are the detail screen's
    /// (`FinletTVDetailScreen.metaLine`), so the player and the page agree.
    func testSpecialsNeverPrintAsSeasonZero() {
        let line = FinletTVPlayerChrome.episodeLine(series: "Peppa Pig", season: 0, episode: 2)
        XCTAssertEqual(line, "Peppa Pig · Specials · Episode 2")
        XCTAssertFalse(line.contains("S0"))
    }

    /// Numbered seasons keep the compact form the player's chrome has always
    /// used: a subtitle line is not a detail page.
    func testNumberedSeasonsStayCompact() {
        XCTAssertEqual(
            FinletTVPlayerChrome.episodeLine(series: "Peppa Pig", season: 1, episode: 3),
            "Peppa Pig · S1E3"
        )
    }

    /// No season data at all: "Ep n", as before.
    func testEpisodeWithoutSeason() {
        XCTAssertEqual(
            FinletTVPlayerChrome.episodeLine(series: "Peppa Pig", season: nil, episode: 4),
            "Peppa Pig · Ep 4"
        )
    }

    /// A movie has none of this, and the subtitle must then be ABSENT —
    /// `externalMetadata` skips the item on an empty string rather than
    /// hanging an empty subtitle under the title.
    func testMovieHasNoEpisodeLine() {
        XCTAssertEqual(FinletTVPlayerChrome.episodeLine(series: nil, season: nil, episode: nil), "")
        XCTAssertEqual(FinletTVPlayerChrome.episodeLine(series: "", season: nil, episode: nil), "")
    }

    /// Series name absent but numbers present — the numbers still print,
    /// and nothing leads with a stray separator.
    func testNumbersWithoutSeriesName() {
        XCTAssertEqual(
            FinletTVPlayerChrome.episodeLine(series: nil, season: 0, episode: 1),
            "Specials · Episode 1"
        )
    }

    /// The `MediaItem` overload reads the same three fields the panel and
    /// the metadata host hand it.
    func testMediaItemOverloadReadsTheSameFields() {
        var item = MediaItem(id: "ep", name: "Mr. Dinosaur is Lost", type: .episode)
        item.seriesName = "Peppa Pig"
        item.parentIndexNumber = 0
        item.indexNumber = 2
        XCTAssertEqual(FinletTVPlayerChrome.episodeLine(for: item), "Peppa Pig · Specials · Episode 2")
    }
}
