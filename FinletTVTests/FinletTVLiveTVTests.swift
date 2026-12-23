import XCTest
@testable import FinletTV

// MARK: - Stub

class FinletTVLiveTVStubAPI: LiveTVAPI {
    private let lock = NSLock()
    var channels: [LiveTVChannel] = []
    var programs: [LiveTVProgram] = []
    var tuneError: Error?
    private(set) var channelCalls = 0
    private(set) var programCalls: [(ids: [String], from: Date, to: Date)] = []
    private(set) var tuned: [String] = []
    private(set) var reports: [(LiveTVPlaybackEvent, String)] = []

    func liveTVChannels() async throws -> [LiveTVChannel] {
        lock.withLock { channelCalls += 1 }
        return channels
    }

    func liveTVPrograms(channelIDs: [String], from: Date, to: Date) async throws -> [LiveTVProgram] {
        lock.withLock { programCalls.append((channelIDs, from, to)) }
        return programs.filter { channelIDs.contains($0.channelID) && $0.end > from && $0.start < to }
    }

    func tuneLiveTVChannel(channelID: String) async throws -> LiveTVPlaybackPlan {
        lock.withLock { tuned.append(channelID) }
        if let tuneError { throw tuneError }
        return LiveTVPlaybackPlan(
            channelID: channelID,
            url: URL(string: "http://127.0.0.1:9/\(channelID).m3u8")!,
            liveStreamID: "ls-\(channelID)",
            playSessionID: "ps-\(channelID)",
            playMethod: "Transcode"
        )
    }

    func reportLiveTVPlayback(_ event: LiveTVPlaybackEvent, plan: LiveTVPlaybackPlan) async {
        lock.withLock { reports.append((event, plan.channelID)) }
    }

    func liveTVImageURL(itemID: String, tag: String?, maxWidth: Int) -> URL? { nil }

    var stoppedChannels: [String] {
        lock.withLock { reports.filter { $0.0 == .stopped }.map(\.1) }
    }
}

private let t0 = Date(timeIntervalSinceReferenceDate: 800_001_000) // on a half hour (1800 × 444_445)

private func program(
    _ id: String, channel: String, startMinutes: Double, minutes: Double, name: String? = nil
) -> LiveTVProgram {
    LiveTVProgram(
        id: id,
        channelID: channel,
        name: name ?? id,
        start: t0 + startMinutes * 60,
        end: t0 + (startMinutes + minutes) * 60
    )
}

// MARK: - Kid gate (identity, not visibleItems)

@MainActor
final class FinletTVLiveTVGateTests: XCTestCase {
    private var harness: FinletTVStoreHarness!

    override func setUp() async throws { harness = FinletTVStoreHarness() }
    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    private let channel = MediaItem(id: "chan-1", name: "Harbor News", type: .tvChannel)
    private let programme = MediaItem(id: "prog-1", name: "Late Movie", type: .program)
    private let liveProgramme = MediaItem(id: "prog-2", name: "Late Show", type: .liveTvProgram)
    private let recording = MediaItem(id: "rec-1", name: "Recorded", type: .recording)

    func testKidNeverSeesLiveTVItemsEvenUnrated() {
        let h = harness!
        h.goOnline()
        h.enterKid(rating: .pg)
        let movie = finletTVMovie("m1", rating: "G")
        let visible = h.store.visibleItems([channel, programme, liveProgramme, recording, movie])
        XCTAssertEqual(visible.map(\.id), ["m1"])
        XCTAssertTrue(h.store.isBlocked(channel))
    }

    func testKidIsBlockedFromLiveTVWithTheRatingLimitOff() {
        let h = harness!
        h.goOnline()
        h.enterKid()
        h.store.settings.ratingLimitOn = false
        XCTAssertTrue(h.store.isBlocked(channel))
        XCTAssertTrue(h.store.isBlocked(programme))
        XCTAssertFalse(h.store.isBlocked(finletTVMovie("m1", rating: "R")), "rating limit off still lets films through")
    }

