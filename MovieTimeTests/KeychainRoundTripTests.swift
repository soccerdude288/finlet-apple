import XCTest
@testable import MovieTime

/// Exercises the REAL Keychain (not the UserDefaults test mode) inside the
/// app host — catches signing/entitlement issues that break token storage.
final class KeychainRoundTripTests: XCTestCase {
    func testRealKeychainRoundTrip() {
        let keychain = KeychainStore()
        keychain.setToken("tok-test", serverID: "test-srv", userID: "test-user")
        XCTAssertEqual(keychain.token(serverID: "test-srv", userID: "test-user"), "tok-test")
        keychain.deleteTokens(serverID: "test-srv")
        XCTAssertNil(keychain.token(serverID: "test-srv", userID: "test-user"))
    }
}
