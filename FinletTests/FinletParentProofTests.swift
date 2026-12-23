import XCTest
@testable import Finlet

// MARK: - The parent-proof gate
// The fork hosts the gate but decides nothing about it: the challenge, the
// judging, and the 3-strike ladder are all AppStore's, shared verbatim with
// the 16 app. What is worth pinning from here is the presentation logic the
// fork added, plus the one shared contract the sheet leans on — that a math
// challenge's stated question and its answer actually agree. The generator
// picks an operation at random, so a wrong arm would surface intermittently
// in a kid's hands rather than in a build.

final class FinletParentProofTests: XCTestCase {

    // MARK: Lockout countdown

    func testLockoutTextIsMinutesAndPaddedSeconds() {
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 0), "0:00")
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 5), "0:05")
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 59), "0:59")
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 60), "1:00")
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 61), "1:01")
        // The escalation ladder's own steps: 60s, 5min, 15min.
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 300), "5:00")
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 900), "15:00")
    }

    // A cooldown of 0.3s must not read as "0:00", which looks unlocked while
    // the store is still refusing every guess.
    func testPartialSecondsRoundUpSoTheCountdownNeverLies() {
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 0.3), "0:01")
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: 59.2), "1:00")
    }

    func testNegativeRemainingClampsToZero() {
        XCTAssertEqual(FinletParentProofSheet.lockoutText(remaining: -10), "0:00")
    }

    func testInlineSettingsGateDoesNotAutofocus() {
        XCTAssertFalse(FinletProofSheet.shouldAutofocusEntry(chrome: .inline))
    }

    func testSheetGateStillAutofocuses() {
        XCTAssertTrue(FinletProofSheet.shouldAutofocusEntry(chrome: .sheet(onCancel: {})))
    }
}

// MARK: - The shared challenge generator

@MainActor
final class MathChallengeTests: XCTestCase {

    private func makeStore() -> AppStore {
        AppStore(
            api: JellyfinClient(),
            downloads: DownloadManager(api: JellyfinClient()),
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: PersistenceStore(),
            keychain: KeychainStore()
        )
    }

    // Every draw must be a problem whose printed form evaluates to the answer
    // the gate will accept. Looped, because the operation is chosen at random
    // and a broken arm would otherwise appear in maybe a third of launches.
    func testEveryChallengeQuestionEvaluatesToItsAnswer() {
        let store = makeStore()
        for _ in 0..<400 {
            let challenge = store.mathChallenge()
            XCTAssertEqual(
                Self.evaluate(challenge.question), challenge.answer,
                "question \(challenge.question) does not equal \(challenge.answer)"
            )
        }
    }

    // A negative answer cannot be typed on a number pad, so it would be an
    // unanswerable gate. The generator orders subtraction to prevent it.
    func testAnswersAreNeverNegative() {
        let store = makeStore()
        for _ in 0..<400 {
            XCTAssertGreaterThanOrEqual(store.mathChallenge().answer, 0)
        }
    }

    /// Evaluates the generator's own printed forms — note the MINUS SIGN
    /// (U+2212), not a hyphen, which is what the question strings use.
    private static func evaluate(_ question: String) -> Int? {
        for (symbol, op) in [("+", (+)), ("−", (-)), ("×", (*))] as [(String, (Int, Int) -> Int)] {
            let parts = question.components(separatedBy: " \(symbol) ")
            if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) {
                return op(a, b)
            }
        }
        return nil
    }
}
