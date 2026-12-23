import XCTest
@testable import MovieTime

final class SmokeTests: XCTestCase {
    func testTicksConversion() {
        XCTAssertEqual(JellyfinTicks.seconds(from: 600_000_000), 60)
        XCTAssertEqual(JellyfinTicks.ticks(fromSeconds: 60), 600_000_000)
    }

    func testParentalRatingBlocking() {
        XCTAssertFalse(ParentalRating.isBlocked(itemRating: "TV-Y", limit: .tvY))
        XCTAssertTrue(ParentalRating.isBlocked(itemRating: "TV-Y7", limit: .tvY))
        XCTAssertFalse(ParentalRating.isBlocked(itemRating: "G", limit: .pg))
        XCTAssertTrue(ParentalRating.isBlocked(itemRating: "PG-13", limit: .pg))
        // No rating → blocked; unknown
        // rating → blocked.
        XCTAssertTrue(ParentalRating.isBlocked(itemRating: nil, limit: .tvY))
        XCTAssertTrue(ParentalRating.isBlocked(itemRating: "  ", limit: .pg))
        XCTAssertTrue(ParentalRating.isBlocked(itemRating: "XYZ", limit: .pg))
    }
}
