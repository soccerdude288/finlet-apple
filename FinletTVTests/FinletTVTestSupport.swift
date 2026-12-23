import Combine
import Foundation
@testable import FinletTV

// MARK: - Stubs
// Minimal doubles so FinletTVTests can seed an AppStore the way MovieTimeTests
// does, without sharing that file (different host module).

struct FinletTVStubError: Error {}

final class FinletTVStubAPI: JellyfinAPI {
    var baseURL: URL?
    var accessToken: String?
    var userID: String?
    var maxStreamingBitrate = StreamQuality.auto.maxBitrate

    var itemByID: [String: MediaItem] = [:]

    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo {
        throw FinletTVStubError()
    }
    func publicUsers() async throws -> [JellyfinUser] { [] }
    func allUsers() async throws -> [JellyfinUser] { [] }
    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        throw FinletTVStubError()
    }
    func views() async throws -> [MediaItem] { [] }
    /// Canned members by `ParentId` (box sets), empty otherwise.
    var itemsByParent: [String: [MediaItem]] = [:]
    func items(_ query: ItemQuery) async throws -> [MediaItem] {
        query.parentID.flatMap { itemsByParent[$0] } ?? []
    }
    var specialFeaturesResult: [MediaItem] = []
    func specialFeatures(itemID: String) async throws -> [MediaItem] { specialFeaturesResult }
    func filters() async throws -> QueryFilters { QueryFilters() }
    func item(id: String) async throws -> MediaItem {
        guard let item = itemByID[id] else { throw FinletTVStubError() }
        return item
    }
    func resumeItems() async throws -> [MediaItem] { [] }
    func nextUp(seriesID: String?) async throws -> [MediaItem] { [] }
    func episodes(seriesID: String) async throws -> [MediaItem] { [] }
    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? { nil }
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?
    ) async throws -> PlaybackInfoResponse {
        PlaybackInfoResponse(mediaSources: [])
    }
    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? { nil }
    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? { nil }
    func mediaSegments(itemID: String) async throws -> [MediaSegment] { [] }
    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan {
        throw FinletTVStubError()
    }
    func reportPlaybackStart(itemID: String, positionSeconds: Double) async {}
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {}
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {}
    func setFavorite(itemID: String, isFavorite: Bool) async throws {}
    func markPlayed(itemID: String, played: Bool) async throws {}
}

@MainActor
final class FinletTVStubDownloads: DownloadManaging {
    private let subject = CurrentValueSubject<[String: DownloadRecord], Never>([:])
    var records: [String: DownloadRecord] = [:] {
        didSet { subject.send(records) }
    }
    var recordsPublisher: AnyPublisher<[String: DownloadRecord], Never> {
        subject.eraseToAnyPublisher()
    }
    var totalBytesUsed: Int64 = 0

    func enqueue(item: MediaItem, seriesID: String?, quality: DownloadQuality, wifiOnly: Bool) {}
    func cancel(itemID: String) {}
    func delete(itemID: String) {}
    func deleteAll() { records = [:] }
    func localVideoURL(for itemID: String) -> URL? { nil }
    func localImageURL(for itemID: String, kind: ImageKind) -> URL? { nil }
}

struct FinletTVStubDiscovery: ServerDiscovering {
    func discover(timeout: TimeInterval) async -> [DiscoveredServer] { [] }
}

final class FinletTVStubProber: ConnectionProbing {
    func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool { true }
}

/// Rated TV-Y by default (the harness kid's cap): kids never see unrated
/// titles. Pass `rating: nil` for an unrated fixture.
func finletTVMovie(
    _ id: String,
    name: String = "Movie",
    rating: String? = "TV-Y",
    year: Int? = nil,
    genres: [String]? = nil
) -> MediaItem {
    MediaItem(
        id: id,
        name: name,
        type: .movie,
        genres: genres,
        officialRating: rating,
        productionYear: year
    )
}

@MainActor
final class FinletTVStoreHarness {
    let api: FinletTVStubAPI
    let downloads: FinletTVStubDownloads
    let persistenceDir: URL
    let keychainSuite: String
    let keychainDefaults: UserDefaults
    let store: AppStore
    let navigation: FinletTVNavigation

    init() {
        api = FinletTVStubAPI()
        downloads = FinletTVStubDownloads()
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinletTVTests-\(UUID().uuidString)", isDirectory: true)
        let suite = "FinletTVTests.keychain.\(UUID().uuidString)"
        keychainSuite = suite
        keychainDefaults = UserDefaults(suiteName: suite)!
        keychainDefaults.removePersistentDomain(forName: suite)
        let keychain = KeychainStore(useUserDefaults: true, userDefaults: keychainDefaults)
        let persistence = PersistenceStore(directory: persistenceDir)
        navigation = FinletTVNavigation()
        store = AppStore(
            api: api,
            downloads: downloads,
            discovery: FinletTVStubDiscovery(),
            prober: FinletTVStubProber(),
            persistence: persistence,
            keychain: keychain
        )
        // Same wiring as FinletTVComposition: deep links land on Home.
        store.showDetail = { [navigation] item in
            navigation.openDetailOnHome(itemID: item.id)
        }
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: persistenceDir)
        keychainDefaults.removePersistentDomain(forName: keychainSuite)
    }

    @discardableResult
    func installActiveServer() -> ServerAddress {
        let lan = ServerAddress(
            label: "Local",
            url: URL(string: "http://192.168.1.42:8096")!,
            type: .lan
        )
        store.servers = [ServerRecord(
            id: "srv1",
            name: "Living Room Server",
            addresses: [lan],
            activeAddressID: lan.id
        )]
        store.activeServerID = "srv1"
        return lan
    }

    func goOnline() {
        store.networkAvailable = true
        store.effectiveAddress = ServerAddress(
            label: "Local",
            url: URL(string: "http://192.168.1.42:8096")!,
            type: .lan
        )
    }

    func enterKid(id: String = "kid-1", name: String = "Maya", rating: KidRating = .tvY) {
        store.profile = JellyfinUser(id: id, name: name)
        store.settings.ratingLimitOn = true
        store.kidRatings = [id: rating]
    }

    func enterGrownUp(id: String = "parent-1", name: String = "Alex") {
        store.profile = JellyfinUser(id: id, name: name, hasPassword: true)
    }
}
