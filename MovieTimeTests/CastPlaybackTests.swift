import XCTest
@testable import MovieTime

// MARK: - Chromecast device profile

/// Snapshot assertions on the encoded chromecast profile JSON — what the
/// server is told a cast device can play. Deliberately conservative: the
/// sender can't know the Chromecast generation, so this must stay at the
/// lowest common denominator (h264/aac, SDR, HLS/ts, VTT external subs).
final class ChromecastProfileTests: XCTestCase {

    private func encodedProfile(maxStreamingBitrate: Int = DeviceProfile.chromecastMaxBitrate) throws -> [String: Any] {
        let data = try JSONEncoder().encode(DeviceProfile.chromecast(maxStreamingBitrate: maxStreamingBitrate))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testTopLevelShape() throws {
        let json = try encodedProfile(maxStreamingBitrate: 7)
        XCTAssertEqual(json["Name"] as? String, "Finlet Chromecast")
        XCTAssertEqual(json["MaxStreamingBitrate"] as? Int, 7)
        XCTAssertNotNil(json["DirectPlayProfiles"])
        XCTAssertNotNil(json["TranscodingProfiles"])
        XCTAssertNotNil(json["CodecProfiles"])
        XCTAssertNotNil(json["SubtitleProfiles"])
    }

    func testDirectPlayIsDefaultReceiverSafe() throws {
        let json = try encodedProfile()
        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])

        let mp4 = try XCTUnwrap(direct.first { ($0["Container"] as? String) == "mp4" })
        XCTAssertEqual(mp4["Type"] as? String, "Video")
        XCTAssertEqual(mp4["VideoCodec"] as? String, "h264")
        XCTAssertEqual(mp4["AudioCodec"] as? String, "aac,mp3")

        let webm = try XCTUnwrap(direct.first { ($0["Container"] as? String) == "webm" })
        XCTAssertEqual(webm["VideoCodec"] as? String, "vp8")
        XCTAssertEqual(webm["AudioCodec"] as? String, "vorbis")

        // No hevc anywhere in direct play — first-gen sticks can't decode it.
        for profile in direct {
            XCTAssertFalse((profile["VideoCodec"] as? String ?? "").contains("hevc"))
        }
    }

    func testTranscodingIsHLSTsH264AacOnly() throws {
        let json = try encodedProfile()
        let transcoding = try XCTUnwrap(json["TranscodingProfiles"] as? [[String: Any]])
        XCTAssertEqual(transcoding.count, 1)

        let hls = transcoding[0]
        XCTAssertEqual(hls["Protocol"] as? String, "hls")
        XCTAssertEqual(hls["Container"] as? String, "ts")
        XCTAssertEqual(hls["Type"] as? String, "Video")
        XCTAssertEqual(hls["VideoCodec"] as? String, "h264")
        XCTAssertEqual(hls["AudioCodec"] as? String, "aac")
        XCTAssertEqual(hls["Context"] as? String, "Streaming")
        XCTAssertEqual(hls["BreakOnNonKeyFrames"] as? Bool, true)
        XCTAssertEqual(hls["MinSegments"] as? Int, 2)
    }

    func testH264IsBoundedAndSDROnly() throws {
        let json = try encodedProfile()
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        XCTAssertEqual(codecs.count, 1)

        let h264 = try XCTUnwrap(codecs.first { ($0["Codec"] as? String) == "h264" })
        let conditions = try XCTUnwrap(h264["Conditions"] as? [[String: Any]])
        let level = try XCTUnwrap(conditions.first { ($0["Property"] as? String) == "VideoLevel" })
        // 4.2 (1080p) — the floor every Chromecast generation decodes.
        XCTAssertEqual(level["Value"] as? String, "42")
        let range = try XCTUnwrap(conditions.first { ($0["Property"] as? String) == "VideoRangeType" })
        XCTAssertEqual(range["Value"] as? String, "SDR")
    }

    func testSubtitlesAreExternalVTTOnly() throws {
        // VTT/External is the ONLY declared method: the receiver side-loads
        // text tracks; declaring Encode would silently force burn-in
        // transcodes, and Hls/Embed tracks never reach GCKMediaTracks.
        let json = try encodedProfile()
        let subs = try XCTUnwrap(json["SubtitleProfiles"] as? [[String: Any]])
        let pairs = subs.map { "\($0["Format"] as? String ?? "")/\($0["Method"] as? String ?? "")" }
        XCTAssertEqual(pairs, ["vtt/External"])
    }

    func testProfileRoundTripsThroughCodable() throws {
        let profile = DeviceProfile.chromecast()
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded, profile)
    }
}

