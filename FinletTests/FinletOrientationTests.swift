import XCTest
import UIKit
@testable import Finlet

// MARK: - The orientation gate
//
// `setPlayerActive` cannot be tested without a UIWindowScene, and the parts
// of it that matter are UIKit calls rather than decisions. The DECISION is
// `mask(idiom:playerIsOnScreen:)`, and that is what is pinned here.
//
// It is worth pinning because both directions are silently wrong rather than
// loudly wrong. Too narrow and the player is a letterbox on a phone that will
// not turn — the bug this whole file exists because of, and one that looks
// exactly like a working app in a screenshot. Too wide and the SHELL rotates,
// landing Home and Browse in a landscape they have no layout for.

final class FinletOrientationMaskTests: XCTestCase {

    // MARK: iPhone

    /// The whole point: landscape becomes available, and only here.
    func testPhoneWithPlayerAllowsLandscape() {
        let mask = FinletOrientationGate.mask(idiom: .phone, playerIsOnScreen: true)
        XCTAssertTrue(mask.contains(.landscapeLeft))
        XCTAssertTrue(mask.contains(.landscapeRight))
    }

    /// `.allButUpsideDown`, not `.all` — the 16 app's choice, kept. Upside
    /// down on a phone is a hand-off gesture nobody makes on purpose.
    func testPhoneWithPlayerExcludesUpsideDown() {
        let mask = FinletOrientationGate.mask(idiom: .phone, playerIsOnScreen: true)
        XCTAssertFalse(mask.contains(.portraitUpsideDown))
    }

    /// The shell is portrait-only, and this is what holds it there. If this
    /// ever answers landscape, Home and Browse rotate into a layout that was
    /// never designed.
    func testPhoneWithoutPlayerIsPortraitOnly() {
        XCTAssertEqual(
            FinletOrientationGate.mask(idiom: .phone, playerIsOnScreen: false),
            .portrait
        )
    }

    // MARK: iPad

    /// iPad is landscape throughout and never consults the player state —
    /// the fork's iPad layout is landscape the way the 16 app's is. Asserted
    /// for BOTH player states, because the guard that makes this true is an
    /// early return that a later edit could easily drop.
    func testPadIsLandscapeRegardlessOfPlayer() {
        for playing in [true, false] {
            XCTAssertEqual(
                FinletOrientationGate.mask(idiom: .pad, playerIsOnScreen: playing),
                .landscape,
                "iPad should be landscape with playerIsOnScreen = \(playing)"
            )
        }
    }

    /// Anything that is not a phone takes the iPad branch. `.unspecified` is
    /// the value UIKit hands back when the idiom is not yet resolved, and it
    /// must not fall into the portrait-only arm — a shell locked to portrait
    /// on a device the app never identified is the harder failure to spot.
    func testUnspecifiedIdiomTakesTheNonPhoneBranch() {
        XCTAssertEqual(
            FinletOrientationGate.mask(idiom: .unspecified, playerIsOnScreen: false),
            .landscape
        )
    }
}

// MARK: - The turn request
//
// The bug this fixed: the gate widened the mask and
// the phone never turned, because widening is permission and nobody had
// asked. `turnRequest` is the ask, split out the same way `mask` is so the
// decision can be pinned without a UIWindowScene. `playerDidAppear` issues
// it once the cover has landed and after a mask refresh; that timing is
// UIKit's rule and cannot be asserted here, only read at the call site.

final class FinletOrientationTurnRequestTests: XCTestCase {

    /// The fix itself: a phone is asked to turn to landscape once the
    /// player is on screen. Either side — the system picks the one nearest to
    /// how the phone is held, and a kid holding it "wrong" must not be
    /// handed an upside-down show.
    func testPhonePlayerUpAsksForLandscape() {
        let turn = FinletOrientationGate.turnRequest(idiom: .phone, playerIsOnScreen: true)
        XCTAssertEqual(turn, .landscape)
        XCTAssertTrue(turn?.contains(.landscapeLeft) ?? false)
        XCTAssertTrue(turn?.contains(.landscapeRight) ?? false)
        XCTAssertFalse(turn?.contains(.portrait) ?? true)
    }

    /// The snap-back, now expressed through the same function: the shell
    /// behind the player has no landscape layout.
    func testPhonePlayerDownAsksForPortrait() {
        XCTAssertEqual(
            FinletOrientationGate.turnRequest(idiom: .phone, playerIsOnScreen: false),
            .portrait
        )
    }

    /// Whatever is asked for must be something the delegate will allow at
    /// that moment, or UIKit refuses the request and the phone stays put —
    /// the silent failure this whole file is about.
    func testTurnRequestIsAlwaysWithinTheMask() {
        for playing in [true, false] {
            let mask = FinletOrientationGate.mask(idiom: .phone, playerIsOnScreen: playing)
            let turn = FinletOrientationGate.turnRequest(idiom: .phone, playerIsOnScreen: playing)
            XCTAssertNotNil(turn)
            XCTAssertTrue(
                mask.contains(turn ?? []),
                "turn \(String(describing: turn)) is outside mask \(mask) with playerIsOnScreen = \(playing)"
            )
        }
    }

    /// An iPad is never asked to turn: it is landscape throughout, and a
    /// geometry request on a window that is already there still animates.
    func testPadIsNeverAskedToTurn() {
        for playing in [true, false] {
            XCTAssertNil(
                FinletOrientationGate.turnRequest(idiom: .pad, playerIsOnScreen: playing),
                "iPad should not be asked to turn with playerIsOnScreen = \(playing)"
            )
        }
        XCTAssertNil(FinletOrientationGate.turnRequest(idiom: .unspecified, playerIsOnScreen: true))
    }
}
