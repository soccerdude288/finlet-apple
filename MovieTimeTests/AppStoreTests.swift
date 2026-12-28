import XCTest
import Combine
@testable import MovieTime

// MARK: - Stubs

private struct StubError: Error {}

private final class StubAPI: JellyfinAPI {
    var baseURL: URL?
    var accessToken: String?
    var userID: String?
    var maxStreamingBitrate = StreamQuality.auto.maxBitrate

    var publicInfoResult: PublicSystemInfo?
    var publicUsersResult: [JellyfinUser] = []
    /// Auth results keyed by username; missing username → throws.
    var authResults: [String: AuthenticationResult] = [:]
    var viewsResult: [MediaItem] = []
    var itemsResult: [MediaItem] = []
    var resumeResult: [MediaItem] = []
    var episodesBySeries: [String: [MediaItem]] = [:]
    var downloadPlans: [String: DownloadPlan] = [:]
    var filtersResult = QueryFilters()
    /// In-memory DisplayPreferences CustomPrefs bag (server-side per-user kv).
    var customPrefs: [String: String] = [:]

    /// Other users' bags, keyed by user id (nil userID = `customPrefs`).
    var customPrefsByUser: [String: [String: String]] = [:]
    /// Every multi-key write: (userID, token) — nil = the active session.
    var customPrefWrites: [(userID: String?, token: String?)] = []
    /// Users whose bag refuses reads/writes (a kid token on another user).
    var forbiddenPrefUsers: Set<String> = []

    func customPref(key: String) async throws -> String? { customPrefs[key] }
    func setCustomPref(key: String, value: String) async throws { customPrefs[key] = value }

    func customPrefs(userID: String?, token: String?) async throws -> [String: String] {
        guard let userID else { return customPrefs }
        if forbiddenPrefUsers.contains(userID) { throw StubError() }
        return customPrefsByUser[userID] ?? [:]
    }

    func setCustomPrefs(_ values: [String: String?], userID: String?, token: String?) async throws {
        if let userID, forbiddenPrefUsers.contains(userID) { throw StubError() }
        customPrefWrites.append((userID, token))
        var bag = userID.map { customPrefsByUser[$0] ?? [:] } ?? customPrefs
        for (key, value) in values { bag[key] = value ?? "" }
        if let userID { customPrefsByUser[userID] = bag } else { customPrefs = bag }
    }

    /// When > 0, publicInfo sleeps first — lets tests cancel a connect
    /// mid-flight (Task.sleep throws CancellationError on cancellation).
    var publicInfoDelayNanos: UInt64 = 0

    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo {
        if publicInfoDelayNanos > 0 {
            try await Task.sleep(nanoseconds: publicInfoDelayNanos)
        }
        guard let info = publicInfoResult else { throw StubError() }
        return info
    }

    /// When > 0, publicUsers sleeps first — lets tests land a cancellation
    /// between connect's install and its post-await commit.
    var publicUsersDelayNanos: UInt64 = 0

    var publicUsersFails = false

    func publicUsers() async throws -> [JellyfinUser] {
        if publicUsersFails { throw StubError() }
        if publicUsersDelayNanos > 0 {
            try await Task.sleep(nanoseconds: publicUsersDelayNanos)
        }
        return publicUsersResult
    }
    func allUsers() async throws -> [JellyfinUser] { publicUsersResult }

    /// Usernames the server turns away with a 401 (an account that now has a
    /// password and was tried with none).
    var authRejected: Set<String> = []

    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        if authRejected.contains(username) { throw JellyfinError.http(401) }
        guard let result = authResults[username] else { throw StubError() }
        return result
    }

    /// Accounts by their own token (`GET /Users/Me` as that user). Tokens in
    /// `revokedTokens` answer 401, like an account the server has deleted; a
    /// token the double knows nothing about fails like an unreachable server.
    var tokenUsers: [String: JellyfinUser] = [:]
    var revokedTokens: Set<String> = []
    var tokenErrors: [String: Error] = [:]

    func user(forToken token: String) async throws -> JellyfinUser {
        if let error = tokenErrors[token] { throw error }
        if revokedTokens.contains(token) { throw JellyfinError.http(401) }
        guard let user = tokenUsers[token] else { throw StubError() }
        return user
    }

    /// Fresh /Users/Me record; nil → throws (protocol default behavior).
    var currentUserResult: JellyfinUser?

    func currentUser() async throws -> JellyfinUser {
        guard let currentUserResult else { throw StubError() }
        return currentUserResult
    }

    /// Error injection for the failure-reporting query paths (LoadState).
    var itemsError: Error?
    var episodesError: Error?
    /// Items resolvable by id (deep-link tests); missing id still throws.
    var itemByID: [String: MediaItem] = [:]

    func views() async throws -> [MediaItem] { viewsResult }

    /// Every ItemQuery passed to items() — lets tests assert HOW a surface
    /// fetched (e.g. the favorites `Ids=` bound), not just what it shows.
    /// Guarded: `fetchPlaylists` and the Home fan-out call `items` from several
    /// concurrent tasks, and an unguarded append crashed the test host about
    /// one run in three.
    private let itemsLock = NSLock()
    private var recordedItemQueries: [ItemQuery] = []
    var itemQueries: [ItemQuery] {
        itemsLock.lock(); defer { itemsLock.unlock() }
        return recordedItemQueries
    }
    /// When non-empty, each items() call consumes the next canned result
    /// (per-call sequencing, e.g. playlist list → member fetches);
    /// `itemsResult` answers once drained.
    var itemsResultsQueue: [[MediaItem]] = []
    /// Canned members keyed by parentID, for callers that probe several
    /// parents concurrently (fetchPlaylists) and so cannot rely on the
    /// queue's call order.
    var itemsResultsByParent: [String: [MediaItem]] = [:]
    /// When > 0, items() sleeps first — the content rows arriving after
    /// the activity rows, as they do against a real library.
    var itemsDelayNanos: UInt64 = 0
    /// The user's server favorites (`IsFavorite=true`); empty by default.
    var serverFavoritesResult: [MediaItem] = []
    func items(_ query: ItemQuery) async throws -> [MediaItem] {
        itemsLock.lock()
        recordedItemQueries.append(query)
        itemsLock.unlock()
        if itemsDelayNanos > 0 {
            try await Task.sleep(nanoseconds: itemsDelayNanos)
        }
        if let itemsError { throw itemsError }
        itemsLock.lock(); defer { itemsLock.unlock() }
        // The server-favorites query has its own canned answer, so it
        // never consumes the queue or answers with the whole library.
        if query.isFavorite == true { return serverFavoritesResult }
        if let parentID = query.parentID, let canned = itemsResultsByParent[parentID] { return canned }
        if !itemsResultsQueue.isEmpty { return itemsResultsQueue.removeFirst() }
        return itemsResult
    }
    func filters() async throws -> QueryFilters { filtersResult }
    func item(id: String) async throws -> MediaItem {
        guard let item = itemByID[id] else { throw StubError() }
        return item
    }
    /// When true, each resumeItems() call parks until `releaseParkedResume()`
    /// — holds a Home refresh mid-flight. Deliberately ignores cancellation
    /// (a request already on the wire) and answers with the `resumeResult`
    /// at CALL time, like a server answering what it knew then.
    var holdResume = false
    private let resumeLock = NSLock()
    private var parkedResumes: [CheckedContinuation<Void, Never>] = []
    private var resumeCalls = 0
    var parkedResumeCount: Int { resumeLock.withLock { parkedResumes.count } }
    var resumeCallCount: Int { resumeLock.withLock { resumeCalls } }
    /// Releases the OLDEST parked resumeItems() call. Nothing parked (a
    /// run that never arrived, or a slow machine outlasting a wait) fails
    /// the test instead of trapping and taking the whole suite down.
    func releaseParkedResume(file: StaticString = #filePath, line: UInt = #line) {
        let parked: CheckedContinuation<Void, Never>? = resumeLock.withLock {
            parkedResumes.isEmpty ? nil : parkedResumes.removeFirst()
        }
        guard let parked else {
            XCTFail("no parked resumeItems() call to release", file: file, line: line)
            return
        }
        parked.resume()
    }

    func resumeItems() async throws -> [MediaItem] {
        let answer = resumeResult
        resumeLock.withLock { resumeCalls += 1 }
        if holdResume {
            await withCheckedContinuation { continuation in
                resumeLock.withLock { parkedResumes.append(continuation) }
            }
        }
        return answer
    }

    var nextUpResult: [MediaItem] = []
    var nextUpError: Error?
    func nextUp(seriesID: String?) async throws -> [MediaItem] {
        if let nextUpError { throw nextUpError }
        return nextUpResult
    }

    var specialFeaturesResult: [MediaItem] = []
    func specialFeatures(itemID: String) async throws -> [MediaItem] { specialFeaturesResult }

    /// Recently Added (Users/{id}/Items/Latest); error injection for the
    /// failure-isolation test; call count pins "one fetch per refresh"
    /// (updateTopShelf must reuse the row, not re-ask).
    var latestItemsResult: [MediaItem] = []
    var latestItemsError: Error?
    private(set) var latestItemsCallCount = 0
    func latestItems(limit: Int) async throws -> [MediaItem] {
        latestItemsCallCount += 1
        if let latestItemsError { throw latestItemsError }
        return latestItemsResult
    }

    /// Theme songs (Items/{id}/ThemeMedia) + their stream URLs. Call count
    /// pins the session memo (including negative answers).
    var themeMediaResult: [MediaItem] = []
    private(set) var themeMediaCallCount = 0
    func themeMedia(itemID: String) async throws -> [MediaItem] {
        themeMediaCallCount += 1
        return themeMediaResult
    }
    var audioStreamBase: URL?
    func audioStreamURL(itemID: String) -> URL? {
        audioStreamBase?.appendingPathComponent("Audio/\(itemID)/universal")
    }

    var similarResult: [MediaItem] = []
    private(set) var similarLimits: [Int] = []
    func similar(itemID: String, limit: Int) async throws -> [MediaItem] {
        similarLimits.append(limit)
        return similarResult
    }

    private(set) var episodesCalls: [String] = []
    func episodes(seriesID: String) async throws -> [MediaItem] {
        episodesCalls.append(seriesID)
        if let episodesError { throw episodesError }
        return episodesBySeries[seriesID] ?? []
    }

    /// Built from `baseURL` like the real client, so a test can see which
    /// host an image request would go to; nil without a base.
    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? {
        baseURL.map { $0.appendingPathComponent("Items/\(itemID)/Images/\(kind.rawValue)") }
    }

    /// Server profile pictures (avatar fallback tests); nil unless set.
    var userImageURLBase: URL?
    func userImageURL(userID: String, tag: String?, maxWidth: Int) -> URL? {
        userImageURLBase?.appendingPathComponent("Users/\(userID)/Images/Primary")
    }

    var playbackInfoResult = PlaybackInfoResponse(mediaSources: [])
    private(set) var playbackInfoAudioStreamIndexes: [Int?] = []
    private(set) var playbackInfoSubtitleStreamIndexes: [Int?] = []

    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?
    ) async throws -> PlaybackInfoResponse {
        playbackInfoAudioStreamIndexes.append(audioStreamIndex)
        playbackInfoSubtitleStreamIndexes.append(subtitleStreamIndex)
        return playbackInfoResult
    }

    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? {
        guard let baseURL else { return nil }
        let name = container.map { "stream.\($0)" } ?? "stream"
        return baseURL.appendingPathComponent("Videos/\(itemID)/\(name)")
    }

    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? {
        baseURL?.appendingPathComponent("Videos/\(itemID)/Trickplay/\(width)/\(index).jpg")
    }

    var mediaSegmentsResult: [MediaSegment] = []
    func mediaSegments(itemID: String) async throws -> [MediaSegment] { mediaSegmentsResult }

    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan {
        guard let plan = downloadPlans[item.id] else { throw StubError() }
        return plan
    }

    func reportPlaybackStart(itemID: String, positionSeconds: Double) async {}
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {}
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {}
    /// When set, favorite writes fail.
    var setFavoriteError: Error?
    func setFavorite(itemID: String, isFavorite: Bool) async throws {
        if let setFavoriteError { throw setFavoriteError }
    }

    private(set) var markPlayedCalls: [(itemID: String, played: Bool)] = []
    func markPlayed(itemID: String, played: Bool) async throws {
        markPlayedCalls.append((itemID, played))
    }

    // Context-carrying report variants OVERRIDDEN (the Contracts.swift
    // defaults silently drop the context in every fake — a regression that
    // stopped forwarding it would stay green without these).
    private(set) var startContexts: [PlaybackReportContext?] = []
    private(set) var progressContexts: [PlaybackReportContext?] = []
    private(set) var stopContexts: [PlaybackReportContext?] = []

    func reportPlaybackStart(itemID: String, positionSeconds: Double, context: PlaybackReportContext?) async {
        startContexts.append(context)
    }

    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool, context: PlaybackReportContext?) async {
        progressContexts.append(context)
    }

    func reportPlaybackStopped(itemID: String, positionSeconds: Double, context: PlaybackReportContext?) async {
        stopContexts.append(context)
    }

    // Never hit the network from a unit-test fake.
    func imageData(at url: URL) async throws -> Data { Data() }
}

@MainActor
private final class StubDownloads: DownloadManaging {
    private let subject = CurrentValueSubject<[String: DownloadRecord], Never>([:])

    var records: [String: DownloadRecord] = [:] {
        didSet { subject.send(records) }
    }
    var recordsPublisher: AnyPublisher<[String: DownloadRecord], Never> {
        subject.eraseToAnyPublisher()
    }
    var totalBytesUsed: Int64 = 0
    var capacityLimit: Int64?
    func hasCapacity(forExpectedBytes bytes: Int64) -> Bool {
        capacityLimit.map { bytes <= $0 } ?? true
    }

    var enqueued: [(item: MediaItem, seriesID: String?)] = []
    var cancelled: [String] = []
    var deleted: [String] = []
    var paused: [String] = []
    var resumed: [String] = []
    /// Item ids `resume(itemID:)` reports as having no usable resume data.
    var unresumable: Set<String> = []
    /// Items with a "downloaded file on disk" for localVideoURL queries.
    var localURLs: [String: URL] = [:]

    func enqueue(item: MediaItem, seriesID: String?, quality: DownloadQuality, wifiOnly: Bool) {
        enqueue(item: item, seriesID: seriesID, seriesRating: nil, quality: quality,
                wifiOnly: wifiOnly, mediaSourceID: nil)
    }

    func enqueue(
        item: MediaItem,
        seriesID: String?,
        seriesRating: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    ) {
        enqueued.append((item, seriesID))
        records[item.id] = DownloadRecord(
            itemID: item.id, phase: .queued, item: item, seriesID: seriesID,
            mediaSourceID: mediaSourceID, seriesRating: seriesRating
        )
    }

    func cancel(itemID: String) {
        cancelled.append(itemID)
        records.removeValue(forKey: itemID)
    }

    func delete(itemID: String) {
        deleted.append(itemID)
        records.removeValue(forKey: itemID)
    }

    func deleteAll() { records = [:] }

    func pause(itemID: String) {
        paused.append(itemID)
        records[itemID]?.phase = .paused
    }

    @discardableResult
    func resume(itemID: String) -> Bool {
        guard !unresumable.contains(itemID) else { return false }
        resumed.append(itemID)
        records[itemID]?.phase = .downloading
        return true
    }

    func localVideoURL(for itemID: String) -> URL? { localURLs[itemID] }
    func localImageURL(for itemID: String, kind: ImageKind) -> URL? { nil }
}

private final class StubSpotlight: SpotlightIndexing {
    var replaced: [(entries: [SpotlightEntry], serverDomain: String, profileDomain: String)] = []
    var deleted: [String] = []

    func replaceIndex(entries: [SpotlightEntry], serverDomain: String, profileDomain: String) {
        replaced.append((entries, serverDomain, profileDomain))
    }

    func deleteAll(serverDomain: String) {
        deleted.append(serverDomain)
    }
}

private struct StubDiscovery: ServerDiscovering {
    var found: [DiscoveredServer] = []
    func discover(timeout: TimeInterval) async -> [DiscoveredServer] { found }
}

private final class StubProber: ConnectionProbing {
    /// Per-URL reachability; defaults to "everything answers".
    var reachable: @Sendable (URL) -> Bool = { _ in true }
    /// What a reachable address pins to; defaults to the address itself.
    var endpoint: @Sendable (URL) -> URL = { $0 }
    func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool { reachable(url) }
    func reachableEndpoint(for url: URL, timeout: TimeInterval) async -> URL? {
        reachable(url) ? endpoint(url) : nil
    }
}

// MARK: - Fixtures

/// Rated G by default: kids never see unrated titles, so a fixture
/// that isn't about ratings carries one. Pass `rating: nil` for unrated.
private func makeMovie(
    _ id: String,
    name: String = "Movie",
    rating: String? = "G",
    tags: [String]? = nil
) -> MediaItem {
    MediaItem(id: id, name: name, type: .movie, tags: tags, officialRating: rating)
}

private func makeEpisode(
    _ id: String,
    seriesID: String,
    index: Int,
    season: Int? = nil,
    rating: String? = "TV-Y"
) -> MediaItem {
    MediaItem(
        id: id,
        name: "Ep \(index)",
        type: .episode,
        officialRating: rating,
        seriesId: seriesID,
        indexNumber: index,
        parentIndexNumber: season
    )
}

private func doneRecord(_ item: MediaItem, seriesID: String? = nil) -> DownloadRecord {
    DownloadRecord(itemID: item.id, phase: .done, progress: 1, item: item, seriesID: seriesID)
}

// MARK: - Tests

@MainActor
final class AppStoreTests: XCTestCase {
    private var api: StubAPI!
    private var downloadsStub: StubDownloads!
    private var prober: StubProber!
    private var persistenceDir: URL!
    private var persistence: PersistenceStore!
    private var keychainDefaults: UserDefaults!
    private var keychain: KeychainStore!
    private var store: AppStore!

    private static let keychainSuite = "AppStoreTests.keychain"

    override func setUp() async throws {
        api = StubAPI()
        downloadsStub = StubDownloads()
        prober = StubProber()
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStoreTests-\(UUID().uuidString)", isDirectory: true)
        persistence = PersistenceStore(directory: persistenceDir)
        keychainDefaults = UserDefaults(suiteName: Self.keychainSuite)
        keychainDefaults.removePersistentDomain(forName: Self.keychainSuite)
        keychain = KeychainStore(useUserDefaults: true, userDefaults: keychainDefaults)
        store = AppStore(
            api: api,
            downloads: downloadsStub,
            discovery: StubDiscovery(),
            prober: prober,
            persistence: persistence,
            keychain: keychain
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: persistenceDir)
        keychainDefaults.removePersistentDomain(forName: Self.keychainSuite)
        TopShelfStore.containerURLOverride = nil
    }

    private func installActiveServer(
        lanURL: URL = URL(string: "http://192.168.1.42:8096")!,
        remoteURL: URL = URL(string: "https://jelly.tailnet.example.com")!
    ) -> (lan: ServerAddress, remote: ServerAddress) {
        let lan = ServerAddress(label: "Local", url: lanURL, type: .lan)
        let remote = ServerAddress(label: "Tailscale", url: remoteURL, type: .remote)
        store.servers = [ServerRecord(
            id: "srv1", name: "Living Room Server",
            addresses: [lan, remote], activeAddressID: lan.id
        )]
        store.activeServerID = "srv1"
        return (lan, remote)
    }

    // MARK: Bootstrap

    func testBootstrapWithNoServersShowsServerSetup() async {
        await store.bootstrap()
        XCTAssertTrue(store.showServerSetup)
        XCTAssertFalse(store.showProfilePicker)
        XCTAssertNil(store.effectiveAddress)
        XCTAssertTrue(store.offline)
    }

    func testBootstrapAdoptsSavedServerAndKidEntersOfflineWithoutSavedProfile() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        store.users = [kid]
        persistence.remove(PersistenceKeys.activeServerID)
        persistence.remove(PersistenceKeys.profile)
        keychain.setToken("tok-k", serverID: "srv1", userID: kid.id)
        prober.reachable = { _ in false }

        await store.bootstrap()

        XCTAssertFalse(store.showServerSetup)
        XCTAssertTrue(store.showProfilePicker)
        XCTAssertEqual(store.activeServerID, "srv1")
        let savedID: String? = persistence.load(PersistenceKeys.activeServerID)
        XCTAssertEqual(savedID, "srv1")
        XCTAssertTrue(store.offline)

        await store.selectProfile(kid)

