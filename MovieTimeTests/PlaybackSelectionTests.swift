import XCTest
import Combine
@testable import MovieTime

// MARK: - Pure classification (PlaybackSelector)

final class PlaybackSelectorTests: XCTestCase {

    private func source(
        container: String = "mkv",
        directPlay: Bool? = nil,
        directStream: Bool? = nil,
        transcodingUrl: String? = nil,
        transcodeReasons: [String]? = nil,
        videoCodec: String? = nil
    ) -> MediaSourceInfo {
        var streams: [MediaSourceInfo.MediaStream] = []
        if let videoCodec {
            streams.append(.init(type: "Video", codec: videoCodec, index: 0))
        }
        return MediaSourceInfo(
            id: "src-1",
            container: container,
            supportsDirectPlay: directPlay,
            supportsDirectStream: directStream,
            transcodingUrl: transcodingUrl,
            transcodeReasons: transcodeReasons,
            mediaStreams: streams.isEmpty ? nil : streams
        )
    }

    func testDirectPlayWinsRegardlessOfTranscodingUrl() {
        let s = source(
            container: "mp4",
            directPlay: true,
            transcodingUrl: "/videos/x/master.m3u8",
            videoCodec: "h264"
        )
        XCTAssertEqual(PlaybackSelector.classify(s), .directPlay)
    }

    func testMKVWithCopyableVideoAndContainerReasonIsDirectStream() {
        // The headline case: MKV + HEVC + EAC3 — server repackages, video copied.
        let s = source(
            directStream: true,
            transcodingUrl: "/videos/x/master.m3u8",
            transcodeReasons: ["ContainerNotSupported", "AudioCodecNotSupported"],
            videoCodec: "hevc"
        )
        XCTAssertEqual(PlaybackSelector.classify(s), .directStream)
    }

    func testVideoReencodeReasonForcesTranscode() {
        let s = source(
            transcodingUrl: "/videos/x/master.m3u8",
            transcodeReasons: ["VideoCodecNotSupported"],
            videoCodec: "vc1"
        )
        XCTAssertEqual(PlaybackSelector.classify(s), .transcode)

        // Even a copyable codec is a transcode when the server says the
        // video itself is the problem (e.g. level/profile beyond us).
        let levelLimited = source(
            transcodingUrl: "/videos/x/master.m3u8",
            transcodeReasons: ["VideoLevelNotSupported"],
            videoCodec: "hevc"
        )
        XCTAssertEqual(PlaybackSelector.classify(levelLimited), .transcode)
    }

    func testUnknownVideoCodecWithTranscodingUrlIsTranscode() {
        let s = source(transcodingUrl: "/videos/x/master.m3u8")
        XCTAssertEqual(PlaybackSelector.classify(s), .transcode)
    }

    func testSupportsDirectStreamWithoutUrlIsDirectStream() {
        let s = source(directStream: true)
        XCTAssertEqual(PlaybackSelector.classify(s), .directStream)
    }

    func testNothingSupportedIsTranscode() {
        XCTAssertEqual(PlaybackSelector.classify(source()), .transcode)
    }

    // MARK: TranscodeReasons decoding tolerance

    func testTranscodeReasonsDecodesArrayAndCommaString() throws {
        let arrayJSON = #"{"Id":"s","TranscodeReasons":["ContainerNotSupported","AudioCodecNotSupported"]}"#
        let fromArray = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(arrayJSON.utf8))
        XCTAssertEqual(fromArray.transcodeReasons, ["ContainerNotSupported", "AudioCodecNotSupported"])

