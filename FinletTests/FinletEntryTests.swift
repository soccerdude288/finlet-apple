import XCTest
@testable import Finlet

@MainActor
final class FinletRentalStoreEntryTests: XCTestCase {
    func testStoreEntryRequiresAnActiveOnlineProfileAndOptIn() {
        let visible = FinletRentalStoreEntry.isVisible(
            hasProfile: true, enabled: true, available: true, offline: false
        )
        XCTAssertTrue(visible)
        XCTAssertFalse(FinletRentalStoreEntry.isVisible(
            hasProfile: false, enabled: true, available: true, offline: false
        ))
        XCTAssertFalse(FinletRentalStoreEntry.isVisible(
            hasProfile: true, enabled: false, available: true, offline: false
        ))
        XCTAssertFalse(FinletRentalStoreEntry.isVisible(
            hasProfile: true, enabled: true, available: false, offline: false
        ))
        XCTAssertFalse(FinletRentalStoreEntry.isVisible(
            hasProfile: true, enabled: true, available: true, offline: true
        ))
    }
}

// MARK: - The entry path
//
// The fork's first two screens are mostly presentation over AppStore, and the
// store's own rules are already covered by the 16 app's 711 tests. What is NOT
// covered anywhere else is the arbitration the fork introduced: ONE full-screen
// slot, shared by server setup and the profile picker, derived from four
// independent pieces of store state. SwiftUI cannot present two covers at once,
// so a wrong answer here is not a cosmetic bug — it is either a stranded parent
// (setup hidden behind a picker with no server to list) or a shell rendering
// for nobody.

final class FinletEntryStageTests: XCTestCase {

    // MARK: First run

    /// Empty servers alone are no longer setup: that state is the pre-
    /// bootstrap flash. True first run raises `showServerSetup` from
    /// bootstrap once persistence has been checked.
    func testEmptyServersWithoutTheSetupFlagWait() {
        XCTAssertNil(
            FinletEntryStage.stage(
                hasServers: false, hasProfile: false,
                showServerSetup: false, showProfilePicker: false
            )
        )
    }

    /// Bootstrap's first-run path: no servers, flag raised → setup.
    func testNoServerWithSetupFlagMeansSetup() {
        XCTAssertEqual(
            FinletEntryStage.stage(
                hasServers: false, hasProfile: false,
                showServerSetup: true, showProfilePicker: false
            ),
            .serverSetup
        )
    }

    // A stale profile with no server left (the record was removed) still
    // lands on setup once bootstrap raises the flag.
    func testNoServerBeatsAProfileWhenSetupIsRaised() {
        XCTAssertEqual(
            FinletEntryStage.stage(
                hasServers: false, hasProfile: true,
                showServerSetup: true, showProfilePicker: false
            ),
            .serverSetup
        )
    }

    /// Pre-bootstrap with a stale in-memory profile must not flash setup.
    func testEmptyServersIgnoreAStaleProfileUntilBootstrap() {
        XCTAssertNil(
            FinletEntryStage.stage(
                hasServers: false, hasProfile: true,
                showServerSetup: false, showProfilePicker: false
            )
        )
    }

    // MARK: Change servers mid-session

    /// `beginAddServer()` raises `showServerSetup` while a profile is still
    /// active. If the picker outranked setup here, "change server" would open
    /// the picker instead — the exact bug this ordering exists to prevent.
    func testShowServerSetupOutranksAnActiveSession() {
        XCTAssertEqual(
            FinletEntryStage.stage(
                hasServers: true, hasProfile: true,
                showServerSetup: true, showProfilePicker: false
            ),
            .serverSetup
        )
    }

    func testShowServerSetupOutranksTheProfilePicker() {
        XCTAssertEqual(
            FinletEntryStage.stage(
                hasServers: true, hasProfile: true,
                showServerSetup: true, showProfilePicker: true
            ),
            .serverSetup
        )
    }

    // MARK: The picker

    func testAServerWithoutAProfileOpensThePicker() {
        XCTAssertEqual(
            FinletEntryStage.stage(
                hasServers: true, hasProfile: false,
                showServerSetup: false, showProfilePicker: false
            ),
            .profilePicker
        )
    }

    func testSwitchProfileOpensThePickerOverALiveSession() {
        XCTAssertEqual(
            FinletEntryStage.stage(
                hasServers: true, hasProfile: true,
                showServerSetup: false, showProfilePicker: true
            ),
            .profilePicker
        )
    }

    // MARK: The shell

    /// The one combination that shows the app: a server, a signed-in profile,
    /// and nothing requested. If this ever returns non-nil the fork is
    /// unusable, because the cover would never come down.
    func testAServerAndAProfileShowTheShell() {
        XCTAssertNil(
            FinletEntryStage.stage(
                hasServers: true, hasProfile: true,
                showServerSetup: false, showProfilePicker: false
            )
        )
    }