        XCTAssertEqual(store.profile, kid)
        XCTAssertEqual(api.accessToken, "tok-k")
        XCTAssertFalse(store.showProfilePicker)
        XCTAssertNil(store.authError)
    }

    // MARK: Family list sync, and kids who gain a password

    private let cap13 = JellyfinUser.Policy(maxParentalRating: 13)

    /// Jellyfin 12 reports HasPassword for every account; the cap says kid.
    func testRatingCappedAccountIsAKidEvenThoughTheServerSaysItHasAPassword() {
        let kid = JellyfinUser(id: "k", name: "Nina", hasPassword: true, policy: cap13)
        XCTAssertFalse(kid.isGrownUp)
        let parent = JellyfinUser(id: "p", name: "Alex", hasPassword: true,
                                  policy: .init(isAdministrator: true))
        XCTAssertTrue(parent.isGrownUp)
        // A cap never demotes an administrator.
        XCTAssertTrue(JellyfinUser(id: "a", name: "A", hasPassword: true,
                                   policy: .init(isAdministrator: true, maxParentalRating: 13)).isGrownUp)
        // No cap: the old rule — a password means a grown-up, none means a kid.
        XCTAssertTrue(JellyfinUser(id: "u", name: "U", hasPassword: true).isGrownUp)
        XCTAssertFalse(JellyfinUser(id: "v", name: "V", hasPassword: false).isGrownUp)
        XCTAssertTrue(JellyfinUser(id: "w", name: "W", hasPassword: true,
                                   policy: .init(isAdministrator: false)).isGrownUp)
    }

    /// The shape Jellyfin 12.4.0 really sends from `/Users/Public`.
    func testJellyfin12PublicUserJSONDecodesToTheRightIdentity() throws {
        func user(_ name: String, cap: Int?, admin: Bool) throws -> JellyfinUser {
            let rating = cap.map { "\"MaxParentalRating\":\($0)," } ?? ""
            let json = """
            {"Name":"\(name)","ServerId":"s","Id":"id-\(name)","HasPassword":true,
             "HasConfiguredPassword":true,"HasConfiguredEasyPassword":false,
             "Policy":{\(rating)"IsAdministrator":\(admin),"IsDisabled":false,"BlockedTags":["Mature"]}}
            """
            return try JSONDecoder().decode(JellyfinUser.self, from: Data(json.utf8))
        }
        XCTAssertFalse(try user("nina", cap: 13, admin: false).isGrownUp)
        XCTAssertFalse(try user("ivy", cap: 13, admin: false).isGrownUp)
        XCTAssertTrue(try user("maya", cap: nil, admin: false).isGrownUp, "no cap, a password: the old rule")
        XCTAssertTrue(try user("alex", cap: nil, admin: true).isGrownUp)
    }

    /// The account used to open with no password; someone set one. Say so and
    /// ask — never slip in on a saved sign-in or show a generic error.
    func testKidWhoNowNeedsAPasswordIsAskedForItInsteadOfLetIn() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "k1", name: "Nina", hasPassword: true, policy: cap13)
        store.users = [kid]
        keychain.setToken("old-token", serverID: "srv1", userID: kid.id)
        api.authRejected = ["Nina"]

        await store.selectProfile(kid)

        XCTAssertNil(store.profile, "must not enter on the saved token")
        XCTAssertEqual(store.pendingAuthUser, kid)
        XCTAssertTrue(store.authError?.contains("password") == true)
    }

    func testPickerDropsADeletedHiddenProfileAndKeepsARealOne() async {
        _ = installActiveServer()
        let listed = JellyfinUser(id: "k1", name: "Nina", policy: cap13)
        let hiddenReal = JellyfinUser(id: "h1", name: "Hidden")
        let deleted = JellyfinUser(id: "d1", name: "Removed")
        api.publicUsersResult = [listed]
        store.users = [listed, hiddenReal, deleted]
        keychain.setToken("t-h", serverID: "srv1", userID: "h1")
        keychain.setToken("t-d", serverID: "srv1", userID: "d1")
        api.tokenUsers = ["t-h": hiddenReal]
        api.revokedTokens = ["t-d"]                   // the account is gone

        await store.refreshUsers()

        XCTAssertEqual(store.users.map(\.id), ["k1", "h1"])
        XCTAssertNil(keychain.token(serverID: "srv1", userID: "d1"), "a deleted account's token goes too")
        XCTAssertNotNil(keychain.token(serverID: "srv1", userID: "h1"))
    }

    func testPickerKeepsACachedProfileWhenTheCheckCannotBeMade() async {
        _ = installActiveServer()
        let hidden = JellyfinUser(id: "h1", name: "Hidden")
        api.publicUsersResult = []
        store.users = [hidden]
        keychain.setToken("t-h", serverID: "srv1", userID: "h1")
        api.tokenErrors = ["t-h": JellyfinError.http(500)]

        await store.refreshUsers()

        XCTAssertEqual(store.users.map(\.id), ["h1"], "a server hiccup is not a deletion")
    }

    /// The common stale profile: seen on the public list, never entered on this
    /// device (so no token), then deleted on the server.
    func testServerThatListsUsersDropsAnUnlistedProfileWithNoToken() async {
        _ = installActiveServer()
        api.publicUsersResult = [JellyfinUser(id: "k1", name: "Nina", policy: cap13)]
        store.users = [JellyfinUser(id: "k1", name: "Nina", policy: cap13), JellyfinUser(id: "x", name: "Stale")]

        await store.refreshUsers()

        XCTAssertEqual(store.users.map(\.id), ["k1"])
    }

    /// A server that hides everyone leaves the cache as the only source.
    func testServerThatHidesEveryoneKeepsWhatItCannotCheck() async {
        _ = installActiveServer()
        api.publicUsersResult = []
        store.users = [JellyfinUser(id: "x", name: "Unverifiable")]

        await store.refreshUsers()

        XCTAssertEqual(store.users.map(\.id), ["x"])
    }

    func testOfflineRefreshLeavesTheCachedFamilyAlone() async {
        _ = installActiveServer()
        store.users = [JellyfinUser(id: "k1", name: "Nina", policy: cap13)]
        api.publicUsersFails = true

        await store.refreshUsers()

        XCTAssertEqual(store.users.map(\.id), ["k1"])
    }

    func testBootstrapAdoptsSavedServerWhenActiveIDIsStale() async {
        _ = installActiveServer()
        persistence.save("removed-server", key: PersistenceKeys.activeServerID)
        prober.reachable = { _ in false }

        await store.bootstrap()

        XCTAssertFalse(store.showServerSetup)
        XCTAssertEqual(store.activeServerID, "srv1")
        let savedID: String? = persistence.load(PersistenceKeys.activeServerID)
        XCTAssertEqual(savedID, "srv1")
    }

    func testBootstrapFailedLoadsDoNotChangePersistedFiles() async throws {
        let corruptProfile = Data("{broken".utf8)
        let profileURL = persistence.fileURL(for: PersistenceKeys.profile)
        try corruptProfile.write(to: profileURL)
        let corruptSettings = Data("{broken-settings".utf8)
        let settingsURL = persistence.fileURL(for: PersistenceKeys.settings)
        try corruptSettings.write(to: settingsURL)
        persistence.save(["k1": KidRating.tvY], key: PersistenceKeys.kidRatings)
        let ratingsURL = persistence.fileURL(for: PersistenceKeys.kidRatings)
        let originalRatings = try Data(contentsOf: ratingsURL)
        let originalFiles = try Set(FileManager.default.contentsOfDirectory(
            atPath: persistenceDir.path
        ))

        await store.bootstrap()

        XCTAssertTrue(store.showServerSetup)
        XCTAssertEqual(try Data(contentsOf: profileURL), corruptProfile)
        XCTAssertEqual(try Data(contentsOf: settingsURL), corruptSettings)
        XCTAssertEqual(try Data(contentsOf: ratingsURL), originalRatings)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(
            atPath: persistenceDir.path
        )), originalFiles)
    }

    func testMutationAfterBootstrapStillPersists() async {
        persistence.save(true, key: "readAloudDefaultMigrated")
        await store.bootstrap()

        store.kidRatings = ["k1": .tvY]

        let saved: [String: KidRating]? = persistence.load(PersistenceKeys.kidRatings)
        XCTAssertEqual(saved, ["k1": .tvY])
    }

    // MARK: UI mode

    func testUiModeFollowsProfileAndOverrideWins() {
        // No profile → kid.
        XCTAssertEqual(store.uiMode, .kid)

        store.profile = JellyfinUser(id: "kid", name: "Maya")
        XCTAssertEqual(store.uiMode, .kid)

        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        XCTAssertEqual(store.uiMode, .grownup)

        // The settings override beats the profile in both directions.
        store.settings.uiModeOverride = .kid
        XCTAssertEqual(store.uiMode, .kid)
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.uiModeOverride = .grownup
        XCTAssertEqual(store.uiMode, .grownup)
    }

    func testReadAloudDisabledInGrownupMode() {
        store.settings.readAloud = true
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        XCTAssertTrue(store.readAloudActive)

        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        XCTAssertFalse(store.readAloudActive)

        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.readAloud = false
        XCTAssertFalse(store.readAloudActive)
    }

    // MARK: Profiles & auth

    func testSelectPasswordlessKidAuthenticatesAndSetsProfile() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "u1", name: "Maya", hasPassword: false)
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-123", user: kid, serverId: "srv1"
        )

        await store.selectProfile(kid)

        XCTAssertEqual(store.profile, kid)
        XCTAssertNil(store.pendingAuthUser)
        XCTAssertNil(store.authError)
        XCTAssertFalse(store.showProfilePicker)
        XCTAssertEqual(api.accessToken, "tok-123")
        XCTAssertEqual(api.userID, "u1")
        XCTAssertEqual(keychain.token(serverID: "srv1", userID: "u1"), "tok-123")
    }

    func testManualSignInWithHiddenUsersSeedsUserList() async {
        _ = installActiveServer()
        api.publicUsersResult = [] // server hides everyone from login screens
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        api.authResults["nina"] = AuthenticationResult(
            accessToken: "tok-g", user: nina, serverId: "srv1"
        )

        await store.refreshUsers()
        XCTAssertTrue(store.users.isEmpty)

        await store.signIn(username: " nina ", password: "test-password") // trims input
        XCTAssertEqual(store.profile, nina)
        XCTAssertEqual(store.users, [nina]) // allUsers empty → seeded with signed-in user
        XCTAssertEqual(keychain.token(serverID: "srv1", userID: "g1"), "tok-g")
        XCTAssertNil(store.authError)
    }

    func testRefreshUsersKeepsManuallySignedInAccounts() async {
        _ = installActiveServer()
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        store.users = [nina]

        // Hidden-users server: public list is empty — nina must survive.
        api.publicUsersResult = []
        await store.refreshUsers()
        XCTAssertEqual(store.users, [nina])

        // Public list present but nina hidden from it — merged, not clobbered.
        // (A manual sign-in stores a token; that token still working is how a
        // hidden account is told apart from a deleted one.)
        keychain.setToken("tok-g", serverID: "srv1", userID: "g1")
        api.tokenUsers = ["tok-g": nina]
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        api.publicUsersResult = [kid]
        await store.refreshUsers()
        XCTAssertEqual(store.users, [kid, nina])
    }

    func testManualSignInAppendsToExistingUserList() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        store.users = [kid]
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        api.authResults["nina"] = AuthenticationResult(
            accessToken: "tok-g", user: nina, serverId: "srv1"
        )

        await store.signIn(username: "nina", password: "test-password")
        XCTAssertEqual(store.users, [kid, nina])
    }

    func testSignInReplacesStaleCachedUserRecord() async {
        // A parent removed this account's server password, but the cached
        // record still says hasPassword=true — and on a hidden-users server
        // /Users/Public can never correct it. The fresh auth result must
        // replace the stale entry so the picker stops PIN-gating a profile
        // that is now a kid.
        _ = installActiveServer()
        let stale = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        store.users = [stale]
        let fresh = JellyfinUser(id: "g1", name: "nina", hasPassword: false)
        api.authResults["nina"] = AuthenticationResult(
            accessToken: "tok-g", user: fresh, serverId: "srv1"
        )

        await store.signIn(username: "nina", password: "")

        XCTAssertEqual(store.users, [fresh])
        XCTAssertFalse(store.users[0].isGrownUp)
    }

    func testPasswordGateAuthReplacesStaleCachedUserRecord() async {
        // Same staleness, via the picker's password gate instead of manual
        // sign-in: the gated entry refreshes the cached record too.
        await goOnline()
        let stale = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        store.users = [stale]
        let fresh = JellyfinUser(id: "g1", name: "nina", hasPassword: false)
        api.authResults["nina"] = AuthenticationResult(
            accessToken: "tok-g", user: fresh, serverId: "srv1"
        )

        await store.selectProfile(stale)
        XCTAssertEqual(store.pendingAuthUser, stale)
        await store.submitPassword("")

        XCTAssertEqual(store.profile, fresh)
        XCTAssertEqual(store.users, [fresh])
    }

    func testStoredTokenEntryRefreshesStaleCachedUserRecord() async {
        // The PIN-gate path enters with a stored token and never
        // re-authenticates — GET /Users/Me is its only correction source
        // for a record that changed server-side.
        await goOnline()
        let stale = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        store.users = [stale]
        keychain.setToken("tok-stored", serverID: "srv1", userID: "g1")
        let fresh = JellyfinUser(id: "g1", name: "nina", hasPassword: false)
        api.currentUserResult = fresh

        let entered = await store.selectProfileWithStoredToken(stale)

        XCTAssertTrue(entered)
        XCTAssertEqual(store.users, [fresh])
        XCTAssertEqual(store.profile, fresh)
    }

    func testGrownUpProfileRequiresAuthEvenWithStoredToken() async {
        // Grown-up profiles are locked by default: while the server is
        // reachable, a stored token alone must never open one. With no PIN
        // set, the account password is the wall.
        await goOnline()
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        store.users = [nina]
        keychain.setToken("tok-stored", serverID: "srv1", userID: "g1")

        await store.selectProfile(nina)

        XCTAssertNil(store.profile)
        XCTAssertEqual(store.pendingAuthUser, nina)
        XCTAssertNil(store.pendingPINUser)
        XCTAssertNil(api.accessToken)
    }

    func testLockedKidProfileGetsMathGateAndEntersAfterProof() async {
        // A kid a grown-up opted to lock never enters straight from a tap —
        // the store flags the math gate. Once the gate window is open, the
        // re-selection goes through.
        await goOnline()
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        store.users = [kid]
        store.setProfileLocked(true, for: "k1")
        keychain.setToken("tok-stored", serverID: "srv1", userID: "k1")
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )

        await store.selectProfile(kid)

        XCTAssertNil(store.profile, "locked kid must not enter without the gate")
        XCTAssertEqual(store.pendingKidGateUser, kid)
        XCTAssertNil(api.accessToken)

        // Cancel clears the gate flag.
        store.cancelKidGate()
        XCTAssertNil(store.pendingKidGateUser)

        // Solved gate → open window → the selection proceeds.
        await store.selectProfile(kid)
        XCTAssertTrue(store.unlockSettings(answer: 6, guess: 6))
        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)
        XCTAssertNil(store.pendingKidGateUser)
    }

    func testOfflineGrownUpEntersWithStoredTokenWhenNoPIN() async {
        // Offline with no PIN the password wall would be a dead end (nothing
        // to verify against) — the stored token gets a parent on a plane in.
        _ = installActiveServer() // no resolveConnection → offline
        XCTAssertTrue(store.offline)
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        keychain.setToken("tok-d", serverID: "srv1", userID: "d1")

        await store.selectProfile(dad)

        XCTAssertEqual(store.profile, dad)
        XCTAssertNil(store.pendingAuthUser)
        XCTAssertEqual(api.accessToken, "tok-d")
    }

    func testReselectingActiveProfileJustDismissesPicker() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )
        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)

        store.go(.downloads)
        store.showProfilePicker = true
        await store.selectProfile(kid)

        XCTAssertFalse(store.showProfilePicker)
        XCTAssertEqual(store.profile, kid)
        XCTAssertEqual(store.current, .downloads, "re-entering must keep the kid's place")
    }

    func testAdminProfileRequiresAuthEvenWithStoredToken() async {
        // Admins are grown-ups too — default-locked like every isGrownUp
        // profile, no silent token reuse while the server is reachable.
        await goOnline()
        let admin = JellyfinUser(
            id: "a1", name: "Dad", hasPassword: true,
            policy: .init(isAdministrator: true)
        )
        keychain.setToken("tok-admin", serverID: "srv1", userID: "a1")

        await store.selectProfile(admin)

        XCTAssertNil(store.profile)
        XCTAssertEqual(store.pendingAuthUser, admin)
        XCTAssertNil(api.accessToken)
    }

    func testPasswordedProfileWithoutStoredTokenGetsPasswordGate() async {
        _ = installActiveServer()
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)

        await store.selectProfile(nina)

        XCTAssertNil(store.profile)
        XCTAssertEqual(store.pendingAuthUser, nina)
    }

    func testManualSignInFailureSetsAuthError() async {
        _ = installActiveServer()
        await store.signIn(username: "nobody", password: "x")
        XCTAssertNil(store.profile)
        XCTAssertNotNil(store.authError)
    }

    func testSelectPasswordUserOpensGateAndSubmitPasswordAuthenticates() async {
        _ = installActiveServer()
        let grownUp = JellyfinUser(id: "u9", name: "Dad", hasPassword: true)
        api.authResults["Dad"] = AuthenticationResult(
            accessToken: "tok-dad", user: grownUp, serverId: "srv1"
        )

        await store.selectProfile(grownUp)
        XCTAssertEqual(store.pendingAuthUser, grownUp)
        XCTAssertNil(store.profile)

        await store.submitPassword("hunter2")
        XCTAssertEqual(store.profile, grownUp)
        XCTAssertNil(store.pendingAuthUser)
        XCTAssertEqual(keychain.token(serverID: "srv1", userID: "u9"), "tok-dad")
    }

    func testFailedPasswordSetsAuthError() async {
        _ = installActiveServer()
        let grownUp = JellyfinUser(id: "u9", name: "Dad", hasPassword: true)
        // No canned auth result → authenticate throws.

        await store.selectProfile(grownUp)
        await store.submitPassword("wrong")

        XCTAssertNil(store.profile)
        XCTAssertNotNil(store.authError)
    }

    // MARK: Parental filtering

    func testIsBlockedRespectsKidRatingAndToggleAndGrownUpBypass() {
        let kid = JellyfinUser(id: "u1", name: "Maya", hasPassword: false)
        store.profile = kid
        store.settings.ratingLimitOn = true
        store.kidRatings = ["u1": .tvY]

        let pgMovie = makeMovie("m1", rating: "PG")
        let tvYMovie = makeMovie("m2", rating: "TV-Y")
        let unrated = makeMovie("m3", rating: nil)

        XCTAssertTrue(store.isBlocked(pgMovie))
        XCTAssertFalse(store.isBlocked(tvYMovie))
        // Kids never see unrated titles.
        XCTAssertTrue(store.isBlocked(unrated))

        // Default limit when no per-kid rating is set: PG.
        store.kidRatings = [:]
        XCTAssertFalse(store.isBlocked(pgMovie))
        XCTAssertTrue(store.isBlocked(makeMovie("m4", rating: "PG-13")))

        // Toggle off → nothing blocked.
        store.settings.ratingLimitOn = false
        store.kidRatings = ["u1": .tvY]
        XCTAssertFalse(store.isBlocked(pgMovie))

        // Grown-up bypass.
        store.settings.ratingLimitOn = true
        store.profile = JellyfinUser(id: "u9", name: "Dad", hasPassword: true)
        XCTAssertFalse(store.isBlocked(pgMovie))
    }

    // MARK: Offline visibility

    func testVisibleItemsOfflineKeepsOnlyCompletedDownloads() {
        // No effectiveAddress → offline.
        XCTAssertTrue(store.offline)

        let done = makeMovie("m1", name: "Saved")
        let downloading = makeMovie("m2", name: "Saving")
        let notDownloaded = makeMovie("m3", name: "Cloud only")
        downloadsStub.records = [
            "m1": doneRecord(done),
            "m2": DownloadRecord(itemID: "m2", phase: .downloading, progress: 0.4, item: downloading),
        ]

        let visible = store.visibleItems([done, downloading, notDownloaded])
        XCTAssertEqual(visible.map(\.id), ["m1"])
    }

    func testVisibleItemsOnlineDropsOnlyBlocked() {
        store.effectiveAddress = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
        store.networkAvailable = true
        XCTAssertFalse(store.offline)

        store.profile = JellyfinUser(id: "u1", name: "Maya", hasPassword: false)
        store.settings.ratingLimitOn = true
        store.kidRatings = ["u1": .tvY]

        let ok = makeMovie("m1", rating: "TV-Y")
        let blocked = makeMovie("m2", rating: "PG-13")
        XCTAssertEqual(store.visibleItems([ok, blocked]).map(\.id), ["m1"])
    }

    // MARK: Series download aggregation

    func testSeriesDownloadStateAggregates() {
        let series = MediaItem(id: "s1", name: "Ocean Explorers", type: .series)
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)

        // Mixed phases → downloading with mean progress.
        downloadsStub.records = [
            "e1": doneRecord(e1, seriesID: "s1"),
            "e2": DownloadRecord(
                itemID: "e2", phase: .downloading, progress: 0.5, item: e2, seriesID: "s1"
            ),
        ]
        let mixed = store.downloadState(for: series)
        XCTAssertEqual(mixed?.phase, .downloading)
        XCTAssertEqual(mixed?.progress ?? 0, 0.75, accuracy: 0.001)

        // All done → done.
        downloadsStub.records["e2"] = doneRecord(e2, seriesID: "s1")
        let done = store.downloadState(for: series)
        XCTAssertEqual(done?.phase, .done)
        XCTAssertEqual(done?.progress, 1)

        // No episode records → nil.
        downloadsStub.records = [:]
        XCTAssertNil(store.downloadState(for: series))
    }

    func testCollectionDownloadEnqueuesMembersNotTheBoxSet() async {
        _ = installActiveServer()
        await store.resolveConnection()
        XCTAssertFalse(store.offline)

        let boxSet = MediaItem(id: "c1", name: "Pup Movies", type: .boxSet)
        let m1 = makeMovie("m1", name: "Movie One")
        let m2 = makeMovie("m2", name: "Movie Two")
        api.itemsResult = [m1, m2]

        await store.requestDownload(boxSet)

        // The BoxSet itself has no media — only its members are enqueued,
        // linked by seriesID so the aggregate badge works.
        XCTAssertEqual(downloadsStub.enqueued.map(\.item.id).sorted(), ["m1", "m2"])
        XCTAssertTrue(downloadsStub.enqueued.allSatisfy { $0.seriesID == "c1" })
        XCTAssertNil(downloadsStub.records["c1"])

        // Aggregate state over the members reads as the collection's state
        // (not-all-done aggregates as .downloading).
        XCTAssertEqual(store.downloadState(for: boxSet)?.phase, .downloading)
    }

    func testSaveAllRefusesWhenKnownSizesExceedCapacity() async {
        let series = MediaItem(id: "s1", name: "Ocean Explorers", type: .series)
        let episodes = [makeEpisode("e1", seriesID: "s1", index: 1),
                        makeEpisode("e2", seriesID: "s1", index: 2)]
        api.episodesBySeries["s1"] = episodes
        for episode in episodes {
            api.downloadPlans[episode.id] = DownloadPlan(
                videoURL: URL(string: "http://127.0.0.1:9/video")!,
                fileExtension: "mp4", expectedBytes: 100)
        }
        downloadsStub.capacityLimit = 150

        await store.requestDownload(series)

        XCTAssertTrue(downloadsStub.enqueued.isEmpty)
        XCTAssertEqual(store.downloadError,
                       AppCopy(mode: store.uiMode).notEnoughStorage(name: series.name))
    }

    func testLiveStorageFailureAlertsOnlyOnceForSaveAllBurst() {
        let first = DownloadRecord(itemID: "e1", phase: .failed,
                                   item: makeEpisode("e1", seriesID: "s1", index: 1),
                                   seriesID: "s1", failureReason: .insufficientStorage)
        var second = first
        second.itemID = "e2"
        second.item = makeEpisode("e2", seriesID: "s1", index: 2)

        store.handleDownloadFailed(first)
        XCTAssertEqual(store.downloadError,
                       AppCopy(mode: store.uiMode).notEnoughStorage(name: first.item.name))
        store.downloadError = nil
        store.handleDownloadFailed(second)
        XCTAssertNil(store.downloadError)
    }

    // MARK: Favorites

    func testToggleFavoriteFlipsAndPersists() async {
        // Favorites are per-user state: they persist under the session's
        // namespaced key, and never under the legacy global key.
        _ = installActiveServer()
        let kid = JellyfinUser(id: "u1", name: "Maya", hasPassword: false)
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )
        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)

        let movie = makeMovie("m1")
        store.toggleFavorite(movie)
        XCTAssertTrue(store.isFavorite(movie))

        // Persisted: a fresh store over the same directory sees it.
        let reopened = PersistenceStore(directory: persistenceDir)
        let namespacedKey = "\(PersistenceKeys.favorites).srv1|u1"
        let saved: Set<String>? = reopened.load(namespacedKey)
        XCTAssertEqual(saved, ["m1"])
        let legacy: Set<String>? = reopened.load(PersistenceKeys.favorites)
        XCTAssertNil(legacy, "per-user state must never write the legacy global key")

        store.toggleFavorite(movie)
        XCTAssertFalse(store.isFavorite(movie))
        let cleared: Set<String>? = reopened.load(namespacedKey)
        XCTAssertEqual(cleared, [])
    }

    // MARK: Routing

    func testGoBackAndSwitchSection() {
        XCTAssertEqual(store.current, .home)

        store.go(.browse)
        let movie = makeMovie("m1")
        store.go(.detail(movie))
        XCTAssertEqual(store.current, .detail(movie))
        XCTAssertEqual(store.routeStack.count, 3)

        store.back()
        XCTAssertEqual(store.current, .browse)
        store.back()
        XCTAssertEqual(store.current, .home)
        // Never pops below one route.
        store.back()
        XCTAssertEqual(store.routeStack, [.home])

        store.go(.detail(movie))
        store.switchSection(.downloads)
        XCTAssertEqual(store.routeStack, [.downloads])
        XCTAssertEqual(store.current, .downloads)
    }

    func testSwitchSectionParksAndRestoresStacks() {
        let movie = makeMovie("m1")
        store.switchSection(.browse)
        store.go(.detail(movie))

        // Tabbing away parks the Browse trail…
        store.switchSection(.home)
        XCTAssertEqual(store.routeStack, [.home])

        // …and tabbing back restores it exactly.
        store.switchSection(.browse)
        XCTAssertEqual(store.routeStack, [.browse, .detail(movie)])

        // Re-tapping the active section pops it to its root.
        store.switchSection(.browse)
        XCTAssertEqual(store.routeStack, [.browse])
    }

    func testNonRestoringSwitchGoesToSectionRoot() {
        let movie = makeMovie("m1")
        store.go(.detail(movie))     // [home, detail] — a parked trail for Home
        store.switchSection(.browse)

        // The tvOS Menu button's "go Home" is a back gesture: it must land on
        // Home's root, and drop the parked trail so it can't resurface later.
        store.switchSection(.home, restoring: false)
        XCTAssertEqual(store.routeStack, [.home])
        store.switchSection(.browse)
        store.switchSection(.home)
        XCTAssertEqual(store.routeStack, [.home])
    }

    func testSignOutDropsParkedStacks() {
        let movie = makeMovie("m1")
        store.go(.detail(movie))
        store.switchSection(.browse) // parks [home, detail]
        store.signOut()
        XCTAssertEqual(store.routeStack, [.home])

        // The next session starts at the section roots, not the old trail.
        store.switchSection(.browse)
        store.switchSection(.home)
        XCTAssertEqual(store.routeStack, [.home])
    }

    // MARK: Failover

    func testResolveConnectionAwaySimulationFailsOverToRemote() async {
        let (lan, remote) = installActiveServer()
        prober.reachable = { _ in true } // everything answers…
        store.awaySimulation = true      // …but LAN is skipped when "away"

        await store.resolveConnection()

        XCTAssertEqual(store.effectiveAddress?.id, remote.id)
        XCTAssertEqual(api.baseURL, remote.url)
        XCTAssertEqual(store.connectionStates[lan.id], false)
        XCTAssertEqual(store.connectionStates[remote.id], true)
        XCTAssertFalse(store.offline)
    }

    func testResolveConnectionPrefersSelectedLanWhenHome() async {
        let (lan, _) = installActiveServer()
        await store.resolveConnection()
        XCTAssertEqual(store.effectiveAddress?.id, lan.id)
        XCTAssertEqual(api.baseURL, lan.url)
    }

    func testResolveConnectionPointsTheClientAtThePinnedLiteral() async {
        let (lan, _) = installActiveServer(lanURL: URL(string: "http://media-server.local:8096")!)
        let literal = URL(string: "http://192.168.1.50:8096")!
        prober.endpoint = { $0.host == "media-server.local" ? literal : $0 }

        await store.resolveConnection()

        XCTAssertEqual(store.effectiveAddress?.id, lan.id, "Settings keeps showing the saved name")
        XCTAssertEqual(api.baseURL, literal, "every request goes to the literal that answered")
        XCTAssertEqual(store.connectionStates[lan.id], true)
    }

    func testResolveConnectionNothingReachableGoesOffline() async {
        _ = installActiveServer()
        prober.reachable = { _ in false }
        await store.resolveConnection()
        XCTAssertNil(store.effectiveAddress)
        XCTAssertTrue(store.offline)
    }

    // MARK: Auto-next

    func testHandleDownloadCompletedEnqueuesOnlyNextEpisode() async {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let e3 = makeEpisode("e3", seriesID: "s1", index: 3)
        api.episodesBySeries["s1"] = [e1, e2, e3]
        store.setAutoSaveNext(seriesID: "s1", on: true)

        let completed = doneRecord(e1, seriesID: "s1")
        downloadsStub.records = ["e1": completed]

        await store.handleDownloadCompleted(completed)

        XCTAssertEqual(downloadsStub.enqueued.count, 1)
        XCTAssertEqual(downloadsStub.enqueued.first?.item.id, "e2")
        XCTAssertEqual(downloadsStub.enqueued.first?.seriesID, "s1")
    }

    func testHandleDownloadCompletedSkipsAlreadyDownloadedEpisodes() async {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let e3 = makeEpisode("e3", seriesID: "s1", index: 3)
        api.episodesBySeries["s1"] = [e1, e2, e3]
        store.setAutoSaveNext(seriesID: "s1", on: true)

        let completed = doneRecord(e1, seriesID: "s1")
        downloadsStub.records = [
            "e1": completed,
            "e2": doneRecord(e2, seriesID: "s1"),
        ]

        await store.handleDownloadCompleted(completed)

        XCTAssertEqual(downloadsStub.enqueued.map(\.item.id), ["e3"])
    }

    func testHandleDownloadCompletedDoesNothingWhenAutoSaveOff() async {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e1, e2]
        store.setAutoSaveNext(seriesID: "s1", on: false)

        await store.handleDownloadCompleted(doneRecord(e1, seriesID: "s1"))

        XCTAssertTrue(downloadsStub.enqueued.isEmpty)
    }

    /// The bug: saving ONE episode queued the next, then the next, until the
    /// whole series was on the iPad — because auto-save fell back to the
    /// global Up Next autoplay setting, which defaults on.
    func testSavingOneEpisodeDoesNotChainIntoTheRestOfTheSeries() async {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e1, e2]
        XCTAssertTrue(store.settings.autoNextGlobal, "autoplay is on by default")

        await store.handleDownloadCompleted(doneRecord(e1, seriesID: "s1"))

        XCTAssertTrue(downloadsStub.enqueued.isEmpty, "no per-series opt-in, so nothing is queued")
        XCTAssertFalse(store.autoDownloadNextEnabled(forSeries: "s1"))
    }

    func testAutoSaveIsIndependentOfAutoplayOverrides() {
        store.setAutoSaveNext(seriesID: "s1", on: true)
        store.setAutoNext(seriesID: "s1", on: false)
        XCTAssertTrue(store.autoDownloadNextEnabled(forSeries: "s1"), "autoplay off must not disable saves")
        XCTAssertFalse(store.autoPlayNextEnabled(forSeries: "s1"))

        // …and the other way: turning saves off leaves autoplay alone.
        store.autoNext = [:]
        store.setAutoSaveNext(seriesID: "s1", on: false)
        XCTAssertTrue(store.autoPlayNextEnabled(forSeries: "s1"))
    }

    func testOldPerSeriesToggleStillCountsAsOptIn() {
        // Before the switches were split, the detail toggle wrote `autoNext`.
        store.autoNext = ["s1": true]
        XCTAssertTrue(store.autoDownloadNextEnabled(forSeries: "s1"))
        store.setAutoSaveNext(seriesID: "s1", on: false)
        XCTAssertFalse(store.autoDownloadNextEnabled(forSeries: "s1"), "the new switch wins once touched")
    }

    func testAutoDownloadIgnoresProfileAutoplayOverride() async {
        // The profile "Autoplay next episode" row is a PLAYBACK preference —
        // it must never silently govern auto-downloads, in either direction.
        await goOnline()
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        api.authResults["Dad"] = AuthenticationResult(
            accessToken: "tok-d", user: dad, serverId: "srv1"
        )
        store.pendingAuthUser = dad
        await store.submitPassword("pw")
        XCTAssertEqual(store.profile, dad)

        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e1, e2]

        // Series opted in, profile autoplay OFF → still saves.
        store.setAutoSaveNext(seriesID: "s1", on: true)
        store.profileAutoplayNext = false
        XCTAssertFalse(store.autoPlayNextEnabled(forSeries: "s1"))
        XCTAssertTrue(store.autoDownloadNextEnabled(forSeries: "s1"))
        await store.handleDownloadCompleted(doneRecord(e1, seriesID: "s1"))
        XCTAssertEqual(downloadsStub.enqueued.map(\.item.id), ["e2"])

        // Not opted in, profile autoplay ON and global autoplay ON → must NOT save.
        downloadsStub.enqueued = []
        downloadsStub.records = [:]
        store.autoSaveNext = [:]
        store.autoNext = [:]
        store.settings.autoNextGlobal = true
        store.profileAutoplayNext = true
        XCTAssertTrue(store.autoPlayNextEnabled(forSeries: "s1"))
        XCTAssertFalse(store.autoDownloadNextEnabled(forSeries: "s1"))
        await store.handleDownloadCompleted(doneRecord(e1, seriesID: "s1"))
        XCTAssertTrue(downloadsStub.enqueued.isEmpty)
    }

    func testAutoplayAndAutoDownloadPrecedenceChains() {
        // Autoplay: per-series → profile → global.
        store.settings.autoNextGlobal = true
        XCTAssertTrue(store.autoPlayNextEnabled(forSeries: "s1"))
        store.settings.autoNextGlobal = false
        XCTAssertFalse(store.autoPlayNextEnabled(forSeries: "s1"))
        store.profileAutoplayNext = true
        XCTAssertTrue(store.autoPlayNextEnabled(forSeries: "s1"), "profile beats global")
        store.setAutoNext(seriesID: "s1", on: false)
        XCTAssertFalse(store.autoPlayNextEnabled(forSeries: "s1"), "per-series beats profile")

        // Auto-download: the per-series switch only — off until turned on,
        // whatever the autoplay settings say.
        store.autoNext = [:]
        store.profileAutoplayNext = false
        store.settings.autoNextGlobal = true
        XCTAssertFalse(store.autoDownloadNextEnabled(forSeries: "s1"), "global autoplay must not enable saves")
        store.setAutoSaveNext(seriesID: "s1", on: true)
        store.settings.autoNextGlobal = false
        XCTAssertTrue(store.autoDownloadNextEnabled(forSeries: "s1"), "per-series on beats global off")

        // The tri-state settings row round-trips through the same override.
        store.setAutoplayNextChoice(.followGlobal)
        XCTAssertNil(store.profileAutoplayNext)
        XCTAssertEqual(store.autoplayNextChoice, .followGlobal)
        store.setAutoplayNextChoice(.on)
        XCTAssertEqual(store.profileAutoplayNext, true)
        store.setAutoplayNextChoice(.off)
        XCTAssertEqual(store.profileAutoplayNext, false)
    }

    // MARK: Group downloads — stop / pause / resume without losing saved episodes

    private func record(
        _ item: MediaItem, _ phase: DownloadPhase, seriesID: String? = "s1", progress: Double = 0
    ) -> DownloadRecord {
        DownloadRecord(itemID: item.id, phase: phase, progress: progress, item: item, seriesID: seriesID)
    }

    private var show: MediaItem { MediaItem(id: "s1", name: "Show", type: .series) }

    func testSingleEpisodeDownloadQueuesOnlyThatEpisode() async {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e1, e2]

        await store.requestDownload(e1)

        XCTAssertEqual(downloadsStub.enqueued.map(\.item.id), ["e1"])
    }

    func testStopUnfinishedKeepsFinishedEpisodesAndOtherTitles() {
        let eps = (1...5).map { makeEpisode("e\($0)", seriesID: "s1", index: $0) }
        let movie = makeMovie("m1", name: "Movie")
        downloadsStub.records = [
            "e1": record(eps[0], .done, progress: 1),
            "e2": record(eps[1], .downloading, progress: 0.4),
            "e3": record(eps[2], .queued),
            "e4": record(eps[3], .paused, progress: 0.2),
            "e5": record(eps[4], .failed),
            "m1": record(movie, .queued, seriesID: nil),
        ]
        store.setAutoSaveNext(seriesID: "s1", on: true)

        store.stopUnfinishedDownloads(forGroup: show)

        XCTAssertEqual(Set(downloadsStub.cancelled), ["e2", "e3", "e4", "e5"])
        XCTAssertTrue(downloadsStub.deleted.isEmpty, "nothing finished is deleted")
        XCTAssertEqual(Set(downloadsStub.records.keys), ["e1", "m1"], "the saved episode and the movie stay")
        XCTAssertFalse(store.autoDownloadNextEnabled(forSeries: "s1"),
                       "the episode about to finish must not queue the next one")
    }

    func testStopAllKeepsSavedAndSwitchesOffAutoSaveForAffectedSeries() {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let movie = makeMovie("m1", name: "Movie")
        downloadsStub.records = [
            "e1": record(e1, .done, progress: 1),
            "e2": record(e2, .downloading, progress: 0.5),
            "m1": record(movie, .queued, seriesID: nil),
        ]
        store.setAutoSaveNext(seriesID: "s1", on: true)

        store.stopAllUnfinishedDownloads()

        XCTAssertEqual(Set(downloadsStub.cancelled), ["e2", "m1"])
        XCTAssertEqual(Set(downloadsStub.records.keys), ["e1"])
        XCTAssertFalse(store.autoDownloadNextEnabled(forSeries: "s1"))
    }

    func testGroupStateIsNotDoneWhileOnlyPartOfTheSeriesIsSaved() {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        downloadsStub.records = ["e1": record(e1, .done, progress: 1)]

        XCTAssertNil(store.groupDownloadState(for: show, totalMembers: 3),
                     "one saved episode of three is not a saved series")
        XCTAssertEqual(store.groupDownloadState(for: show, totalMembers: 1)?.phase, .done)
        XCTAssertEqual(store.groupDownloadState(for: show, totalMembers: nil)?.phase, .done,
                       "offline the manifest is the whole list")
    }

    func testGroupStateReflectsUnfinishedChildren() {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)

        downloadsStub.records = ["e1": record(e1, .done, progress: 1), "e2": record(e2, .downloading, progress: 0.5)]
        let running = store.groupDownloadState(for: show, totalMembers: 2)
        XCTAssertEqual(running?.phase, .downloading)
        XCTAssertEqual(running?.progress ?? 0, 0.75, accuracy: 0.001)

        downloadsStub.records = ["e1": record(e1, .done, progress: 1), "e2": record(e2, .paused, progress: 0.5)]
        XCTAssertEqual(store.groupDownloadState(for: show, totalMembers: 2)?.phase, .paused)

        downloadsStub.records = ["e1": record(e1, .done, progress: 1), "e2": record(e2, .failed)]
        XCTAssertEqual(store.groupDownloadState(for: show, totalMembers: 2)?.phase, .failed)
    }

    func testPauseGroupPausesOnlyInFlightChildren() {
        let eps = (1...4).map { makeEpisode("e\($0)", seriesID: "s1", index: $0) }
        downloadsStub.records = [
            "e1": record(eps[0], .done, progress: 1),
            "e2": record(eps[1], .downloading),
            "e3": record(eps[2], .queued),
            "e4": record(eps[3], .failed),
        ]

        store.pauseDownloads(forGroup: show)

        XCTAssertEqual(Set(downloadsStub.paused), ["e2", "e3"])
    }

    func testResumeGroupContinuesPausedAndRetriesFailedButLeavesSavedAlone() {
        let eps = (1...5).map { makeEpisode("e\($0)", seriesID: "s1", index: $0) }
        downloadsStub.records = [
            "e1": record(eps[0], .done, progress: 1),
            "e2": record(eps[1], .paused, progress: 0.3),
            "e3": record(eps[2], .paused, progress: 0.1),
            "e4": record(eps[3], .failed),
            "e5": record(eps[4], .downloading),
        ]
        downloadsStub.unresumable = ["e3"]   // paused while queued: no resume blob

        store.resumeDownloads(forGroup: show)

        XCTAssertEqual(downloadsStub.resumed, ["e2"])
        XCTAssertEqual(Set(downloadsStub.enqueued.map(\.item.id)), ["e3", "e4"],
                       "no blob, or failed → a fresh enqueue; saved and running ones are untouched")
    }

    // MARK: Next-episode autoplay

    private func goOnline() async {
        _ = installActiveServer()
        await store.resolveConnection()
        XCTAssertFalse(store.offline)
    }

    // MARK: Favorites & Next Up home rows

    func testFavoritesRowAssembledFromHeartedItems() async {
        await goOnline()
        api.itemsResult = [makeMovie("m1", name: "Hearted"), makeMovie("m2", name: "Other")]
        store.favorites = ["m1"]

        await store.refreshContent()
        let row = store.homeRows.first { $0.kind == .favorites }
        XCTAssertEqual(row?.items.map(\.id), ["m1"])
    }

    func testFavoritesRowAbsentWhenNothingHearted() async {
        await goOnline()
        api.itemsResult = [makeMovie("m1")]

        await store.refreshContent()
        XCTAssertFalse(store.homeRows.contains { $0.kind == .favorites })
    }

    func testNextUpRowDedupedAgainstKeepWatchingAndOrdered() async {
        await goOnline()
        // e1 resumes mid-episode (Keep Watching); Next Up offers it AND e2.
        var e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        e1.runTimeTicks = 1_000 * 10_000_000
        e1.userData = UserItemData(
            playbackPositionTicks: 300 * 10_000_000,
            lastPlayedDate: "2035-01-01T00:00:00Z"
        )
        let e2 = makeEpisode("e2", seriesID: "s2", index: 2)
        api.resumeResult = [e1]
        api.nextUpResult = [e1, e2]

        await store.refreshContent()
        let keepIndex = store.homeRows.firstIndex { $0.kind == .keepWatching }
        let nextIndex = store.homeRows.firstIndex { $0.kind == .nextUp }
        XCTAssertNotNil(keepIndex)
        XCTAssertNotNil(nextIndex)
        XCTAssertLessThan(keepIndex ?? 99, nextIndex ?? 0, "Keep Watching stays first")
        XCTAssertEqual(
            store.homeRows[nextIndex ?? 0].items.map(\.id), ["e2"],
            "an episode in Keep Watching never repeats in Next Up"
        )
    }

    func testNextUpAndFavoritesPureRules() {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s2", index: 1)
        XCTAssertEqual(
            AppStore.dedupedNextUp([e1, e2], keepWatchingIDs: ["e1"]).map(\.id),
            ["e2"]
        )
        XCTAssertEqual(
            AppStore.dedupedNextUp([e1, e2], keepWatchingIDs: []).map(\.id),
            ["e1", "e2"]
        )
        let items = [makeMovie("a"), makeMovie("b"), makeMovie("c")]
        XCTAssertEqual(
            AppStore.favoritesRowItems(in: items, favoriteIDs: ["c", "a"]).map(\.id),
            ["a", "c"],
            "library order is kept"
        )
    }

    // MARK: Recently Added row

    func testRecentlyAddedRowAssembledAfterFavorites() async {
        await goOnline()
        api.latestItemsResult = [makeMovie("n1", name: "Newest"), makeMovie("n2")]
        api.itemsResult = [makeMovie("f1")]
        store.favorites = ["f1"]

        await store.refreshContent()
        let row = store.homeRows.first { $0.kind == .recentlyAdded }
        XCTAssertEqual(row?.items.map(\.id), ["n1", "n2"])
        XCTAssertEqual(row?.key, "recentlyAdded")
        let favIndex = store.homeRows.firstIndex { $0.kind == .favorites }
        let recentIndex = store.homeRows.firstIndex { $0.kind == .recentlyAdded }
        XCTAssertLessThan(favIndex ?? 99, recentIndex ?? 0, "favorites stay above Recently Added")
    }

    func testRecentlyAddedRowSitsAboveLibraryAndGenreRows() async {
        await goOnline()
        api.viewsResult = [MediaItem(
            id: "v1", name: "Movies", type: .collectionFolder, collectionType: "movies"
        )]
        api.itemsResult = [makeMovie("m1")]
        api.latestItemsResult = [makeMovie("n1")]
        api.nextUpResult = [makeEpisode("e1", seriesID: "s1", index: 1)]

        await store.refreshContent()
        XCTAssertEqual(
            store.homeRows.map(\.key),
            ["nextUp", "recentlyAdded", "library-movies-New in Movies"],
            "new arrivals follow the activity rows and lead the library rows"
        )
    }

    func testRecentlyAddedPublishesWithTheFirstPaint() async {
        await goOnline()
        api.viewsResult = [MediaItem(
            id: "v1", name: "Movies", type: .collectionFolder, collectionType: "movies"
        )]
        api.itemsResult = [makeMovie("m1")]
        api.itemsDelayNanos = 50_000_000
        api.latestItemsResult = [makeMovie("n1")]

        var publishes: [[HomeRow]] = []
        let watch = store.$homeRows.dropFirst().sink { publishes.append($0) }
        defer { watch.cancel() }

        await store.refreshContent()
        XCTAssertEqual(
            publishes.map { $0.map(\.key) },
            [["recentlyAdded"], ["recentlyAdded", "library-movies-New in Movies"]],
            "a new arrival does not wait on the library queries"
        )
    }

    func testNewBadgeNeedsRecentUnwatchedTitle() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func movie(_ id: String, ageDays: Double, played: Bool = false) -> MediaItem {
            var item = MediaItem(
                id: id, name: id, type: .movie,
                dateCreated: ISO8601DateFormatter().string(from: now.addingTimeInterval(-ageDays * 86_400))
            )
            if played { item.userData = UserItemData(played: true) }
            return item
        }
        XCTAssertTrue(store.showsNewBadge(movie("fresh", ageDays: 2), now: now))
        XCTAssertTrue(store.showsNewBadge(movie("edge", ageDays: 13.9), now: now))
        XCTAssertFalse(store.showsNewBadge(movie("old", ageDays: 15), now: now), "past the window")
        XCTAssertFalse(store.showsNewBadge(movie("seen", ageDays: 2, played: true), now: now),
                       "a title the viewer has watched is not new to them")
        var started = movie("started", ageDays: 2)
        started.userData = UserItemData(playbackPositionTicks: 600 * 10_000_000)
        XCTAssertFalse(store.showsNewBadge(started, now: now),
                       "a title halfway through is Keep Watching, not new")
        var partlySeen = movie("partly", ageDays: 2)
        partlySeen.userData = UserItemData(playedPercentage: 30)
        XCTAssertFalse(store.showsNewBadge(partlySeen, now: now),
                       "a series with some episodes seen is not new either")
    }

    func testNewArrivalIgnoresEpisodesFutureDatesAndMissingDates() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fmt = ISO8601DateFormatter()
        let recent = fmt.string(from: now.addingTimeInterval(-86_400))
        XCTAssertFalse(MediaItem(id: "e", name: "e", type: .episode, dateCreated: recent).isNewArrival(now: now),
                       "a new episode of an old show is Next Up, not a new title")
        XCTAssertFalse(MediaItem(id: "n", name: "n", type: .movie).isNewArrival(now: now), "no date, no badge")
        let future = fmt.string(from: now.addingTimeInterval(10 * 86_400))
        XCTAssertFalse(MediaItem(id: "f", name: "f", type: .movie, dateCreated: future).isNewArrival(now: now),
                       "a date well in the future is bad metadata, not news")
        XCTAssertTrue(MediaItem(id: "s", name: "s", type: .series, dateCreated: recent).isNewArrival(now: now))
        // .NET writes a 7-digit fraction; the parser clamps it.
        XCTAssertTrue(MediaItem(id: "d", name: "d", type: .movie, dateCreated: "2027-01-14T07:20:00.1234567Z")
            .isNewArrival(now: JellyfinDate.parse("2027-01-15T00:00:00Z")!))
    }

    func testRecentlyAddedRowAbsentWhenEmptyAndFailureIsolated() async {
        await goOnline()
        await store.refreshContent()
        XCTAssertFalse(store.homeRows.contains { $0.kind == .recentlyAdded })

        // A throwing Latest endpoint must not take the rest of Home down.
        api.latestItemsError = StubError()
        api.nextUpResult = [makeEpisode("e1", seriesID: "s1", index: 1)]
        await store.refreshContent()
        XCTAssertFalse(store.homeRows.contains { $0.kind == .recentlyAdded })
        XCTAssertTrue(store.homeRows.contains { $0.kind == .nextUp },
                      "other rows survive a failing Latest endpoint")
    }

    func testRecentlyAddedItemsRatingFilteredAtRender() async {
        await goOnline()
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.ratingLimitOn = true
        api.latestItemsResult = [makeMovie("ok", rating: "G"), makeMovie("no", rating: "R")]

        await store.refreshContent()
        let row = store.homeRows.first { $0.kind == .recentlyAdded }
        // Rows store the raw server answer; visibleItems (what every screen
        // renders through) is where the kid filter bites.
        XCTAssertEqual(store.visibleItems(row?.items ?? []).map(\.id), ["ok"])
    }

    // MARK: Spotlight indexing

    func testSpotlightPlanCapsDomainsAndDeepLinks() {
        let items = (0..<600).map { makeMovie("m\($0)", name: "Movie \($0)") }
        let entries = SpotlightIndexPlan.entries(from: items, cap: 500)
        XCTAssertEqual(entries.count, 500, "the index is capped")
        XCTAssertEqual(entries.first?.uniqueID, "finlet://item/m0",
                       "a tapped result replays the app's own deep link")
        XCTAssertEqual(SpotlightIndexPlan.serverDomain(serverID: "srv1"), "finlet.srv1")
        XCTAssertEqual(
            SpotlightIndexPlan.profileDomain(serverID: "srv1", profileID: "kid"),
            "finlet.srv1.kid",
            "profile domains nest under the server domain (hierarchical delete)"
        )
    }

    func testSpotlightReindexIndexesOnlyVisibleItemsAndThrottles() async {
        await goOnline()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.ratingLimitOn = true
        api.itemsResult = [makeMovie("ok", rating: "G"), makeMovie("no", rating: "R")]

        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 1)
        XCTAssertEqual(
            spotlight.replaced.first?.entries.map(\.uniqueID), ["finlet://item/ok"],
            "a kid's Spotlight must not hold blocked titles"
        )
        XCTAssertEqual(spotlight.replaced.first?.serverDomain, "finlet.srv1")
        XCTAssertEqual(spotlight.replaced.first?.profileDomain, "finlet.srv1.kid")

        // Same domain immediately again: throttled, no second replace.
        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 1, "same-domain reindexes are throttled")

        // A profile switch changes the domain — always reindexed.
        store.profile = JellyfinUser(id: "kid2", name: "Ben")
        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 2)
        XCTAssertEqual(spotlight.replaced.last?.profileDomain, "finlet.srv1.kid2")
    }

    func testSignOutDeindexesTheServerDomain() {
        _ = installActiveServer()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight

        store.signOut()
        XCTAssertEqual(spotlight.deleted, ["finlet.srv1"],
                       "sign-out drops every indexed item of the server (all profiles)")
    }

    func testSpotlightClampsGrownUpSessionsToStrictestKidCap() async {
        // Device search is a shared family surface like the Top Shelf: a
        // grown-up session must not fail open and index R titles a kid's
        // Home-Screen search would then surface.
        await goOnline()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight
        store.users = [
            JellyfinUser(id: "k1", name: "Maya"), // cap defaults to PG
            JellyfinUser(id: "dad", name: "Dad", hasPassword: true),
        ]
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        api.itemsResult = [makeMovie("ok", rating: "PG"), makeMovie("no", rating: "R")]

        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(
            spotlight.replaced.first?.entries.map(\.uniqueID), ["finlet://item/ok"],
            "a grown-up session indexes only items under the strictest kid cap"
        )
    }

    func testSpotlightClampsToPGForGrownUpWhenKidRosterUnknown() async {
        // Hidden-users servers return [] from the public list — the clamp
        // must still hold (default PG), never fail open.
        await goOnline()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight
        store.users = []
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        api.itemsResult = [makeMovie("ok", rating: "G"), makeMovie("no", rating: "PG-13")]

        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(
            spotlight.replaced.first?.entries.map(\.uniqueID), ["finlet://item/ok"]
        )
    }

    func testSignOutCancelsInFlightSpotlightReindex() async {
        await goOnline()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        api.itemsResult = [makeMovie("m1")]

        // Schedule, then sign out BEFORE the task runs: the privacy delete
        // in signOut must win — a cancelled reindex can never repopulate
        // the index it just cleared.
        store.scheduleSpotlightReindex()
        store.signOut()
        await store.spotlightIndexTask?.value
        XCTAssertTrue(spotlight.replaced.isEmpty,
                      "a cancelled reindex must never touch the index")
        XCTAssertEqual(spotlight.deleted, ["finlet.srv1"])
    }

    func testProfileSwitchEagerlyDeletesDeviceSearchIndex() async {
        _ = installActiveServer()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight
        let kid = JellyfinUser(id: "k1", name: "Maya")
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )

        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)
        XCTAssertEqual(spotlight.deleted, ["finlet.srv1"],
                       "entering a session deletes the old profile's index eagerly (fail closed)")
        XCTAssertTrue(spotlight.replaced.isEmpty,
                      "the delete happens BEFORE any reindex; the new profile's refresh rebuilds")
    }

    func testRatingConfigChangesInvalidateSpotlightThrottle() async {
        await goOnline()
        let spotlight = StubSpotlight()
        store.spotlight = spotlight
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        api.itemsResult = [makeMovie("m1", rating: "G")]

        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 1)

        // Unrelated settings keep the throttle.
        store.settings.wifiOnly.toggle()
        store.scheduleSpotlightReindex()
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 1,
                       "a non-rating settings change must not bust the throttle")

        // A kid cap change reindexes immediately…
        store.kidRatings = ["kid": .tvY]
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 2)

        // …and so does flipping the rating limit (default is on).
        store.settings.ratingLimitOn = false
        await store.spotlightIndexTask?.value
        XCTAssertEqual(spotlight.replaced.count, 3)
    }

    // MARK: Top Shelf / widget write budget

    func testTopShelfWriteSkippedWhenSectionsUnchanged() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-skip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TopShelfStore.containerURLOverride = dir
        defer {
            TopShelfStore.containerURLOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }

        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.homeRows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [makeMovie("m1")]),
        ]
        await store.updateTopShelf()
        XCTAssertNotNil(TopShelfStore.read())

        // Plant a sentinel: an updateTopShelf with UNCHANGED sections must
        // skip the write (and the widget reload) entirely — the sentinel
        // survives. `updatedAt` alone never counts as a change.
        let sentinelDate = Date(timeIntervalSince1970: 0)
        TopShelfStore.write(TopShelfSnapshot(sections: [], updatedAt: sentinelDate))
        await store.updateTopShelf()
        XCTAssertEqual(TopShelfStore.read()?.updatedAt, sentinelDate,
                       "unchanged sections skip the write")

        // Changed content writes again.
        store.homeRows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [makeMovie("m2")]),
        ]
        await store.updateTopShelf()
        XCTAssertEqual(TopShelfStore.read()?.sections.first?.items.first?.id, "m2")
    }

    func testTopShelfSnapshotCarriesTheSavedNameNotThePinnedLiteral() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-portable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TopShelfStore.containerURLOverride = dir
        defer {
            TopShelfStore.containerURLOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }

        _ = installActiveServer(lanURL: URL(string: "http://media-server.local:8096")!)
        prober.endpoint = { $0.host == "media-server.local" ? URL(string: "http://192.168.1.50:8096")! : $0 }
        await store.resolveConnection()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        var movie = makeMovie("m1")
        movie.imageTags = ["Primary": "tag1"]
        store.homeRows = [HomeRow(title: "Keep Watching", kind: .keepWatching, items: [movie])]

        XCTAssertEqual(store.imageURL(for: movie)?.host, "192.168.1.50",
                       "live requests go to the literal that answered")
        await store.updateTopShelf()
        let written = TopShelfStore.read()?.sections.first?.items.first?.imageURL
        XCTAssertEqual(written.flatMap(URL.init(string:))?.host, "media-server.local",
                       "the snapshot outlives the DHCP lease, so it carries the name")
        XCTAssertEqual(written, "http://media-server.local:8096/Items/m1/Images/Primary",
                       "only scheme/host/port change")
    }

    func testUpdateTopShelfReusesRecentlyAddedRowWithoutSecondFetch() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-reuse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TopShelfStore.containerURLOverride = dir
        defer {
            TopShelfStore.containerURLOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }

        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        api.latestItemsResult = [makeMovie("n1", name: "Newest")]

        await store.refreshContent()
        XCTAssertEqual(api.latestItemsCallCount, 1,
                       "updateTopShelf reuses the Recently Added row — one Latest fetch per refresh")
        let snapshot = TopShelfStore.read()
        XCTAssertEqual(
            snapshot?.sections.first(where: { $0.title == "Recently Added" })?.items.map(\.id),
            ["n1"]
        )
    }

    // MARK: Theme URL memoization

    func testThemeSongURLMemoizedPerItemIncludingNegatives() async {
        await goOnline()
        api.themeMediaResult = [MediaItem(id: "t9", name: "Main Theme", type: .unknown)]
        api.audioStreamBase = URL(string: "http://192.168.1.42:8096")!
        let m1 = makeMovie("m1")

        let first = await store.themeSongURL(for: m1)
        let second = await store.themeSongURL(for: m1)
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)
        XCTAssertEqual(api.themeMediaCallCount, 1, "the resolved URL is memoized for the session")

        // Negative answers memoize too — "no theme" is the common case and
        // re-asking on every detail visit just to stay silent is waste.
        api.themeMediaResult = []
        let negativeFirst = await store.themeSongURL(for: makeMovie("m2"))
        let negativeSecond = await store.themeSongURL(for: makeMovie("m2"))
        XCTAssertNil(negativeFirst)
        XCTAssertNil(negativeSecond)
        XCTAssertEqual(api.themeMediaCallCount, 2)

        // Session boundary: sign-out clears the memo.
        store.signOut()
        _ = await store.themeSongURL(for: m1)
        XCTAssertEqual(api.themeMediaCallCount, 3)
    }

    // MARK: Siri intents (deep-link routing)

    func testContinueWatchingTargetPureRule() {
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s2", index: 1)
        let n1 = makeEpisode("n1", seriesID: "s3", index: 3)
        let rows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [e1, e2]),
            HomeRow(title: "Next up", kind: .nextUp, items: [n1]),
        ]
        XCTAssertEqual(AppStore.continueWatchingTarget(in: rows)?.id, "e1",
                       "most recent Keep Watching item wins")
        XCTAssertEqual(
            AppStore.continueWatchingTarget(in: rows, isEligible: { $0.id != "e1" })?.id,
            "e2",
            "an ineligible (blocked) item falls through to the next"
        )
        XCTAssertEqual(
            AppStore.continueWatchingTarget(in: Array(rows.dropFirst()))?.id, "n1",
            "no Keep Watching → the first Next Up episode"
        )
        XCTAssertNil(AppStore.continueWatchingTarget(in: []))
    }

    func testContinueDeepLinkPlaysMostRecentKeepWatching() async {
        await goOnline()
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.homeRows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [makeMovie("m1")]),
        ]

        await store.openDeepLink(URL(string: "finlet://continue")!)
        XCTAssertEqual(store.playerTarget?.item.id, "m1")
        XCTAssertEqual(store.current, .detail(makeMovie("m1")),
                       "the detail lands behind the player, like finlet://play")
    }

    func testContinueDeepLinkStashesWithoutASession() async {
        await goOnline()
        // No profile yet — the link must wait for the session, never bypass
        // profile selection.
        await store.openDeepLink(URL(string: "finlet://continue")!)
        XCTAssertNil(store.playerTarget)
        XCTAssertEqual(store.pendingDeepLink?.host, "continue")
    }

    // MARK: Theme-song ambience

    func testThemeSongURLUsesFirstThemeSongAndGoesQuietOffline() async {
        await goOnline()
        api.themeMediaResult = [MediaItem(id: "t9", name: "Main Theme", type: .unknown)]
        api.audioStreamBase = URL(string: "http://192.168.1.42:8096")!

        let url = await store.themeSongURL(for: makeMovie("m1"))
        XCTAssertEqual(url?.absoluteString.contains("Audio/t9/universal"), true)

        store.networkAvailable = false
        let offlineURL = await store.themeSongURL(for: makeMovie("m1"))
        XCTAssertNil(offlineURL, "offline detail screens stay silent")
    }

    func testThemeSongURLNilWhenServerHasNoTheme() async {
        await goOnline()
        api.themeMediaResult = []
        let url = await store.themeSongURL(for: makeMovie("m1"))
        XCTAssertNil(url)
    }

    // MARK: Watched state

    func testResolvedPlayedMapping() {
        XCTAssertFalse(AppStore.resolvedPlayed(override: nil, userData: nil))
        XCTAssertFalse(AppStore.resolvedPlayed(override: nil, userData: UserItemData(played: false)))
        XCTAssertTrue(AppStore.resolvedPlayed(override: nil, userData: UserItemData(played: true)))
        // A session flip beats the (stale) dto in both directions.
        XCTAssertFalse(AppStore.resolvedPlayed(override: false, userData: UserItemData(played: true)))
        XCTAssertTrue(AppStore.resolvedPlayed(override: true, userData: UserItemData(played: false)))
    }

    func testSetPlayedOverridesClearsResumeAndSyncs() async {
        await goOnline()
        // Identity-gated: the affordance belongs to grown-up PROFILES.
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        let movie = makeMovie("m1", name: "Movie")
        store.setResume(itemID: "m1", positionSeconds: 100, durationSeconds: 1_000)

        store.setPlayed(movie, played: true)
        XCTAssertTrue(store.isPlayed(movie))
        XCTAssertNil(store.continueStates["m1"], "marking watched clears the resume point")

        // The server sync is an awaitable task — no detached-task polling.
        await store.playedSyncTask?.value
        XCTAssertEqual(api.markPlayedCalls.first?.itemID, "m1")
        XCTAssertEqual(api.markPlayedCalls.first?.played, true)

        store.setPlayed(movie, played: false)
        XCTAssertFalse(store.isPlayed(movie))
    }

    /// The cosmetic "Grown-up look" override changes
    /// PRESENTATION only — it must not grant a kid profile the grown-up
    /// affordances (mark watched, playback speed, cast strip), all of which
    /// key off `profileIsGrownUp`.
    func testGrownUpLookOverrideGrantsNoGrownUpAffordances() async {
        await goOnline()
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.uiModeOverride = .grownup
        XCTAssertEqual(store.uiMode, .grownup, "presentation follows the override")
        XCTAssertFalse(store.profileIsGrownUp,
                       "the identity gate every affordance uses must not")

        // The watched affordance is inert for the kid identity.
        let movie = makeMovie("m1")
        store.setPlayed(movie, played: true)
        XCTAssertFalse(store.isPlayed(movie), "no local flip")
        XCTAssertTrue(store.playedOverrides.isEmpty)
        XCTAssertNil(store.playedSyncTask, "no server sync is even attempted")
        await Task.yield()
        XCTAssertTrue(api.markPlayedCalls.isEmpty)

        // The real grown-up identity is what unlocks it.
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        store.settings.uiModeOverride = .kid
        XCTAssertTrue(store.profileIsGrownUp, "…and kid LOOK doesn't revoke it")
        store.setPlayed(movie, played: true)
        XCTAssertTrue(store.isPlayed(movie))
        await store.playedSyncTask?.value
    }

    /// Marking a whole series/box set watched must read coherently on the
    /// already-loaded children and drop the finished cards from the
    /// activity rows immediately; the server gets ONE group-level call
    /// (Jellyfin cascades it) followed by a light refresh.
    func testSetPlayedSeriesFlipsLoadedChildrenAndRefreshes() async {
        await goOnline()
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        let series = MediaItem(id: "s1", name: "Show", type: .series)
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let other = makeEpisode("x1", seriesID: "s9", index: 1)
        store.setResume(itemID: "e1", positionSeconds: 100, durationSeconds: 1_000)
        store.homeRows = [
            HomeRow(title: "Keep Watching", kind: .keepWatching, items: [e1]),
            HomeRow(title: "Next up", kind: .nextUp, items: [e2, other]),
        ]
        // The refresh the sync triggers rebuilds rows from this fresh state.
        api.resumeResult = [other]

        store.setPlayed(series, played: true, children: [e1, e2])

        XCTAssertTrue(store.isPlayed(series))
        XCTAssertTrue(store.isPlayed(e1), "loaded children flip too")
        XCTAssertTrue(store.isPlayed(e2))
        XCTAssertNil(store.continueStates["e1"], "children lose their resume points")
        XCTAssertFalse(
            store.homeRows.contains { $0.kind == .keepWatching },
            "the finished episode leaves Keep Watching immediately"
        )
        XCTAssertEqual(
            store.homeRows.first { $0.kind == .nextUp }?.items.map(\.id), ["x1"],
            "only the marked series' episode leaves Next Up"
        )

        await store.playedSyncTask?.value
        XCTAssertEqual(api.markPlayedCalls.map(\.itemID), ["s1"],
                       "one group-level call — the server cascades to children")
        XCTAssertEqual(
            store.homeRows.first { $0.kind == .keepWatching }?.items.map(\.id), ["x1"],
            "the sync triggered a content refresh with the server's fresh rows"
        )
    }

    func testPlayedOverridesPrunedWhenServerAgrees() async {
        // Pure rule: agreeing overrides drop; absent or disagreeing stay.
        var fresh = makeMovie("m1")
        fresh.userData = UserItemData(played: true)
        XCTAssertEqual(
            AppStore.prunedOverrides(
                ["m1": true, "m2": false, "m3": true],
                freshItems: [fresh]
            ),
            ["m2": false, "m3": true]
        )

        // Integration: a server-answered refresh prunes the caught-up entry.
        await goOnline()
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        store.setPlayed(makeMovie("m1"), played: true)
        await store.playedSyncTask?.value
        XCTAssertEqual(store.playedOverrides, ["m1": true],
                       "kept while no fresh dto mentions the item")

        api.resumeResult = [fresh] // the server now reports m1 played
        await store.refreshContent()
        XCTAssertTrue(store.playedOverrides.isEmpty, "server caught up — override spent")
    }

    func testPlayedOverridesClearedOnSignOut() async {
        await goOnline()
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        store.setPlayed(makeMovie("m1"), played: true)
        XCTAssertEqual(store.playedOverrides, ["m1": true])

        store.signOut()
        XCTAssertTrue(store.playedOverrides.isEmpty, "session flips die with the session")
    }

    func testPlayedOverridesResetOnProfileSwitch() async {
        await goOnline()
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        store.setPlayed(makeMovie("m1"), played: true)
        XCTAssertEqual(store.playedOverrides, ["m1": true])

        let kid = JellyfinUser(id: "k1", name: "Maya")
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )
        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)
        XCTAssertTrue(store.playedOverrides.isEmpty,
                      "the incoming profile starts from the server's truth")
    }

    // MARK: Surprise me

    func testSurprisePickRespectsRatingLimit() async {
        await goOnline()
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = ["kid": .pg]
        api.itemsResult = [makeMovie("ok", rating: "G"), makeMovie("blocked", rating: "R")]

        await store.surpriseMe()
        XCTAssertEqual(store.playerTarget?.item.id, "ok", "only rating-eligible items can win")
    }

    func testSurpriseMeDebouncesRepeatTaps() async {
        await goOnline()
        api.itemsResult = [makeMovie("m1")]
        let t0 = Date()

        await store.surpriseMe(now: t0)
        XCTAssertNotNil(store.playerTarget)
        store.closePlayer()

        await store.surpriseMe(now: t0.addingTimeInterval(1))
        XCTAssertNil(store.playerTarget, "a tap inside the 2s window is swallowed")

        await store.surpriseMe(now: t0.addingTimeInterval(3))
        XCTAssertNotNil(store.playerTarget)
    }

    func testSurpriseMeOfflineFallsBackToDownloads() async {
        // No connection resolved → offline; the pool is completed downloads.
        let movie = makeMovie("m1", name: "Saved")
        downloadsStub.records = ["m1": doneRecord(movie)]
        downloadsStub.localURLs["m1"] = URL(fileURLWithPath: "/tmp/m1.mp4")

        await store.surpriseMe()
        XCTAssertEqual(store.playerTarget?.item.id, "m1")
        XCTAssertNotNil(store.playerTarget?.localURL)
    }

    // MARK: Playback speed

    func testPlaybackSpeedTable() {
        XCTAssertEqual(PlaybackSpeed.allCases.map(\.rawValue), [0.75, 1.0, 1.25, 1.5, 2.0])
        XCTAssertEqual(PlaybackSpeed.normal.displayName, "1×")
        XCTAssertEqual(PlaybackSpeed.threeQuarters.displayName, "0.75×")
        XCTAssertEqual(PlaybackSpeed.oneAndHalf.displayName, "1.5×")
        XCTAssertEqual(PlaybackSpeed.double.displayName, "2×")
        XCTAssertEqual(PlaybackSpeed.closest(to: 1.4), .oneAndHalf)
        XCTAssertEqual(PlaybackSpeed.closest(to: 0), .threeQuarters)
        XCTAssertEqual(PlaybackSpeed.closest(to: 99), .double)
    }

    // MARK: Rental store

    /// The store overlay is session-scoped like the player: entering a
    /// session (profile switch) must never land the new profile inside the
    /// previous profile's store.
    func testRentalStoreOverlayClearsOnProfileSwitch() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "u1", name: "Maya")
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-123", user: kid, serverId: "srv1"
        )
        store.showRentalStore = true

        await store.selectProfile(kid)

        XCTAssertEqual(store.profile, kid)
        XCTAssertFalse(store.showRentalStore)
    }

    func testRentalStoreOverlayClearsOnSignOutAndAuthFailure() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "u1", name: "Maya")
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-123", user: kid, serverId: "srv1"
        )
        await store.selectProfile(kid)

        store.showRentalStore = true
        store.handleAuthFailure()
        XCTAssertFalse(store.showRentalStore)

        await store.selectProfile(kid)
        store.showRentalStore = true
        store.signOut()
        XCTAssertFalse(store.showRentalStore)
    }

    /// The store hand-off contract: popping the EXACT route the store
    /// pushed re-raises the store (pose restore rides storeParkedWalker);
    /// deeper pushes don't trigger early, and explicit section navigation
    /// abandons the pending return.
    func testBackFromStoreHandoffReturnsToStore() {
        let movie = MediaItem(id: "m1", name: "The Iron Giant", type: .movie)
        let similar = MediaItem(id: "m2", name: "Robots", type: .movie)

        // Hand-off: park, remember the route, close the overlay, push.
        store.showRentalStore = true
        store.storeParkedWalker = WalkerState(position: SIMD3(1, 1.55, 2), yaw: 0.5)
        store.storeReturnRoute = .detail(movie)
        store.showRentalStore = false
        store.go(.detail(movie))

        // A deeper detail push+pop must NOT re-raise the store early.
        store.go(.detail(similar))
        store.back()
        XCTAssertFalse(store.showRentalStore, "deeper pop doesn't trigger the return")

        store.back()
        XCTAssertTrue(store.showRentalStore, "popping the hand-off route returns to the store")
        XCTAssertNil(store.storeReturnRoute)
        XCTAssertNotNil(store.storeParkedWalker, "pose survives for the re-entry restore")

        // Abandoned errand: section navigation clears a pending return.
        store.storeReturnRoute = .detail(movie)
        store.switchSection(.browse)
        XCTAssertNil(store.storeReturnRoute)
    }

    /// The Experiments toggle survives relaunch via the settings didSet →
    /// persistence path, exactly like every other setting.
    func testRentalStoreSettingPersistsAcrossStores() async {
        store.settings.rentalStoreEnabled = true

        let second = AppStore(
            api: api,
            downloads: downloadsStub,
            discovery: StubDiscovery(),
            prober: prober,
            persistence: persistence,
            keychain: keychain
        )
        await second.bootstrap()
        XCTAssertTrue(second.settings.rentalStoreEnabled)
    }

    func testPlaybackRatePersistsPerProfile() async {
        _ = installActiveServer()
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        store.playbackRate = 1.5

        // A fresh store over the same persistence loads the profile's rate.
        let second = AppStore(
            api: api,
            downloads: downloadsStub,
            discovery: StubDiscovery(),
            prober: prober,
            persistence: persistence,
            keychain: keychain
        )
        await second.bootstrap()
        XCTAssertEqual(second.playbackRate, 1.5)
    }

    // MARK: Extras / similar

    func testSpecialFeaturesAndSimilarRespectRatingLimits() async {
        await goOnline()
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = ["kid": .pg]
        api.specialFeaturesResult = [makeMovie("x1", rating: "G"), makeMovie("x2", rating: "R")]
        api.similarResult = [makeMovie("s1", rating: "G"), makeMovie("s2", rating: "R")]

        let item = makeMovie("m1")
        let extras = await store.specialFeatures(for: item)
        XCTAssertEqual(extras.map(\.id), ["x1"])
        let similar = await store.similarItems(for: item)
        XCTAssertEqual(similar.map(\.id), ["s1"])
        XCTAssertEqual(api.similarLimits, [12])
    }

    func testEnrichmentEmptyOffline() async {
        // Never resolved a connection → offline; no requests, no rows.
        api.specialFeaturesResult = [makeMovie("x1")]
        api.similarResult = [makeMovie("s1")]
        let item = makeMovie("m1")
        let extras = await store.specialFeatures(for: item)
        let similar = await store.similarItems(for: item)
        XCTAssertEqual(extras, [])
        XCTAssertEqual(similar, [])
    }

    /// Kid extras fail closed on unrated: an extra without its own rating
    /// inherits the parent item's, so it is exactly as admissible as the
    /// feature it belongs to. Grown-ups unchanged.
    func testKidExtrasInheritParentRating() async {
        await goOnline()
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = ["kid": .pg]

        let unrated = makeMovie("x1", name: "Bonus", rating: nil)
        api.specialFeaturesResult = [unrated]
        // Visible parent (G): the unrated extra inherits G and passes.
        var extras = await store.specialFeatures(for: makeMovie("p1", rating: "G"))
        XCTAssertEqual(extras.map(\.id), ["x1"])
        // Blocked-level parent (R): the unrated extra inherits R and hides.
        extras = await store.specialFeatures(for: makeMovie("p2", rating: "R"))
        XCTAssertTrue(extras.isEmpty, "unrated extras clamp to the parent's rating")
        // An extra's OWN rating still wins over inheritance.
        // `.reload` because this step changes what the server returns for a
        // parent already asked about: extras are cached per item id now, and
        // the rule under test here is the rating one, not the cache's.
        api.specialFeaturesResult = [makeMovie("x2", rating: "R")]
        extras = await store.specialFeatures(for: makeMovie("p1", rating: "G"), policy: .reload)
        XCTAssertTrue(extras.isEmpty)

        // Grown-up profiles are unchanged: unrated extras stay visible.
        // The profile switch clears the caches on its own in the app; the
        // store is driven directly here, so this one says `.reload` too.
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        api.specialFeaturesResult = [unrated]
        extras = await store.specialFeatures(for: makeMovie("p2", rating: "R"), policy: .reload)
        XCTAssertEqual(extras.map(\.id), ["x1"])
    }

    // MARK: Content caches — the WIRING
    //
    // MemoCacheTests pins the TTL rule; these pin that the reads actually use
    // it. They fail for different reasons: the rule tests break on bad maths,
    // these break if a read forgets to consult the cache, forgets to fill it,
    // or caches something it must not.

    /// The whole point: opening a series, leaving, and opening it again is
    /// one request rather than two. That second request is the spinner that
    /// used to appear on every back-navigation.
    func testSecondEpisodesReadIsServedFromCache() async {
        await goOnline()
        api.episodesBySeries = ["s1": [makeEpisode("e1", seriesID: "s1", index: 1)]]

        _ = await store.fetchEpisodes(seriesID: "s1")
        _ = await store.fetchEpisodes(seriesID: "s1")

        XCTAssertEqual(api.episodesCalls, ["s1"], "the second read should not reach the server")
    }

    /// Pull-to-refresh has to mean something.
    func testReloadPolicyGoesBackToTheServer() async {
        await goOnline()
        api.episodesBySeries = ["s1": [makeEpisode("e1", seriesID: "s1", index: 1)]]

        _ = await store.fetchEpisodes(seriesID: "s1")
        _ = await store.fetchEpisodes(seriesID: "s1", policy: .reload)

        XCTAssertEqual(api.episodesCalls, ["s1", "s1"])
    }

    /// A failure is never cached, or one flaky moment strands the screen on
    /// an error for the whole TTL.
    func testFailedReadIsNotCached() async {
        await goOnline()
        api.episodesError = QueryError()
        _ = await store.fetchEpisodes(seriesID: "s1")

        api.episodesError = nil
        api.episodesBySeries = ["s1": [makeEpisode("e1", seriesID: "s1", index: 1)]]
        let second = await store.fetchEpisodes(seriesID: "s1")

        XCTAssertEqual(api.episodesCalls, ["s1", "s1"])
        guard case let .success(items) = second else {
            return XCTFail("the retry should succeed")
        }
        XCTAssertEqual(items.map(\.id), ["e1"])
    }

    /// Cached answers belong to one profile on one server. A kid must never
    /// be handed a list a grown-up's session fetched.
    func testInvalidationDropsCachedReads() async {
        await goOnline()
        api.episodesBySeries = ["s1": [makeEpisode("e1", seriesID: "s1", index: 1)]]

        _ = await store.fetchEpisodes(seriesID: "s1")
        store.invalidateContentCaches()
        _ = await store.fetchEpisodes(seriesID: "s1")

        XCTAssertEqual(api.episodesCalls, ["s1", "s1"])
    }

    /// Toggling a favourite changes what the favourites GRID contains, so
    /// that one cached query has to go even though the rest may stay.
    func testFavoriteToggleDropsTheFavoritesGrid() async {
        await goOnline()
        api.itemsResult = [makeMovie("m1")]
        _ = await store.fetchItems(for: GridSpec(title: "Favourites", kind: .favorites))
        let before = api.itemQueries.count

        store.toggleFavorite(makeMovie("m1"))
        _ = await store.fetchItems(for: GridSpec(title: "Favourites", kind: .favorites))

        XCTAssertGreaterThan(api.itemQueries.count, before,
                             "the favourites grid must re-query after a toggle")
    }

    // MARK: Favorites fetch shape (bounded, BoxSets included)

    func testFavoritesQueriesAreIdBoundedAndIncludeBoxSets() async {
        await goOnline()
        let movie = makeMovie("m1", name: "Hearted")
        let box = MediaItem(id: "b1", name: "Trilogy", type: .boxSet)
        api.itemsResult = [movie, box]
        store.favorites = ["m1", "b1"]

        await store.refreshContent()
        let row = store.homeRows.first { $0.kind == .favorites }
        XCTAssertEqual(Set(row?.items.map(\.id) ?? []), ["m1", "b1"],
                       "a hearted BoxSet renders in the home row")
        let homeQuery = api.itemQueries.last { !$0.ids.isEmpty }
        XCTAssertEqual(homeQuery?.ids, ["b1", "m1"],
                       "an Ids= fetch of the hearted set, not a library walk")
        XCTAssertEqual(homeQuery?.includeItemTypes, [],
                       "no type filter — the ids are exact, BoxSets included")

        let grid = await store.fetchItems(for: GridSpec(title: "Favorites", kind: .favorites))
        guard case .success(let gridItems) = grid else { return XCTFail("grid fetch failed") }
        XCTAssertEqual(Set(gridItems.map(\.id)), ["m1", "b1"],
                       "and in the favorites grid")
        XCTAssertEqual(api.itemQueries.last { !$0.ids.isEmpty }?.ids, ["b1", "m1"])
    }

    func testFavoritesFetchChunksLargeSets() async {
        await goOnline()
        store.favorites = Set((0..<60).map { String(format: "id-%02d", $0) })
        _ = await store.fetchItems(for: GridSpec(title: "Favorites", kind: .favorites))
        let idQueries = api.itemQueries.filter { !$0.ids.isEmpty }
        XCTAssertEqual(idQueries.map(\.ids.count), [50, 10], "chunked at 50 ids per request")
    }

    // MARK: Refresh resilience

    func testRefreshContentSurvivesThrowingNextUp() async {
        await goOnline()
        api.nextUpError = StubError()
        api.itemsResult = [makeMovie("m1", name: "Hearted")]
        store.favorites = ["m1"]

        await store.refreshContent()
        XCTAssertFalse(store.homeRows.contains { $0.kind == .nextUp })
        XCTAssertEqual(
            store.homeRows.first { $0.kind == .favorites }?.items.map(\.id), ["m1"],
            "a throwing Next Up endpoint must not take the rest of Home down"
        )
    }

    /// The startPlaying() rate funnel's pure parts: the persisted
    /// store.playbackRate round-trips through the PlaybackSpeed.closest
    /// mapping the menus and toasts rely on. (A PlayerModel-level test
    /// needs a real AVPlayer harness — impractical in unit tests, so the
    /// player-side application of the rate is exercised by builds only.)
    func testStartPlayingRateFunnelMapping() {
        _ = installActiveServer()
        store.profile = JellyfinUser(id: "parent", name: "Dad", hasPassword: true)
        for speed in PlaybackSpeed.allCases {
            store.playbackRate = speed.rawValue
            XCTAssertEqual(PlaybackSpeed.closest(to: store.playbackRate), speed)
        }
    }

    // MARK: Group play routing (hero Play on a series/box set)

    /// `play(group)` resolves the child asynchronously — poll for the target.
    private func waitForPlayerTarget(timeout: TimeInterval = 2) async -> PlayerTarget? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let target = store.playerTarget { return target }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return store.playerTarget
    }

    func testPlaySeriesResolvesToNextUpEpisode() async {
        await goOnline()
        let series = MediaItem(id: "s1", name: "Show", type: .series)
        var e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        e1.userData = UserItemData(played: true)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e2, e1]

        store.play(series)
        let target = await waitForPlayerTarget()
        XCTAssertEqual(target?.item.id, "e2")
    }

    func testPlaySeriesPrefersResumedEpisode() async {
        await goOnline()
        let series = MediaItem(id: "s1", name: "Show", type: .series)
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e1, e2]
        store.setResume(itemID: "e2", positionSeconds: 300, durationSeconds: 1_000)

        store.play(series)
        let target = await waitForPlayerTarget()
        XCTAssertEqual(target?.item.id, "e2")
    }

    func testPlayBoxSetResolvesToFirstUnwatchedMember() async {
        await goOnline()
        let boxSet = MediaItem(id: "b1", name: "Trilogy", type: .boxSet)
        let watched = MediaItem(id: "m1", name: "Part 1", type: .movie, userData: UserItemData(played: true))
        let unwatched = MediaItem(id: "m2", name: "Part 2", type: .movie, userData: UserItemData(played: false))
        api.itemsResult = [watched, unwatched]

        store.play(boxSet)
        let target = await waitForPlayerTarget()
        XCTAssertEqual(target?.item.id, "m2")
    }

    func testPlayMergesServerResumeForTheItem() async {
        await goOnline()
        // Server knows a newer position than this device does.
        let movie = MediaItem(
            id: "m9", name: "Movie", type: .movie,
            runTimeTicks: 1_000 * 10_000_000,
            userData: UserItemData(
                playbackPositionTicks: 400 * 10_000_000,
                lastPlayedDate: "2035-01-01T00:00:00Z"
            )
        )
        store.setResume(itemID: "m9", positionSeconds: 100, durationSeconds: 1_000)

        store.play(movie)
        XCTAssertEqual(store.continueStates["m9"]?.positionSeconds, 400)
        XCTAssertEqual(store.playerTarget?.item.id, "m9")
    }

    func testNextEpisodePicksFollowingEpisodeOnline() async {
        await goOnline()
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let e3 = makeEpisode("e3", seriesID: "s1", index: 3)
        api.episodesBySeries["s1"] = [e3, e1, e2] // order independent

        let next = await store.nextEpisode(after: e1)
        XCTAssertEqual(next?.id, "e2")

        // The last episode has no successor.
        let afterLast = await store.nextEpisode(after: e3)
        XCTAssertNil(afterLast)
    }

    func testNextEpisodeCrossesSeasonBoundary() async {
        await goOnline()
        let s1e8 = makeEpisode("s1e8", seriesID: "s1", index: 8, season: 1)
        let s2e1 = makeEpisode("s2e1", seriesID: "s1", index: 1, season: 2)
        let s2e2 = makeEpisode("s2e2", seriesID: "s1", index: 2, season: 2)
        api.episodesBySeries["s1"] = [s2e2, s1e8, s2e1]

        let next = await store.nextEpisode(after: s1e8)
        XCTAssertEqual(next?.id, "s2e1", "season 2 episode 1 follows season 1 episode 8")
    }

    func testNextEpisodeRespectsAutoNextSettingWiring() async {
        await goOnline()
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        api.episodesBySeries["s1"] = [e1, e2]

        // Global on (default), no per-series override → plays.
        store.settings.autoNextGlobal = true
        var next = await store.nextEpisode(after: e1)
        XCTAssertEqual(next?.id, "e2")

        // Per-series OFF beats global ON.
        store.setAutoNext(seriesID: "s1", on: false)
        next = await store.nextEpisode(after: e1)
        XCTAssertNil(next)

        // Per-series ON beats global OFF.
        store.settings.autoNextGlobal = false
        store.setAutoNext(seriesID: "s1", on: true)
        next = await store.nextEpisode(after: e1)
        XCTAssertEqual(next?.id, "e2")

        // Global OFF, no per-series override → no autoplay.
        store.autoNext = [:]
        next = await store.nextEpisode(after: e1)
        XCTAssertNil(next)
    }

    func testNextEpisodeRespectsRatingLimits() async {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = ["u1": .tvY]

        let e1 = makeEpisode("e1", seriesID: "s1", index: 1, rating: "TV-Y")
        let blocked = makeEpisode("e2", seriesID: "s1", index: 2, rating: "PG-13")
        let e3 = makeEpisode("e3", seriesID: "s1", index: 3, rating: "TV-Y")
        api.episodesBySeries["s1"] = [e1, blocked, e3]

        let next = await store.nextEpisode(after: e1)
        XCTAssertEqual(next?.id, "e3", "a blocked episode is skipped, never autoplayed")
    }

    func testNextEpisodeOfflineUsesDownloadsAndRequiresLocalFile() async {
        // No server: offline. The pool is the completed downloads of the
        // series, and only ones whose file is actually on disk qualify.
        XCTAssertTrue(store.offline)
        let e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        let e2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let e3 = makeEpisode("e3", seriesID: "s1", index: 3)
        downloadsStub.records = [
            "e1": doneRecord(e1, seriesID: "s1"),
            "e2": doneRecord(e2, seriesID: "s1"), // record exists, file missing
            "e3": doneRecord(e3, seriesID: "s1"),
        ]
        downloadsStub.localURLs = [
            "e1": URL(fileURLWithPath: "/tmp/e1.mp4"),
            "e3": URL(fileURLWithPath: "/tmp/e3.mp4"),
        ]

        let next = await store.nextEpisode(after: e1)
        XCTAssertEqual(next?.id, "e3", "e2 has no file on disk, so e3 is up next")
    }

    func testNextEpisodeNilForNonEpisodes() async {
        await goOnline()
        let movie = makeMovie("m1")
        let next = await store.nextEpisode(after: movie)
        XCTAssertNil(next)
    }

    // MARK: Math gate

    func testMathChallengeAnswerMatchesQuestion() {
        // The parent gate mixes add / subtract / small multiply; whichever it
        // picks, the stated answer must be correct and never negative.
        for _ in 0..<100 {
            let (question, answer) = store.mathChallenge()
            let op: Character
            if question.contains(" + ") { op = "+" }
            else if question.contains(" − ") { op = "−" }
            else if question.contains(" × ") { op = "×" }
            else { XCTFail("unexpected question format: \(question)"); continue }
            let parts = question.components(separatedBy: " \(op) ")
            XCTAssertEqual(parts.count, 2, "unexpected question format: \(question)")
            let a = Int(parts[0]) ?? -1
            let b = Int(parts[1]) ?? -1
            let expected: Int
            switch op {
            case "+": expected = a + b
            case "−": expected = a - b
            default: expected = a * b
            }
            XCTAssertEqual(answer, expected, "wrong answer for \(question)")
            XCTAssertGreaterThanOrEqual(answer, 0, "answer should never be negative: \(question)")
        }
    }

    // MARK: Avatar server sync (DisplayPreferences CustomPrefs)

    func testSyncAvatarFromServerMergesServerValue() async {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        api.customPrefs[AppStore.avatarPrefKey] = "🦄"

        await store.syncAvatarFromServer()

        XCTAssertEqual(store.avatarCharacter(for: "u1"), "🦄")
    }

    func testSyncAvatarFromServerNoOpWhenOffline() async {
        // No effectiveAddress → offline; must not overwrite the local cache.
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        store.setAvatarCharacter("🐯", for: "u1")
        api.customPrefs[AppStore.avatarPrefKey] = "🦄"

        await store.syncAvatarFromServer()

        XCTAssertEqual(store.avatarCharacter(for: "u1"), "🐯")
    }

    func testSetAvatarPushesSignedInUserToServer() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")

        store.setAvatarCharacter("🐼", for: "u1")
        XCTAssertEqual(store.avatarCharacter(for: "u1"), "🐼", "local cache updates instantly")

        // The push is a detached best-effort Task; give it a moment to land.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(api.customPrefs[AppStore.avatarPrefKey], "🐼")
    }

    func testSetAvatarForOtherUserDoesNotPush() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")

        // Setting a different user's avatar (e.g. from the at-rest picker)
        // must not push — DisplayPreferences only round-trips the signed-in user.
        store.setAvatarCharacter("🐸", for: "u2")

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(api.customPrefs[AppStore.avatarPrefKey])
        XCTAssertTrue(api.customPrefWrites.isEmpty, "no token for u2 and not admin: stays local")
    }

    // MARK: Avatar collections

    func testSetAvatarWritesIDAndEmojiInOnePost() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        let fox = try XCTUnwrap(store.avatarCatalog.icon(id: "storybook.fox"))

        store.setAvatar(fox, for: "u1")
        XCTAssertEqual(store.avatarSelection(for: "u1"), AvatarSelection(iconID: "storybook.fox", emoji: "🦊"))

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(api.customPrefWrites.count, 1, "both keys in a single write")
        XCTAssertEqual(api.customPrefs[AppStore.avatarIDPrefKey], "storybook.fox")
        XCTAssertEqual(api.customPrefs[AppStore.avatarPrefKey], "🦊", "older apps keep working")
    }

    func testLegacyEmojiPickMapsToCatalogID() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        store.setAvatarCharacter("🐼", for: "u1")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(api.customPrefs[AppStore.avatarIDPrefKey], "animals.panda")
    }

    func testOffCatalogEmojiBlanksServerID() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        api.customPrefs[AppStore.avatarIDPrefKey] = "storybook.fox"

        store.setAvatarCharacter("🐯", for: "u1")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(api.customPrefs[AppStore.avatarIDPrefKey], "", "a stale image id must not linger")
        XCTAssertEqual(api.customPrefs[AppStore.avatarPrefKey], "🐯")
        XCTAssertNil(store.avatarSelection(for: "u1")?.iconID)
    }

    func testSetAvatarForOtherProfileUsesItsStoredToken() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        keychain.setToken("nina-token", serverID: "srv1", userID: "u2")
        let owl = try XCTUnwrap(store.avatarCatalog.icon(id: "animals.owl"))

        store.setAvatar(owl, for: "u2")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(api.customPrefWrites.first?.userID, "u2")
        XCTAssertEqual(api.customPrefWrites.first?.token, "nina-token")
        XCTAssertEqual(api.customPrefsByUser["u2"]?[AppStore.avatarIDPrefKey], "animals.owl")
        XCTAssertNil(api.customPrefs[AppStore.avatarIDPrefKey], "not written to the signed-in user")
    }

    func testAdminSessionWritesOtherProfileWithoutStoredToken() async throws {
        await goOnline()
        var admin = JellyfinUser(id: "u1", name: "Parent")
        admin.policy = JellyfinUser.Policy(isAdministrator: true)
        store.profile = admin

        store.setAvatarCharacter("🐸", for: "u2")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(api.customPrefWrites.first?.userID, "u2")
        XCTAssertNil(api.customPrefWrites.first?.token, "the admin's own session")
        XCTAssertEqual(api.customPrefsByUser["u2"]?[AppStore.avatarPrefKey], "🐸")
    }

    func testSyncPullsOtherProfilesWithStoredTokens() async {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        store.users = [
            JellyfinUser(id: "u1", name: "Maya"),
            JellyfinUser(id: "u2", name: "Nina"),
            JellyfinUser(id: "u3", name: "Ivy"),
        ]
        keychain.setToken("nina-token", serverID: "srv1", userID: "u2")
        api.customPrefs = [AppStore.avatarPrefKey: "🦊", AppStore.avatarIDPrefKey: "animals.fox"]
        api.customPrefsByUser["u2"] = [AppStore.avatarPrefKey: "🦉", AppStore.avatarIDPrefKey: "storybook.owl"]
        api.customPrefsByUser["u3"] = [AppStore.avatarPrefKey: "🐸"]

        await store.syncAvatarFromServer()

        XCTAssertEqual(store.avatarSelection(for: "u1")?.iconID, "animals.fox")
        XCTAssertEqual(store.avatarSelection(for: "u2"), AvatarSelection(iconID: "storybook.owl", emoji: "🦉"))
        XCTAssertNil(store.avatarSelection(for: "u3"), "no token for u3: not read")
    }

    func testSyncAppliesStalenessRule() async {
        await goOnline()
        store.profile = JellyfinUser(id: "u1", name: "Maya")
        // An older app changed the emoji and left the image id behind.
        api.customPrefs = [AppStore.avatarPrefKey: "🐼", AppStore.avatarIDPrefKey: "storybook.fox"]

        await store.syncAvatarFromServer()

        XCTAssertEqual(store.avatarSelection(for: "u1"), AvatarSelection(iconID: "animals.panda", emoji: "🐼"))
        XCTAssertEqual(store.avatarArt(for: "u1", imageAvailable: { _ in true }), .emoji("🐼"))
    }

    func testServerPictureHiddenOnceAnIconIsPicked() async throws {
        await goOnline()
        var user = JellyfinUser(id: "u1", name: "Maya")
        user.primaryImageTag = "tag"
        store.profile = user
        let fox = try XCTUnwrap(store.avatarCatalog.icon(id: "storybook.fox"))
        store.setAvatar(fox, for: "u1")
        XCTAssertNil(store.serverAvatarURL(for: user))
    }

    func testUnlockSettings() {
        XCTAssertFalse(store.settingsUnlocked)
        XCTAssertFalse(store.unlockSettings(answer: 56, guess: 55))
        XCTAssertFalse(store.settingsUnlocked)
        XCTAssertTrue(store.unlockSettings(answer: 56, guess: 56))
        XCTAssertTrue(store.settingsUnlocked)
        store.lockSettings()
        XCTAssertFalse(store.settingsUnlocked)
    }

    func testSettingsUnlockPublishesWhenWindowExpires() async {
        store.openGate(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(store.settingsUnlocked)

        let expired = expectation(description: "settings unlock expiry publishes")
        var cancellable: AnyCancellable? = store.objectWillChange.sink {
            expired.fulfill()
        }

        await fulfillment(of: [expired], timeout: 1)
        withExtendedLifetime(cancellable) {}
        cancellable = nil
        XCTAssertFalse(store.settingsUnlocked)
    }

    func testGateLocksOutAfterRepeatedWrongGuesses() {
        for _ in 0..<AppStore.maxGateAttempts {
            XCTAssertFalse(store.unlockSettings(answer: 56, guess: 1))
        }
        XCTAssertTrue(store.gateLockoutRemaining > 0, "gate should be locked out")
        // Even the RIGHT answer is rejected during the lockout window.
        XCTAssertFalse(store.unlockSettings(answer: 56, guess: 56))
        XCTAssertFalse(store.settingsUnlocked)
    }

    // MARK: Resume

    func testResumeStateRoundTrip() {
        store.setResume(itemID: "m1", positionSeconds: 300, durationSeconds: 1200)
        XCTAssertEqual(store.resumeFraction(for: "m1") ?? 0, 0.25, accuracy: 0.001)

        store.clearResume(itemID: "m1")
        XCTAssertNil(store.resumeFraction(for: "m1"))
    }

    // MARK: Parent PIN

    func testGrownUpProfileWithPINSetGetsPINGate() async {
        _ = installActiveServer()
        store.setParentPIN("1234")
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)
        store.users = [nina]
        keychain.setToken("tok-stored", serverID: "srv1", userID: "g1")

        await store.selectProfile(nina)

        XCTAssertEqual(store.pendingPINUser, nina)
        XCTAssertNil(store.pendingAuthUser)
        XCTAssertNil(store.profile)

        // Wrong PIN is rejected (and counted toward the lockout).
        let wrong = await store.submitPIN("9999")
        XCTAssertFalse(wrong)
        XCTAssertNil(store.profile)
        XCTAssertEqual(store.pendingPINUser, nina)

        // Right PIN enters with the stored token.
        let right = await store.submitPIN("1234")
        XCTAssertTrue(right)
        XCTAssertEqual(store.profile, nina)
        XCTAssertNil(store.pendingPINUser)
        XCTAssertEqual(api.accessToken, "tok-stored")
    }

    func testPINEntryWithoutStoredTokenFallsBackToPassword() async {
        _ = installActiveServer()
        store.setParentPIN("1234")
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)

        await store.selectProfile(nina)
        XCTAssertEqual(store.pendingPINUser, nina)

        // Correct PIN but no token on this device → one-time password gate.
        let accepted = await store.submitPIN("1234")
        XCTAssertTrue(accepted)
        XCTAssertNil(store.profile)
        XCTAssertNil(store.pendingPINUser)
        XCTAssertEqual(store.pendingAuthUser, nina)
    }

    func testForgotPINKeepsPINUntilPasswordProof() async {
        // "Forgot PIN?" must not destroy the PIN unauthenticated: it only
        // moves to the password gate. The PIN is cleared solely by a
        // SUCCESSFUL password sign-in (which then re-offers setup).
        _ = installActiveServer()
        store.setParentPIN("1234")
        let nina = JellyfinUser(id: "g1", name: "nina", hasPassword: true)

        await store.selectProfile(nina)
        XCTAssertEqual(store.pendingPINUser, nina)

        store.forgotParentPIN()
        XCTAssertTrue(store.parentPINIsSet, "forgot alone must leave the PIN intact")
        XCTAssertNil(store.pendingPINUser)
        XCTAssertEqual(store.pendingAuthUser, nina)

        // Cancelling the password gate abandons the reset — PIN still works.
        store.cancelPasswordGate()
        XCTAssertTrue(store.parentPINIsSet)
        XCTAssertTrue(store.verifyParentPIN("1234"))

        // A failed password attempt changes nothing either.
        await store.selectProfile(nina)
        store.forgotParentPIN()
        await store.submitPassword("wrong")
        XCTAssertTrue(store.parentPINIsSet)

        // The real reset: a successful password sign-in clears the PIN and
        // raises setup again.
        api.authResults["nina"] = AuthenticationResult(
            accessToken: "tok-g", user: nina, serverId: "srv1"
        )
        await store.submitPassword("test-password")
        XCTAssertEqual(store.profile, nina)
        XCTAssertFalse(store.parentPINIsSet, "password proof completes the reset")
        XCTAssertTrue(store.showPINSetup, "setup is offered fresh after the reset")
    }

    func testPasswordSignInOffersPINSetupAndCompletesIt() async {
        _ = installActiveServer()
        let dad = JellyfinUser(id: "u9", name: "Dad", hasPassword: true)
        api.authResults["Dad"] = AuthenticationResult(
            accessToken: "tok-dad", user: dad, serverId: "srv1"
        )

        await store.selectProfile(dad)
        XCTAssertEqual(store.pendingAuthUser, dad, "no PIN yet → password wall")

        await store.submitPassword("hunter2")
        XCTAssertEqual(store.profile, dad)
        XCTAssertTrue(store.showPINSetup, "first password entry offers PIN setup")

        store.completePINSetup("4321")
        XCTAssertFalse(store.showPINSetup)
        XCTAssertTrue(store.parentPINIsSet)
        XCTAssertTrue(store.verifyParentPIN("4321"))

        // With the PIN in place the next grown-up entry uses the PIN gate.
        store.profile = nil
        await store.selectProfile(dad)
        XCTAssertEqual(store.pendingPINUser, dad)
    }

    func testPINSharesGateLockout() {
        _ = installActiveServer()
        store.setParentPIN("1234")
        for _ in 0..<AppStore.maxGateAttempts {
            XCTAssertFalse(store.verifyParentPIN("0000"))
        }
        XCTAssertTrue(store.gateLockoutRemaining > 0, "PIN guesses hit the shared lockout")
        // Even the RIGHT PIN is rejected during the lockout window.
        XCTAssertFalse(store.verifyParentPIN("1234"))
    }

    func testParentPINRejectsMalformedValues() {
        _ = installActiveServer()
        XCTAssertFalse(store.setParentPIN("12"))      // too short
        XCTAssertFalse(store.parentPINIsSet)
        XCTAssertFalse(store.setParentPIN("abcd"))    // not digits
        XCTAssertFalse(store.parentPINIsSet)
        XCTAssertTrue(store.setParentPIN("0042"))
        XCTAssertTrue(store.parentPINIsSet)
    }

    func testMalformedPINValueCannotReplaceExistingPIN() {
        _ = installActiveServer()
        XCTAssertTrue(store.setParentPIN("1234"))
        XCTAssertFalse(store.setParentPIN("12"))
        XCTAssertFalse(store.setParentPIN("abcd"))
        XCTAssertFalse(store.setParentPIN("12345"))
        XCTAssertTrue(store.parentPINIsSet)
        XCTAssertTrue(store.verifyParentPIN("1234"), "the original PIN survives malformed writes")
    }

    func testSubmitPINWithNoPendingUserIsNoOp() async {
        _ = installActiveServer()
        store.setParentPIN("1234")
        let accepted = await store.submitPIN("1234")
        XCTAssertFalse(accepted)
        XCTAssertNil(store.profile)
        XCTAssertNil(store.pendingAuthUser)
        XCTAssertNil(api.accessToken)
    }

    func testPlaintextPINBlobMigratesToHashOnVerify() {
        // Early builds stored the raw digits; the first verify must re-store
        // the salted hash without changing behavior.
        _ = installActiveServer()
        keychain.setData(Data("1234".utf8), key: "parentPIN|srv1")
        XCTAssertTrue(store.parentPINIsSet)
        XCTAssertFalse(store.verifyParentPIN("9999"))
        XCTAssertTrue(store.verifyParentPIN("1234"))
        let stored = keychain.data(key: "parentPIN|srv1")
        XCTAssertNotNil(stored)
        XCTAssertNotEqual(stored, Data("1234".utf8), "blob must no longer be plaintext")
        XCTAssertTrue(store.verifyParentPIN("1234"), "hashed blob still verifies")
    }

    func testGateLockoutEscalationLadder() {
        XCTAssertEqual(AppStore.lockoutDuration(forLevel: 0), 60)
        XCTAssertEqual(AppStore.lockoutDuration(forLevel: 1), 300)
        XCTAssertEqual(AppStore.lockoutDuration(forLevel: 2), 900)
        // The ladder caps at its top rung.
        XCTAssertEqual(AppStore.lockoutDuration(forLevel: 9), 900)
    }

    func testGateLockoutPersistsAcrossStoreRebuild() {
        // Force-quitting the app must not reset the lockout clock: a fresh
        // store hydrates the persisted state from the Keychain blob.
        _ = installActiveServer()
        store.setParentPIN("1234")
        for _ in 0..<AppStore.maxGateAttempts {
            XCTAssertFalse(store.verifyParentPIN("0000"))
        }
        XCTAssertTrue(store.gateLockoutRemaining > 0)

        let rebuilt = AppStore(
            api: api,
            downloads: downloadsStub,
            discovery: StubDiscovery(),
            prober: prober,
            persistence: persistence,
            keychain: keychain
        )
        rebuilt.activeServerID = "srv1"
        XCTAssertTrue(rebuilt.gateLockoutRemaining > 0, "lockout survives a relaunch")
        XCTAssertFalse(rebuilt.verifyParentPIN("1234"), "even the right PIN waits out the lockout")
    }

    // MARK: Bootstrap re-proof (grown-up sessions never restore silently)

    func testBootstrapGrownUpSessionRequiresReproof() async {
        _ = installActiveServer()
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        persistence.save(dad, key: PersistenceKeys.profile)
        keychain.setToken("tok-d", serverID: "srv1", userID: "d1")

        await store.bootstrap() // prober default: reachable → online

        XCTAssertNil(store.profile, "a relaunch must not re-enter a grown-up silently")
        XCTAssertTrue(store.showProfilePicker)
        XCTAssertEqual(store.pendingAuthUser, dad, "no PIN → the password wall")
        XCTAssertNil(api.accessToken)
    }

    func testBootstrapGrownUpWithPINGetsPINGate() async {
        _ = installActiveServer()
        store.setParentPIN("1234")
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        persistence.save(dad, key: PersistenceKeys.profile)
        keychain.setToken("tok-d", serverID: "srv1", userID: "d1")

        await store.bootstrap()

        XCTAssertNil(store.profile)
        XCTAssertTrue(store.showProfilePicker)
        XCTAssertEqual(store.pendingPINUser, dad)
        XCTAssertNil(store.pendingAuthUser)
    }

    func testBootstrapGrownUpOfflineNoPINRestoresSession() async {
        // Offline with no PIN there is nothing to re-prove against — the
        // stored session restores so a parent on a plane isn't locked out.
        _ = installActiveServer()
        prober.reachable = { _ in false }
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        persistence.save(dad, key: PersistenceKeys.profile)
        keychain.setToken("tok-d", serverID: "srv1", userID: "d1")

        await store.bootstrap()

        XCTAssertEqual(store.profile, dad)
        XCTAssertEqual(api.accessToken, "tok-d")
        XCTAssertFalse(store.showProfilePicker)
    }

    func testRememberGrownUpsRestoresGrownUpOnColdLaunch() async {
        // The proof-gated opt-in waives the relaunch re-proof: an already-
        // proved grown-up on this device comes straight back.
        _ = installActiveServer()
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        persistence.save(dad, key: PersistenceKeys.profile)
        persistence.save(AppSettings(rememberGrownUps: true), key: PersistenceKeys.settings)
        keychain.setToken("tok-d", serverID: "srv1", userID: "d1")

        await store.bootstrap()

        XCTAssertEqual(store.profile, dad)
        XCTAssertEqual(api.accessToken, "tok-d")
        XCTAssertFalse(store.showProfilePicker)
        XCTAssertNil(store.pendingPINUser)
        XCTAssertNil(store.pendingAuthUser)
    }

    func testRememberGrownUpsSkipsBackgroundRelock() async {
        await goOnline()
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        api.authResults["Dad"] = AuthenticationResult(
            accessToken: "tok-d", user: dad, serverId: "srv1"
        )
        store.pendingAuthUser = dad
        await store.submitPassword("pw")
        XCTAssertEqual(store.profile, dad)
        store.settings.rememberGrownUps = true

        let t0 = Date()
        store.noteBackgrounded(now: t0)
        store.noteForegrounded(now: t0.addingTimeInterval(3600))

        XCTAssertEqual(store.profile, dad, "session survives a long background")
        XCTAssertFalse(store.showProfilePicker)
    }

    func testBootstrapKidSessionRestoresDirectly() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        persistence.save(kid, key: PersistenceKeys.profile)
        keychain.setToken("tok-k", serverID: "srv1", userID: "k1")

        await store.bootstrap()

        XCTAssertEqual(store.profile, kid)
        XCTAssertEqual(api.accessToken, "tok-k")
        XCTAssertFalse(store.showProfilePicker)
    }

    // MARK: Auth failure (401 mid-session)

    func testAuthFailureDropsDeadTokenAndPINProofLandsAtPasswordGate() async {
        // The revoked token must be deleted, or the PIN gate's stored-token
        // entry re-enters the dead session forever (PIN → 401 → PIN → …).
        await goOnline()
        store.setParentPIN("1234")
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        keychain.setToken("tok-dead", serverID: "srv1", userID: "d1")
        store.pendingPINUser = dad
        let entered = await store.submitPIN("1234")
        XCTAssertTrue(entered)
        XCTAssertEqual(store.profile, dad)
        store.openGate() // a grown-up unlock window is open when the 401 hits

        store.handleAuthFailure()

        XCTAssertNil(store.profile)
        XCTAssertNil(store.playerTarget)
        XCTAssertNil(api.accessToken)
        XCTAssertNil(keychain.token(serverID: "srv1", userID: "d1"), "the dead token must be deleted")
        XCTAssertFalse(store.settingsUnlocked, "the gate window must not survive auth failure")
        XCTAssertTrue(store.showProfilePicker)
        XCTAssertEqual(store.pendingPINUser, dad)

        // PIN proof succeeds, but with no stored token the flow falls
        // through to the password gate — never back into a dead session.
        let reproved = await store.submitPIN("1234")
        XCTAssertTrue(reproved)
        XCTAssertNil(store.profile, "no dead-token session")
        XCTAssertNil(store.pendingPINUser)
        XCTAssertEqual(store.pendingAuthUser, dad, "falls through to the password gate")
    }

    func testLatePersistAfterAuthFailureNeverWritesLegacyKey() async {
        // handleAuthFailure nils the profile before the player's async
        // teardown reports its final position — that write must be dropped,
        // not land in the legacy un-namespaced key where it would leak into
        // every other profile.
        await goOnline()
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        api.authResults["Dad"] = AuthenticationResult(
            accessToken: "tok-d", user: dad, serverId: "srv1"
        )
        store.pendingAuthUser = dad
        await store.submitPassword("pw")
        XCTAssertEqual(store.profile, dad)

        store.handleAuthFailure()
        // The player's teardown persists resume state after the profile is
        // already gone.
        store.setResume(itemID: "m1", positionSeconds: 100, durationSeconds: 1_000)

        let legacy: [String: ResumeState]? = persistence.load(PersistenceKeys.continueStates)
        XCTAssertNil(legacy?["m1"], "no-session writes must never hit the legacy key")
        let namespaced: [String: ResumeState]? =
            persistence.load("\(PersistenceKeys.continueStates).srv1|d1")
        XCTAssertNil(namespaced?["m1"], "and must not be misattributed to the old profile either")
    }

    // MARK: Server resume merge (store level)

    func testMergeServerResumeRemovesLocalEntryFinishedElsewhere() {
        // Server: position 0 with a NEWER LastPlayedDate = watched to the
        // end on another device → the local resume entry is deleted.
        store.setResume(itemID: "m1", positionSeconds: 300, durationSeconds: 1_000)
        let item = MediaItem(
            id: "m1", name: "Movie", type: .movie,
            runTimeTicks: 1_000 * 10_000_000,
            userData: UserItemData(
                playbackPositionTicks: 0,
                lastPlayedDate: "2035-01-01T00:00:00Z"
            )
        )
        store.mergeServerResume([item])
        XCTAssertNil(store.continueStates["m1"], "finished-elsewhere must clear the local resume")
    }

    // MARK: Playback report context (PlayerModel → AppStore → api)

    func testPlaybackReportsCarrySessionContextThroughToAPI() async throws {
        await goOnline()
        let movie = makeMovie("m1")
        let localURL = URL(fileURLWithPath: "/tmp/m1.mp4")
        downloadsStub.localURLs["m1"] = localURL

        // Real chain: PlayerModel resolves (local file → DirectPlay
        // context) and its start report must reach the api WITH context.
        let model = PlayerModel()
        await model.start(
            store: store,
            target: PlayerTarget(item: movie, localURL: localURL, streamURL: nil)
        )
        // The store forwards reports on a detached task — give it a moment.
        var deadline = Date().addingTimeInterval(2)
        while api.startContexts.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(api.startContexts.count, 1)
        XCTAssertEqual(api.startContexts.first??.playMethod, "DirectPlay")
        model.teardown()
        deadline = Date().addingTimeInterval(2)
        while api.stopContexts.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(api.stopContexts.first??.playMethod, "DirectPlay")

        // Store level: an explicit context flows through untouched.
        let context = PlaybackReportContext(
            playSessionID: "sess-9", mediaSourceID: "src-9", playMethod: "DirectStream"
        )
        store.reportPlaybackProgress(
            movie, positionSeconds: 10, durationSeconds: 100, isPaused: false, context: context
        )
        deadline = Date().addingTimeInterval(2)
        while api.progressContexts.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(api.progressContexts.first??.playSessionID, "sess-9")
        XCTAssertEqual(api.progressContexts.first??.playMethod, "DirectStream")
    }

    // MARK: Background grace window (scenePhase)

    func testGrownUpSessionReprovesAfterLongBackground() async {
        _ = installActiveServer()
        store.setParentPIN("1234")
        let dad = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        keychain.setToken("tok-d", serverID: "srv1", userID: "d1")
        store.pendingPINUser = dad
        let entered = await store.submitPIN("1234")
        XCTAssertTrue(entered)
        XCTAssertEqual(store.profile, dad)

        // A short trip away (checking a text) must not re-prompt.
        let t0 = Date()
        store.noteBackgrounded(now: t0)
        store.noteForegrounded(now: t0.addingTimeInterval(60))
        XCTAssertEqual(store.profile, dad)

        // Past the grace window: drop to the picker, PIN gate raised.
        store.noteBackgrounded(now: t0)
        store.noteForegrounded(now: t0.addingTimeInterval(600))
        XCTAssertNil(store.profile)
        XCTAssertTrue(store.showProfilePicker)
        XCTAssertEqual(store.pendingPINUser, dad)
        XCTAssertNil(api.accessToken)
    }

    func testKidSessionSurvivesLongBackground() async {
        _ = installActiveServer()
        let kid = JellyfinUser(id: "k1", name: "Maya", hasPassword: false)
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )
        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)

        let t0 = Date()
        store.noteBackgrounded(now: t0)
        store.noteForegrounded(now: t0.addingTimeInterval(3600))
        XCTAssertEqual(store.profile, kid, "kid sessions never drop on background")
    }

    // MARK: Parent proof (destructive / parental-config actions)

    func testRequestParentProofDemandsPINEvenForGrownUpProfile() {
        _ = installActiveServer()
        store.setParentPIN("1234")
        store.profile = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)

        var ran = false
        store.requestParentProof(reason: "sign out") { ran = true }
        XCTAssertFalse(ran, "a grown-up session alone must not skip the PIN")
        XCTAssertNotNil(store.parentProofRequest)

        // Wrong PIN → still pending; right PIN + completion → runs.
        XCTAssertFalse(store.verifyParentPIN("0000"))
        XCTAssertTrue(store.verifyParentPIN("1234"))
        store.completeParentProof()
        XCTAssertTrue(ran)
        XCTAssertNil(store.parentProofRequest)

        // Inside the proof window the next request runs without a prompt.
        var ranAgain = false
        store.requestParentProof(reason: "clear all downloads") { ranAgain = true }
        XCTAssertTrue(ranAgain)

        // Backgrounding closes the window.
        store.noteBackgrounded()
        var ranAfterLock = false
        store.requestParentProof(reason: "sign out") { ranAfterLock = true }
        XCTAssertFalse(ranAfterLock)
        store.cancelParentProof()
    }

    func testRequestParentProofWithoutPINUsesGateWindow() {
        store.profile = JellyfinUser(id: "k1", name: "Maya")

        var ran = false
        store.requestParentProof(reason: "sign out") { ran = true }
        XCTAssertFalse(ran)
        XCTAssertNotNil(store.parentProofRequest)
        store.cancelParentProof()

        // With no PIN, the math-gate window is the wall — inside it the
        // action runs directly.
        XCTAssertTrue(store.unlockSettings(answer: 6, guess: 6))
        store.requestParentProof(reason: "sign out") { ran = true }
        XCTAssertTrue(ran)
    }

    func testGateRelocksWhenProfilePickerRaised() {
        XCTAssertTrue(store.unlockSettings(answer: 6, guess: 6))
        XCTAssertTrue(store.settingsUnlocked)
        store.showProfilePicker = true
        XCTAssertFalse(store.settingsUnlocked, "raising the picker relocks the window")
    }

    // MARK: Overlay-gate derivation (one live gate keypad at a time)

    func testOverlayGateUpTracksEveryOverlayGateSurface() {
        // The Settings inline math gate mutes its hardware-keyboard bridge
        // whenever ANY overlay gate is up — each surface must flip the
        // derived flag on its own, and clearing it must drop the flag.
        XCTAssertFalse(store.overlayGateUp)

        store.pendingPINUser = JellyfinUser(id: "d1", name: "Dad", hasPassword: true)
        XCTAssertTrue(store.overlayGateUp, "PIN entry gate")
        store.pendingPINUser = nil
        XCTAssertFalse(store.overlayGateUp)

        store.requestParentProof(reason: "sign out") {}
        XCTAssertTrue(store.overlayGateUp, "parent-proof gate")
        store.cancelParentProof()
        XCTAssertFalse(store.overlayGateUp)

        store.showPINSetup = true
        XCTAssertTrue(store.overlayGateUp, "PIN setup modal")
        store.showPINSetup = false
        XCTAssertFalse(store.overlayGateUp)

        store.showProfilePicker = true
        XCTAssertTrue(store.overlayGateUp, "profile picker (hosts its own gates)")
        store.showProfilePicker = false
        XCTAssertFalse(store.overlayGateUp)
    }

    // MARK: Identity-based settings gating

    func testUIModeOverrideDoesNotUnlockSettings() {
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        store.settings.uiModeOverride = .grownup
        XCTAssertEqual(store.uiMode, .grownup, "override changes presentation…")
        XCTAssertFalse(store.settingsAccessGranted, "…but must never unlock settings")

        // A grown-up PROFILE unlocks regardless of a kid-look override.
        store.settings.uiModeOverride = .kid
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        XCTAssertTrue(store.settingsAccessGranted)

        // Kid profile + solved math gate unlocks too.
        store.profile = JellyfinUser(id: "kid", name: "Maya")
        XCTAssertFalse(store.settingsAccessGranted)
        XCTAssertTrue(store.unlockSettings(answer: 6, guess: 6))
        XCTAssertTrue(store.settingsAccessGranted)
    }

    func testGateWindowRelocksWhenLeavingSettings() {
        store.unlockSettings(answer: 6, guess: 6)
        store.switchSection(.settings)
        XCTAssertTrue(store.settingsUnlocked, "entering settings keeps the window open")

        store.switchSection(.home)
        XCTAssertFalse(store.settingsUnlocked, "leaving settings relocks immediately")

        // The window is scoped to the settings surface: unlocking and then
        // navigating anywhere else relocks too.
        store.unlockSettings(answer: 6, guess: 6)
        XCTAssertTrue(store.settingsUnlocked)
        store.go(.browse)
        XCTAssertFalse(store.settingsUnlocked)
    }

    // MARK: Kids-lock guard ("Change server" with no active profile)

    func testChangeServerGateHoldsAfterSignOutWhenKidsModeLocked() {
        // No profile + lock off → first-run setup stays one tap away.
        XCTAssertFalse(store.changeServerNeedsGate)

        // "Lock into Kids Mode" must gate even with NO active profile —
        // the post-sign-out picker is exactly where kids end up.
        store.settings.lockKidsMode = true
        XCTAssertTrue(store.changeServerNeedsGate)

        // Any active session gates regardless of the lock.
        store.settings.lockKidsMode = false
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        XCTAssertTrue(store.changeServerNeedsGate)

        // A solved gate opens the path.
        store.unlockSettings(answer: 6, guess: 6)
        XCTAssertFalse(store.changeServerNeedsGate)
    }

    // MARK: Top Shelf hygiene

    func testTopShelfItemsFilteredToStrictestKidCap() {
        store.effectiveAddress = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
        store.networkAvailable = true
        store.settings.ratingLimitOn = true
        store.users = [
            JellyfinUser(id: "k1", name: "Maya"),
            JellyfinUser(id: "k2", name: "Ivy"),
            JellyfinUser(id: "dad", name: "Dad", hasPassword: true),
        ]
        store.kidRatings = ["k1": .tvY] // k2 defaults to PG; strictest = TV-Y
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)

        let tvY = makeMovie("m1", rating: "TV-Y")
        let pg = makeMovie("m2", rating: "PG")
        let pg13 = makeMovie("m3", rating: "PG-13")
        let unrated = makeMovie("m4", rating: nil)

        // The grown-up profile sees everything, but the SHARED shelf clamps
        // to the strictest kid cap — and kids never see unrated.
        XCTAssertEqual(store.visibleItems([tvY, pg, pg13, unrated]).count, 4)
        XCTAssertEqual(store.topShelfItems([tvY, pg, pg13, unrated]).map(\.id), ["m1"])

        // FAIL CLOSED: the clamp holds for a grown-up even with the rating
        // limit switched off — the Home Screen is shared with the kids.
        store.settings.ratingLimitOn = false
        XCTAssertEqual(store.topShelfItems([tvY, pg13]).map(\.id), ["m1"])

        // An active KID profile writes its own view (rating limit on: the
        // kid's cap; off: whatever the kid sees in-app).
        store.settings.ratingLimitOn = true
        store.profile = JellyfinUser(id: "k2", name: "Ivy") // cap defaults to PG
        XCTAssertEqual(store.topShelfItems([tvY, pg, pg13]).map(\.id), ["m1", "m2"])
    }

    func testTopShelfClampsToPGWhenKidRosterUnknown() {
        // Hidden-users servers return [] from the public list, so kid
        // profiles may be invisible — the shared shelf must still clamp
        // (default PG), never fail open.
        store.effectiveAddress = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
        store.networkAvailable = true
        store.users = []
        store.settings.ratingLimitOn = false
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)

        let pg = makeMovie("m1", rating: "PG")
        let pg13 = makeMovie("m2", rating: "PG-13")
        let r = makeMovie("m3", rating: "R")

        XCTAssertEqual(store.topShelfItems([pg, pg13, r]).map(\.id), ["m1"])
    }

    func testTopShelfClearedOnSignOutAndProfileSwitch() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TopShelfStore.containerURLOverride = dir
        defer {
            TopShelfStore.containerURLOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }

        _ = installActiveServer()
        let snapshot = TopShelfSnapshot(
            sections: [.init(title: "Keep Watching", items: [
                .init(id: "m1", title: "Movie", imageURL: nil, displayURL: "finlet://item/m1"),
            ])],
            updatedAt: Date()
        )

        // Profile switch clears the previous profile's shelf.
        TopShelfStore.write(snapshot)
        XCTAssertNotNil(TopShelfStore.read())
        let kid = JellyfinUser(id: "k1", name: "Maya")
        api.authResults["Maya"] = AuthenticationResult(
            accessToken: "tok-k", user: kid, serverId: "srv1"
        )
        await store.selectProfile(kid)
        XCTAssertEqual(store.profile, kid)
        XCTAssertNil(TopShelfStore.read(), "profile switch must clear the shared snapshot")

        // Sign-out clears it too.
        TopShelfStore.write(snapshot)
        XCTAssertNotNil(TopShelfStore.read())
        store.signOut()
        XCTAssertNil(TopShelfStore.read(), "sign-out must clear the shared snapshot")
    }

    // MARK: Playlists (read-only)

    func testPlaylistGridFetchesMembersByParentID() async {
        await goOnline()
        api.itemsResult = [makeMovie("m1"), makeMovie("m2")]

        let result = await store.fetchItems(for: GridSpec(
            title: "Saturday morning", kind: .playlist(id: "pl1")
        ))

        guard case .success(let members) = result else {
            return XCTFail("playlist members should fetch")
        }
        XCTAssertEqual(members.map(\.id), ["m1", "m2"])
        let query = api.itemQueries.last
        XCTAssertEqual(query?.parentID, "pl1", "members come via ParentId — read-only")
        XCTAssertEqual(query?.recursive, false)
        XCTAssertNil(query?.sortBy, "the playlist's own order must be kept")
        XCTAssertEqual(query?.includeItemTypes.isEmpty, true, "mixed playlists come back whole")
    }

    func testFetchPlaylistsQueriesPlaylistTypeAndIsEmptyOffline() async {
        // Offline: an empty SUCCESS (the section just hides).
        store.networkAvailable = false
        var result = await store.fetchPlaylists()
        guard case .success(let offlineLists) = result else {
            return XCTFail("offline playlists should be an empty success")
        }
        XCTAssertTrue(offlineLists.isEmpty)

        store.networkAvailable = true
        await goOnline()
        api.itemsResult = [MediaItem(id: "pl1", name: "Saturday", type: .playlist)]
        result = await store.fetchPlaylists()
        guard case .success(let lists) = result else {
            return XCTFail("online playlists should fetch")
        }
        XCTAssertEqual(lists.map(\.id), ["pl1"])
        XCTAssertEqual(api.itemQueries.last?.includeItemTypes, [.playlist])
    }

    func testBlockedPlaylistMembersAreFilteredForKids() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.settings.ratingLimitOn = true
        api.itemsResult = [
            makeMovie("ok", rating: "G"),
            makeMovie("blocked", rating: "R"),
        ]

        let result = await store.fetchItems(for: GridSpec(title: "P", kind: .playlist(id: "pl1")))
        guard case .success(let members) = result else { return XCTFail() }
        // The grid screens run members through visibleItems — same rule.
        XCTAssertEqual(store.visibleItems(members).map(\.id), ["ok"])
    }

    /// F4 (kid-hide rule), asserted through the ACTUAL fetch path: a kid
    /// profile only sees a playlist chip when at least one member survives
    /// the rating filter — the playlist NAME must not leak otherwise. And a
    /// playlist the server reports empty is hidden for everyone.
    func testFetchPlaylistsHidesBlockedAndEmptyPlaylistsForKids() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings["k1"] = .pg

        let visible = MediaItem(id: "plOK", name: "Saturday", type: .playlist, childCount: 2)
        let allBlocked = MediaItem(id: "plR", name: "Date night", type: .playlist, childCount: 3)
        let empty = MediaItem(id: "plEmpty", name: "Empty", type: .playlist, childCount: 0)
        api.itemsResultsQueue = [[visible, allBlocked, empty]]   // the playlist listing
        // Member probes run concurrently, so answer them by parent, not by call order.
        api.itemsResultsByParent = [
            "plOK": [makeMovie("g", rating: "G")],
            "plR": [makeMovie("r", rating: "R")],   // all blocked
        ]

        let result = await store.fetchPlaylists()

        guard case .success(let lists) = result else { return XCTFail("should succeed") }
        XCTAssertEqual(lists.map(\.id), ["plOK"], "blocked-only and empty playlists stay hidden")
        // The empty playlist was dropped by ChildCount — no member fetch.
        XCTAssertEqual(api.itemQueries.count, 3)
        XCTAssertEqual(Set(api.itemQueries.dropFirst().compactMap(\.parentID)), ["plOK", "plR"])
    }

    /// F4 (everyone-empty rule): grown-ups keep the cheap name-only list —
    /// no member fetches — minus playlists the server reports empty.
    func testFetchPlaylistsHidesOnlyKnownEmptyForGrownUps() async {
        await goOnline()
        store.profile = JellyfinUser(id: "p1", name: "Dad", hasPassword: true)
        api.itemsResult = [
            MediaItem(id: "plOK", name: "Movie night", type: .playlist, childCount: 5),
            MediaItem(id: "plEmpty", name: "Empty", type: .playlist, childCount: 0),
            MediaItem(id: "plUnknown", name: "No count", type: .playlist),
        ]

        let result = await store.fetchPlaylists()

        guard case .success(let lists) = result else { return XCTFail("should succeed") }
        XCTAssertEqual(lists.map(\.id), ["plOK", "plUnknown"],
                       "only an explicit ChildCount == 0 is a known dead end")
        XCTAssertEqual(api.itemQueries.count, 1, "grown-ups trigger no member fetches")
    }

    // MARK: Bedtime curfew enforcement at play()

    private func clock(hour: Int, minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(
            year: 2026, month: 8, day: 3, hour: hour, minute: minute
        ))!
    }

    func testCurfewBlocksPlayOutsideWindowForKidProfile() {
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.kidCurfews["k1"] = CurfewWindow(
            enabled: true, startMinute: 7 * 60, endMinute: 19 * 60 + 30
        )
        let movie = makeMovie("m1")

        // Inside the window: plays normally.
        store.play(movie, now: clock(hour: 12))
        XCTAssertEqual(store.playerTarget?.item.id, "m1")
        store.closePlayer()

        // Outside: no playback, the wind-down panel instead.
        store.play(movie, now: clock(hour: 20))
        XCTAssertNil(store.playerTarget)
        XCTAssertTrue(store.showCurfewPanel)
        XCTAssertEqual(store.curfewBlockedItem?.id, "m1")
    }

    func testCurfewNeverAppliesToGrownUpsOrDisabledWindows() {
        store.profile = JellyfinUser(id: "p1", name: "Dad", hasPassword: true)
        store.kidCurfews["p1"] = CurfewWindow(
            enabled: true, startMinute: 7 * 60, endMinute: 8 * 60
        )
        XCTAssertTrue(store.curfewAllowsPlayback(now: clock(hour: 23)))

        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.kidCurfews["k1"] = CurfewWindow(
            enabled: false, startMinute: 7 * 60, endMinute: 8 * 60
        )
        XCTAssertTrue(store.curfewAllowsPlayback(now: clock(hour: 23)))
        // No window configured at all → allowed.
        store.kidCurfews = [:]
        XCTAssertTrue(store.curfewAllowsPlayback(now: clock(hour: 23)))

        // Negative control: the SAME window at the SAME hour does block a
        // kid — the cases above pass because of who/what they are, not
        // because the check is vacuous.
        store.profile = JellyfinUser(id: "k2", name: "Ben")
        store.kidCurfews["k2"] = CurfewWindow(
            enabled: true, startMinute: 7 * 60, endMinute: 8 * 60
        )
        XCTAssertFalse(store.curfewAllowsPlayback(now: clock(hour: 23)))
    }

    func testCurfewOverrideGrantsHourExemptionAndPlaysBlockedItem() {
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.kidCurfews["k1"] = CurfewWindow(
            enabled: true, startMinute: 7 * 60, endMinute: 19 * 60 + 30
        )
        let movie = makeMovie("m1")
        let night = clock(hour: 20)
        store.play(movie, now: night)
        XCTAssertTrue(store.showCurfewPanel)

        store.grantCurfewException(now: night)

        XCTAssertFalse(store.showCurfewPanel)
        XCTAssertEqual(store.playerTarget?.item.id, "m1", "the override plays the blocked item")
        XCTAssertTrue(store.curfewAllowsPlayback(now: night.addingTimeInterval(3599)))
        // The exemption expires after an hour — the window bites again.
        XCTAssertFalse(store.curfewAllowsPlayback(now: night.addingTimeInterval(3601)))
    }

    /// An exemption is granted to ONE profile — switching to a sibling with
    /// the same curfew must not inherit it. And no exemption survives
    /// sign-out or an auth failure (session hygiene).
    func testCurfewExemptionIsScopedToProfileAndClearedOnSignOut() {
        _ = installActiveServer()
        let window = CurfewWindow(enabled: true, startMinute: 7 * 60, endMinute: 19 * 60 + 30)
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.kidCurfews["k1"] = window
        store.kidCurfews["k2"] = window
        let night = clock(hour: 20)

        store.grantCurfewException(now: night)
        XCTAssertTrue(store.curfewAllowsPlayback(now: night.addingTimeInterval(60)))

        // The sibling stays blocked.
        store.profile = JellyfinUser(id: "k2", name: "Ben")
        XCTAssertFalse(store.curfewAllowsPlayback(now: night.addingTimeInterval(60)))

        // signOut wipes every exemption.
        store.signOut()
        XCTAssertTrue(store.curfewExemptionsUntil.isEmpty)

        // handleAuthFailure does too.
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.grantCurfewException(now: night)
        XCTAssertFalse(store.curfewExemptionsUntil.isEmpty)
        store.handleAuthFailure()
        XCTAssertTrue(store.curfewExemptionsUntil.isEmpty)
    }

    func testCurfewBlockedChainClosesTheOldPlayer() {
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.kidCurfews["k1"] = CurfewWindow(
            enabled: true, startMinute: 7 * 60, endMinute: 19 * 60 + 30
        )
        // Episode started inside the window…
        let ep3 = makeEpisode("e3", seriesID: "s1", index: 3)
        store.play(ep3, now: clock(hour: 19))
        XCTAssertEqual(store.playerTarget?.item.id, "e3")

        // …Up Next chains PAST the boundary: play(next) closes the player
        // and raises the panel instead of chaining.
        let ep4 = makeEpisode("e4", seriesID: "s1", index: 4)
        store.play(ep4, now: clock(hour: 20))
        XCTAssertNil(store.playerTarget, "a blocked chain must not strand the old player")
        XCTAssertTrue(store.showCurfewPanel)
    }

    // MARK: Viewing ledger recording

    func testWatchTicksAccumulateIntoTheProfileLedger() {
        _ = installActiveServer()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let episode = makeEpisode("e1", seriesID: "s1", index: 1)
        let now = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!

        // First tick baselines; the second records the delta (10s over a
        // 10s wall gap).
        store.recordWatchTick(item: episode, positionSeconds: 100, isPaused: false, now: now)
        store.recordWatchTick(
            item: episode, positionSeconds: 110, isPaused: false,
            now: now.addingTimeInterval(10)
        )
        // A seek's implausible delta records nothing (but re-baselines).
        store.recordWatchTick(
            item: episode, positionSeconds: 900, isPaused: false,
            now: now.addingTimeInterval(20)
        )
        store.recordWatchTick(
            item: episode, positionSeconds: 910, isPaused: false,
            now: now.addingTimeInterval(30)
        )

        let ledger = store.viewingLedger(profileID: "k1", now: now)
        XCTAssertEqual(ledger?.seconds(onDayKey: ViewingLedger.dayKey(for: now)), 20)
    }

    /// F6 pinned end-to-end: a grown-up at 2× advances the position 20s per
    /// 10s wall gap — the ledger books the 10s of REAL time, never 20.
    func testWatchTicksBookWallClockAtDoubleSpeed() {
        _ = installActiveServer()
        store.profile = JellyfinUser(id: "p1", name: "Dad", hasPassword: true)
        let movie = makeMovie("m1", name: "Ocean")
        let now = Calendar.current.date(bySettingHour: 21, minute: 0, second: 0, of: Date())!

        store.recordWatchTick(item: movie, positionSeconds: 100, isPaused: false, now: now)
        store.recordWatchTick(
            item: movie, positionSeconds: 120, isPaused: false,
            now: now.addingTimeInterval(10)
        )

        let ledger = store.viewingLedger(profileID: "p1", now: now)
        XCTAssertEqual(ledger?.seconds(onDayKey: ViewingLedger.dayKey(for: now)), 10)
    }

    func testPausedTicksResetTheBaseline() {
        _ = installActiveServer()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let movie = makeMovie("m1")
        let now = clock(hour: 12)

        store.recordWatchTick(item: movie, positionSeconds: 100, isPaused: false, now: now)
        // Paused: nothing recorded AND the baseline drops.
        store.recordWatchTick(item: movie, positionSeconds: 100, isPaused: true, now: now)
        store.recordWatchTick(item: movie, positionSeconds: 110, isPaused: false, now: now)

        XCTAssertNil(store.viewingLedger(profileID: "k1"),
                     "post-pause first tick only re-baselines")
    }

    func testLedgerIsReadableAcrossProfiles() {
        _ = installActiveServer()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let movie = makeMovie("m1", name: "Ocean")
        let now = clock(hour: 12)
        store.addWatchSeconds(600, item: movie, now: now)

        // The parent (a different profile) can read the kid's ledger.
        store.profile = JellyfinUser(id: "p1", name: "Dad", hasPassword: true)
        let ledger = store.viewingLedger(profileID: "k1", now: now)
        XCTAssertEqual(ledger?.topTitles(limit: 1).first?.title, "Ocean")
        XCTAssertEqual(ledger?.topTitles(limit: 1).first?.seconds, 600)
    }

    // MARK: Home refresh coalescing

    // Generous: a loaded CI simulator can take seconds to schedule a park.
    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return true
    }

    func testRefreshRequestedMidFlightGetsOneMoreFullPass() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        api.holdResume = true

        let first = Task { await store.refreshContent() }
        let firstParked = await waitUntil { self.api.parkedResumeCount == 1 }
        XCTAssertTrue(firstParked)
        // Two change-driven requests (a watched flip, a curation edit) arrive
        // while the first pass is on the wire: it may have fetched too early.
        let second = Task { await store.refreshContent() }
        let third = Task { await store.refreshContent() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(api.resumeCallCount, 1, "joiners don't start a parallel run")

        api.releaseParkedResume()
        let rerunParked = await waitUntil { self.api.parkedResumeCount == 1 }
        XCTAssertTrue(rerunParked, "the in-flight run makes one more pass")
        XCTAssertEqual(api.resumeCallCount, 2)
        // First-phase fetches run together, so the rerun asks for Latest while
        // its Resume is parked. In either order: Resume can park first.
        let latestAsked = await waitUntil { self.api.latestItemsCallCount == 2 }
        XCTAssertTrue(latestAsked, "the rerun's phase 1 is in flight")
        api.releaseParkedResume()

        await second.value
        // A joiner returns only after the final pass completed.
        XCTAssertEqual(api.latestItemsCallCount, 2)
        await third.value
        await first.value
        XCTAssertEqual(api.resumeCallCount, 2, "both joiners share ONE extra pass")

        // Nothing in flight now: the next request starts a fresh run.
        api.holdResume = false
        await store.refreshContent()
        XCTAssertEqual(api.resumeCallCount, 3)
    }

    func testSupersededRefreshCannotClearTheNewerSameProfileRun() async {
        await goOnline()
        let kidA = JellyfinUser(id: "kA", name: "Maya")
        let kidB = JellyfinUser(id: "kB", name: "Leo")
        api.latestItemsResult = [makeMovie("m1", name: "New")]
        api.holdResume = true

        store.profile = kidA
        let a1 = Task { await store.refreshContent() }
        let a1Parked = await waitUntil { self.api.parkedResumeCount == 1 }
        XCTAssertTrue(a1Parked)
        store.profile = kidB
        let b2 = Task { await store.refreshContent() }
        let b2Parked = await waitUntil { self.api.parkedResumeCount == 2 }
        XCTAssertTrue(b2Parked)
        store.profile = kidA
        let a3 = Task { await store.refreshContent() }
        let a3Parked = await waitUntil { self.api.parkedResumeCount == 3 }
        XCTAssertTrue(a3Parked)

        // A1 (cancelled when B took over) answers late, and its caller
        // returns while A3 is still in flight.
        api.releaseParkedResume()
        await a1.value
        XCTAssertEqual(store.homeRows, [], "a cancelled run publishes nothing")

        // A same-profile request must join A3, not start a parallel run.
        let a4 = Task { await store.refreshContent() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(api.resumeCallCount, 3, "A4 joined A3 instead of running beside it")

        api.releaseParkedResume() // B2, cancelled
        api.releaseParkedResume() // A3 → A4's extra pass parks next
        let rerunParked = await waitUntil { self.api.resumeCallCount == 4 && self.api.parkedResumeCount == 1 }
        XCTAssertTrue(rerunParked)
        api.releaseParkedResume()
        await a4.value
        await a3.value
        await b2.value

        XCTAssertEqual(api.resumeCallCount, 4)
        XCTAssertEqual(store.homeRows.first { $0.kind == .recentlyAdded }?.items.map(\.id), ["m1"])
        // Only the surviving profile's run wrote its cache.
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: persistence.fileURL(for: "\(PersistenceKeys.homeRows).srv1|kA").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: persistence.fileURL(for: "\(PersistenceKeys.homeRows).srv1|kB").path
        ))
    }

    // MARK: Progressive Home publish

    func testEmptyHomePublishesActivityRowsBeforeTheLibraryRowsArrive() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        api.viewsResult = [MediaItem(
            id: "v1", name: "Movies", type: .collectionFolder, collectionType: "movies"
        )]
        api.itemsResult = [makeMovie("m1")]
        api.itemsDelayNanos = 50_000_000
        var e1 = makeEpisode("e1", seriesID: "s1", index: 1)
        e1.runTimeTicks = 1_000 * 10_000_000
        e1.userData = UserItemData(
            playbackPositionTicks: 300 * 10_000_000,
            lastPlayedDate: "2035-01-01T00:00:00Z"
        )
        api.resumeResult = [e1]
        api.nextUpResult = [makeEpisode("e2", seriesID: "s2", index: 1)]

        var publishes: [[HomeRow]] = []
        let watch = store.$homeRows.dropFirst().sink { publishes.append($0) }
        defer { watch.cancel() }

        await store.refreshContent()

        XCTAssertEqual(
            publishes.map { $0.map(\.key) },
            [["keepWatching", "nextUp"], ["keepWatching", "nextUp", "library-movies-New in Movies"]],
            "the activity rows land first, then the whole set in plan order"
        )
        XCTAssertEqual(
            publishes.compactMap { AppStore.continueWatchingTarget(in: $0)?.id },
            ["e1", "e1"],
            "the hero is the same item before and after the library rows append"
        )
        let cached: [HomeRow]? = persistence.load("\(PersistenceKeys.homeRows).srv1|k1")
        XCTAssertEqual(cached?.count, 3, "only the complete set is persisted for offline")

        // A Home that already has rows keeps them until the full set is ready.
        publishes = []
        await store.refreshContent()
        XCTAssertEqual(publishes.count, 1, "no partial publish over rows already on screen")
        XCTAssertEqual(publishes.first?.count, 3)
    }

    func testProfileSwitchMidRefreshDropsTheOldProfilesRows() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        api.viewsResult = [MediaItem(
            id: "v1", name: "Movies", type: .collectionFolder, collectionType: "movies"
        )]
        api.itemsResult = [makeMovie("m1")]
        api.itemsDelayNanos = 200_000_000

        let refresh = Task { await store.refreshContent() }
        // The first phase is in; the library rows are still in flight.
        try await Task.sleep(nanoseconds: 50_000_000)
        store.homeRows = []
        store.profile = JellyfinUser(id: "k2", name: "Leo")
        await refresh.value

        XCTAssertTrue(store.homeRows.isEmpty, "k1's rows must not land on k2's Home")
        let k2Cache: [HomeRow]? = persistence.load("\(PersistenceKeys.homeRows).srv1|k2")
        XCTAssertNil(k2Cache, "k1's rows must not persist under k2's key")
    }

    // MARK: Curated Home rows through refreshContent

    func testRefreshContentHonorsCurationOrderAndFallsBackWithout() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        api.viewsResult = [MediaItem(
            id: "v1", name: "Movies", type: .collectionFolder, collectionType: "movies"
        )]
        api.filtersResult = QueryFilters(genres: ["Adventure", "Bedtime"], tags: ["Robots"])
        api.itemsResult = [makeMovie("m1")]

        // No curation: default order (library first, then genres).
        await store.refreshContent()
        var contentTitles = store.homeRows
            .filter { !$0.kind.isActivityRow }
            .map(\.title)
        XCTAssertEqual(contentTitles, ["New in Movies", "Adventure", "Bedtime"])

        // Curated: exactly the picked rows, in the picked order.
        store.rowCurations["k1"] = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .tag, value: "Robots"),
            HomeRowCuration.Entry(kind: .genre, value: "Bedtime"),
        ])
        await store.refreshContent()
        contentTitles = store.homeRows
            .filter { !$0.kind.isActivityRow }
            .map(\.title)
        XCTAssertEqual(contentTitles, ["Robots", "Bedtime"])
        if case .tag("Robots") = store.homeRows.first(where: { $0.title == "Robots" })!.kind {
        } else {
            XCTFail("curated tag entries build .tag rows")
        }
    }

    // MARK: Row-curation sync (local-newer-wins)

    /// F1: a session-entry pull must NOT stomp a newer local copy (the
    /// parent edited this kid's rows on this device while the kid was
    /// signed out) — instead the newer local copy is PUSHED, completing the
    /// parent-edit sync loop now that the device holds the kid's token.
    func testSyncRowCurationPullDoesNotStompNewerLocalAndPushesIt() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let base = clock(hour: 12)

        var serverCopy = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Stale"),
        ])
        serverCopy.updatedAt = base
        api.customPrefs[HomeRowCuration.customPrefKey] = serverCopy.encodedString()!

        let localEdit = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Fresh"),
        ])
        store.rowCurations["k1"] = {
            var stamped = localEdit
            stamped.updatedAt = base.addingTimeInterval(60)
            return stamped
        }()

        await store.syncRowCurationFromServer()

        XCTAssertEqual(store.rowCurations["k1"]?.entries, localEdit.entries,
                       "the newer local edit survives the pull")
        let pushed = api.customPrefs[HomeRowCuration.customPrefKey]
            .flatMap(HomeRowCuration.init(encodedString:))
        XCTAssertEqual(pushed?.entries, localEdit.entries,
                       "kid entry pushes the pending parent edit to the server")
    }

    /// F1: a genuinely newer server copy (edited on another device) is
    /// still adopted — local-newer-wins is not local-always-wins.
    func testSyncRowCurationAdoptsNewerServerCopy() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let base = clock(hour: 12)

        store.rowCurations["k1"] = {
            var stale = HomeRowCuration(entries: [
                HomeRowCuration.Entry(kind: .genre, value: "Old"),
            ])
            stale.updatedAt = base
            return stale
        }()

        var serverCopy = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .tag, value: "New"),
        ])
        serverCopy.updatedAt = base.addingTimeInterval(60)
        api.customPrefs[HomeRowCuration.customPrefKey] = serverCopy.encodedString()!

        await store.syncRowCurationFromServer()

        XCTAssertEqual(store.rowCurations["k1"]?.entries, serverCopy.entries)
        // And with no local copy at all, any server copy is adopted.
        store.rowCurations = [:]
        await store.syncRowCurationFromServer()
        XCTAssertEqual(store.rowCurations["k1"]?.entries, serverCopy.entries)
    }

    /// setCustomPref push payload shape: setRowCuration for the signed-in
    /// user pushes JSON that round-trips to the same entries, carrying a
    /// real (stamped) updatedAt.
    func testSetRowCurationPushesDecodableStampedPayload() async throws {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let curation = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .library, value: "movies"),
            HomeRowCuration.Entry(kind: .tag, value: "Robots"),
        ])

        store.setRowCuration(curation, for: "k1", now: clock(hour: 12))

        // The push is a detached best-effort Task; give it a moment to land.
        try await Task.sleep(nanoseconds: 200_000_000)
        let raw = api.customPrefs[HomeRowCuration.customPrefKey]
        XCTAssertNotNil(raw, "signed-in user's edit must push")
        let decoded = HomeRowCuration(encodedString: raw!)
        XCTAssertEqual(decoded?.entries, curation.entries)
        XCTAssertEqual(decoded?.updatedAt, clock(hour: 12), "the edit stamp rides along")
    }

    /// Reset (empty curation) is stamped and KEPT locally, so it too wins
    /// over a stale server copy at the kid's next entry — and Home renders
    /// the default rows.
    func testResetRowCurationOutlivesAStaleServerCopy() async {
        await goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let base = clock(hour: 12)

        var serverCopy = HomeRowCuration(entries: [
            HomeRowCuration.Entry(kind: .genre, value: "Stale"),
        ])
        serverCopy.updatedAt = base
        api.customPrefs[HomeRowCuration.customPrefKey] = serverCopy.encodedString()!

        store.setRowCuration(HomeRowCuration(), for: "k1", now: base.addingTimeInterval(60))
        await store.syncRowCurationFromServer()

        XCTAssertEqual(store.rowCurations["k1"]?.isEmpty, true,
                       "the stale server copy must not resurrect the old rows")
        let pushed = api.customPrefs[HomeRowCuration.customPrefKey]
            .flatMap(HomeRowCuration.init(encodedString:))
        XCTAssertEqual(pushed?.isEmpty, true, "the reset reaches the server too")
    }

    // MARK: Server profile pictures as avatar fallback

    func testServerAvatarURLOnlyWhenNoLocalCharacterAndOnline() {
        goOnlineSynchronously()
        api.userImageURLBase = URL(string: "http://192.168.1.42:8096")!
        let pictured = JellyfinUser(id: "u1", name: "Maya", primaryImageTag: "tag1")
        let plain = JellyfinUser(id: "u2", name: "Ben")

        // Server picture offered when there's no chosen local character.
        XCTAssertNotNil(store.serverAvatarURL(for: pictured))
        // No server image tag → nothing to offer.
        XCTAssertNil(store.serverAvatarURL(for: plain))

        // An explicit local pick always wins over the server picture.
        store.avatarCharacters["u1"] = "🐙"
        XCTAssertNil(store.serverAvatarURL(for: pictured))
        store.avatarCharacters = [:]

        // Offline: remote artwork is never offered.
        store.networkAvailable = false
        XCTAssertNil(store.serverAvatarURL(for: pictured))
    }

    /// Online state without the async resolve (for synchronous tests).
    private func goOnlineSynchronously() {
        store.networkAvailable = true
        store.effectiveAddress = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
    }
}

