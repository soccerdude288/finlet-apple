import XCTest
@testable import Finlet

// MARK: - FinletRoute
// FinletRoute exists because the shared `Route` is only Equatable and carries
// whole MediaItem DTOs, which NavigationStack(path:) cannot use. The two
// properties that buys — Hashable identity and Codable state restoration —
// are only real if they are checked, and GridKindKey's whole job is to map
// losslessly back onto the shared GridKind.

final class FinletRouteTests: XCTestCase {

    private let allRoutes: [FinletRoute] = [
        .detail(itemID: "abc"),
        .detail(itemID: "abc", rowKey: "genre-Comedy"),
        .grid(title: "Favorites", kind: .favorites),
        .grid(title: "Bluey", kind: .library(viewID: "v1", collectionType: "tvshows")),
        .grid(title: "No Type", kind: .library(viewID: "v2", collectionType: nil)),
        .grid(title: "Dinosaurs", kind: .tag("dinosaurs")),
        .grid(title: "Comedy", kind: .genre("Comedy")),
        .grid(title: "Everything", kind: .everything),
        .grid(title: "Mix", kind: .playlist(id: "p9")),
        .settingsSection(.playback),
        .settingsSection(.parental),
        .viewingReport(userID: "kid-1"),
        .viewingReport(userID: nil),
        .serverConnections,
    ]

    // State restoration is the reason path elements stay small and Codable;
    // a route that cannot survive a round-trip silently breaks it.
    func testEveryRouteSurvivesACodableRoundTrip() throws {
        for route in allRoutes {
            let data = try JSONEncoder().encode(route)
            let decoded = try JSONDecoder().decode(FinletRoute.self, from: data)
            XCTAssertEqual(decoded, route)
        }
    }

    // NavigationStack diffs paths by value: two distinct destinations that
    // compare equal would collapse into one push.
    func testDistinctRoutesAreDistinct() {
        let hashes = Set(allRoutes.map { $0.hashValue })
        XCTAssertEqual(hashes.count, allRoutes.count, "two routes collided")

        for (i, a) in allRoutes.enumerated() {
            for (j, b) in allRoutes.enumerated() where i != j {
                XCTAssertNotEqual(a, b)
            }
        }
    }

    func testSameRouteIsEqualAndHashesAlike() {
        let a = FinletRoute.grid(title: "Dinosaurs", kind: .tag("dinosaurs"))
        let b = FinletRoute.grid(title: "Dinosaurs", kind: .tag("dinosaurs"))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.hashValue, b.hashValue)
    }

    // A grid pushed with the same kind but a different title is a different
    // screen — the title is displayed, so it must not be dropped from identity.
    func testGridTitleParticipatesInIdentity() {
        XCTAssertNotEqual(
            FinletRoute.grid(title: "Favorites", kind: .favorites),
            FinletRoute.grid(title: "Loved", kind: .favorites)
        )
    }

    // Two cards for the same title (overlapping Home rows, Home+Browse) must
    // not share a zoom source id — the row key is what keeps them apart, and
    // it participates in route identity so the destination names the card
    // that was tapped.
    func testDetailRowKeyParticipatesInIdentity() {
        XCTAssertNotEqual(
            FinletRoute.detail(itemID: "abc"),
            FinletRoute.detail(itemID: "abc", rowKey: "genre-Comedy")
        )
        XCTAssertNotEqual(
            FinletRoute.detail(itemID: "abc", rowKey: "keepWatching"),
            FinletRoute.detail(itemID: "abc", rowKey: "nextUp")
        )
        XCTAssertEqual(
            FinletRoute.detail(itemID: "abc"),
            FinletRoute.detail(itemID: "abc", rowKey: nil)
        )
    }

    func testZoomSourceIDComposesRowKeyAndItemID() {
        XCTAssertEqual(
            FinletRoute.zoomSourceID(itemID: "m1", rowKey: "genre-Comedy"),
            "genre-Comedy/m1"
        )
    }
}

// MARK: - GridKindKey → GridKind

final class GridKindKeyTests: XCTestCase {

