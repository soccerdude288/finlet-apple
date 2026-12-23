import XCTest
@testable import MovieTime

/// Snapshot-ish assertions on the encoded DeviceProfile JSON — the contract
/// the Jellyfin server's playback decisions hinge on. If these change, the
/// direct-play/remux/transcode behavior of every library changes with them.
final class DeviceProfileTests: XCTestCase {

    private func encodedProfile(maxStreamingBitrate: Int = 120_000_000) throws -> [String: Any] {
        let data = try JSONEncoder().encode(DeviceProfile.movieTime(maxStreamingBitrate: maxStreamingBitrate))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testTopLevelShape() throws {
        let json = try encodedProfile(maxStreamingBitrate: 42)
        // Platform-aware: this suite runs on the iPad simulator.
        XCTAssertEqual(json["Name"] as? String, DeviceProfile.profileName)
        XCTAssertEqual(json["Name"] as? String, "Finlet iPad")
        XCTAssertEqual(json["MaxStreamingBitrate"] as? Int, 42)
        XCTAssertNotNil(json["DirectPlayProfiles"])
        XCTAssertNotNil(json["TranscodingProfiles"])
        XCTAssertNotNil(json["CodecProfiles"])
        XCTAssertNotNil(json["SubtitleProfiles"])
    }

    func testWithoutDirectPlayKeepsEverythingElse() {
        let full = DeviceProfile.movieTime(maxStreamingBitrate: 42)
        let stripped = full.withoutDirectPlay()
        XCTAssertTrue(stripped.directPlayProfiles.isEmpty)
        XCTAssertEqual(stripped.transcodingProfiles, full.transcodingProfiles)
        XCTAssertEqual(stripped.codecProfiles, full.codecProfiles)
        XCTAssertEqual(stripped.subtitleProfiles, full.subtitleProfiles)
        XCTAssertEqual(stripped.maxStreamingBitrate, 42)
    }

    func testDirectPlayProfilesCoverAVPlayerContainers() throws {
        let json = try encodedProfile()
        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])

        let mp4 = try XCTUnwrap(direct.first { ($0["Container"] as? String) == "mp4,m4v,mov" })
        XCTAssertEqual(mp4["Type"] as? String, "Video")
        XCTAssertEqual(mp4["VideoCodec"] as? String, "h264,hevc")
        XCTAssertEqual(mp4["AudioCodec"] as? String, "aac,ac3,eac3,alac,flac")

