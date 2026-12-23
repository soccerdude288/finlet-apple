import XCTest
@testable import MovieTime

// MARK: - HomeRowPlanner (parent-curated Home rows)

final class HomeRowCurationTests: XCTestCase {
    private func view(_ id: String, name: String, type: String?) -> MediaItem {
        MediaItem(id: id, name: name, type: .collectionFolder, collectionType: type)
    }

    private var views: [MediaItem] {
        [
            view("v1", name: "Movies", type: "movies"),
            view("v2", name: "Shows", type: "tvshows"),
            view("v3", name: "Collections", type: "boxsets"),
        ]
    }

    private var filters: QueryFilters {
        QueryFilters(
            genres: ["Adventure", "Comedy", "Animals", "Bedtime", "Space", "Dinosaurs", "Music"],
            tags: ["Saturday Morning", "Robots"]
        )
    }

    // MARK: Fallback (no curation)

    func testNilCurationFallsBackToLibrariesPlusFirstFiveGenres() {
        let plan = HomeRowPlanner.contentRowPlan(
            curation: nil, views: views, filters: filters, maxGenreRows: 5
        )

        XCTAssertEqual(plan.count, 7) // 2 eligible libraries + 5 genres
        XCTAssertEqual(plan[0], .library(views[0]))
        XCTAssertEqual(plan[1], .library(views[1]))
        XCTAssertEqual(plan[2], .genre("Adventure"))
        XCTAssertEqual(plan[6], .genre("Space"))
        // Box sets never become a default Home row.
        XCTAssertFalse(plan.contains(.library(views[2])))
    }

    func testEmptyCurationBehavesLikeNil() {
        let plan = HomeRowPlanner.contentRowPlan(
            curation: HomeRowCuration(), views: views, filters: filters, maxGenreRows: 5
        )
        XCTAssertEqual(plan, HomeRowPlanner.contentRowPlan(
            curation: nil, views: views, filters: filters, maxGenreRows: 5
        ))
    }

    // MARK: Curated plans