// MARK: - Navigation & flow correctness

@MainActor
final class NavigationFlowTests: XCTestCase {
    private var api: StubAPI!
    private var downloadsStub: StubDownloads!
    private var persistenceDir: URL!
    private var keychainDefaults: UserDefaults!
    private var store: AppStore!

    private static let keychainSuite = "NavigationFlowTests.keychain"

    override func setUp() async throws {
        api = StubAPI()
        downloadsStub = StubDownloads()
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NavigationFlowTests-\(UUID().uuidString)", isDirectory: true)
        keychainDefaults = UserDefaults(suiteName: Self.keychainSuite)
        keychainDefaults.removePersistentDomain(forName: Self.keychainSuite)
        store = AppStore(
            api: api,
            downloads: downloadsStub,
            discovery: StubDiscovery(),
            prober: StubProber(),
            persistence: PersistenceStore(directory: persistenceDir),
            keychain: KeychainStore(useUserDefaults: true, userDefaults: keychainDefaults)
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: persistenceDir)
        keychainDefaults.removePersistentDomain(forName: Self.keychainSuite)
    }

    /// Puts the store in a believable "online" state without a resolve.
    private func goOnline() {
        store.networkAvailable = true
        store.effectiveAddress = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
    }

    // MARK: Stack hygiene