    func testGrownUpSeesLiveTVItems() {
        let h = harness!
        h.goOnline()
        h.enterGrownUp()
        XCTAssertEqual(h.store.visibleItems([channel, programme]).count, 2)
    }

    func testNoProfileBlocksLiveTV() {
        let h = harness!
        h.goOnline()
        h.store.profile = nil
        XCTAssertTrue(h.store.isBlocked(channel))
    }

    func testTabOnlyForAGrownUpOnAServerWithLiveTV() {
        let liveView = MediaItem(id: "v-live", name: "Live TV", type: .unknown, collectionType: "livetv")
        let movies = MediaItem(id: "v-mov", name: "Movies", type: .collectionFolder, collectionType: "movies")
        XCTAssertTrue(LiveTVPolicy.isAvailable(views: [movies, liveView], profileIsGrownUp: true))
        XCTAssertFalse(LiveTVPolicy.isAvailable(views: [movies, liveView], profileIsGrownUp: false))
        XCTAssertFalse(LiveTVPolicy.isAvailable(views: [movies], profileIsGrownUp: true))
    }

    func testKidDeepLinkToAChannelIsRefused() async {
        let h = harness!
        h.goOnline()
        h.enterKid()
        h.api.itemByID["chan-1"] = channel
        h.api.itemByID["prog-1"] = programme

        await h.store.openDeepLink(URL(string: "finlet://item/chan-1")!)
        await h.store.openDeepLink(URL(string: "finlet://play/chan-1")!)
        await h.store.openDeepLink(URL(string: "finlet://item/prog-1")!)

        XCTAssertTrue(h.navigation.homePath.isEmpty)
        XCTAssertNil(h.store.playerTarget)
        XCTAssertNotNil(h.store.downloadError, "a refused link says why")
    }

    func testKidSelectionCanNeverRestOnLiveTV() {
        let h = harness!
        h.navigation.selection = .liveTV
        h.navigation.liveTVPath = [.detail(itemID: "x")]
        h.navigation.enforceLiveTVAvailability(false)
        XCTAssertEqual(h.navigation.selection, .home)
        XCTAssertTrue(h.navigation.liveTVPath.isEmpty)

        h.navigation.selection = .liveTV
        h.navigation.enforceLiveTVAvailability(true)
        XCTAssertEqual(h.navigation.selection, .liveTV)
    }

    func testProfileSwitchClearsTheLiveTVStack() {
        let h = harness!
        h.navigation.selection = .liveTV
        h.navigation.liveTVPath = [.detail(itemID: "x")]
        h.navigation.resetForNewSession()
        XCTAssertEqual(h.navigation.selection, .home)
        XCTAssertTrue(h.navigation.liveTVPath.isEmpty)
    }

    func testKidPlaybackRefusesToTune() async {
        let api = FinletTVLiveTVStubAPI()
        let playback = FinletLiveTVPlayback(api: api, isAllowed: { false })
        playback.tune(LiveTVChannel(id: "c1", name: "One"))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(playback.phase, .failed(.notAllowed))
        XCTAssertTrue(api.tuned.isEmpty)
    }

    func testLiveItemTypesDecode() throws {
        let json = #"[{"Id":"a","Name":"A","Type":"TvChannel"},{"Id":"b","Name":"B","Type":"Program"},{"Id":"c","Name":"C","Type":"LiveTvProgram"},{"Id":"d","Name":"D","Type":"Folder"}]"#
        let items = try JSONDecoder().decode([MediaItem].self, from: Data(json.utf8))
        XCTAssertEqual(items.map(\.type), [.tvChannel, .program, .liveTvProgram, .unknown])
    }

    func testStartTokenMapsToTheTab() {
        XCTAssertEqual(FinletTVLaunchHooks.tab(forStartToken: "livetv"), .liveTV)
        XCTAssertEqual(FinletTVTab.liveTV.title, "Live TV")
    }
}

// MARK: - Models and guide math

final class FinletTVLiveTVModelTests: XCTestCase {