        // AVPlayer can't open a progressive MPEG-TS file; .ts sources remux.
        XCTAssertNil(direct.first { ($0["Container"] as? String) == "ts" })
        XCTAssertEqual(direct.count, 1)
    }

    func testTranscodingProfilesAllowVideoCopyThrough() throws {
        let json = try encodedProfile()
        let transcoding = try XCTUnwrap(json["TranscodingProfiles"] as? [[String: Any]])
        XCTAssertEqual(transcoding.count, 2)

        // First match wins server-side: the fMP4 HLS profile that lets the
        // server COPY hevc/h264 video (the remux tier) must come first.
        let fmp4 = transcoding[0]
        XCTAssertEqual(fmp4["Protocol"] as? String, "hls")
        XCTAssertEqual(fmp4["Container"] as? String, "mp4")
        XCTAssertEqual(fmp4["Type"] as? String, "Video")
        XCTAssertEqual(fmp4["VideoCodec"] as? String, "hevc,h264")
        XCTAssertEqual(fmp4["AudioCodec"] as? String, "aac,ac3,eac3")
        XCTAssertEqual(fmp4["Context"] as? String, "Streaming")
        XCTAssertEqual(fmp4["BreakOnNonKeyFrames"] as? Bool, true)
        XCTAssertEqual(fmp4["MinSegments"] as? Int, 2)
        XCTAssertEqual(fmp4["MaxAudioChannels"] as? String, "6")

        // TS/h264 fallback second.
        let ts = transcoding[1]
        XCTAssertEqual(ts["Protocol"] as? String, "hls")
        XCTAssertEqual(ts["Container"] as? String, "ts")
        XCTAssertEqual(ts["VideoCodec"] as? String, "h264")
        XCTAssertEqual(ts["BreakOnNonKeyFrames"] as? Bool, true)
    }

    func testCodecProfilesBoundHardwareDecoding() throws {
        let json = try encodedProfile()
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])

        let hevc = try XCTUnwrap(codecs.first { ($0["Codec"] as? String) == "hevc" })
        XCTAssertEqual(hevc["Type"] as? String, "Video")
        let hevcConditions = try XCTUnwrap(hevc["Conditions"] as? [[String: Any]])
        let hevcProfile = try XCTUnwrap(
            hevcConditions.first { ($0["Property"] as? String) == "VideoProfile" }
        )
        XCTAssertEqual(hevcProfile["Condition"] as? String, "EqualsAny")
        XCTAssertEqual(hevcProfile["Value"] as? String, "main|main 10")
        // hev1-tagged HEVC must be remuxed (retagged hvc1), not direct-played.
        let tag = try XCTUnwrap(hevcConditions.first { ($0["Property"] as? String) == "VideoCodecTag" })
        XCTAssertEqual(tag["Condition"] as? String, "EqualsAny")
        XCTAssertEqual(tag["Value"] as? String, "hvc1|dvh1")
        XCTAssertEqual(hevcProfile["IsRequired"] as? Bool, false)
        let hevcLevel = try XCTUnwrap(
            hevcConditions.first { ($0["Property"] as? String) == "VideoLevel" }
        )
        XCTAssertEqual(hevcLevel["Condition"] as? String, "LessThanEqual")
        XCTAssertEqual(hevcLevel["Value"] as? String, "153")

        let h264 = try XCTUnwrap(codecs.first { ($0["Codec"] as? String) == "h264" })
        let h264Conditions = try XCTUnwrap(h264["Conditions"] as? [[String: Any]])
        let h264Level = try XCTUnwrap(
            h264Conditions.first { ($0["Property"] as? String) == "VideoLevel" }
        )
        XCTAssertEqual(h264Level["Value"] as? String, "52")
    }

    // MARK: HDR

    func testHEVCDeclaresHDRVideoRangeTypes() throws {
        let json = try encodedProfile()
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        let hevc = try XCTUnwrap(codecs.first { ($0["Codec"] as? String) == "hevc" })
        let conditions = try XCTUnwrap(hevc["Conditions"] as? [[String: Any]])
        let range = try XCTUnwrap(
            conditions.first { ($0["Property"] as? String) == "VideoRangeType" }
        )
        XCTAssertEqual(range["Condition"] as? String, "EqualsAny")
        let declared = Set((range["Value"] as? String ?? "").split(separator: "|").map(String.init))
        // HDR10 + HLG play (and copy through) untouched; DV always needs a
        // base layer the device renders without Dolby's RPU (profile 8 et
        // al.); HDR10+ degrades to plain HDR10 in AVPlayer.
        XCTAssertEqual(declared, [
            "SDR", "HDR10", "HDR10Plus", "HLG",
            "DOVIWithHDR10", "DOVIWithHLG", "DOVIWithSDR",
        ])
        // Bare profile-5 Dolby Vision must NOT be declared — the server has
        // to handle it (tone-map / convert) rather than send it raw.
        XCTAssertFalse(declared.contains("DOVI"))
    }

    func testH264IsSDROnly() throws {
        let json = try encodedProfile()
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        let h264 = try XCTUnwrap(codecs.first { ($0["Codec"] as? String) == "h264" })
        let conditions = try XCTUnwrap(h264["Conditions"] as? [[String: Any]])
        let range = try XCTUnwrap(
            conditions.first { ($0["Property"] as? String) == "VideoRangeType" }
        )
        XCTAssertEqual(range["Value"] as? String, "SDR")
    }

    func testTranscodeFallbackPrefersHEVCMain10OverH264() throws {
        let json = try encodedProfile()
        let transcoding = try XCTUnwrap(json["TranscodingProfiles"] as? [[String: Any]])

        // First (winning) profile: fMP4 HLS with hevc listed BEFORE h264, so
        // a forced re-encode produces HEVC (main10 allowed by CodecProfiles,
        // HDR preserved) instead of washed-out h264 SDR.
        let first = try XCTUnwrap(transcoding.first)
        let videoCodecs = (first["VideoCodec"] as? String ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(videoCodecs.first, "hevc")
        XCTAssertTrue(videoCodecs.contains("h264"))

        // h264-only TS remains the very last resort.
        let last = try XCTUnwrap(transcoding.last)
        XCTAssertEqual(last["VideoCodec"] as? String, "h264")
    }

    func testSubtitleProfiles() throws {
        let json = try encodedProfile()
        let subs = try XCTUnwrap(json["SubtitleProfiles"] as? [[String: Any]])
        let pairs = Set(subs.map { "\($0["Format"] as? String ?? "")/\($0["Method"] as? String ?? "")" })
        XCTAssertEqual(pairs, [
            "vtt/Hls", "vtt/External", "srt/External", "subrip/External",
            "mov_text/Embed", "pgssub/Encode",
        ])
    }

    func testPGSIsEncodeOnly() throws {
        // PGS must never be declared External/Embed — AVPlayer can't render
        // image subs, so burn-in (Encode) is the only correct method.
        let json = try encodedProfile()
        let subs = try XCTUnwrap(json["SubtitleProfiles"] as? [[String: Any]])
        let pgsMethods = subs
            .filter { ($0["Format"] as? String) == "pgssub" }
            .compactMap { $0["Method"] as? String }
        XCTAssertEqual(pgsMethods, ["Encode"])
    }

    func testProfileRoundTripsThroughCodable() throws {
        let profile = DeviceProfile.movieTime()
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(DeviceProfile.self, from: data)
        XCTAssertEqual(decoded, profile)
    }
}