    func testGoCapsStackDepthAndKeepsRoot() {
        for index in 0..<12 {
            store.go(.detail(makeMovie("m\(index)")))
        }
        // The ENTIRE array is pinned: the cap must trim the OLDEST push
        // (index 1) each time — a `remove(at: count - 2)` (or any other
        // index) would produce a different survivor set.
        XCTAssertEqual(
            store.routeStack,
            [.home] + (5...11).map { Route.detail(makeMovie("m\($0)")) },
            "root survives; pushes m5…m11 remain; m0…m4 fell off oldest-first"
        )
    }

    /// Shell mounting identity derives from the route alone — trimming the
    /// oldest push (which shifts every index) must not change the identity
    /// of surviving layers, and a legal duplicate deeper in the stack
    /// (A→B→A) gets a distinct occurrence-numbered id.
    func testRouteLayersKeyOnRouteNotIndex() {
        let a = Route.detail(makeMovie("a"))
        let b = Route.detail(makeMovie("b"))
        XCTAssertEqual(
            [Route.home, a, b, a].routeLayers.map(\.id),
            ["home", "detail-a", "detail-b", "detail-a#1"]
        )
        // Simulate the depth-cap trim removing index 1: the surviving
        // layers' ids are unchanged even though their indices shifted.
        let before = [Route.home, .browse, a, b].routeLayers
        let after = [Route.home, a, b].routeLayers
        XCTAssertEqual(before.suffix(2).map(\.id), after.suffix(2).map(\.id))
    }