    func testEveryKeyMapsOntoItsSharedGridKind() {
        let pairs: [(GridKindKey, GridKind)] = [
            (.library(viewID: "v1", collectionType: "movies"),
             .library(viewID: "v1", collectionType: "movies")),
            (.library(viewID: "v2", collectionType: nil),
             .library(viewID: "v2", collectionType: nil)),
            (.tag("dinosaurs"), .tag("dinosaurs")),
            (.genre("Comedy"), .genre("Comedy")),
            (.favorites, .favorites),
            (.everything, .everything),
            (.playlist(id: "p9"), .playlist(id: "p9")),
        ]

        for (key, expected) in pairs {
            XCTAssertEqual(key.gridKind, expected)
        }
    }

    // Guards the mapping against a case being added to GridKindKey and wired
    // to the wrong GridKind — the failure mode a switch cannot catch, because
    // every arm still compiles.
    func testDistinctKeysProduceDistinctGridKinds() {
        let keys: [GridKindKey] = [
            .library(viewID: "v1", collectionType: "movies"),
            .library(viewID: "v1", collectionType: nil),
            .tag("x"),
            .genre("x"),
            .favorites,
            .everything,
            .playlist(id: "x"),
        ]
        for (i, a) in keys.enumerated() {
            for (j, b) in keys.enumerated() where i != j {
                XCTAssertNotEqual(a.gridKind, b.gridKind)
            }
        }
    }

    // The zoom namespace is app-wide, so two grids showing different queries
    // must never give the same title the same source id (
    // every grid used to key on the shared "grid" width kind). The search
    // grid's literal "search" and a Detail rail's "detail.<id>.<role>" must
    // stay clear of these too.
    func testZoomKeysAreDistinctPerQueryAndNeverTheSharedWidthKind() {
        // Same pairs as testDistinctKeysProduceDistinctGridKinds: a
        // library's collectionType selects the item types fetched, so the
        // same view with and without one shows different items.
        let keys: [GridKindKey] = [
            .library(viewID: "v1", collectionType: "movies"),
            .library(viewID: "v1", collectionType: nil),
            .tag("x"),
            .genre("x"),
            .favorites,
            .everything,
            .playlist(id: "x"),
        ]
        let zoomKeys = keys.map(\.zoomKey)
        XCTAssertEqual(Set(zoomKeys).count, keys.count, "\(zoomKeys)")
        for key in zoomKeys {
            XCTAssertNotEqual(key, "grid")
            XCTAssertNotEqual(key, "search")
            XCTAssertFalse(key.hasPrefix("detail."))
        }
        XCTAssertEqual(GridKindKey.genre("Comedy").zoomKey, "grid.genre.Comedy")
        XCTAssertEqual(
            FinletRoute.zoomSourceID(itemID: "m1", rowKey: GridKindKey.genre("Comedy").zoomKey),
            "grid.genre.Comedy/m1"
        )
    }

    func testKeysAreCodable() throws {
        let key = GridKindKey.library(viewID: "v1", collectionType: "tvshows")
        let decoded = try JSONDecoder().decode(
            GridKindKey.self, from: JSONEncoder().encode(key)
        )
        XCTAssertEqual(decoded.gridKind, key.gridKind)
    }
}

// MARK: - SettingsSection

final class SettingsSectionTests: XCTestCase {

    func testEverySectionHasATitleAndSymbol() {
        for section in SettingsSection.allCases {
            XCTAssertFalse(section.title.isEmpty)
            XCTAssertFalse(section.symbol.isEmpty)
        }
    }

    // The raw values are the persisted form of a navigation path element;
    // renaming one silently invalidates a restored path.
    func testRawValuesAreStable() {
        XCTAssertEqual(
            SettingsSection.allCases.map(\.rawValue),
            ["playback", "downloads", "parental", "appearance", "about"]
        )
    }

    func testTitlesAreUnique() {
        let titles = Set(SettingsSection.allCases.map(\.title))
        XCTAssertEqual(titles.count, SettingsSection.allCases.count)
    }
}
