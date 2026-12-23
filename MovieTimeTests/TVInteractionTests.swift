import XCTest
@testable import MovieTime

// MARK: - TV back-cascade + settings-row cycling (focus-free logic)

final class TVInteractionTests: XCTestCase {

    // MARK: Back cascade ordering (gate → player → pop → home → picker)

    func testGateWinsOverEverything() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: true, playerOpen: true, routeDepth: 3, atHome: false, hasProfile: true),
            .closeGate
        )
    }

    func testPlayerClosesBeforePoppingRoutes() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: false, playerOpen: true, routeDepth: 3, atHome: false, hasProfile: true),
            .closePlayer
        )
    }

    func testDeepStackPops() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: false, playerOpen: false, routeDepth: 2, atHome: false, hasProfile: true),
            .popRoute
        )
    }

    func testRootNonHomeSectionGoesHome() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: false, playerOpen: false, routeDepth: 1, atHome: false, hasProfile: true),
            .goHome
        )
    }

    func testHomeGoesToProfilePicker() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: false, playerOpen: false, routeDepth: 1, atHome: true, hasProfile: true),
            .showProfiles
        )
    }

    func testPickerLetsTheSystemSuspend() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: false, playerOpen: false, routeDepth: 1, atHome: true, hasProfile: false),
            .none
        )
    }

    /// A pushed route pops even while not at home — pop must come before the
    /// go-home step or Detail-from-Browse would jump straight to Home.
    func testPopBeatsGoHome() {
        XCTAssertEqual(
            TVBackCascade.action(gateOpen: false, playerOpen: false, routeDepth: 4, atHome: false, hasProfile: true),
            .popRoute
        )
    }

    // MARK: Choice cycling (SELECT advances and wraps)

    func testCycleAdvances() {
        XCTAssertEqual(tvCycledValue(in: ["Standard", "High"], after: "Standard"), "High")
    }

    func testCycleWraps() {
        XCTAssertEqual(tvCycledValue(in: ["Standard", "High"], after: "High"), "Standard")
    }

    func testKidRatingCycleOrder() {
        XCTAssertEqual(tvCycledValue(in: KidRating.allCases, after: .tvY), .tvY7)
        XCTAssertEqual(tvCycledValue(in: KidRating.allCases, after: .tvY7), .pg)
        XCTAssertEqual(tvCycledValue(in: KidRating.allCases, after: .pg), .tvY)
    }

    func testUnknownCurrentLandsOnFirstOption() {
        XCTAssertEqual(tvCycledValue(in: ["A", "B", "C"], after: "Z"), "A")
    }

    func testEmptyOptionsReturnCurrent() {
        XCTAssertEqual(tvCycledValue(in: [String](), after: "X"), "X")
    }

    // MARK: Server setup attempt ownership

    func testCancelLeavesSetupEditableAndRejectsLateCompletion() {
        var state = TVServerConnectAttempt()
        let first = state.begin()
        XCTAssertTrue(state.isConnecting)

        state.cancel()
        XCTAssertFalse(state.isConnecting)
        XCTAssertFalse(state.owns(first))
        XCTAssertFalse(state.finish(first))
        XCTAssertFalse(state.isConnecting)
    }

    func testLateFirstCompletionCannotFinishSecondAttempt() {
        var state = TVServerConnectAttempt()
        let first = state.begin()
        state.cancel()
        let second = state.begin()

        XCTAssertFalse(state.finish(first))
        XCTAssertTrue(state.isConnecting)
        XCTAssertTrue(state.owns(second))

        XCTAssertTrue(state.finish(second))
        XCTAssertFalse(state.isConnecting)
        XCTAssertFalse(state.finish(first))
    }
}