    func testGoDeduplicatesIdenticalTopRoute() {
        let movie = makeMovie("m1")
        store.go(.detail(movie))
        store.go(.detail(movie))
        XCTAssertEqual(store.routeStack.count, 2, "double-pushing the same route must not stack twice")
        // A DIFFERENT route still pushes.
        store.go(.detail(makeMovie("m2")))
        XCTAssertEqual(store.routeStack.count, 3)
    }

    func testNavMotionTracksPushPopAndSectionSwitch() {
        XCTAssertEqual(store.lastNavMotion, .section)
        store.go(.detail(makeMovie("m1")))
        XCTAssertEqual(store.lastNavMotion, .push)
        store.back()
        XCTAssertEqual(store.lastNavMotion, .pop)
        store.switchSection(.browse)
        XCTAssertEqual(store.lastNavMotion, .section)
    }

    /// Direct stack resets (sign-out, auth failure, session entry, age-out)
    /// go through `setStack` — Home must never slide in with a stale `.push`
    /// motion left over from the session that just ended.
    func testStackResetsClearStalePushMotion() {
        store.go(.detail(makeMovie("m1")))
        XCTAssertEqual(store.lastNavMotion, .push)
        store.signOut()
        XCTAssertEqual(store.routeStack, [.home])
        XCTAssertEqual(store.lastNavMotion, .section)

        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.go(.detail(makeMovie("m2")))
        XCTAssertEqual(store.lastNavMotion, .push)
        store.handleAuthFailure()
        XCTAssertEqual(store.routeStack, [.home])
        XCTAssertEqual(store.lastNavMotion, .section)
    }

