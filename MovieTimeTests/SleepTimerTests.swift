import XCTest
import Combine
@testable import MovieTime

// MARK: - Sleep timer (bedtime tool)
// Pure state-machine rules plus the store-level lifecycle (set → announce,
// fire → consume, close → clear). The timer lives in the AppStore so it
// survives Up Next chaining — the "across a chain" tests pin exactly that.

final class SleepTimerRulesTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: Mode transitions

    func testOptionToModeTransitions() {
        XCTAssertEqual(SleepTimer.mode(for: .off, now: t0), .off)
        XCTAssertEqual(SleepTimer.mode(for: .afterThisEpisode, now: t0), .afterThisEpisode)
        XCTAssertEqual(
            SleepTimer.mode(for: .minutes(30), now: t0),
            .timed(endsAt: t0.addingTimeInterval(30 * 60))
        )
        XCTAssertEqual(
            SleepTimer.mode(for: .minutes(60), now: t0),
            .timed(endsAt: t0.addingTimeInterval(60 * 60))
        )
    }

    /// One coherence test instead of restating the constants: every listed
    /// menu row must be distinct (checkmark identity), include an "Off" row,
    /// and arm a mode whose behavior matches what the row promises — active
    /// exactly when it isn't "Off", and a JUST-armed timer never fires or
    /// suppresses the chain immediately.
    func testMenuOptionsMapToCoherentModes() {
        XCTAssertTrue(SleepTimer.menuOptions.contains(.off))
        for (index, option) in SleepTimer.menuOptions.enumerated() {
            for other in SleepTimer.menuOptions[(index + 1)...] {
                XCTAssertNotEqual(option, other, "duplicate menu row breaks checkmarks")
            }
            let mode = SleepTimer.mode(for: option, now: t0)
            XCTAssertEqual(SleepTimer.isActive(mode), option != .off)
            XCTAssertEqual(
                SleepTimer.suppressesUpNext(mode, now: t0),
                option == .afterThisEpisode,
                "a just-armed timer must only stop the chain for after-this-episode"
            )
            XCTAssertFalse(SleepTimer.timedFired(mode, now: t0))
        }
    }

    // MARK: Timed firing

    func testTimedFiresOnlyAtDeadline() {
        let mode = SleepTimer.mode(for: .minutes(30), now: t0)
        XCTAssertFalse(SleepTimer.timedFired(mode, now: t0))
        XCTAssertFalse(SleepTimer.timedFired(mode, now: t0.addingTimeInterval(29 * 60)))
        XCTAssertTrue(SleepTimer.timedFired(mode, now: t0.addingTimeInterval(30 * 60)))
        XCTAssertTrue(SleepTimer.timedFired(mode, now: t0.addingTimeInterval(31 * 60)))
    }

    func testNonTimedModesNeverTimeFire() {
        XCTAssertFalse(SleepTimer.timedFired(.off, now: .distantFuture))
        XCTAssertFalse(SleepTimer.timedFired(.afterThisEpisode, now: .distantFuture))
    }

    // MARK: Up Next suppression (the chain-stopping rule)

    func testAfterThisEpisodeAlwaysSuppressesUpNext() {
        XCTAssertTrue(SleepTimer.suppressesUpNext(.afterThisEpisode, now: t0))
    }

    /// A 30-minute timer set during ep 3 must let the chain continue into
    /// ep 4 when the boundary comes early — and then fire mid-ep-4. The
    /// deadline is absolute, so a fresh player reading the same store mode
    /// gets the same answer.
    func testTimedTimerCountsAcrossTheChain() {
        let mode = SleepTimer.mode(for: .minutes(30), now: t0)
        let ep3End = t0.addingTimeInterval(22 * 60)
        // Boundary before the deadline: chain proceeds.
        XCTAssertFalse(SleepTimer.suppressesUpNext(mode, now: ep3End))
        XCTAssertFalse(SleepTimer.timedFired(mode, now: ep3End))
        // Mid-episode-4, deadline passes: the (new) player's tick fires it.
        let midEp4 = t0.addingTimeInterval(31 * 60)
        XCTAssertTrue(SleepTimer.timedFired(mode, now: midEp4))
    }

    /// A timed deadline that lapses DURING the credits (no playing tick left
    /// to fire it) still stops the chain at the boundary.
    func testTimedDeadlineLapsedAtBoundarySuppressesUpNext() {
        let mode = SleepTimer.mode(for: .minutes(30), now: t0)
        let lateBoundary = t0.addingTimeInterval(30 * 60 + 5)
        XCTAssertTrue(SleepTimer.suppressesUpNext(mode, now: lateBoundary))
    }

    func testSecondsRemaining() {
        let mode = SleepTimer.mode(for: .minutes(30), now: t0)
        XCTAssertEqual(SleepTimer.secondsRemaining(mode, now: t0), 30 * 60)
        XCTAssertEqual(
            SleepTimer.secondsRemaining(mode, now: t0.addingTimeInterval(31 * 60)), 0
        )
        XCTAssertNil(SleepTimer.secondsRemaining(.afterThisEpisode, now: t0))
        XCTAssertNil(SleepTimer.secondsRemaining(.off, now: t0))
    }
}