    func testCurationOrderAndSelectionAreHonored() {
        let curation = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Bedtime"),
            HomeRowCuration.Entry(kind: .library, value: "tvshows"),
            HomeRowCuration.Entry(kind: .tag, value: "Saturday Morning"),
        ])

        let plan = HomeRowPlanner.contentRowPlan(
            curation: curation, views: views, filters: filters, maxGenreRows: 5
        )

        XCTAssertEqual(plan, [
            .genre("Bedtime"),
            .library(views[1]),
            .tag("Saturday Morning"),
        ])
    }

    func testCurationSkipsRowsTheServerNoLongerHas() {
        let curation = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Westerns"),      // gone
            HomeRowCuration.Entry(kind: .library, value: "music"),       // no such view
            HomeRowCuration.Entry(kind: .tag, value: "Robots"),          // still real
        ])

        let plan = HomeRowPlanner.contentRowPlan(
            curation: curation, views: views, filters: filters, maxGenreRows: 5
        )

        XCTAssertEqual(plan, [.tag("Robots")])
    }

    /// When EVERY curated entry is stale the plan must fall back to the
    /// default rows — never a blank Home.
    func testAllStaleCurationFallsBackToDefaultPlan() {
        let curation = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Westerns"),      // gone
            HomeRowCuration.Entry(kind: .library, value: "music"),       // gone
        ])

        let plan = HomeRowPlanner.contentRowPlan(
            curation: curation, views: views, filters: filters, maxGenreRows: 5
        )

        XCTAssertEqual(plan, HomeRowPlanner.contentRowPlan(
            curation: nil, views: views, filters: filters, maxGenreRows: 5
        ))
        XCTAssertFalse(plan.isEmpty)
    }

    /// F2: duplicated entries collapse to their first occurrence in the
    /// plan, even when the curation was constructed (not decoded).
    func testContentRowPlanDedupesRepeatedEntries() {
        let curation = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Bedtime"),
            HomeRowCuration.Entry(kind: .tag, value: "Robots"),
            HomeRowCuration.Entry(kind: .genre, value: "Bedtime"),
            HomeRowCuration.Entry(kind: .tag, value: "Robots"),
        ])

        let plan = HomeRowPlanner.contentRowPlan(
            curation: curation, views: views, filters: filters, maxGenreRows: 5
        )

        XCTAssertEqual(plan, [.genre("Bedtime"), .tag("Robots")])
    }

    // MARK: Editor helpers

    func testAvailableEntriesListsLibrariesThenGenresThenTags() {
        let entries = HomeRowPlanner.availableEntries(views: views, filters: filters)

        XCTAssertEqual(entries.first, HomeRowCuration.Entry(kind: .library, value: "movies"))
        XCTAssertEqual(entries[1], HomeRowCuration.Entry(kind: .library, value: "tvshows"))
        // Box sets are not curatable rows.
        XCTAssertFalse(entries.contains(HomeRowCuration.Entry(kind: .library, value: "boxsets")))
        XCTAssertTrue(entries.contains(HomeRowCuration.Entry(kind: .genre, value: "Music")))
        XCTAssertEqual(entries.last, HomeRowCuration.Entry(kind: .tag, value: "Robots"))
    }

    func testLabelResolvesLibraryNamesFromViews() {
        XCTAssertEqual(
            HomeRowPlanner.label(for: HomeRowCuration.Entry(kind: .library, value: "tvshows"), views: views),
            "Shows"
        )
        XCTAssertEqual(
            HomeRowPlanner.label(for: HomeRowCuration.Entry(kind: .genre, value: "Space"), views: views),
            "Space"
        )
    }

    // MARK: Server mirroring round-trip

    func testEncodedStringRoundTrips() {
        let curation = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .library, value: "movies"),
            HomeRowCuration.Entry(kind: .tag, value: "Saturday Morning"),
        ])

        let encoded = curation.encodedString()
        XCTAssertNotNil(encoded)
        XCTAssertEqual(HomeRowCuration(encodedString: encoded!), curation)
    }

    func testGarbageEncodedStringDecodesToNil() {
        XCTAssertNil(HomeRowCuration(encodedString: "not json"))
    }

    /// F1: blobs written before `updatedAt` existed still decode — and land
    /// on `.distantPast`, so any stamped edit beats them.
    func testOldBlobWithoutUpdatedAtStillDecodes() {
        let oldBlob = #"{"entries":[{"kind":"genre","value":"Bedtime"},{"kind":"tag","value":"Robots"}]}"#

        let decoded = HomeRowCuration(encodedString: oldBlob)

        XCTAssertEqual(decoded?.entries, [
            HomeRowCuration.Entry(kind: .genre, value: "Bedtime"),
            HomeRowCuration.Entry(kind: .tag, value: "Robots"),
        ])
        XCTAssertEqual(decoded?.updatedAt, .distantPast)
    }

    /// F2: a hostile 10 000-entry blob (with duplicates) decodes to at most
    /// `maxEntries` unique entries — a corrupt server value can never
    /// balloon the Home plan.
    func testHostileTenThousandEntryBlobIsDedupedAndCappedAtDecode() {
        // 5 000 distinct genres, each duplicated once.
        let hostile = HomeRowCuration(entries: (0..<10_000).map { index in
            HomeRowCuration.Entry(kind: .genre, value: "G\(index / 2)")
        })
        let encoded = hostile.encodedString()
        XCTAssertNotNil(encoded)

        let decoded = HomeRowCuration(encodedString: encoded!)

        XCTAssertEqual(decoded?.entries.count, HomeRowCuration.maxEntries)
        XCTAssertEqual(HomeRowCuration.maxEntries, 30)
        // First occurrences win, in order, unique.
        XCTAssertEqual(decoded?.entries.first, HomeRowCuration.Entry(kind: .genre, value: "G0"))
        XCTAssertEqual(Set(decoded!.entries.map(\.id)).count, decoded!.entries.count)
    }
}
