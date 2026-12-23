import XCTest
import Combine
@testable import MovieTime

// MARK: - Quick Connect (first-run rescue)
// The store's code-login state machine against a scripted API double:
// initiate → poll → authenticated → enterSession (with the kid-safety
// invariant that a Quick Connect grown-up gets the same PIN-setup offer as
// a password sign-in), plus timeout, cancel, and the enabled-flag gate.
// Also covers the discovery-tile → connect flow (store-level).

@MainActor
final class QuickConnectTests: XCTestCase {
    private var api: QCStubAPI!
    private var persistenceDir: URL!
    private var keychainDefaults: UserDefaults!
    private var keychain: KeychainStore!
    private var discovery: QCStubDiscovery!
    private var store: AppStore!

    private static let keychainSuite = "QuickConnectTests.keychain"

    override func setUp() async throws {
        api = QCStubAPI()
        discovery = QCStubDiscovery()
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickConnectTests-\(UUID().uuidString)", isDirectory: true)
        keychainDefaults = UserDefaults(suiteName: Self.keychainSuite)
        keychainDefaults.removePersistentDomain(forName: Self.keychainSuite)
        keychain = KeychainStore(useUserDefaults: true, userDefaults: keychainDefaults)
        store = AppStore(
            api: api,
            downloads: QCInertDownloads(),
            discovery: discovery,
            prober: QCStubProber(),
            persistence: PersistenceStore(directory: persistenceDir),
            keychain: keychain
        )
        store.quickConnectPollInterval = 0.01
        store.quickConnectTimeout = 2
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: persistenceDir)
        keychainDefaults.removePersistentDomain(forName: Self.keychainSuite)
        TopShelfStore.containerURLOverride = nil
    }

    private func installOnlineServer() async {
        let lan = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
        store.servers = [ServerRecord(
            id: "srv1", name: "Living Room", addresses: [lan], activeAddressID: lan.id
        )]
        store.activeServerID = "srv1"
        await store.resolveConnection()
        XCTAssertFalse(store.offline)
    }

    /// Waits (bounded) for a condition the poll loop satisfies.
    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: Availability gate

    func testAvailabilityFollowsServerFlag() async {
        await installOnlineServer()
        api.qcEnabled = false
        await store.refreshQuickConnectAvailability()
        XCTAssertEqual(store.quickConnectAvailable, false)

        api.qcEnabled = true
        await store.refreshQuickConnectAvailability()
        XCTAssertEqual(store.quickConnectAvailable, true)
    }

    func testAvailabilityIsFalseOffline() async {
        api.qcEnabled = true
        store.networkAvailable = false
        await store.refreshQuickConnectAvailability()
        XCTAssertEqual(store.quickConnectAvailable, false)
    }

    // MARK: Happy path

    func testInitiatePollAuthenticateEntersSession() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s3cret", code: "ABC123")
        api.authenticateAfterPolls = 2
        let parent = JellyfinUser(id: "parent1", name: "Alex", hasPassword: true)
        api.qcAuthResult = AuthenticationResult(
            accessToken: "tok-qc", user: parent, serverId: "srv1"
        )
        store.showProfilePicker = true

        store.beginQuickConnect()
        await waitUntil { self.store.profile != nil }

        XCTAssertEqual(store.profile?.id, "parent1")
        XCTAssertFalse(store.showProfilePicker)
        XCTAssertEqual(store.quickConnectPhase, .idle)
        // The token persisted like any other sign-in.
        XCTAssertEqual(keychain.token(serverID: "srv1", userID: "parent1"), "tok-qc")
        // Kid-safety parity: a Quick Connect GROWN-UP routes through the
        // same enterSession path — including the PIN-setup offer.
        XCTAssertTrue(store.showPINSetup)
        // The attempt exchanged the same secret it initiated with.
        XCTAssertEqual(api.exchangedSecrets, ["s3cret"])
    }

    func testWaitingPhasePublishesTheCode() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s", code: "XYZ789")
        api.authenticateAfterPolls = nil // never approved

        store.beginQuickConnect()
        await waitUntil {
            if case .waitingForApproval = self.store.quickConnectPhase { return true }
            return false
        }

        XCTAssertEqual(store.quickConnectPhase, .waitingForApproval(code: "XYZ789"))
        store.cancelQuickConnect()
    }

    // MARK: Timeout / failure / cancel

    func testTimeoutFailsWithExpiredMessage() async {
        await installOnlineServer()
        store.quickConnectTimeout = 0.05
        api.initiateResult = QuickConnectResult(secret: "s", code: "ABC123")
        api.authenticateAfterPolls = nil

        store.beginQuickConnect()
        await waitUntil {
            if case .failed = self.store.quickConnectPhase { return true }
            return false
        }

        XCTAssertEqual(
            store.quickConnectPhase,
            .failed(message: AppCopy(mode: .kid).quickConnectTimedOut)
        )
        XCTAssertNil(store.profile)
    }

    func testExpiredCodeMidPollReadsAsTimeout() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s", code: "ABC123")
        api.stateError = JellyfinError.http(404)

        store.beginQuickConnect()
        await waitUntil {
            if case .failed = self.store.quickConnectPhase { return true }
            return false
        }

        XCTAssertEqual(
            store.quickConnectPhase,
            .failed(message: AppCopy(mode: .kid).quickConnectTimedOut)
        )
    }

    func testCancelReturnsToIdleWithoutSigningIn() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s", code: "ABC123")
        api.authenticateAfterPolls = nil

        store.beginQuickConnect()
        await waitUntil {
            if case .waitingForApproval = self.store.quickConnectPhase { return true }
            return false
        }
        store.cancelQuickConnect()

        XCTAssertEqual(store.quickConnectPhase, .idle)
        XCTAssertNil(store.profile)
    }

    // MARK: Cancel → restart race (generation token)

    /// Cancel-then-immediate-restart: the cancelled task's continuations
    /// resume LATE, after the new attempt has started — they must not stomp
    /// the new attempt's phase back to .idle, and must not nil the NEW
    /// attempt's task handle (which would leave it uncancellable).
    func testCancelThenImmediateRestartKeepsTheNewAttempt() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "old", code: "OLD111")
        api.authenticateAfterPolls = nil

        store.beginQuickConnect()
        await waitUntil {
            if case .waitingForApproval = self.store.quickConnectPhase { return true }
            return false
        }

        store.cancelQuickConnect()
        api.initiateResult = QuickConnectResult(secret: "new", code: "NEW222")
        store.beginQuickConnect() // same turn — the old task unwinds after

        await waitUntil {
            self.store.quickConnectPhase == .waitingForApproval(code: "NEW222")
        }
        XCTAssertEqual(store.quickConnectPhase, .waitingForApproval(code: "NEW222"))
        // Let the cancelled attempt's late continuations fully unwind…
        try? await Task.sleep(nanoseconds: 100_000_000)
        // …the new attempt's phase survives them.
        XCTAssertEqual(store.quickConnectPhase, .waitingForApproval(code: "NEW222"))
        // And the new attempt is still cancellable (the stale unwind did
        // not steal its task handle).
        store.cancelQuickConnect()
        XCTAssertEqual(store.quickConnectPhase, .idle)
        XCTAssertNil(store.profile)
    }

    /// Approval that lands AFTER a cancel must never enter a session — that
    /// would be a silent parent sign-in with no Quick Connect UI on screen.
    func testApprovalAfterCancelNeverEntersASession() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s", code: "ABC123")
        api.authenticateAfterPolls = 1 // the first poll would approve…
        api.qcAuthResult = AuthenticationResult(
            accessToken: "tok-race",
            user: JellyfinUser(id: "parent1", name: "Alex", hasPassword: true),
            serverId: "srv1"
        )
        api.holdStatePolls = true // …but it hangs until we release it

        store.beginQuickConnect()
        await waitUntil { self.api.heldPollCount > 0 }
        store.cancelQuickConnect()
        api.releaseHeldPolls() // the approval arrives after the cancel

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(store.profile)
        XCTAssertTrue(api.exchangedSecrets.isEmpty)
        XCTAssertEqual(store.quickConnectPhase, .idle)
        XCTAssertNil(keychain.token(serverID: "srv1", userID: "parent1"))
    }

    // MARK: Transient poll errors

    /// A few flaky polls (Wi-Fi blip) must not burn the code — the attempt
    /// keeps polling and still completes.
    func testPollShrugsOffTransientErrors() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s3", code: "ABC123")
        api.transientStateErrors = AppStore.quickConnectTransientErrorTolerance
        api.authenticateAfterPolls = 1 // first SUCCESSFUL poll approves
        api.qcAuthResult = AuthenticationResult(
            accessToken: "tok-transient",
            user: JellyfinUser(id: "parent1", name: "Alex", hasPassword: true),
            serverId: "srv1"
        )

        store.beginQuickConnect()
        await waitUntil { self.store.profile != nil }
        XCTAssertEqual(store.profile?.id, "parent1")
        XCTAssertEqual(store.quickConnectPhase, .idle)
    }

    /// Errors on EVERY poll exhaust the tolerance and fail the attempt
    /// (with the generic failure copy — a 404 still reads as expired).
    func testPersistentPollErrorsFailTheAttempt() async {
        await installOnlineServer()
        api.initiateResult = QuickConnectResult(secret: "s", code: "ABC123")
        api.stateError = JellyfinError.http(500)

        store.beginQuickConnect()
        await waitUntil {
            if case .failed = self.store.quickConnectPhase { return true }
            return false
        }
        XCTAssertEqual(
            store.quickConnectPhase,
            .failed(message: AppCopy(mode: .kid).quickConnectFailed)
        )
        XCTAssertNil(store.profile)
    }

    // MARK: Discovery tile → connect flow

    func testDiscoveryTileConnectInstallsServerAndRaisesPicker() async {
        let url = URL(string: "http://192.168.1.99:8096")!
        discovery.found = [DiscoveredServer(id: "srv9", name: "Attic Server", url: url)]
        api.publicInfoResult = PublicSystemInfo(id: "srv9", serverName: "Attic Server")

        let tiles = await store.discoverServers()
        XCTAssertEqual(tiles.map(\.id), ["srv9"])

        let connected = await store.connect(to: tiles[0].url)
        XCTAssertTrue(connected)
        XCTAssertEqual(store.activeServerID, "srv9")
        XCTAssertEqual(store.activeServer?.name, "Attic Server")
        XCTAssertEqual(store.activeServer?.addresses.first?.url, url)
        XCTAssertFalse(store.showServerSetup)
        XCTAssertTrue(store.showProfilePicker)
    }
}