// MARK: - Store-level lifecycle

@MainActor
final class SleepTimerStoreTests: XCTestCase {
    private var store: AppStore!
    private var persistenceDir: URL!

    override func setUp() async throws {
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SleepTimerStoreTests-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "SleepTimerStoreTests.keychain")!
        defaults.removePersistentDomain(forName: "SleepTimerStoreTests.keychain")
        store = AppStore(
            api: JellyfinClient(),
            downloads: InertSleepTestDownloads(),
            discovery: InertSleepTestDiscovery(),
            prober: InertSleepTestProber(),
            persistence: PersistenceStore(directory: persistenceDir),
            keychain: KeychainStore(useUserDefaults: true, userDefaults: defaults)
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: persistenceDir)
    }

    func testSetSleepTimerArmsModeAndOptionAndAnnounces() {
        let original = Announce.sink
        defer { Announce.sink = original }
        var announced: [String] = []
        Announce.sink = { announced.append($0) }

        let before = Date()
        store.setSleepTimer(.minutes(30), now: before)
        XCTAssertEqual(store.sleepTimerOption, .minutes(30))
        XCTAssertEqual(
            store.sleepTimerMode,
            .timed(endsAt: before.addingTimeInterval(30 * 60))
        )
        XCTAssertEqual(announced, [AppCopy(mode: .kid).sleepTimerSet(.minutes(30))])
    }

    func testConsumeSleepTimerResetsBothFields() {
        store.setSleepTimer(.afterThisEpisode)
        store.consumeSleepTimer()
        XCTAssertEqual(store.sleepTimerMode, .off)
        XCTAssertEqual(store.sleepTimerOption, .off)
    }

    func testClosePlayerClearsTheTimerButPlayDoesNot() {
        // Up Next chaining goes through play() (target swap) — the timer
        // must survive that; only leaving the player clears it.
        store.setSleepTimer(.afterThisEpisode)
        store.play(MediaItem(id: "ep4", name: "Ep 4", type: .episode))
        XCTAssertEqual(store.sleepTimerMode, .afterThisEpisode)

        store.closePlayer()
        XCTAssertEqual(store.sleepTimerMode, .off)
        XCTAssertEqual(store.sleepTimerOption, .off)
    }

    /// A grown-up session aging out in the background unmounts the player —
    /// the orphaned timer must go with it (a later session must not inherit
    /// a live deadline).
    func testGrownUpAgeoutClearsPlayerAndTimer() {
        let lan = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
        store.servers = [ServerRecord(
            id: "srv1", name: "Living Room", addresses: [lan], activeAddressID: lan.id
        )]
        store.activeServerID = "srv1"
        // A stored PIN makes re-proving possible offline, so the ageout path
        // actually runs (no-PIN + offline deliberately keeps the session).
        XCTAssertTrue(store.setParentPIN("1234"))
        store.profile = JellyfinUser(id: "p1", name: "Alex", hasPassword: true)
        store.playerTarget = PlayerTarget(item: MediaItem(id: "m1", name: "Movie", type: .movie))
        store.setSleepTimer(.minutes(30))

        let start = Date()
        store.noteBackgrounded(now: start)
        store.noteForegrounded(
            now: start.addingTimeInterval(AppStore.grownUpBackgroundGraceSeconds + 1)
        )

        XCTAssertNil(store.profile)
        XCTAssertNil(store.playerTarget)
        XCTAssertEqual(store.sleepTimerMode, .off)
        XCTAssertEqual(store.sleepTimerOption, .off)
    }

    /// A 401 mid-session unmounts the player — same rule: no orphaned timer.
    func testAuthFailureClearsPlayerAndTimer() {
        store.profile = JellyfinUser(id: "p1", name: "Alex", hasPassword: true)
        store.playerTarget = PlayerTarget(item: MediaItem(id: "m1", name: "Movie", type: .movie))
        store.setSleepTimer(.afterThisEpisode)

        store.handleAuthFailure()

        XCTAssertNil(store.profile)
        XCTAssertNil(store.playerTarget)
        XCTAssertEqual(store.sleepTimerMode, .off)
        XCTAssertEqual(store.sleepTimerOption, .off)
    }
}

// MARK: - Inert doubles

@MainActor
private final class InertSleepTestDownloads: DownloadManaging {
    private let subject = CurrentValueSubject<[String: DownloadRecord], Never>([:])
    var records: [String: DownloadRecord] = [:]
    var recordsPublisher: AnyPublisher<[String: DownloadRecord], Never> {
        subject.eraseToAnyPublisher()
    }
    var totalBytesUsed: Int64 = 0
    func enqueue(item: MediaItem, seriesID: String?, quality: DownloadQuality, wifiOnly: Bool) {}
    func cancel(itemID: String) {}
    func delete(itemID: String) {}
    func deleteAll() {}
    func localVideoURL(for itemID: String) -> URL? { nil }
    func localImageURL(for itemID: String, kind: ImageKind) -> URL? { nil }
}

private struct InertSleepTestDiscovery: ServerDiscovering {
    func discover(timeout: TimeInterval) async -> [DiscoveredServer] { [] }
}

private struct InertSleepTestProber: ConnectionProbing {
    func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool { false }
}