        let stringJSON = #"{"Id":"s","TranscodeReasons":"ContainerNotSupported, AudioCodecNotSupported"}"#
        let fromString = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(stringJSON.utf8))
        XCTAssertEqual(fromString.transcodeReasons, ["ContainerNotSupported", "AudioCodecNotSupported"])

        let absentJSON = #"{"Id":"s"}"#
        let absent = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(absentJSON.utf8))
        XCTAssertNil(absent.transcodeReasons)
    }

    // MARK: Audio track parsing

    func testAudioTracksParseFromMediaStreams() {
        let source = MediaSourceInfo(mediaStreams: [
            .init(type: "Video", codec: "hevc", index: 0),
            .init(type: "Audio", codec: "aac", index: 1, language: "eng",
                  displayTitle: "English (AAC Stereo)", isDefault: true),
            .init(type: "Audio", codec: "ac3", index: 2, language: "spa",
                  displayTitle: "Español (AC3 5.1)"),
            .init(type: "Subtitle", codec: "srt", index: 3),
        ])

        let tracks = PlaybackAudioTrack.tracks(from: source)
        XCTAssertEqual(tracks.map(\.index), [1, 2])
        XCTAssertEqual(tracks[0].displayName, "English (AAC Stereo)")
        XCTAssertTrue(tracks[0].isDefault)
        XCTAssertEqual(tracks[0].languageCode, "eng")
        XCTAssertEqual(tracks[1].displayName, "Español (AC3 5.1)")
        XCTAssertFalse(tracks[1].isDefault)
    }

    func testAudioTrackDisplayNameFallbacks() {
        let source = MediaSourceInfo(mediaStreams: [
            .init(type: "Audio", codec: "aac", index: 1, title: "Director commentary"),
            .init(type: "Audio", codec: "aac", index: 2, language: "eng"),
            .init(type: "Audio", codec: "aac", index: 3),
        ])
        let tracks = PlaybackAudioTrack.tracks(from: source)
        XCTAssertEqual(tracks[0].displayName, "Director commentary")
        // Language code resolves to a human name (locale-dependent spelling,
        // but never empty and never the generic fallback).
        XCTAssertFalse(tracks[1].displayName.isEmpty)
        XCTAssertNotEqual(tracks[1].displayName, "Track 2")
        XCTAssertEqual(tracks[2].displayName, "Track 3")
    }

    func testAudioTracksWithoutIndexAreSkipped() {
        let source = MediaSourceInfo(mediaStreams: [
            .init(type: "Audio", codec: "aac"),
            .init(type: "Audio", codec: "aac", index: 4, displayTitle: "Usable"),
        ])
        let tracks = PlaybackAudioTrack.tracks(from: source)
        XCTAssertEqual(tracks.map(\.index), [4])
    }

    // MARK: Subtitle track parsing

    func testSubtitleTracksParseEmbeddedExternalAndPGS() throws {
        let json = """
        {
            "Id": "src-1",
            "MediaStreams": [
                {"Type": "Video", "Codec": "hevc", "Index": 0},
                {"Type": "Audio", "Codec": "eac3", "Index": 1},
                {"Type": "Subtitle", "Codec": "mov_text", "Index": 2,
                 "DisplayTitle": "English (Embedded)", "Language": "eng", "IsDefault": true},
                {"Type": "Subtitle", "Codec": "subrip", "Index": 3,
                 "DisplayTitle": "English (SRT)", "IsExternal": true, "DeliveryMethod": "External"},
                {"Type": "Subtitle", "Codec": "pgssub", "Index": 4,
                 "DisplayTitle": "English (PGS)", "DeliveryMethod": "Encode"}
            ]
        }
        """
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(json.utf8))
        let tracks = PlaybackSubtitleTrack.tracks(from: source)
        XCTAssertEqual(tracks.map(\.index), [2, 3, 4])

        let embedded = tracks[0]
        XCTAssertEqual(embedded.displayName, "English (Embedded)")
        XCTAssertTrue(embedded.isDefault)
        XCTAssertFalse(embedded.isExternal)
        XCTAssertFalse(embedded.isImageBased)

        let external = tracks[1]
        XCTAssertTrue(external.isExternal)
        XCTAssertFalse(external.isImageBased)

        let pgs = tracks[2]
        XCTAssertFalse(pgs.isExternal)
        XCTAssertTrue(pgs.isImageBased)
    }

    func testSubtitleTrackDisplayNameFallbacksAndIndexRequirement() {
        let source = MediaSourceInfo(mediaStreams: [
            .init(type: "Subtitle", codec: "subrip", index: 2, title: "Signs only"),
            .init(type: "Subtitle", codec: "subrip", index: 3, language: "eng"),
            .init(type: "Subtitle", codec: "subrip", index: 4),
            .init(type: "Subtitle", codec: "subrip"), // no index → unusable
        ])
        let tracks = PlaybackSubtitleTrack.tracks(from: source)
        XCTAssertEqual(tracks.map(\.index), [2, 3, 4])
        XCTAssertEqual(tracks[0].displayName, "Signs only")
        XCTAssertFalse(tracks[1].displayName.isEmpty)
        XCTAssertNotEqual(tracks[1].displayName, "Subtitle 2")
        XCTAssertEqual(tracks[2].displayName, "Subtitle 3")
    }

    func testNonSubtitleStreamsAreNotSubtitleTracks() {
        let source = MediaSourceInfo(mediaStreams: [
            .init(type: "Video", codec: "h264", index: 0),
            .init(type: "Audio", codec: "aac", index: 1),
        ])
        XCTAssertTrue(PlaybackSubtitleTrack.tracks(from: source).isEmpty)
    }
}