    // MARK: Identity keys (kind+title)

    func testStackKeyDistinguishesGridKindsSharingATitle() {
        let genre = Route.grid(GridSpec(title: "Space", kind: .genre("Space")))
        let tag = Route.grid(GridSpec(title: "Space", kind: .tag("Space")))
        let library = Route.grid(GridSpec(
            title: "Space", kind: .library(viewID: "v1", collectionType: "movies")
        ))
        XCTAssertNotEqual(genre.stackKey, tag.stackKey)
        XCTAssertNotEqual(genre.stackKey, library.stackKey)
        XCTAssertNotEqual(tag.stackKey, library.stackKey)
        XCTAssertEqual(Route.detail(makeMovie("m1")).stackKey, "detail-m1")
    }

    func testHomeRowKeyDistinguishesKindsSharingATitle() {
        let genre = HomeRow(title: "Space", kind: .genre("Space"), items: [])
        let tag = HomeRow(title: "Space", kind: .tag("Space"), items: [])
        let library = HomeRow(title: "Space", kind: .library(collectionType: "movies"), items: [])
        XCTAssertNotEqual(genre.key, tag.key)
        XCTAssertNotEqual(genre.key, library.key)
        XCTAssertEqual(HomeRow(title: "x", kind: .keepWatching, items: []).key, "keepWatching")
    }