    /// Exhaustive: of 16 input combinations, the shell (nil) is reachable
    /// when setup is down and either (a) servers+profile with picker down,
    /// or (b) no servers yet (pre-bootstrap wait). Setup and picker still
    /// claim every other state.
    func testShellAndWaitStatesAreTheOnlyNils() {
        var nilStates = 0
        for hasServers in [false, true] {
            for hasProfile in [false, true] {
                for setup in [false, true] {
                    for picker in [false, true] {
                        let stage = FinletEntryStage.stage(
                            hasServers: hasServers, hasProfile: hasProfile,
                            showServerSetup: setup, showProfilePicker: picker
                        )
                        if stage == nil { nilStates += 1 }
                    }
                }
            }
        }
        // Pre-bootstrap wait: 4 (hasServers false × profile × picker) with
        // setup false, plus the one live-shell state = 5.
        XCTAssertEqual(nilStates, 5)
    }

    func testStageIdentitiesAreDistinct() {
        XCTAssertNotEqual(FinletEntryStage.serverSetup.id, FinletEntryStage.profilePicker.id)
    }
}

// MARK: - Server setup formatting

final class FinletServerSetupTests: XCTestCase {

    func testOlderDiscoveryCannotReplaceNewerResultsOrClearItsSpinner() throws {
        var scan = FinletServerDiscoveryScan()
        let old = DiscoveredServer(
            id: "old", name: "Old", url: try XCTUnwrap(URL(string: "http://old.local"))
        )
        let current = DiscoveredServer(
            id: "current", name: "Current", url: try XCTUnwrap(URL(string: "http://current.local"))
        )

        scan.begin(generation: 0)
        scan.begin(generation: 1)
        scan.finish(generation: 0, servers: [old], cancelled: false)
        XCTAssertTrue(scan.scanning)
        XCTAssertTrue(scan.found.isEmpty)

        scan.finish(generation: 1, servers: [current], cancelled: false)
        scan.finish(generation: 0, servers: [old], cancelled: false)
        XCTAssertFalse(scan.scanning)
        XCTAssertEqual(scan.found, [current])
    }

    func testCancelledDiscoveryCannotPublishResults() throws {
        var scan = FinletServerDiscoveryScan()
        let server = DiscoveredServer(
            id: "cancelled", name: "Cancelled",
            url: try XCTUnwrap(URL(string: "http://cancelled.local"))
        )

        scan.begin(generation: 0)
        scan.finish(generation: 0, servers: [server], cancelled: true)
        XCTAssertTrue(scan.scanning)
        XCTAssertTrue(scan.found.isEmpty)
    }

    func testCancelledAttemptCannotHideNewSpinner() {
        var attempt = FinletServerConnectAttempt()
        let old = attempt.begin(host: "old server")
        attempt.cancel()
        let current = attempt.begin(host: "new server")

        XCTAssertFalse(attempt.finish(generation: old, succeeded: false))
        XCTAssertEqual(attempt.connectingTo, "new server")
        XCTAssertTrue(attempt.finish(generation: current, succeeded: true))
        XCTAssertEqual(attempt.connectingTo, "new server")
    }

    func testCancelledAttemptCannotReplaceNewFailureResult() {
        var attempt = FinletServerConnectAttempt()
        let old = attempt.begin(host: "old server")
        attempt.cancel()
        let current = attempt.begin(host: "new server")

        XCTAssertTrue(attempt.finish(generation: current, succeeded: false))
        XCTAssertNil(attempt.connectingTo)
        XCTAssertFalse(attempt.finish(generation: old, succeeded: true))
        XCTAssertNil(attempt.connectingTo)
    }

    func testActiveFailureReturnsToEditableSetup() {
        var attempt = FinletServerConnectAttempt()
        let current = attempt.begin(host: "unreachable server")

        XCTAssertTrue(attempt.finish(generation: current, succeeded: false))
        XCTAssertNil(attempt.connectingTo)
    }

    @MainActor
    func testStopTryingCancelsHeldTaskAndLetsNextAttemptFinish() async throws {
        let action = FinletServerConnectAction()
        let url = try XCTUnwrap(URL(string: "http://jellyfin.local"))
        let oldStarted = expectation(description: "old connection started")
        let nextStarted = expectation(description: "next connection started")
        var finishOld: CheckedContinuation<Bool, Never>?
        var finishNext: CheckedContinuation<Bool, Never>?
        var connectError: String? = "Couldn't reach that address"

        let oldTask = action.begin(to: url, host: "old server") { _ in
            await withCheckedContinuation { continuation in
                finishOld = continuation
                oldStarted.fulfill()
            }
        }
        await fulfillment(of: [oldStarted], timeout: 2)
        XCTAssertEqual(action.connectingTo, "old server")
        XCTAssertNotNil(action.connectTask)

        action.cancel { connectError = nil }
        XCTAssertTrue(oldTask.isCancelled)
        XCTAssertNil(action.connectTask)
        XCTAssertNil(action.connectingTo) // The manual fields are editable again.
        XCTAssertNil(connectError)

        let nextTask = action.begin(to: url, host: "next server") { _ in
            await withCheckedContinuation { continuation in
                finishNext = continuation
                nextStarted.fulfill()
            }
        }
        await fulfillment(of: [nextStarted], timeout: 2)
        finishOld?.resume(returning: false)
        await oldTask.value
        XCTAssertEqual(action.connectingTo, "next server")
        XCTAssertNotNil(action.connectTask)

        finishNext?.resume(returning: true)
        await nextTask.value
        XCTAssertEqual(action.connectingTo, "next server")
        XCTAssertNil(action.connectTask)
    }