// MARK: - Playback path selection through the store

private struct StubError: Error {}

private final class PathStubAPI: JellyfinAPI {
    var baseURL: URL?
    var accessToken: String?
    var userID: String?
    var maxStreamingBitrate = StreamQuality.auto.maxBitrate

    var playbackInfoResult = PlaybackInfoResponse(mediaSources: [])
    private(set) var audioStreamIndexes: [Int?] = []
    private(set) var subtitleStreamIndexes: [Int?] = []
    private(set) var profiles: [DeviceProfile?] = []
    private(set) var mediaSourceIDs: [String?] = []
    var fullItemResult: MediaItem?
    var mediaSegmentsResult: [MediaSegment] = []

    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo {
        PublicSystemInfo(id: "srv1")
    }
    func publicUsers() async throws -> [JellyfinUser] { [] }
    func allUsers() async throws -> [JellyfinUser] { [] }
    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        throw StubError()
    }
    func views() async throws -> [MediaItem] { [] }
    func items(_ query: ItemQuery) async throws -> [MediaItem] { [] }
    func filters() async throws -> QueryFilters { QueryFilters() }
    func item(id: String) async throws -> MediaItem {
        guard let fullItemResult else { throw StubError() }
        return fullItemResult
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
        audioStreamIndexes.append(audioStreamIndex)
        subtitleStreamIndexes.append(subtitleStreamIndex)
        return playbackInfoResult
    }

    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?
    ) async throws -> PlaybackInfoResponse {
        profiles.append(profile)
        return try await playbackInfo(
            itemID: itemID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex
        )
    }

    /// Answers like the server: a requested version comes back alone.
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?,
        mediaSourceID: String?
    ) async throws -> PlaybackInfoResponse {
        mediaSourceIDs.append(mediaSourceID)
        let all = try await playbackInfo(
            itemID: itemID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            profile: profile
        )
        guard let mediaSourceID else { return all }
        // Like Jellyfin: the one version asked for, or NOTHING for an id it
        // does not have (verified against 12.4.0, which re-issued an id).
        let only = all.mediaSources.filter { $0.id == mediaSourceID }
        return PlaybackInfoResponse(mediaSources: only, playSessionId: all.playSessionId)
    }

    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? {
        guard let baseURL else { return nil }
        let name = container.map { "stream.\($0)" } ?? "stream"
        return baseURL.appendingPathComponent("Videos/\(itemID)/\(name)")
    }

    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? {
        guard let baseURL else { return nil }
        var url = baseURL.appendingPathComponent("Videos/\(itemID)/Trickplay/\(width)/\(index).jpg")
        if let mediaSourceID {
            url = URL(string: url.absoluteString + "?MediaSourceId=\(mediaSourceID)") ?? url
        }
        return url
    }

    func mediaSegments(itemID: String) async throws -> [MediaSegment] { mediaSegmentsResult }

    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan {
        throw StubError()
    }
    func reportPlaybackStart(itemID: String, positionSeconds: Double) async {}
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {}
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {}
    func setFavorite(itemID: String, isFavorite: Bool) async throws {}
    func markPlayed(itemID: String, played: Bool) async throws {}
    // Never hit the network from a unit-test fake.
    func imageData(at url: URL) async throws -> Data { Data() }
}