    // MARK: Rail/tab root mapping

    func testSectionKeyMapsRoutesToRailSections() {
        XCTAssertEqual(AppStore.sectionKey(.home), "home")
        XCTAssertEqual(AppStore.sectionKey(.browse), "browse")
        XCTAssertEqual(AppStore.sectionKey(.search), "search")
        XCTAssertEqual(AppStore.sectionKey(.downloads), "downloads")
        XCTAssertEqual(AppStore.sectionKey(.settings), "settings")
        // Grids/details group with Browse when they somehow sit at a root.
        XCTAssertEqual(
            AppStore.sectionKey(.grid(GridSpec(title: "Space", kind: .genre("Space")))),
            "browse"
        )
        XCTAssertEqual(AppStore.sectionKey(.detail(makeMovie("m1"))), "browse")
    }

    /// A grid pushed from Search keeps Search as the stack root — the rail
    /// highlight derives from the root, so Search stays lit.
    func testGridPushedFromSearchKeepsSearchRoot() {
        store.switchSection(.search)
        store.go(.grid(GridSpec(title: "Space", kind: .genre("Space"))))
        XCTAssertEqual(AppStore.sectionKey(store.routeStack.first!), "search")
    }

    // MARK: LoadState

    func testLoadStateResolution() {
        XCTAssertEqual(LoadState(result: .success([1, 2])), .loaded)
        XCTAssertEqual(LoadState(result: .success([Int]())), .empty)
        XCTAssertEqual(LoadState(result: Result<[Int], QueryError>.failure(QueryError())), .failed)
    }

    func testFetchItemsReportsFailureOnline() async {
        goOnline()
        api.itemsError = StubError()
        let result = await store.fetchItems(for: GridSpec(title: "All", kind: .everything))
        XCTAssertEqual(LoadState(result: result), .failed)
        // The legacy shape still degrades to the offline fallback.
        let legacy = await store.items(for: GridSpec(title: "All", kind: .everything))
        XCTAssertEqual(legacy, [])
    }

    func testFetchItemsOfflineFallsBackToDownloads() async {
        store.networkAvailable = false
        let movie = makeMovie("m1")
        downloadsStub.records = [movie.id: doneRecord(movie)]
        let result = await store.fetchItems(for: GridSpec(title: "All", kind: .everything))
        guard case .success(let items) = result else {
            return XCTFail("offline must be a success (downloads-only mode), not a failure")
        }
        XCTAssertEqual(items.map(\.id), ["m1"])
    }

    func testFetchSearchReportsFailureOnlineAndMatchesDownloadsOffline() async {
        goOnline()
        api.itemsError = StubError()
        let online = await store.fetchSearch("dragon")
        XCTAssertEqual(LoadState(result: online), .failed)

        store.networkAvailable = false
        let movie = makeMovie("m1", name: "The Sleepy Dragon")
        downloadsStub.records = [movie.id: doneRecord(movie)]
        let offline = await store.fetchSearch("dragon")
        guard case .success(let found) = offline else {
            return XCTFail("offline search must be a success")
        }
        XCTAssertEqual(found.map(\.id), ["m1"])
    }

    func testFetchEpisodesFailureOnlineAndManifestOffline() async {
        goOnline()
        api.episodesError = StubError()
        let online = await store.fetchEpisodes(seriesID: "s1")
        XCTAssertEqual(LoadState(result: online), .failed)

        store.networkAvailable = false
        let ep2 = makeEpisode("e2", seriesID: "s1", index: 2)
        let ep1 = makeEpisode("e1", seriesID: "s1", index: 1)
        downloadsStub.records = [
            "e2": doneRecord(ep2, seriesID: "s1"),
            "e1": doneRecord(ep1, seriesID: "s1"),
        ]
        let offline = await store.fetchEpisodes(seriesID: "s1")
        guard case .success(let episodes) = offline else {
            return XCTFail("offline episodes must come from the manifest")
        }
        XCTAssertEqual(episodes.map(\.id), ["e1", "e2"], "episode order, not manifest order")
    }

    func testFetchCollectionItemsDistinguishesFailedFromEmpty() async {
        goOnline()
        let boxSet = MediaItem(id: "b1", name: "Box", type: .boxSet)
        api.itemsError = StubError()
        let failed = await store.fetchCollectionItems(for: boxSet)
        XCTAssertEqual(LoadState(result: failed), .failed)

        api.itemsError = nil
        api.itemsResult = []
        let empty = await store.fetchCollectionItems(for: boxSet)
        XCTAssertEqual(LoadState(result: empty), .empty, "a loaded-but-empty collection is EMPTY, not loading forever")
    }

    // MARK: Per-section UI state hoisting

    func testSectionUIStateSurvivesTabSwitchAndClearsOnSignOut() {
        store.browseSearchQuery = "dragons"
        store.browseSearchResults = [makeMovie("m1")]
        store.searchQuery = "space"
        store.searchResults = [makeMovie("m2")]

        // Tab away and back: the hoisted state is untouched.
        store.switchSection(.home)
        store.switchSection(.browse)
        XCTAssertEqual(store.browseSearchQuery, "dragons")
        XCTAssertEqual(store.browseSearchResults.map(\.id), ["m1"])

        // Session boundary: the next user starts fresh.
        store.signOut()
        XCTAssertEqual(store.browseSearchQuery, "")
        XCTAssertTrue(store.browseSearchResults.isEmpty)
        XCTAssertEqual(store.searchQuery, "")
        XCTAssertTrue(store.searchResults.isEmpty)
    }

    // MARK: Deep links (Top Shelf)

    func testDeepLinkBeforeSessionIsStashedAndReplayedAfterEntry() async {
        goOnline()
        let movie = makeMovie("m1")
        api.itemByID["m1"] = movie

        // No profile yet: the link must stash, not navigate.
        await store.openDeepLink(URL(string: "finlet://item/m1")!)
        XCTAssertEqual(store.routeStack, [.home])
        XCTAssertNotNil(store.pendingDeepLink)

        // Session begins → replay routes to the detail screen.
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        await store.replayPendingDeepLink()
        XCTAssertEqual(store.routeStack.last, .detail(movie))
        XCTAssertNil(store.pendingDeepLink)
    }

    func testPlayDeepLinkStartsPlaybackWithDetailBeneath() async {
        goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let movie = makeMovie("m1")
        api.itemByID["m1"] = movie

        await store.openDeepLink(URL(string: "finlet://play/m1")!)
        XCTAssertEqual(store.playerTarget?.item.id, "m1")
        XCTAssertEqual(store.routeStack.last, .detail(movie), "closing the player should land on the item's detail")
    }

    func testDeepLinkNeverOpensBlockedItemForActiveKid() async {
        goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.settings.ratingLimitOn = true
        let rated = makeMovie("m1", rating: "R")
        api.itemByID["m1"] = rated

        await store.openDeepLink(URL(string: "finlet://play/m1")!)
        XCTAssertNil(store.playerTarget, "a blocked title must never play from a shelf tap")
        XCTAssertEqual(store.routeStack, [.home])
        XCTAssertEqual(
            store.downloadError, AppCopy(mode: store.uiMode).deepLinkUnavailable,
            "a blocked tap says why (never a silent no-op)"
        )
    }

    func testStaleDeepLinkToUnknownItemSaysWhy() async {
        // A Spotlight tile can outlive the item (deleted from the server,
        // or a stale index) — the tap must explain, not silently die.
        goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")

        await store.openDeepLink(URL(string: "finlet://item/gone")!)
        XCTAssertEqual(store.routeStack, [.home])
        XCTAssertEqual(store.downloadError, AppCopy(mode: store.uiMode).deepLinkUnavailable)
    }