    func testParsesJellyfinSevenDigitDates() {
        let date = LiveTVDate.parse("2026-11-08T21:00:00.0000000Z")
        XCTAssertNotNil(date)
        XCTAssertEqual(date, LiveTVDate.parse("2026-11-08T21:00:00Z"))
        XCTAssertEqual(date, LiveTVDate.parse("2026-11-08T21:00:00"))
        XCTAssertNil(LiveTVDate.parse(""))
        XCTAssertNil(LiveTVDate.parse(nil))
    }

    func testChannelDecodeAndGuideOrder() throws {
        let json = #"""
        {"Items":[
          {"Id":"a","Name":"KUCW","ChannelNumber":"4.30","ImageTags":{"Primary":"t1"},"ImageBlurHashes":{"Primary":{"t1":"hash"}}},
          {"Id":"b","Name":"Rewind","ChannelNumber":"4.3"},
          {"Id":"c","Name":"Harbor 2","Number":"2.1"},
          {"Id":"d","Name":"Fave","ChannelNumber":"9.1","UserData":{"IsFavorite":true}},
          {"Id":"e","Name":"NoNumber"}
        ]}
        """#
        let page = try JSONDecoder().decode(LiveTVItemsPage<LiveTVChannel>.self, from: Data(json.utf8))
        XCTAssertEqual(page.items.first?.imageTag, "t1")
        XCTAssertEqual(page.items.first?.imageBlurHash, "hash")
        XCTAssertEqual(page.items[2].number, "2.1")
        let ordered = LiveTVChannel.guideOrder(page.items).map(\.id)
        XCTAssertEqual(ordered, ["d", "c", "b", "a", "e"], "favourite first, then 2.1, 4.3, 4.30, then unnumbered")
    }

    func testProgramDecodeSkipsMalformedEntries() throws {
        let json = #"""
        {"Items":[
          {"Id":"p1","ChannelId":"c","Name":"Game","StartDate":"2026-11-08T18:00:00.0000000Z","EndDate":"2026-11-08T21:00:00.0000000Z","IsLive":true,"Genres":["Sports"],"EpisodeTitle":"A at B"},
          {"Id":"p2","ChannelId":"c","Name":"Broken"},
          {"Id":"p3","ChannelId":"c","Name":"Premiere","StartDate":"2026-11-08T21:00:00Z","EndDate":"2026-11-08T22:00:00Z","IsPremiere":true}
        ]}
        """#
        let page = try JSONDecoder().decode(LiveTVItemsPage<LiveTVProgram>.self, from: Data(json.utf8))
        XCTAssertEqual(page.items.map(\.id), ["p1", "p3"])
        XCTAssertEqual(page.items[0].badge, "Live")
        XCTAssertEqual(page.items[0].duration, 3 * 3600)
        XCTAssertEqual(page.items[0].episodeTitle, "A at B")
        XCTAssertEqual(page.items[1].badge, "New")
    }

    func testNowNextAndProgress() {
        let programs = [
            program("b", channel: "c", startMinutes: 30, minutes: 30),
            program("a", channel: "c", startMinutes: 0, minutes: 30),
            program("c", channel: "c", startMinutes: 60, minutes: 60),
        ]
        let at = t0 + 15 * 60
        let schedule = LiveTVSchedule.nowAndNext(programs, at: at)
        XCTAssertEqual(schedule.now?.id, "a")
        XCTAssertEqual(schedule.next?.id, "b")
        XCTAssertEqual(schedule.now?.progress(at: at) ?? 0, 0.5, accuracy: 0.001)

        let gap = LiveTVSchedule.nowAndNext([program("c", channel: "c", startMinutes: 60, minutes: 60)], at: at)
        XCTAssertNil(gap.now)
        XCTAssertEqual(gap.next?.id, "c")
    }

    func testCellsClipFillGapsAndSpanTheWindow() {
        let programs = [
            program("early", channel: "c", startMinutes: -45, minutes: 60), // clipped at the left edge
            program("mid", channel: "c", startMinutes: 30, minutes: 30),    // gap 15–30
            program("late", channel: "c", startMinutes: 90, minutes: 120),  // clipped at the right
            program("zero", channel: "c", startMinutes: 70, minutes: 0),    // dropped
        ]
        let cells = LiveTVGuideLayout.cells(channelID: "c", programs: programs, from: t0, to: t0 + 120 * 60)
        XCTAssertEqual(cells.map { $0.program?.id ?? "gap" }, ["early", "gap", "mid", "gap", "late"])
        XCTAssertEqual(cells.first?.start, t0)
        XCTAssertEqual(cells.last?.end, t0 + 120 * 60)
        XCTAssertEqual(cells.reduce(0) { $0 + $1.duration }, 120 * 60, accuracy: 0.001)
        XCTAssertEqual(Set(cells.map(\.id)).count, cells.count, "ids are unique for ForEach")

        let empty = LiveTVGuideLayout.cells(channelID: "x", programs: [], from: t0, to: t0 + 3600)
        XCTAssertEqual(empty.count, 1)
        XCTAssertNil(empty[0].program)
    }

    func testTicksSlotsAndChunks() {
        XCTAssertEqual(LiveTVSchedule.slotStart(for: t0 + 29 * 60), t0)
        XCTAssertEqual(LiveTVSchedule.slotStart(for: t0 + 31 * 60), t0 + 30 * 60)
        XCTAssertEqual(LiveTVGuideLayout.ticks(from: t0 + 10 * 60, to: t0 + 95 * 60), [t0 + 1800, t0 + 3600, t0 + 5400])
        let chunks = LiveTVSchedule.chunks(Array(0..<137))
        XCTAssertEqual(chunks.map(\.count), [40, 40, 40, 17])
        XCTAssertTrue(LiveTVSchedule.chunks([Int]()).isEmpty)
    }

    func testMergeDedupesAndDropsEnded() {
        let a = program("a", channel: "c", startMinutes: -60, minutes: 30)
        let b = program("b", channel: "c", startMinutes: 0, minutes: 30)
        var b2 = b
        b2.name = "B updated"
        let c = program("c", channel: "c", startMinutes: 30, minutes: 30)
        let merged = LiveTVSchedule.merge([a, b], with: [b2, c], keepAfter: t0)
        XCTAssertEqual(merged.map(\.id), ["b", "c"])
        XCTAssertEqual(merged.first?.name, "B updated")
    }

    // MARK: Playback plan

    func testPlanUsesTheTranscodeURLUnderAProxyPath() throws {
        let info = LiveTVPlaybackInfo(
            mediaSources: [.init(
                id: "ms1",
                transcodingURL: "/videos/abc/master.m3u8?DeviceId=d&TranscodeReasons=VideoCodecNotSupported,AudioCodecNotSupported",
                liveStreamID: "ls1",
                mediaStreams: [.init(type: "Video", codec: "mpeg2video"), .init(type: "Audio", codec: "ac3"), .init(type: "Subtitle", codec: "cc")]
            )],
            playSessionID: "ps1"
        )
        let plan = try LiveTVPlaybackPlan.resolve(
            info, channelID: "abc", baseURL: URL(string: "https://host.example/jellyfin/")!, token: "tok"
        )
        XCTAssertEqual(plan.url.absoluteString, "https://host.example/jellyfin/videos/abc/master.m3u8?DeviceId=d&TranscodeReasons=VideoCodecNotSupported,AudioCodecNotSupported&ApiKey=tok")
        XCTAssertEqual(plan.playMethod, "Transcode")
        XCTAssertTrue(plan.isTranscoding)
        XCTAssertEqual(plan.liveStreamID, "ls1")
        XCTAssertEqual(plan.playSessionID, "ps1")
        XCTAssertEqual(plan.sourceCodecs, "mpeg2video/ac3")
    }

    func testPlanKeepsAServerTokenAndCallsARemuxDirectStream() throws {
        let info = LiveTVPlaybackInfo(mediaSources: [.init(
            transcodingURL: "/videos/abc/master.m3u8?ApiKey=server",
            transcodeReasons: ["ContainerNotSupported", "AudioCodecNotSupported"]
        )])
        let plan = try LiveTVPlaybackPlan.resolve(info, channelID: "abc", baseURL: URL(string: "http://h:8096")!, token: "tok")
        XCTAssertEqual(plan.url.absoluteString, "http://h:8096/videos/abc/master.m3u8?ApiKey=server")
        XCTAssertEqual(plan.playMethod, "DirectStream")
    }

    func testPlanPlaysAnHLSSourceDirectlyAndRefusesNothingPlayable() throws {
        let hls = LiveTVPlaybackInfo(mediaSources: [.init(path: "http://iptv.example/ch1/index.m3u8", supportsDirectPlay: true)])
        let plan = try LiveTVPlaybackPlan.resolve(hls, channelID: "c", baseURL: URL(string: "http://h")!, token: nil)
        XCTAssertEqual(plan.playMethod, "DirectPlay")
        XCTAssertEqual(plan.url.absoluteString, "http://iptv.example/ch1/index.m3u8")

        // A raw TS the server will neither hand over nor transcode.
        let ts = LiveTVPlaybackInfo(mediaSources: [.init(path: "http://h/LiveTv/LiveStreamFiles/x/stream.ts", supportsDirectPlay: false, supportsDirectStream: false)])
        XCTAssertThrowsError(try LiveTVPlaybackPlan.resolve(ts, channelID: "c", baseURL: URL(string: "http://h")!, token: nil)) {
            XCTAssertEqual($0 as? LiveTVTuneError, .noPlayableStream)
        }
        XCTAssertThrowsError(try LiveTVPlaybackPlan.resolve(.init(mediaSources: []), channelID: "c", baseURL: URL(string: "http://h")!, token: nil))
        XCTAssertThrowsError(try LiveTVPlaybackPlan.resolve(.init(mediaSources: [], errorCode: "NotAllowed"), channelID: "c", baseURL: URL(string: "http://h")!, token: nil)) {
            XCTAssertEqual($0 as? LiveTVTuneError, .notAllowed)
        }
    }

    /// What my server answers for an HDHomeRun channel with the VLC profile
    /// (probed 2026-11-11): direct play, `Path` on the server's own LAN IP.
    func testPlanPlaysTheTunersStreamDirectAgainstTheActiveBase() throws {
        let info = LiveTVPlaybackInfo(
            mediaSources: [.init(
                id: "native_b23",
                path: "http://192.168.1.50:8096/LiveTv/LiveStreamFiles/3b27/stream.ts",
                container: "ts",
                supportsDirectPlay: true,
                supportsDirectStream: true,
                liveStreamID: "e232_af99",
                mediaStreams: [.init(type: "Video", codec: "mpeg2video"), .init(type: "Audio", codec: "ac3")]
            )],
            playSessionID: "5a1f"
        )
        let plan = try LiveTVPlaybackPlan.resolve(
            info, channelID: "cda1", baseURL: URL(string: "https://host.example/jellyfin/")!, token: "tok"
        )
        XCTAssertEqual(
            plan.url.absoluteString,
            "https://host.example/jellyfin/Videos/cda1/stream.ts?static=true&MediaSourceId=native_b23&LiveStreamId=e232_af99&PlaySessionId=5a1f&ApiKey=tok"
        )
        XCTAssertEqual(plan.playMethod, "DirectStream")
        XCTAssertFalse(plan.isTranscoding)
        XCTAssertEqual(plan.liveStreamID, "e232_af99")
        XCTAssertEqual(plan.sourceCodecs, "mpeg2video/ac3")
    }

    func testDirectBeatsATranscodeWhenBothAreOffered() throws {
        let info = LiveTVPlaybackInfo(mediaSources: [.init(
            id: "ms", supportsDirectPlay: true, transcodingURL: "/videos/c/master.m3u8?x=1", liveStreamID: "ls"
        )])
        let plan = try LiveTVPlaybackPlan.resolve(info, channelID: "c", baseURL: URL(string: "http://h:8096")!, token: nil)
        XCTAssertEqual(plan.url.absoluteString, "http://h:8096/Videos/c/stream.ts?static=true&MediaSourceId=ms&LiveStreamId=ls")
    }

    func testLiveProfileOffersTheBroadcastTransportStream() throws {
        let profile = DeviceProfile.liveTV(maxStreamingBitrate: 40_000_000)
        let direct = try XCTUnwrap(profile.directPlayProfiles.first)
        XCTAssertTrue(direct.container.split(separator: ",").contains("ts"))
        XCTAssertTrue(direct.videoCodec?.split(separator: ",").contains("mpeg2video") ?? false)
        XCTAssertTrue(direct.audioCodec?.split(separator: ",").contains("ac3") ?? false)
        XCTAssertEqual(profile.maxStreamingBitrate, 40_000_000)
        XCTAssertEqual(profile.transcodingProfiles.first?.protocolName, "hls")
    }

    func testChannelStepWrapsLikeACableBox() {
        let channels = ["a", "b", "c"].map { LiveTVChannel(id: $0, name: $0.uppercased()) }
        XCTAssertEqual(FinletLiveTVChannelStep.channel(from: "a", delta: 1, in: channels)?.id, "b")
        XCTAssertEqual(FinletLiveTVChannelStep.channel(from: "c", delta: 1, in: channels)?.id, "a")
        XCTAssertEqual(FinletLiveTVChannelStep.channel(from: "a", delta: -1, in: channels)?.id, "c")
        XCTAssertEqual(FinletLiveTVChannelStep.channel(from: "gone", delta: 1, in: channels)?.id, "a")
        XCTAssertNil(FinletLiveTVChannelStep.channel(from: "a", delta: 1, in: [channels[0]]))
        XCTAssertNil(FinletLiveTVChannelStep.channel(from: "a", delta: 1, in: []))
    }

    func testTuneErrorMapping() {
        XCTAssertEqual(LiveTVTuneError.from(JellyfinError.http(500)), .tunerUnavailable)
        XCTAssertEqual(LiveTVTuneError.from(JellyfinError.http(409)), .tunerUnavailable)
        XCTAssertEqual(LiveTVTuneError.from(JellyfinError.http(403)), .notAllowed)
        XCTAssertEqual(LiveTVTuneError.from(URLError(.timedOut)), .network)
        XCTAssertTrue(LiveTVTuneError.tunerUnavailable.message.contains("tuners"))
    }
}

// MARK: - Guide cache and playback engine

@MainActor
final class FinletLiveTVGuideModelTests: XCTestCase {

    private func stub() -> FinletTVLiveTVStubAPI {
        let api = FinletTVLiveTVStubAPI()
        api.channels = (1...90).map { LiveTVChannel(id: "c\($0)", name: "Ch \($0)", number: "\($0).1") }
        api.programs = api.channels.flatMap { channel in
            (0..<40).map { program("\(channel.id)-\($0)", channel: channel.id, startMinutes: Double($0) * 30, minutes: 30) }
        }
        return api
    }

    func testLoadsChannelsThenTheFirstPageInConcurrentChunks() async {
        let api = stub()
        let model = FinletLiveTVGuideModel(clock: { t0 + 10 * 60 })
        await model.load(api: api, sessionKey: "s|u")

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.channels.count, 90)
        XCTAssertEqual(api.channelCalls, 1)
        XCTAssertEqual(api.programCalls.count, 3, "90 channels in chunks of 40")
        XCTAssertEqual(model.windowStart, t0)
        XCTAssertEqual(model.loadedThrough, t0 + LiveTVSchedule.page)
        XCTAssertEqual(model.nowAndNext(for: "c1", at: t0 + 10 * 60).now?.id, "c1-0")
    }

    func testSecondVisitIsServedFromTheCache() async {
        let api = stub()
        let model = FinletLiveTVGuideModel(clock: { t0 + 10 * 60 })
        await model.load(api: api, sessionKey: "s|u")
        let calls = api.programCalls.count
        await model.load(api: api, sessionKey: "s|u")
        XCTAssertEqual(api.channelCalls, 1)
        XCTAssertEqual(api.programCalls.count, calls, "no refetch on revisit")
    }

    func testANewSessionStartsClean() async {
        let api = stub()
        let model = FinletLiveTVGuideModel(clock: { t0 })
        await model.load(api: api, sessionKey: "s|grownup")
        await model.load(api: api, sessionKey: "s|other")
        XCTAssertEqual(api.channelCalls, 2)
        XCTAssertEqual(model.sessionKey, "s|other")
    }

    func testPagesRightNearTheLoadedEdge() async {
        let api = stub()
        let model = FinletLiveTVGuideModel(clock: { t0 })
        await model.load(api: api, sessionKey: "k")
        let before = api.programCalls.count
        await model.extend(api: api)
        XCTAssertEqual(api.programCalls.count, before + 3)
        XCTAssertEqual(model.loadedThrough, t0 + 2 * LiveTVSchedule.page)
        XCTAssertEqual(api.programCalls.last?.from, t0 + LiveTVSchedule.page)
    }

    func testFailedChannelLoadShowsTryAgain() async {
        final class Failing: FinletTVLiveTVStubAPI {
            override func liveTVChannels() async throws -> [LiveTVChannel] { throw JellyfinError.http(500) }
        }
        let saved = FinletLiveTVGuideModel.channelRetryDelays
        FinletLiveTVGuideModel.channelRetryDelays = [0, 0.01, 0.01]
        defer { FinletLiveTVGuideModel.channelRetryDelays = saved }
        let api = Failing()
        let model = FinletLiveTVGuideModel(clock: { t0 })
        await model.load(api: api, sessionKey: "k")
        if case .failed = model.phase {} else { XCTFail("expected failed, got \(model.phase)") }
        XCTAssertEqual(api.channelCalls, 0, "the override skips the counter")
    }

    /// A cold launch can ask before the client has its user; the retry
    /// recovers instead of showing an error.
    func testChannelLoadRetriesBeforeFailing() async {
        final class FlakyOnce: FinletTVLiveTVStubAPI {
            var failed = false
            override func liveTVChannels() async throws -> [LiveTVChannel] {
                if !failed { failed = true; throw JellyfinError.notConnected }
                return try await super.liveTVChannels()
            }
        }
        let saved = FinletLiveTVGuideModel.channelRetryDelays
        FinletLiveTVGuideModel.channelRetryDelays = [0, 0.01, 0.01]
        defer { FinletLiveTVGuideModel.channelRetryDelays = saved }
        let api = FlakyOnce()
        api.channels = [LiveTVChannel(id: "c1", name: "Ch 1", number: "1.1")]
        let model = FinletLiveTVGuideModel(clock: { t0 })
        await model.load(api: api, sessionKey: "k")
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertFalse(model.channels.isEmpty)
        XCTAssertEqual(api.channelCalls, 1, "one failed try, one good one")
    }

    func testChannelChangeReleasesTheOldTunerFirst() async throws {
        let api = FinletTVLiveTVStubAPI()
        let playback = FinletLiveTVPlayback(api: api, isAllowed: { true })
        // Waits on the API calls, not on `plan`: the stub's stream URL is a
        // closed port, so VLC can fail a tune (and clear its plan) before a
        // poll sees it. That race made this test flaky under VLCKit 4.
        playback.tune(LiveTVChannel(id: "a", name: "A"))
        try await waitFor { api.tuned == ["a"] }
        playback.tune(LiveTVChannel(id: "b", name: "B"))
        try await waitFor { api.tuned == ["a", "b"] }
        XCTAssertEqual(api.stoppedChannels.first, "a", "the old tuner goes back first")
        playback.stop()
        try await waitFor { api.stoppedChannels == ["a", "b"] }
        XCTAssertEqual(playback.phase, .idle)
    }

    func testBusyTunerFailsWithAClearMessage() async throws {
        let api = FinletTVLiveTVStubAPI()
        api.tuneError = JellyfinError.http(500)
        let playback = FinletLiveTVPlayback(api: api, isAllowed: { true })
        playback.tune(LiveTVChannel(id: "busy", name: "Busy"))
        try await waitFor { if case .failed = playback.phase { return true } else { return false } }
        XCTAssertEqual(playback.phase, .failed(.tunerUnavailable))
        XCTAssertTrue(api.stoppedChannels.isEmpty, "nothing opened, nothing to release")
    }

    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3) async throws {
        let deadline = Date() + timeout
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