@MainActor
private final class PathStubDownloads: DownloadManaging {
    private let subject = CurrentValueSubject<[String: DownloadRecord], Never>([:])
    var records: [String: DownloadRecord] = [:] { didSet { subject.send(records) } }
    var recordsPublisher: AnyPublisher<[String: DownloadRecord], Never> { subject.eraseToAnyPublisher() }
    var totalBytesUsed: Int64 = 0
    var localURLs: [String: URL] = [:]

    func enqueue(item: MediaItem, seriesID: String?, quality: DownloadQuality, wifiOnly: Bool) {}
    func cancel(itemID: String) {}
    func delete(itemID: String) {}
    func deleteAll() {}
    func localVideoURL(for itemID: String) -> URL? { localURLs[itemID] }
    func localImageURL(for itemID: String, kind: ImageKind) -> URL? { nil }
}

private struct PathStubDiscovery: ServerDiscovering {
    func discover(timeout: TimeInterval) async -> [DiscoveredServer] { [] }
}

private struct PathStubProber: ConnectionProbing {
    func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool { true }
}

@MainActor
final class PlaybackPathSelectionTests: XCTestCase {
    private var api: PathStubAPI!
    private var downloads: PathStubDownloads!
    private var persistenceDir: URL!
    private var store: AppStore!

    private let movie = MediaItem(id: "m1", name: "Movie", type: .movie)