// MARK: - Wire decoding

/// Initiate responses from real servers can omit `Authenticated` — absent
/// must read as "not yet", never crash the decode.
final class QuickConnectResultDecodeTests: XCTestCase {
    func testDecodeWithoutAuthenticatedReadsAsNotYet() throws {
        let json = Data(#"{"Secret":"s3cret","Code":"ABC123"}"#.utf8)
        let result = try JSONDecoder().decode(QuickConnectResult.self, from: json)
        XCTAssertEqual(result.secret, "s3cret")
        XCTAssertEqual(result.code, "ABC123")
        XCTAssertFalse(result.authenticated)
    }

    func testDecodeWithAuthenticatedFlag() throws {
        let approved = Data(#"{"Secret":"s","Code":"ABC123","Authenticated":true}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(QuickConnectResult.self, from: approved).authenticated)
        let pending = Data(#"{"Secret":"s","Code":"ABC123","Authenticated":false}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(QuickConnectResult.self, from: pending).authenticated)
    }
}

// MARK: - Doubles

private struct QCStubError: Error {}

private final class QCStubAPI: JellyfinAPI {
    var baseURL: URL?
    var accessToken: String?
    var userID: String?
    var maxStreamingBitrate = StreamQuality.auto.maxBitrate

    var publicInfoResult: PublicSystemInfo?
    var publicUsersResult: [JellyfinUser] = []

    var qcEnabled = false
    var initiateResult: QuickConnectResult?
    /// After this many state polls the code reads as approved (nil = never).
    var authenticateAfterPolls: Int?
    var stateError: Error?
    /// The first N polls throw a NON-404 error (then behave normally) —
    /// exercises the transient-error tolerance.
    var transientStateErrors = 0
    /// Suspend every state poll until `releaseHeldPolls()` — lets a test
    /// interleave a cancel between the poll going out and coming back.
    var holdStatePolls = false
    private var heldPolls: [CheckedContinuation<Void, Never>] = []
    var heldPollCount: Int { heldPolls.count }
    func releaseHeldPolls() {
        let continuations = heldPolls
        heldPolls = []
        continuations.forEach { $0.resume() }
    }
    var qcAuthResult: AuthenticationResult?
    private(set) var pollCount = 0
    private(set) var exchangedSecrets: [String] = []

    func quickConnectEnabled() async throws -> Bool { qcEnabled }

    func quickConnectInitiate() async throws -> QuickConnectResult {
        guard let initiateResult else { throw QCStubError() }
        return initiateResult
    }

    func quickConnectState(secret: String) async throws -> QuickConnectResult {
        if holdStatePolls {
            await withCheckedContinuation { heldPolls.append($0) }
        }
        if transientStateErrors > 0 {
            transientStateErrors -= 1
            throw JellyfinError.http(500)
        }
        if let stateError { throw stateError }
        pollCount += 1
        let approved = authenticateAfterPolls.map { pollCount >= $0 } ?? false
        return QuickConnectResult(
            secret: secret, code: initiateResult?.code ?? "", authenticated: approved
        )
    }

    func authenticateWithQuickConnect(secret: String) async throws -> AuthenticationResult {
        exchangedSecrets.append(secret)
        guard let qcAuthResult else { throw QCStubError() }
        return qcAuthResult
    }

    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo {
        guard let publicInfoResult else { throw QCStubError() }
        return publicInfoResult
    }
    func publicUsers() async throws -> [JellyfinUser] { publicUsersResult }
    func allUsers() async throws -> [JellyfinUser] { publicUsersResult }
    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        throw QCStubError()
    }
    func views() async throws -> [MediaItem] { [] }
    func items(_ query: ItemQuery) async throws -> [MediaItem] { [] }
    func filters() async throws -> QueryFilters { QueryFilters() }
    func item(id: String) async throws -> MediaItem { throw QCStubError() }
    func resumeItems() async throws -> [MediaItem] { [] }
    func nextUp(seriesID: String?) async throws -> [MediaItem] { [] }
    func episodes(seriesID: String) async throws -> [MediaItem] { [] }
    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? { nil }
    func playbackInfo(
        itemID: String, audioStreamIndex: Int?, subtitleStreamIndex: Int?
    ) async throws -> PlaybackInfoResponse {
        PlaybackInfoResponse(mediaSources: [])
    }
    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? { nil }
    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? { nil }
    func mediaSegments(itemID: String) async throws -> [MediaSegment] { [] }
    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan {
        throw QCStubError()
    }
    func reportPlaybackStart(itemID: String, positionSeconds: Double) async {}
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {}
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {}
    func setFavorite(itemID: String, isFavorite: Bool) async throws {}
    func markPlayed(itemID: String, played: Bool) async throws {}
    func imageData(at url: URL) async throws -> Data { Data() }
}

@MainActor
private final class QCInertDownloads: DownloadManaging {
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

private final class QCStubDiscovery: ServerDiscovering {
    var found: [DiscoveredServer] = []
    func discover(timeout: TimeInterval) async -> [DiscoveredServer] { found }
}

private struct QCStubProber: ConnectionProbing {
    func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool { true }
}
