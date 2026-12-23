import XCTest
@testable import Finlet

// MARK: - What the demo seed writes
//
// `applyDemoSession` reads launch arguments, a keychain and a persistence
// store, so it cannot be called from a test. The DECISION inside it can, and
// it is the one worth pinning: whether to write the fake profile and the
// `"demo-token"` alongside the server record.
//
// This is a rule and not a detail because both wrong answers are quiet.
// Writing the fake session when a real sign-in is coming hands a real
// Jellyfin a token it never issued — the app comes up with a server, a
// profile and a Home shell, and then fails every request, which photographs
// almost exactly like a working app. Withholding it when NO sign-in is coming
// strands every mock run at the profile picker.

// `FinletLaunchHooks` is @MainActor (it writes the store's persistence and
// keychain), so the tests are too. `seed` itself touches nothing.
@MainActor
final class FinletDemoSeedTests: XCTestCase {

    /// `--mt-demo-signin=<user>` present: the session is about to be earned
    /// by `AppStore.signIn`, so the seed must stop at the server record.
    func testARealSignInSeedsTheServerOnly() {
        XCTAssertEqual(
            FinletLaunchHooks.seed(hasSignInUser: true),
            .serverOnly
        )
    }

    /// No sign-in argument: the mock-server shape, where nothing on the other
    /// end checks the token and the point of the hook is to skip the picker.
    func testNoSignInSeedsTheWholeFakeSession() {
        XCTAssertEqual(
            FinletLaunchHooks.seed(hasSignInUser: false),
            .fullSession
        )
    }
}