    override func setUp() async throws {
        api = PathStubAPI()
        downloads = PathStubDownloads()
        persistenceDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybackPathTests-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "PlaybackPathTests.keychain")!
        defaults.removePersistentDomain(forName: "PlaybackPathTests.keychain")
        store = AppStore(
            api: api,
            downloads: downloads,
            discovery: PathStubDiscovery(),
            prober: PathStubProber(),
            persistence: PersistenceStore(directory: persistenceDir),
            keychain: KeychainStore(useUserDefaults: true, userDefaults: defaults)
        )
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: persistenceDir)
    }

    private func goOnline() async {
        let lan = ServerAddress(label: "Local", url: URL(string: "http://192.168.1.42:8096")!, type: .lan)
        store.servers = [ServerRecord(id: "srv1", name: "Server", addresses: [lan], activeAddressID: lan.id)]
        store.activeServerID = "srv1"
        await store.resolveConnection()
        XCTAssertFalse(store.offline)
    }

    func testLocalFileWins() async {
        await goOnline()
        let local = URL(fileURLWithPath: "/tmp/m1.mp4")
        downloads.localURLs["m1"] = local

        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.method, .localFile)
        XCTAssertEqual(resolved?.url, local)
        XCTAssertTrue(api.audioStreamIndexes.isEmpty, "no PlaybackInfo call for a local file")
    }

    // MARK: Versions (2D / 3D)

    private let twoD = MediaSourceInfo(id: "m1", name: "2D", container: "mp4", supportsDirectPlay: true)
    private let threeD = MediaSourceInfo(id: "src-3d", name: "3D", container: "mp4", supportsDirectPlay: true)

    func testNoChoicePlaysThePrimaryVersion() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(mediaSources: [twoD, threeD])
        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.mediaSourceID, "m1")
        XCTAssertEqual(api.mediaSourceIDs.last ?? "x", nil)
    }

    func testTheChosenVersionIsRequestedAndPlayed() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(mediaSources: [twoD, threeD])
        store.setPreferredVersion("src-3d", for: movie)
        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.mediaSourceID, "src-3d")
        XCTAssertEqual(api.mediaSourceIDs.last ?? nil, "src-3d")
    }

    /// The server was updated and re-issued the 3D id: the stored choice is
    /// dead, the server answers it with no sources, and Play must still work —
    /// on the default version, with the dead choice forgotten.
    func testAChoiceThatNoLongerExistsPlaysThePrimaryAndIsForgotten() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(mediaSources: [twoD, threeD])
        store.setPreferredVersion("deleted-version", for: movie)
        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.mediaSourceID, "m1")
        XCTAssertNil(store.preferredMediaSourceID(for: movie), "a dead choice must not be kept")
        XCTAssertEqual(api.mediaSourceIDs.map { $0 ?? "-" }, ["deleted-version", "-"], "asked for the choice, then for the default")
    }

    func testASavedTwoDDoesNotPlayWhenThreeDIsChosen() async {
        await goOnline()
        downloads.localURLs["m1"] = URL(fileURLWithPath: "/tmp/m1.mp4")
        downloads.records["m1"] = DownloadRecord(itemID: "m1", phase: .done, item: movie)
        api.playbackInfoResult = PlaybackInfoResponse(mediaSources: [twoD, threeD])
        store.setPreferredVersion("src-3d", for: movie)

        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertNotEqual(resolved?.method, .localFile)
        XCTAssertEqual(resolved?.mediaSourceID, "src-3d")
        XCTAssertNil(store.playableLocalURL(for: movie))
    }

    func testASavedThreeDPlaysWhenThreeDIsChosen() async {
        await goOnline()
        let local = URL(fileURLWithPath: "/tmp/m1-3d.mp4")
        downloads.localURLs["m1"] = local
        downloads.records["m1"] = DownloadRecord(itemID: "m1", phase: .done, item: movie, mediaSourceID: "src-3d")
        store.setPreferredVersion("src-3d", for: movie)
        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.method, .localFile)
        XCTAssertEqual(resolved?.url, local)
    }

    func testOfflineThePlayableSavedCopyIsUsedWhateverVersionItIs() async {
        await goOnline()
        downloads.localURLs["m1"] = URL(fileURLWithPath: "/tmp/m1.mp4")
        downloads.records["m1"] = DownloadRecord(itemID: "m1", phase: .done, item: movie)
        store.setPreferredVersion("src-3d", for: movie)
        store.networkAvailable = false
        XCTAssertEqual(store.playableLocalURL(for: movie), URL(fileURLWithPath: "/tmp/m1.mp4"))
    }

    func testTheChoiceIsRememberedPerProfile() async {
        store.setPreferredVersion("src-3d", for: movie)
        XCTAssertEqual(store.preferredMediaSourceID(for: movie), "src-3d")
        store.setPreferredVersion(nil, for: movie)
        XCTAssertNil(store.preferredMediaSourceID(for: movie))
    }

    func testDirectPlayUsesStaticStreamURL() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(id: "src-1", container: "mp4", supportsDirectPlay: true)],
            playSessionId: "ps-1"
        )

        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.method, .directPlay)
        XCTAssertEqual(resolved?.url.path, "/Videos/m1/stream.mp4")
        XCTAssertEqual(resolved?.playSessionID, "ps-1")
        XCTAssertEqual(resolved?.mediaSourceID, "src-1")
    }

    func testOwnDeviceResolveSendsNoCustomProfile() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(id: "src-1", container: "mp4", supportsDirectPlay: true)]
        )

        _ = await store.resolvePlayback(for: movie)
        XCTAssertEqual(api.profiles.count, 1)
        XCTAssertNil(api.profiles[0] ?? nil, "nil means the client's own full device profile")
    }

    /// The fallback after AVPlayer rejected a direct-played file: the server
    /// must be asked with direct play removed, and a download must not win.
    func testServerStreamOnlyAsksWithoutDirectPlayAndSkipsLocalFile() async throws {
        await goOnline()
        downloads.localURLs["m1"] = URL(fileURLWithPath: "/tmp/m1.mp4")
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(
                id: "src-1",
                container: "mp4",
                supportsDirectPlay: false,
                transcodingUrl: "/videos/m1/master.m3u8?PlaySessionId=ps-2"
            )],
            playSessionId: "ps-2"
        )

        let resolved = try await store.resolvePlaybackDetailed(for: movie, serverStreamOnly: true)
        let sent = try XCTUnwrap(api.profiles.first ?? nil)
        XCTAssertTrue(sent.directPlayProfiles.isEmpty)
        XCTAssertFalse(sent.transcodingProfiles.isEmpty)
        XCTAssertNotEqual(resolved.method, .directPlay)
        XCTAssertNotEqual(resolved.method, .localFile)
    }

    /// The step-down after repeated stalls: the cap goes out in the device
    /// profile, keeps direct play, and can never exceed the quality setting.
    func testBitrateCapIsSentAndNeverRaisesTheSetting() async throws {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(id: "src-1", container: "mp4", supportsDirectPlay: true)]
        )

        _ = try await store.resolvePlaybackDetailed(for: movie, maxBitrate: 20_000_000)
        let capped = try XCTUnwrap(api.profiles.last ?? nil)
        XCTAssertEqual(capped.maxStreamingBitrate, 20_000_000)
        XCTAssertFalse(capped.directPlayProfiles.isEmpty)

        store.settings.streamQuality = .standard
        _ = try await store.resolvePlaybackDetailed(for: movie, maxBitrate: 20_000_000)
        XCTAssertNil(api.profiles.last ?? nil, "a cap above the setting changes nothing")
    }

    func testBitrateLadderStepsDownAndStopsAtTheBottom() {
        XCTAssertEqual(BitrateLadder.stepDown(from: StreamQuality.auto.maxBitrate), 40_000_000)
        XCTAssertEqual(BitrateLadder.stepDown(from: 40_000_000), 20_000_000)
        XCTAssertEqual(BitrateLadder.stepDown(from: StreamQuality.high.maxBitrate), 10_000_000)
        XCTAssertNil(BitrateLadder.stepDown(from: 4_000_000))
    }

    func testDirectStreamUsesTranscodingUrlAndCarriesAudioTracks() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(
                id: "src-1",
                container: "mkv",
                supportsDirectPlay: false,
                supportsDirectStream: true,
                transcodingUrl: "/videos/m1/master.m3u8?DeviceId=d&api_key=k",
                transcodeReasons: ["ContainerNotSupported"],
                mediaStreams: [
                    .init(type: "Video", codec: "hevc", index: 0),
                    .init(type: "Audio", codec: "eac3", index: 1, displayTitle: "English", isDefault: true),
                    .init(type: "Audio", codec: "ac3", index: 2, displayTitle: "Français"),
                ]
            )],
            playSessionId: "ps-2"
        )

        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.method, .directStream)
        XCTAssertEqual(
            resolved?.url.absoluteString,
            "http://192.168.1.42:8096/videos/m1/master.m3u8?DeviceId=d&api_key=k"
        )
        XCTAssertEqual(resolved?.audioTracks.map(\.index), [1, 2])
        XCTAssertEqual(resolved?.playSessionID, "ps-2")
    }

    func testTranscodeWhenVideoMustReencode() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(
                id: "src-1",
                container: "mkv",
                supportsDirectPlay: false,
                supportsDirectStream: false,
                transcodingUrl: "/videos/m1/master.m3u8",
                transcodeReasons: ["VideoCodecNotSupported"],
                mediaStreams: [.init(type: "Video", codec: "vc1", index: 0)]
            )]
        )

        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertEqual(resolved?.method, .transcode)
        XCTAssertEqual(resolved?.url.path, "/videos/m1/master.m3u8")
    }

    func testAudioStreamIndexReRequestSkipsLocalFileAndRoundTrips() async {
        await goOnline()
        downloads.localURLs["m1"] = URL(fileURLWithPath: "/tmp/m1.mp4")
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(
                id: "src-1",
                container: "mkv",
                transcodingUrl: "/videos/m1/master.m3u8?AudioStreamIndex=2",
                transcodeReasons: ["ContainerNotSupported"],
                mediaStreams: [
                    .init(type: "Video", codec: "h264", index: 0),
                    .init(type: "Audio", codec: "aac", index: 1),
                    .init(type: "Audio", codec: "aac", index: 2),
                ]
            )]
        )

        let resolved = await store.resolvePlayback(for: movie, audioStreamIndex: 2)
        XCTAssertEqual(api.audioStreamIndexes, [2], "the index is forwarded to PlaybackInfo")
        XCTAssertEqual(resolved?.method, .directStream)
        XCTAssertEqual(resolved?.selectedAudioStreamIndex, 2)
    }

    func testSubtitleStreamIndexReRequestSkipsLocalFileAndRoundTrips() async {
        await goOnline()
        downloads.localURLs["m1"] = URL(fileURLWithPath: "/tmp/m1.mp4")
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(
                id: "src-1",
                container: "mkv",
                transcodingUrl: "/videos/m1/master.m3u8?SubtitleStreamIndex=3",
                transcodeReasons: ["ContainerNotSupported"],
                mediaStreams: [
                    .init(type: "Video", codec: "h264", index: 0),
                    .init(type: "Audio", codec: "aac", index: 1),
                    .init(type: "Subtitle", codec: "subrip", index: 3,
                          displayTitle: "English (SRT)", isExternal: true),
                    .init(type: "Subtitle", codec: "pgssub", index: 4,
                          displayTitle: "English (PGS)"),
                ]
            )]
        )

        let resolved = await store.resolvePlayback(for: movie, subtitleStreamIndex: 3)
        XCTAssertEqual(api.subtitleStreamIndexes, [3], "the index is forwarded to PlaybackInfo")
        XCTAssertEqual(resolved?.method, .directStream, "subtitle selection rides the HLS path")
        XCTAssertEqual(resolved?.selectedSubtitleStreamIndex, 3)
        XCTAssertEqual(resolved?.subtitleTracks.map(\.index), [3, 4])
    }

    func testAudioSwitchPreservesNoSubtitleAndCarriesSubtitleTracks() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(
            mediaSources: [MediaSourceInfo(
                id: "src-1",
                container: "mkv",
                transcodingUrl: "/videos/m1/master.m3u8",
                transcodeReasons: ["ContainerNotSupported"],
                mediaStreams: [
                    .init(type: "Video", codec: "hevc", index: 0),
                    .init(type: "Audio", codec: "aac", index: 1),
                    .init(type: "Subtitle", codec: "subrip", index: 2, isExternal: true),
                ]
            )]
        )
        let resolved = await store.resolvePlayback(for: movie, audioStreamIndex: 1)
        XCTAssertEqual(api.audioStreamIndexes, [1])
        XCTAssertEqual(api.subtitleStreamIndexes, [nil])
        XCTAssertNil(resolved?.selectedSubtitleStreamIndex)
        XCTAssertEqual(resolved?.subtitleTracks.map(\.index), [2])
    }

    func testPlaybackExtrasCollectChaptersSegmentsTrickplay() async {
        await goOnline()
        api.fullItemResult = MediaItem(
            id: "m1",
            name: "Movie",
            type: .movie,
            chapters: [
                ChapterInfo(name: "One", startPositionTicks: 0),
                ChapterInfo(name: "Two", startPositionTicks: JellyfinTicks.ticks(fromSeconds: 300)),
            ],
            trickplay: ["src-1": ["320": TrickplayInfo(
                width: 320, height: 180, tileWidth: 10, tileHeight: 10,
                thumbnailCount: 60, interval: 10_000
            )]]
        )
        api.mediaSegmentsResult = [MediaSegment(
            id: "intro",
            type: .intro,
            startTicks: 0,
            endTicks: JellyfinTicks.ticks(fromSeconds: 30)
        )]

        let extras = await store.playbackExtras(for: movie, mediaSourceID: "src-1")
        XCTAssertEqual(extras.chapters.map(\.name), ["One", "Two"])
        XCTAssertEqual(extras.segments.map(\.id), ["intro"])
        XCTAssertEqual(extras.trickplay?.width, 320)
    }

    func testPlaybackExtrasDegradeToEmptyOnServerErrors() async {
        await goOnline()
        api.fullItemResult = nil // item(id:) throws
        api.mediaSegmentsResult = []
        let extras = await store.playbackExtras(for: movie, mediaSourceID: nil)
        XCTAssertTrue(extras.chapters.isEmpty)
        XCTAssertTrue(extras.segments.isEmpty)
        XCTAssertNil(extras.trickplay)
    }

    func testOfflineWithoutDownloadResolvesNil() async {
        XCTAssertTrue(store.offline)
        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertNil(resolved)
    }

    func testEmptyMediaSourcesResolvesNil() async {
        await goOnline()
        api.playbackInfoResult = PlaybackInfoResponse(mediaSources: [])
        let resolved = await store.resolvePlayback(for: movie)
        XCTAssertNil(resolved)
    }
}