    func testTopShelfItemsCarryDistinctPlayURL() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-play-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        TopShelfStore.containerURLOverride = dir
        defer {
            TopShelfStore.containerURLOverride = nil
            try? FileManager.default.removeItem(at: dir)
        }
        goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.homeRows = [HomeRow(title: "Keep Watching", kind: .keepWatching, items: [makeMovie("m1")])]
        await store.updateTopShelf()
        let snapshot = try XCTUnwrap(TopShelfStore.read())
        let item = try XCTUnwrap(snapshot.sections.first?.items.first)
        XCTAssertEqual(item.displayURL, "finlet://item/m1")
        XCTAssertEqual(item.playURL, "finlet://play/m1")
    }

    // MARK: Server-setup connect cancellation

    func testCancelledConnectSetsNoErrorAndAddsNoServer() async {
        api.publicInfoDelayNanos = 500_000_000
        api.publicInfoResult = PublicSystemInfo(id: "srv1", serverName: "Server")
        let task = Task { await store.connect(to: URL(string: "http://192.168.1.42:8096")!) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let ok = await task.value
        XCTAssertFalse(ok)
        XCTAssertNil(store.connectError, "a user-cancelled connect is not a failure")
        XCTAssertTrue(store.servers.isEmpty, "a cancelled connect must not half-install a server")
    }

    /// A cancel landing AFTER publicInfo answered — during the resolve/
    /// refreshUsers awaits — must roll the install back and leave the live
    /// session completely untouched: no server, no sign-out, no picker.
    func testCancelDuringLaterAwaitsRollsBackAndKeepsSession() async {
        // A live session on no-particular-server (the switch branch would
        // wipe it if the old bug were still here).
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        api.accessToken = "live-token"
        api.userID = "k1"

        // publicInfo answers immediately; the cancel lands in refreshUsers.
        api.publicInfoResult = PublicSystemInfo(id: "srv1", serverName: "Server")
        api.publicUsersDelayNanos = 500_000_000

        let task = Task { await store.connect(to: URL(string: "http://192.168.1.42:8096")!) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let ok = await task.value

        XCTAssertFalse(ok)
        XCTAssertNil(store.connectError)
        XCTAssertTrue(store.servers.isEmpty, "the install must roll back")
        XCTAssertNil(store.activeServerID)
        XCTAssertEqual(store.profile?.id, "k1", "the live session must survive")
        XCTAssertEqual(api.accessToken, "live-token", "the token must survive")
        XCTAssertFalse(store.showProfilePicker, "a cancelled connect must not raise the picker")
    }

    // MARK: Deep-link lifecycle (clear / defer / replay)

    func testPendingDeepLinkClearedOnSignOutAndAuthFailure() async {
        // Stash (no profile yet)…
        await store.openDeepLink(URL(string: "finlet://item/m1")!)
        XCTAssertNotNil(store.pendingDeepLink)
        // …sign-out drops it: the next user must not inherit it.
        store.signOut()
        XCTAssertNil(store.pendingDeepLink)

        // Same for a 401 mid-session.
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        await store.openDeepLink(URL(string: "finlet://item/m1")!)  // offline → stashes
        XCTAssertNotNil(store.pendingDeepLink)
        store.handleAuthFailure()
        XCTAssertNil(store.pendingDeepLink)
    }

    /// A link arriving while the profile picker is up over a LIVE session
    /// defers — nothing may navigate or play under the overlay. It replays
    /// when the picker resolves.
    func testDeepLinkDuringPickerDefersAndReplaysOnDismiss() async {
        goOnline()
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        let movie = makeMovie("m1")
        api.itemByID["m1"] = movie
        store.showProfilePicker = true

        await store.openDeepLink(URL(string: "finlet://play/m1")!)
        XCTAssertEqual(store.routeStack, [.home], "no navigation under the picker")
        XCTAssertNil(store.playerTarget, "no playback under the picker")
        XCTAssertNotNil(store.pendingDeepLink)

        // Explicit replay after the overlay resolves (the didSet also fires
        // one asynchronously; awaiting directly keeps the test deterministic).
        store.showProfilePicker = false
        await store.replayPendingDeepLink()
        XCTAssertEqual(store.playerTarget?.item.id, "m1")
        XCTAssertNil(store.pendingDeepLink)
    }

    /// Offline stash → the store comes back online (resolveConnection finds
    /// an address) → the link replays into the live session.
    func testStashedDeepLinkReplaysOnReconnect() async {
        let movie = makeMovie("m1")
        api.itemByID["m1"] = movie
        store.profile = JellyfinUser(id: "k1", name: "Maya")

        // Offline: the tap stashes.
        store.networkAvailable = false
        await store.openDeepLink(URL(string: "finlet://item/m1")!)
        XCTAssertEqual(store.routeStack, [.home])
        XCTAssertNotNil(store.pendingDeepLink)

        // The network returns and a resolve finds the server (StubProber
        // answers for every address) — the stashed link replays.
        let address = ServerAddress(
            label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan
        )
        store.servers = [ServerRecord(
            id: "srv1", name: "Server", addresses: [address], activeAddressID: address.id
        )]
        store.activeServerID = "srv1"
        store.networkAvailable = true
        await store.resolveConnection()

        XCTAssertEqual(store.routeStack.last, .detail(movie), "reconnect must replay the stash")
        XCTAssertNil(store.pendingDeepLink)
    }

    // MARK: tvOS Menu semantics (picker raised by the Back cascade)

    func testPickerRaisedByBackFlagLifecycle() {
        // The cascade raises the picker, then marks it.
        store.showProfilePicker = true
        store.profilePickerRaisedByBack = true
        XCTAssertTrue(store.profilePickerRaisedByBack)

        // Dismissing the picker clears the bit.
        store.showProfilePicker = false
        XCTAssertFalse(store.profilePickerRaisedByBack)

        // An EXPLICIT raise (profile chip) never carries the bit.
        store.profilePickerRaisedByBack = true
        store.showProfilePicker = true
        XCTAssertFalse(store.profilePickerRaisedByBack)
    }
}

// MARK: - Kid gate on unrated, favorites,
// library rows, discovery helpers

extension AppStoreTests {
    private func makeKidActive(_ cap: KidRating? = nil) {
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = cap.map { ["k1": $0] } ?? [:]
    }

    private func series(_ id: String, rating: String?) -> MediaItem {
        MediaItem(id: id, name: "Show \(id)", type: .series, officialRating: rating)
    }

    // Kids never see unrated titles; episodes borrow the series'.

    func testKidGateHidesUnratedButLetsEpisodesInheritTheirSeries() {
        makeKidActive()
        let unratedEpisode = makeEpisode("e1", seriesID: "s1", index: 1, rating: nil)
        var unratedSeason = MediaItem(id: "se1", name: "Season 1", type: .season, seriesId: "s1")
        unratedSeason.officialRating = nil

        XCTAssertTrue(store.isBlocked(makeMovie("m1", rating: nil)), "unrated movie hidden")
        XCTAssertTrue(store.isBlocked(makeMovie("m2", rating: "NR")), "NR stays blocked")
        XCTAssertTrue(store.isBlocked(makeMovie("m3", rating: "Unrated")), "Unrated stays blocked")
        XCTAssertTrue(store.isBlocked(unratedEpisode), "series rating not known yet: fail closed")

        store.noteSeriesRatings(from: [series("s1", rating: "TV-Y")])
        XCTAssertFalse(store.isBlocked(unratedEpisode), "inherits TV-Y from its series")
        XCTAssertFalse(store.isBlocked(unratedSeason), "seasons inherit too")
        XCTAssertTrue(
            store.isBlocked(makeEpisode("e2", seriesID: "s1", index: 2, rating: "TV-14")),
            "an episode's own rating wins over the series'"
        )

        store.noteSeriesRatings(from: [series("s2", rating: "TV-14"), series("s3", rating: nil)])
        XCTAssertTrue(store.isBlocked(makeEpisode("e3", seriesID: "s2", index: 1, rating: nil)))
        XCTAssertTrue(
            store.isBlocked(makeEpisode("e4", seriesID: "s3", index: 1, rating: nil)),
            "neither the episode nor its series is rated: hidden"
        )
        XCTAssertEqual(store.seriesRatings["s3"], "", "known-unrated is remembered as empty")

        // Playlists carry no rating on Jellyfin; their members are gated. An
        // unrated box set is judged by its members: unknown
        // members mean hidden.
        XCTAssertTrue(store.isBlocked(MediaItem(id: "b1", name: "Box", type: .boxSet)))
        XCTAssertFalse(store.isBlocked(MediaItem(id: "p1", name: "List", type: .playlist)))
        XCTAssertTrue(store.isBlocked(MediaItem(id: "b2", name: "Box", type: .boxSet, officialRating: "R")))

        // Grown-ups and the switched-off limit are unaffected.
        store.settings.ratingLimitOn = false
        XCTAssertFalse(store.isBlocked(makeMovie("m1", rating: nil)))
        store.settings.ratingLimitOn = true
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        XCTAssertFalse(store.isBlocked(makeMovie("m1", rating: nil)))
        XCTAssertFalse(store.isBlocked(makeEpisode("e5", seriesID: "unknown", index: 1, rating: nil)))
    }

    func testUnratedExtraOfAnUnratedEpisodeTakesTheSeriesRating() {
        makeKidActive()
        store.noteSeriesRatings(from: [series("s1", rating: "TV-Y")])
        let episode = makeEpisode("e1", seriesID: "s1", index: 1, rating: nil)
        let extra = MediaItem(id: "x1", name: "Behind the scenes", type: .video)
        XCTAssertFalse(store.isExtraBlocked(extra, parent: episode))
        XCTAssertTrue(store.isExtraBlocked(extra, parent: makeMovie("m1", rating: nil)))
    }

    func testResolveSeriesRatingsFetchesOnlyMissingSeriesOnce() async {
        await goOnline()
        makeKidActive()
        api.itemsResult = [series("s1", rating: "TV-Y7")]
        let episodes = [
            makeEpisode("e1", seriesID: "s1", index: 1, rating: nil),
            makeEpisode("e2", seriesID: "gone", index: 1, rating: nil),
            makeEpisode("e3", seriesID: "rated-ep-series", index: 1, rating: "TV-Y"),
        ]
        await store.resolveSeriesRatings(for: episodes)
        let idQueries = api.itemQueries.filter { !$0.ids.isEmpty }
        XCTAssertEqual(idQueries.map(\.ids), [["gone", "s1"]], "one bounded request, rated episodes skipped")
        XCTAssertFalse(store.isBlocked(episodes[0]))
        XCTAssertTrue(store.isBlocked(episodes[1]), "a series the server didn't return stays unknown")

        await store.resolveSeriesRatings(for: episodes)
        XCTAssertEqual(api.itemQueries.filter { !$0.ids.isEmpty }.count, 1,
                       "known and missed series are not asked again")
    }

    func testSeriesRatingsPersistPerServerForOfflineDownloads() async {
        await goOnline()
        makeKidActive()
        store.noteSeriesRatings(from: [series("s1", rating: "TV-Y")])
        let saved: [String: String]? = persistence.load(AppStore.seriesRatingsKey(serverID: "srv1"))
        XCTAssertEqual(saved, ["s1": "TV-Y"])
    }

    func testHomeKeepsAKidsUnratedEpisodeWhoseSeriesIsRated() async {
        await goOnline()
        makeKidActive()
        let episode = makeEpisode("e1", seriesID: "s1", index: 1, rating: nil)
        api.nextUpResult = [episode]
        api.itemsResult = [series("s1", rating: "TV-Y")]

        await store.refreshContent()
        let row = store.homeRows.first { $0.kind == .nextUp }
        XCTAssertEqual(row.map { store.visibleItems($0.items).map(\.id) }, ["e1"],
                       "the series' rating was fetched before the row published")
    }

    // Library rows are the newest additions, retitled.

    func testLibraryRowsAreNewestFirstRetitledAndOverFetchedForKids() async {
        await goOnline()
        let movies = MediaItem(id: "v1", name: "Movies", type: .collectionFolder, collectionType: "movies")
        api.viewsResult = [movies]
        api.itemsResult = [makeMovie("m1")]

        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        await store.refreshContent()
        var query = api.itemQueries.last { $0.parentID == "v1" }
        XCTAssertEqual(query?.sortBy, "DateCreated,SortName")
        XCTAssertEqual(query?.sortOrder, "Descending,Ascending")
        XCTAssertEqual(query?.limit, 20)
        XCTAssertEqual(store.homeRows.first { $0.kind == .library(collectionType: "movies") }?.title,
                       "New in Movies")

        makeKidActive()
        await store.refreshContent()
        query = api.itemQueries.last { $0.parentID == "v1" }
        XCTAssertEqual(query?.limit, 40, "a kid's rows are filtered after the fetch, so fetch more")
    }

    // Server favorites merge into the local set.

    func testFavoritesMergeIsThreeWay() {
        // First sync: union.
        XCTAssertEqual(
            AppStore.mergedFavorites(local: ["a"], server: ["b"], baseline: nil, protected: []),
            ["a", "b"]
        )
        // Unhearted elsewhere since the last sync: removed here.
        XCTAssertEqual(
            AppStore.mergedFavorites(local: ["a", "b"], server: ["b"], baseline: ["a", "b"], protected: []),
            ["b"]
        )
        // Hearted here, never reached the server: kept.
        XCTAssertEqual(
            AppStore.mergedFavorites(local: ["a", "c"], server: ["a"], baseline: ["a"], protected: []),
            ["a", "c"]
        )
        // A toggle in flight keeps its local state either way.
        XCTAssertEqual(
            AppStore.mergedFavorites(local: ["a"], server: ["b"], baseline: ["a", "b"], protected: ["a", "b"]),
            ["a"]
        )
    }

    func testRefreshMergesServerFavoritesAndReusesTheirDtos() async {
        await goOnline()
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        api.serverFavoritesResult = [makeMovie("m1", name: "Hearted in Streamyfin")]

        await store.refreshContent()
        XCTAssertEqual(store.favorites, ["m1"])
        XCTAssertEqual(store.homeRows.first { $0.kind == .favorites }?.items.map(\.id), ["m1"])
        XCTAssertTrue(api.itemQueries.allSatisfy { $0.ids.isEmpty },
                      "the favorites query's own dtos fill the row; no by-id refetch")
        XCTAssertEqual(api.itemQueries.filter { $0.isFavorite == true }.count, 1)

        // Unhearted on another device: gone after the next refresh.
        api.serverFavoritesResult = []
        await store.refreshContent()
        XCTAssertEqual(store.favorites, [])
        XCTAssertNil(store.homeRows.first { $0.kind == .favorites })
    }

    func testAToggleDuringARefreshIsNotUndoneByTheStaleAnswer() async {
        await goOnline()
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        let fetchStarted = Date()
        store.toggleFavorite(makeMovie("m1"))   // hearted after the fetch began
        store.applyServerFavorites([], fetchStartedAt: fetchStarted)
        XCTAssertEqual(store.favorites, ["m1"], "the stale empty answer does not unheart it")

        store.favorites = ["m2"]
        store.serverFavoritesBaseline = ["m2"]
        store.toggleFavorite(makeMovie("m2"))   // unhearted; write in flight
        store.applyServerFavorites(["m2"], fetchStartedAt: Date.distantPast)
        XCTAssertEqual(store.favorites, [], "the in-flight unheart wins over the server's old answer")
    }

    // Store helpers other screens build on.

    func testPersonItemsAreFilteredForKidsAndQueryByPerson() async {
        await goOnline()
        makeKidActive()
        api.itemsResult = [makeMovie("g", rating: "G"), makeMovie("r", rating: "R"), makeMovie("u", rating: nil)]
        guard case .success(let items) = await store.fetchPersonItems(personID: "p1") else {
            return XCTFail("fetch failed")
        }
        XCTAssertEqual(items.map(\.id), ["g"])
        XCTAssertEqual(api.itemQueries.last?.personIDs, ["p1"])

        guard case .success(let studio) = await store.fetchStudioItems(studioID: "st1") else {
            return XCTFail("fetch failed")
        }
        XCTAssertEqual(studio.map(\.id), ["g"])
        XCTAssertEqual(api.itemQueries.last?.studioIDs, ["st1"])
    }

    func testLocalTrailersSkipTheRequestWhenTheCountIsZero() async {
        await goOnline()
        var movie = makeMovie("m1")
        movie.localTrailerCount = 0
        let trailers = await store.localTrailers(for: movie)
        XCTAssertEqual(trailers, [])
    }
}

// MARK: - Kid gate for box sets, offline shows and extras

extension AppStoreTests {
    private func makeKid(_ cap: KidRating = .pg) {
        store.profile = JellyfinUser(id: "k1", name: "Maya")
        store.settings.ratingLimitOn = true
        store.kidRatings = ["k1": cap]
    }

    private func boxSet(_ id: String, rating: String? = nil) -> MediaItem {
        MediaItem(id: id, name: "Box \(id)", type: .boxSet, officialRating: rating)
    }

    // H1: an unrated box set reaches a kid only with a visible member.

    func testKidCollectionsGridShowsAnUnratedBoxSetOnlyWithAVisibleMember() async {
        await goOnline()
        makeKid()
        api.itemsResultsByParent = [
            "v-box": [boxSet("b1"), boxSet("b2"), boxSet("b3"), boxSet("b4", rating: "G"), boxSet("b5", rating: "R")],
            "b1": [makeMovie("m1", rating: "G"), makeMovie("m2", rating: "R")],
            "b2": [makeMovie("m3", rating: "R"), makeMovie("m4", rating: nil)],
            "b3": [],
            "b4": [makeMovie("m5", rating: "R")],
        ]
        XCTAssertTrue(store.isBlocked(boxSet("b1")), "members unknown: fail closed")

        let spec = GridSpec(title: "Collections", kind: .library(viewID: "v-box", collectionType: "boxsets"))
        guard case .success(let sets) = await store.fetchItems(for: spec) else {
            return XCTFail("grid fetch failed")
        }
        XCTAssertEqual(
            store.visibleItems(sets).map(\.id), ["b1", "b4"],
            "b1 has a G member; b2 only blocked ones; b3 is empty; a rated set stands on its own rating"
        )
        XCTAssertEqual(api.itemQueries.filter { $0.parentID == "b1" }.count, 1)

        // A second visit asks nothing again (cached per profile and server).
        _ = await store.fetchItems(for: spec, policy: .reload)
        XCTAssertEqual(api.itemQueries.filter { $0.parentID == "b1" }.count, 1)

        // The members fetched for the gate are what Detail shows, filtered.
        guard case .success(let members) = await store.fetchCollectionItems(for: boxSet("b1")) else {
            return XCTFail("members")
        }
        XCTAssertEqual(store.visibleItems(members).map(\.id), ["m1"])

        // Grown-ups see every box set.
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        XCTAssertFalse(store.isBlocked(boxSet("b2")))
    }

    func testBoxSetAnswerDoesNotCrossProfiles() async {
        await goOnline()
        makeKid()
        api.itemsResultsByParent = ["b1": [makeMovie("m1", rating: "G")]]
        await store.resolveSeriesRatings(for: [boxSet("b1")])
        XCTAssertFalse(store.isBlocked(boxSet("b1")))

        store.profile = JellyfinUser(id: "k2", name: "Sam")
        store.kidRatings = ["k2": .pg]
        XCTAssertTrue(store.isBlocked(boxSet("b1")), "another kid's answer isn't reused")
        // A stricter cap is a different question too.
        makeKid(.tvY)
        XCTAssertTrue(store.isBlocked(boxSet("b1")))
    }

    func testKidFavoritesRowDropsABoxSetWithNoVisibleMembers() async {
        await goOnline()
        makeKid()
        let movie = makeMovie("m1", name: "Hearted")
        api.itemsResult = [movie, boxSet("grown"), boxSet("kids")]
        api.itemsResultsByParent = [
            "grown": [makeMovie("r1", rating: "R"), makeMovie("r2", rating: "TV-MA")],
            "kids": [makeMovie("g1", rating: "G")],
        ]
        store.favorites = ["m1", "grown", "kids"]

        await store.refreshContent()
        let row = store.homeRows.first { $0.kind == .favorites }
        XCTAssertEqual(Set(store.visibleItems(row?.items ?? []).map(\.id)), ["m1", "kids"])
    }

    // L1: the explicit-cap gate never passes Live TV.

    func testExplicitCapGateBlocksLiveTVSoTheTopShelfNeverShowsIt() async {
        await goOnline()
        store.profile = JellyfinUser(id: "dad", name: "Dad", hasPassword: true)
        let recording = MediaItem(id: "rec", name: "News", type: .recording, officialRating: "TV-G")
        let program = MediaItem(id: "pgm", name: "Cartoons", type: .program, officialRating: "TV-Y")
        XCTAssertFalse(store.isBlocked(recording), "a grown-up may watch it")
        XCTAssertTrue(store.isBlocked(recording, limit: .pg))
        XCTAssertTrue(store.isBlocked(program, limit: .pg))
        XCTAssertEqual(store.topShelfItems([recording, program, makeMovie("m1", rating: "G")]).map(\.id), ["m1"])
    }

    // H2: downloaded shows stay visible to kids offline.

    func testOfflineShowTileCarriesTheRatingSavedWithTheDownload() async {
        XCTAssertTrue(store.offline)
        makeKid()
        let episode = makeEpisode("e1", seriesID: "s1", index: 1, rating: nil)
        var record = doneRecord(episode, seriesID: "s1")
        record.seriesRating = "TV-Y"
        downloadsStub.records = ["e1": record]
        XCTAssertTrue(store.seriesRatings.isEmpty, "never been online on this build")

        XCTAssertFalse(store.isBlocked(episode), "Downloads judges the episode by the saved rating")
        let shows = await store.items(for: GridSpec(title: "TV Shows", kind: .library(viewID: "v-tv", collectionType: "tvshows")))
        XCTAssertEqual(shows.first { $0.id == "s1" }?.officialRating, "TV-Y")
        XCTAssertEqual(store.visibleItems(shows).map(\.id), ["s1"], "Browse > TV Shows offline")
        let everything = await store.items(for: GridSpec(title: "All", kind: .everything))
        XCTAssertEqual(store.visibleItems(everything).map(\.id), ["s1"], "Surprise Me / search pool")
    }

    func testOfflineShowFromAnOlderRecordFallsBackToSeriesRatingsThenFailsClosed() async {
        makeKid()
        let episode = makeEpisode("e1", seriesID: "s1", index: 1, rating: nil)
        downloadsStub.records = ["e1": doneRecord(episode, seriesID: "s1")]
        let spec = GridSpec(title: "TV Shows", kind: .library(viewID: "v-tv", collectionType: "tvshows"))

        var shows = await store.items(for: spec)
        XCTAssertTrue(store.visibleItems(shows).isEmpty, "rating unknown: hidden")
        XCTAssertTrue(store.isBlocked(episode))

        store.noteSeriesRatings(from: [MediaItem(id: "s1", name: "Show", type: .series, officialRating: "TV-Y")])
        shows = await store.items(for: spec)
        XCTAssertEqual(store.visibleItems(shows).map(\.id), ["s1"])
        XCTAssertFalse(store.isBlocked(episode))

        // A show rated above the cap stays hidden.
        store.noteSeriesRatings(from: [MediaItem(id: "s1", name: "Show", type: .series, officialRating: "TV-14")])
        shows = await store.items(for: spec)
        XCTAssertTrue(store.visibleItems(shows).isEmpty)
    }

    func testDownloadRecordDecodesOlderManifestsWithoutASeriesRating() throws {
        let record = DownloadRecord(itemID: "e1", phase: .done, item: makeEpisode("e1", seriesID: "s1", index: 1),
                                    seriesID: "s1", seriesRating: "TV-Y")
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(DownloadRecord.self, from: data).seriesRating, "TV-Y")

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "seriesRating")
        let old = try JSONDecoder().decode(DownloadRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.seriesRating)
        XCTAssertEqual(old.itemID, "e1")
    }

    func testSavingEpisodesStoresTheirSeriesRatingOnTheRecord() async {
        await goOnline()
        let series = MediaItem(id: "s1", name: "Bluey", type: .series, officialRating: "TV-Y")
        api.episodesBySeries["s1"] = [makeEpisode("e1", seriesID: "s1", index: 1, rating: nil)]
        await store.requestDownload(series)
        XCTAssertEqual(downloadsStub.records["e1"]?.seriesRating, "TV-Y")

        // A single episode: the series' rating is looked up when unknown.
        let single = makeEpisode("e9", seriesID: "s2", index: 1, rating: nil)
        api.itemByID["e9"] = single
        api.itemsResult = [MediaItem(id: "s2", name: "Show", type: .series, officialRating: "TV-Y7")]
        await store.requestDownload(single)
        XCTAssertEqual(downloadsStub.records["e9"]?.seriesRating, "TV-Y7")
    }

    // H3: extras come back playable under their title's rating.

    func testKidExtrasAreReturnedStampedSoTheyPlay() async {
        await goOnline()
        makeKid()
        let extra = MediaItem(id: "x1", name: "Sing-Along", type: .video)
        api.specialFeaturesResult = [extra]

        let extras = await store.specialFeatures(for: makeMovie("m1", rating: "TV-Y"))
        XCTAssertEqual(extras.map(\.officialRating), ["TV-Y"])
        XCTAssertEqual(store.visibleItems(extras).map(\.id), ["x1"], "a render-time filter keeps them")

        store.play(extras[0])
        let target = await waitForPlayerTarget()
        XCTAssertEqual(target?.item.id, "x1", "the tap plays instead of doing nothing")

        // Extras of a blocked title stay blocked.
        let blocked = await store.specialFeatures(for: makeMovie("m2", rating: "R"))
        XCTAssertTrue(blocked.isEmpty)
    }

    // M3: a failed favorite write is put back and announced.

    func testFailedFavoriteWriteRestoresTheHeartAndSaysSo() async {
        await goOnline()
        api.setFavoriteError = StubError()
        let movie = makeMovie("m1", name: "Moana")

        store.toggleFavorite(movie)
        XCTAssertTrue(store.isFavorite(movie), "optimistic")
        await store.favoriteSyncTask?.value
        XCTAssertFalse(store.isFavorite(movie), "the server never took it")
        XCTAssertNotNil(store.downloadError)

        store.downloadError = nil
        store.favorites = ["m1"]
        store.toggleFavorite(movie)
        XCTAssertFalse(store.isFavorite(movie))
        await store.favoriteSyncTask?.value
        XCTAssertTrue(store.isFavorite(movie), "the un-heart failed: the heart comes back now, not silently later")
        XCTAssertNotNil(store.downloadError)

        // A write that succeeds stays put.
        api.setFavoriteError = nil
        store.downloadError = nil
        store.toggleFavorite(movie)
        await store.favoriteSyncTask?.value
        XCTAssertFalse(store.isFavorite(movie))
        XCTAssertNil(store.downloadError)
    }
}