// MARK: - CastLoadPlan

/// The pure "what do we tell the receiver to play" logic — URL/MIME mapping,
/// metadata shape, and subtitle-track delivery URLs. SDK-free by design.
final class CastLoadPlanTests: XCTestCase {

    private let base = URL(string: "http://192.168.1.50:8096")!

    private func movie(id: String = "m1") -> MediaItem {
        MediaItem(
            id: id,
            name: "Big Movie",
            type: .movie,
            runTimeTicks: 90 * 60 * JellyfinTicks.perSecond
        )
    }

    private func episode() -> MediaItem {
        MediaItem(
            id: "e1",
            name: "The One With The TV",
            type: .episode,
            runTimeTicks: 22 * 60 * JellyfinTicks.perSecond,
            seriesId: "s1",
            seriesName: "Friendly Show",
            indexNumber: 4,
            parentIndexNumber: 2
        )
    }

    // MARK: Content type

    func testHLSTranscodeURLMapsToHLSContentType() {
        let url = URL(string: "http://h/videos/m1/master.m3u8?api_key=t")!
        XCTAssertEqual(CastLoadPlan.contentType(for: url), "application/x-mpegURL")
    }

    func testStaticMP4MapsToMP4ContentType() {
        let url = URL(string: "http://h/Videos/m1/stream.mp4?static=true&api_key=t")!
        XCTAssertEqual(CastLoadPlan.contentType(for: url), "video/mp4")
    }

    func testWebmMapsToWebmContentType() {
        let url = URL(string: "http://h/Videos/m1/stream.webm?static=true")!
        XCTAssertEqual(CastLoadPlan.contentType(for: url), "video/webm")
    }

    // MARK: Metadata

    func testMovieMetadata() {
        let resolution = ResolvedPlayback(
            url: URL(string: "http://h/Videos/m1/stream.mp4?static=true")!,
            method: .directPlay,
            mediaSourceID: "src1",
            playSessionID: "ps1"
        )
        let image = URL(string: "http://h/Items/m1/Images/Backdrop")!
        let plan = CastLoadPlan.make(
            item: movie(),
            resolution: resolution,
            serverBaseURL: base,
            apiKey: "token",
            imageURL: image,
            startPositionSeconds: 0
        )
        XCTAssertEqual(plan.kind, .movie)
        XCTAssertEqual(plan.title, "Big Movie")
        XCTAssertNil(plan.seriesName)
        XCTAssertNil(plan.seasonNumber)
        XCTAssertNil(plan.episodeNumber)
        XCTAssertEqual(plan.imageURL, image)
        XCTAssertEqual(plan.contentType, "video/mp4")
        XCTAssertEqual(plan.durationSeconds, 90 * 60, accuracy: 0.001)
        XCTAssertEqual(plan.playSessionID, "ps1")
        XCTAssertEqual(plan.mediaSourceID, "src1")
    }

    func testEpisodeMetadata() {
        let resolution = ResolvedPlayback(
            url: URL(string: "http://h/videos/e1/master.m3u8?PlaySessionId=ps2")!,
            method: .transcode,
            mediaSourceID: "src2",
            playSessionID: "ps2"
        )
        let plan = CastLoadPlan.make(
            item: episode(),
            resolution: resolution,
            serverBaseURL: base,
            apiKey: "token"
        )
        XCTAssertEqual(plan.kind, .tvEpisode)
        XCTAssertEqual(plan.title, "The One With The TV")
        XCTAssertEqual(plan.seriesName, "Friendly Show")
        XCTAssertEqual(plan.seasonNumber, 2)
        XCTAssertEqual(plan.episodeNumber, 4)
        XCTAssertEqual(plan.contentType, "application/x-mpegURL")
    }