    func testHostLabelKeepsThePortAParentTyped() throws {
        let url = try XCTUnwrap(URL(string: "http://192.168.1.50:8096"))
        XCTAssertEqual(FinletServerSetupScreen.hostLabel(for: url), "192.168.1.50:8096")
    }

    /// A URL with no explicit port shows the host alone rather than "…:nil"
    /// or a port the user never typed.
    func testHostLabelOmitsAnAbsentPort() throws {
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example.com"))
        XCTAssertEqual(FinletServerSetupScreen.hostLabel(for: url), "jellyfin.example.com")
    }

    // MARK: Accessibility type sizes

    func testStatusLineStacksOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletServerSetupStatus.stacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletServerSetupStatus.stacks(isAccessibilitySize: true))
    }
}

// MARK: - Profile tiles

final class FinletProfilePickerTests: XCTestCase {

    func testInitialIsTheFirstLetterUppercased() {
        XCTAssertEqual(FinletProfilePicker.initial(of: "nina"), "N")
        XCTAssertEqual(FinletProfilePicker.initial(of: "Ivy"), "I")
    }

    func testInitialIgnoresLeadingSpace() {
        XCTAssertEqual(FinletProfilePicker.initial(of: "  Alex"), "A")
    }

    /// A server can hold a nameless account; a tile with no letter is better
    /// than a crash on `first!`.
    func testInitialFallsBackForAnEmptyName() {
        XCTAssertEqual(FinletProfilePicker.initial(of: ""), "?")
        XCTAssertEqual(FinletProfilePicker.initial(of: "   "), "?")
    }

    func testInitialHandlesAnEmojiName() {
        XCTAssertEqual(FinletProfilePicker.initial(of: "🦈 Shark"), "🦈")
    }

    // MARK: What VoiceOver says

    /// The active profile is never announced as locked, because re-entering it
    /// asks for nothing — announcing a wall that is not there would send a kid
    /// to find a grown-up for no reason.
    func testTheActiveProfileIsAnnouncedAsWatchingNotLocked() {
        XCTAssertEqual(
            FinletProfilePicker.accessibilityLabel(name: "Nina", locked: true, isActive: true),
            "Nina, watching now"
        )
    }

    func testALockedProfileSaysSo() {
        XCTAssertEqual(
            FinletProfilePicker.accessibilityLabel(name: "Alex", locked: true, isActive: false),
            "Alex, locked"
        )
    }

    func testAnOpenProfileIsJustItsName() {
        XCTAssertEqual(
            FinletProfilePicker.accessibilityLabel(name: "Ivy", locked: false, isActive: false),
            "Ivy"
        )
    }

    /// Two profiles with the same initial must not share a tile colour —
    /// identical grey circles tell nobody apart. Pin stability per id
    /// and that the helper lands in the shared palette.
    func testTileColorIsStablePerUserID() {
        let a = JellyfinUser(id: "user-a", name: "Ivy")
        let again = JellyfinUser(id: "user-a", name: "Other")
        XCTAssertEqual(
            FinletProfilePicker.tileColor(for: a),
            FinletProfilePicker.tileColor(for: again)
        )
        let palette = Palette.avatarGradients.map(\.0)
        XCTAssertTrue(palette.contains(FinletProfilePicker.tileColor(for: a)))
        XCTAssertEqual(FinletProfilePicker.tileColor(for: a), palette[3],
                       "user-a must keep the same FNV-1a palette index across launches")
    }

    /// Known-user password gates must refuse an empty submit — a blank
    /// SecureField used to fire `submitPassword("")`.
    func testKnownUserPasswordRejectsEmptySubmit() {
        XCTAssertFalse(FinletProfilePicker.canSubmitKnownUserPassword(""))
        XCTAssertTrue(FinletProfilePicker.canSubmitKnownUserPassword("secret"))
    }

    // MARK: Accessibility type sizes

    /// The avatar circle and its glyphs widen with the same card scale so
    /// decorative type tracks AX preference without clipping.
    func testAvatarWidensAtAccessibilitySizes() {
        XCTAssertEqual(
            FinletProfileAvatar.diameter(isAccessibilitySize: false),
            FinletProfileAvatar.baseDiameter
        )
        XCTAssertEqual(
            FinletProfileAvatar.diameter(isAccessibilitySize: true),
            FinletProfileAvatar.baseDiameter * CardDynamicTypeWidth.accessibilityScale
        )
        XCTAssertEqual(
            FinletProfileAvatar.glyphPointSize(isAccessibilitySize: true),
            FinletProfileAvatar.baseGlyph * CardDynamicTypeWidth.accessibilityScale
        )
        XCTAssertEqual(
            FinletProfileAvatar.initialPointSize(isAccessibilitySize: true),
            FinletProfileAvatar.baseInitial * CardDynamicTypeWidth.accessibilityScale
        )
    }
}