    func testResumePositionPassesThrough() {
        let resolution = ResolvedPlayback(
            url: URL(string: "http://h/Videos/m1/stream.mp4")!,
            method: .directPlay
        )
        let plan = CastLoadPlan.make(
            item: movie(),
            resolution: resolution,
            serverBaseURL: base,
            apiKey: nil,
            startPositionSeconds: 421.5
        )
        XCTAssertEqual(plan.startPositionSeconds, 421.5)
    }

    // MARK: Subtitle tracks

    func testTextSubtitlesBecomeVTTTracksAndImageSubsAreDropped() throws {
        let resolution = ResolvedPlayback(
            url: URL(string: "http://h/Videos/m1/stream.mp4?static=true")!,
            method: .directPlay,
            mediaSourceID: "src1",
            subtitleTracks: [
                PlaybackSubtitleTrack(index: 2, displayName: "English", languageCode: "eng", isExternal: true),
                PlaybackSubtitleTrack(index: 3, displayName: "Signs (PGS)", isImageBased: true),
                PlaybackSubtitleTrack(index: 5, displayName: "Svenska", languageCode: "swe"),
            ]
        )
        let plan = CastLoadPlan.make(
            item: movie(),
            resolution: resolution,
            serverBaseURL: base,
            apiKey: "token"
        )
        XCTAssertEqual(plan.subtitles.count, 2)

        let english = try XCTUnwrap(plan.subtitles.first)
        // trackID = stream index + 1, always positive and source-unique.
        XCTAssertEqual(english.trackID, 3)
        XCTAssertEqual(english.name, "English")
        XCTAssertEqual(english.languageCode, "eng")
        XCTAssertEqual(
            english.url.absoluteString,
            "http://192.168.1.50:8096/Videos/m1/src1/Subtitles/2/0/Stream.vtt?ApiKey=token"
        )

        let swedish = plan.subtitles[1]
        XCTAssertEqual(swedish.trackID, 6)
        XCTAssertEqual(
            swedish.url.absoluteString,
            "http://192.168.1.50:8096/Videos/m1/src1/Subtitles/5/0/Stream.vtt?ApiKey=token"
        )
    }

    func testSubtitleURLFallsBackToItemIDWithoutMediaSource() throws {
        let url = try XCTUnwrap(CastLoadPlan.subtitleVTTURL(
            itemID: "m1",
            mediaSourceID: nil,
            streamIndex: 4,
            baseURL: base,
            apiKey: nil
        ))
        XCTAssertEqual(
            url.absoluteString,
            "http://192.168.1.50:8096/Videos/m1/m1/Subtitles/4/0/Stream.vtt"
        )
    }

    func testSubtitleURLSurvivesReverseProxyBasePath() throws {
        let proxied = URL(string: "https://media.example.com/jellyfin")!
        let url = try XCTUnwrap(CastLoadPlan.subtitleVTTURL(
            itemID: "m1",
            mediaSourceID: "src1",
            streamIndex: 2,
            baseURL: proxied,
            apiKey: "k"
        ))
        XCTAssertEqual(
            url.absoluteString,
            "https://media.example.com/jellyfin/Videos/m1/src1/Subtitles/2/0/Stream.vtt?ApiKey=k"
        )
    }

    func testNoServerBaseURLMeansNoSubtitleTracks() {
        let resolution = ResolvedPlayback(
            url: URL(string: "http://h/Videos/m1/stream.mp4")!,
            method: .directPlay,
            subtitleTracks: [
                PlaybackSubtitleTrack(index: 2, displayName: "English", isExternal: true),
            ]
        )
        let plan = CastLoadPlan.make(
            item: movie(),
            resolution: resolution,
            serverBaseURL: nil,
            apiKey: "token"
        )
        XCTAssertTrue(plan.subtitles.isEmpty)
    }
}
