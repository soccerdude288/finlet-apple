import Foundation
import UIKit

// MARK: - DeviceProfile
// Sent with POST /Items/{id}/PlaybackInfo so the server knows what this
// device can play natively, and — just as important — what it may *remux*
// (copy the video stream into an HLS container, transcoding only the audio)
// instead of re-encoding the whole file.
//
// Tiers the profile expresses, best to worst:
//  1. Direct play — mp4/m4v/mov (and ts) files AVPlayer opens as-is.
//  2. Direct stream / remux — anything with h264/hevc video (e.g. MKV with
//     EAC3/TrueHD/DTS audio): the TranscodingProfiles list hevc+h264 as
//     allowed HLS video codecs, so the server copies the video stream and
//     only repackages/transcodes audio. Fast, full quality, light on CPU.
//  3. Full transcode — video codecs AVPlayer can't touch (vc1, mpeg2, av1
//     on older hardware…) get re-encoded by the server as a last resort.

public struct DeviceProfile: Codable, Equatable {
    public struct DirectPlayProfile: Codable, Equatable {
        public var container: String
        public var type: String
        public var videoCodec: String?
        public var audioCodec: String?

        enum CodingKeys: String, CodingKey {
            case container = "Container"
            case type = "Type"
            case videoCodec = "VideoCodec"
            case audioCodec = "AudioCodec"
        }

        public init(container: String, type: String, videoCodec: String? = nil, audioCodec: String? = nil) {
            self.container = container
            self.type = type
            self.videoCodec = videoCodec
            self.audioCodec = audioCodec
        }
    }

    public struct TranscodingProfile: Codable, Equatable {
        public var container: String
        public var type: String
        public var videoCodec: String
        public var audioCodec: String
        public var protocolName: String
        public var context: String
        public var maxAudioChannels: String?
        public var minSegments: Int?
        /// Lets the server start an HLS segment on a non-keyframe when the
        /// video stream is being copied — without it, remuxed seeks stall.
        public var breakOnNonKeyFrames: Bool?

        enum CodingKeys: String, CodingKey {
            case container = "Container"
            case type = "Type"
            case videoCodec = "VideoCodec"
            case audioCodec = "AudioCodec"
            case protocolName = "Protocol"
            case context = "Context"
            case maxAudioChannels = "MaxAudioChannels"
            case minSegments = "MinSegments"
            case breakOnNonKeyFrames = "BreakOnNonKeyFrames"
        }

        public init(
            container: String,
            type: String,
            videoCodec: String,
            audioCodec: String,
            protocolName: String,
            context: String,
            maxAudioChannels: String? = nil,
            minSegments: Int? = nil,
            breakOnNonKeyFrames: Bool? = nil
        ) {
            self.container = container
            self.type = type
            self.videoCodec = videoCodec
            self.audioCodec = audioCodec
            self.protocolName = protocolName
            self.context = context
            self.maxAudioChannels = maxAudioChannels
            self.minSegments = minSegments
            self.breakOnNonKeyFrames = breakOnNonKeyFrames
        }
    }

    public struct ProfileCondition: Codable, Equatable {
        public var condition: String
        public var property: String
        public var value: String
        public var isRequired: Bool

        enum CodingKeys: String, CodingKey {
            case condition = "Condition"
            case property = "Property"
            case value = "Value"
            case isRequired = "IsRequired"
        }

        public init(condition: String, property: String, value: String, isRequired: Bool = false) {
            self.condition = condition
            self.property = property
            self.value = value
            self.isRequired = isRequired
        }
    }

    public struct CodecProfile: Codable, Equatable {
        public var type: String
        public var codec: String
        public var conditions: [ProfileCondition]

        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case codec = "Codec"
            case conditions = "Conditions"
        }

        public init(type: String, codec: String, conditions: [ProfileCondition]) {
            self.type = type
            self.codec = codec
            self.conditions = conditions
        }
    }

    public struct SubtitleProfile: Codable, Equatable {
        public var format: String
        public var method: String

        enum CodingKeys: String, CodingKey {
            case format = "Format"
            case method = "Method"
        }

        public init(format: String, method: String) {
            self.format = format
            self.method = method
        }
    }

    public var name: String
    public var maxStreamingBitrate: Int
    public var directPlayProfiles: [DirectPlayProfile]
    public var transcodingProfiles: [TranscodingProfile]
    public var codecProfiles: [CodecProfile]
    public var subtitleProfiles: [SubtitleProfile]

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case maxStreamingBitrate = "MaxStreamingBitrate"
        case directPlayProfiles = "DirectPlayProfiles"
        case transcodingProfiles = "TranscodingProfiles"
        case codecProfiles = "CodecProfiles"
        case subtitleProfiles = "SubtitleProfiles"
    }

    public init(
        name: String,
        maxStreamingBitrate: Int,
        directPlayProfiles: [DirectPlayProfile],
        transcodingProfiles: [TranscodingProfile],
        codecProfiles: [CodecProfile] = [],
        subtitleProfiles: [SubtitleProfile] = []
    ) {
        self.name = name
        self.maxStreamingBitrate = maxStreamingBitrate
        self.directPlayProfiles = directPlayProfiles
        self.transcodingProfiles = transcodingProfiles
        self.codecProfiles = codecProfiles
        self.subtitleProfiles = subtitleProfiles
    }

    /// Audio codecs AVPlayer decodes inside mp4-family containers.
    public static let directPlayAudioCodecs = "aac,ac3,eac3,alac,flac"
    /// Audio codecs allowed in the HLS transcode output.
    public static let hlsAudioCodecs = "aac,ac3,eac3"
    /// Video codecs the server may copy through into HLS (the remux tier).
    /// hevc FIRST: when the server must re-encode it picks the first codec it
    /// can produce, and hevc main10 keeps HDR10/HLG signalling intact where
    /// h264 would force an SDR tone-map (the washed-out failure mode).
    public static let hlsVideoCodecs = "hevc,h264"

    /// Video range types AVPlayer + the OS tone-mapper handle on the hardware
    /// this app runs on (every iPhone/iPad/Apple TV on iOS/tvOS 16 decodes
    /// HEVC main10; HDR display mapping is the OS's job). Declared so the
    /// server does NOT tone-map HDR10/HLG/DV-profile-8 sources to SDR.
    /// Bare DOVI (profile 5, no HDR10 fallback layer) is deliberately absent:
    /// outside Apple's own pipeline it renders unreliably, so the server
    /// keeps handling it (VideoRangeTypeNotSupported → transcode).
    public static let supportedVideoRangeTypes =
        "SDR|HDR10|HDR10Plus|HLG|DOVIWithHDR10|DOVIWithHLG|DOVIWithSDR"

    /// The device name shown in the server's Dashboard → Devices list.
    public static var profileName: String {
        #if os(tvOS)
        return "Finlet Apple TV"
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? "Finlet iPhone" : "Finlet iPad"
        #endif
    }

    /// The profile Movie Time sends for playback-info requests.
    /// The same profile with direct play removed, so the server must answer
    /// with a stream it packages itself (remux or transcode). The fallback
    /// for a file this device's decoder rejected even though the profile
    /// claimed it could play it.
    public func withoutDirectPlay() -> DeviceProfile {
        var copy = self
        copy.directPlayProfiles = []
        return copy
    }

    /// Live TV's profile. Live TV plays through VLCKit, not
    /// AVPlayer, and VLC opens a broadcast transport stream as it comes off
    /// the tuner: MPEG-2 or H.264 video, AC-3/AAC/MP2 audio in MPEG-TS. Saying
    /// so lets the server hand over the tuner's stream untouched instead of
    /// transcoding it, which on my server fails outright (its VideoToolbox
    /// H.264 encoder chokes on the broadcast's caption data). The HLS
    /// transcode stays as the fallback for a source VLC was not offered.
    public static func liveTV(maxStreamingBitrate: Int = 120_000_000) -> DeviceProfile {
        DeviceProfile(
            name: profileName,
            maxStreamingBitrate: maxStreamingBitrate,
            directPlayProfiles: [
                DirectPlayProfile(
                    container: "ts,mpegts,m2ts",
                    type: "Video",
                    videoCodec: "mpeg2video,h264,hevc",
                    audioCodec: "ac3,eac3,aac,mp2,mp3"
                ),
            ],
            transcodingProfiles: [
                TranscodingProfile(
                    container: "ts",
                    type: "Video",
                    videoCodec: "h264",
                    audioCodec: "aac,ac3",
                    protocolName: "hls",
                    context: "Streaming"
                ),
            ]
        )
    }

    public static func movieTime(maxStreamingBitrate: Int = 120_000_000) -> DeviceProfile {
        DeviceProfile(
            name: profileName,
            maxStreamingBitrate: maxStreamingBitrate,
            // Only containers AVPlayer opens as a progressive file. MPEG-TS
            // plays inside HLS but not as a static file, so a .ts source
            // must come back as a remux (copy-through, below), not direct play.
            directPlayProfiles: [
                DirectPlayProfile(
                    container: "mp4,m4v,mov",
                    type: "Video",
                    videoCodec: "h264,hevc",
                    audioCodec: directPlayAudioCodecs
                ),
            ],
            transcodingProfiles: [
                // First match wins server-side. fMP4 segments are required
                // for HEVC-in-HLS on Apple players; listing hevc+h264 here is
                // what lets the server *copy* those video streams (remux)
                // instead of re-encoding them.
                TranscodingProfile(
                    container: "mp4",
                    type: "Video",
                    videoCodec: hlsVideoCodecs,
                    audioCodec: hlsAudioCodecs,
                    protocolName: "hls",
                    context: "Streaming",
                    maxAudioChannels: "6",
                    minSegments: 2,
                    breakOnNonKeyFrames: true
                ),
                // Plain TS/h264 fallback for anything the fMP4 profile can't
                // satisfy (e.g. a server configured without fMP4 support).
                TranscodingProfile(
                    container: "ts",
                    type: "Video",
                    videoCodec: "h264",
                    audioCodec: "aac,ac3",
                    protocolName: "hls",
                    context: "Streaming",
                    maxAudioChannels: "6",
                    minSegments: 2,
                    breakOnNonKeyFrames: true
                ),
            ],
            codecProfiles: [
                // HEVC up to Main 10 level 5.1 — what iPad/Apple TV hardware
                // decoders actually handle; anything past it must transcode.
                // VideoRangeType declares the HDR flavors the device renders
                // (Jellyfin 10.11 semantics) so HDR10/HLG/DV-p8 sources play
                // or copy through untouched instead of being tone-mapped.
                CodecProfile(type: "Video", codec: "hevc", conditions: [
                    ProfileCondition(condition: "EqualsAny", property: "VideoProfile", value: "main|main 10"),
                    ProfileCondition(condition: "LessThanEqual", property: "VideoLevel", value: "153"),
                    ProfileCondition(
                        condition: "EqualsAny",
                        property: "VideoRangeType",
                        value: supportedVideoRangeTypes
                    ),
                    // Apple's players expect HEVC in MP4 tagged hvc1 (or dvh1
                    // for Dolby Vision). An hev1-tagged file — 186 of them on
                    // my server on 2026-10-24 — can fail or play black
                    // without an error. Failing this condition makes the
                    // server remux it: measured there, ffmpeg copies the video
                    // with `-tag:v:0 hvc1`, no re-encode.
                    ProfileCondition(condition: "EqualsAny", property: "VideoCodecTag", value: "hvc1|dvh1"),
                ]),
                // h264 is SDR-only: there is no sane h264 HDR path, so HDR
                // sources must never match the h264 tier.
                CodecProfile(type: "Video", codec: "h264", conditions: [
                    ProfileCondition(
                        condition: "EqualsAny",
                        property: "VideoProfile",
                        value: "high|main|baseline|constrained baseline"
                    ),
                    ProfileCondition(condition: "LessThanEqual", property: "VideoLevel", value: "52"),
                    ProfileCondition(condition: "EqualsAny", property: "VideoRangeType", value: "SDR"),
                ]),
            ],
            subtitleProfiles: [
                // Text subs ride the HLS manifest or arrive as external files
                // (fetched/converted server-side); mp4 timed text is embedded.
                // srt is declared under both names Jellyfin uses for it.
                SubtitleProfile(format: "vtt", method: "Hls"),
                SubtitleProfile(format: "vtt", method: "External"),
                SubtitleProfile(format: "srt", method: "External"),
                SubtitleProfile(format: "subrip", method: "External"),
                SubtitleProfile(format: "mov_text", method: "Embed"),
                // PGS image subs: AVPlayer can't render them, so the server
                // burns them in when one is selected (Method=Encode →
                // SubtitleStreamIndex re-request → transcode with burn-in).
                SubtitleProfile(format: "pgssub", method: "Encode"),
            ]
        )
    }

    // MARK: Google Cast (default media receiver)

    /// Bitrate ceiling for cast streams. Chromecast generation is unknowable
    /// from the sender, so cap at what every model's network + decoder
    /// comfortably handles on a LAN.
    public static let chromecastMaxBitrate = 30_000_000

    /// The profile sent when resolving playback FOR A CHROMECAST rather than
    /// this device — used by CastManager with Google's DEFAULT media
    /// receiver. Deliberately conservative: we can't know the cast device's
    /// generation, and the default receiver universally handles h264/aac in
    /// mp4 (direct) and HLS/ts (transcode). No hevc, no HDR — first-gen
    /// sticks would choke, and the sender can't tell them apart.
    public static func chromecast(maxStreamingBitrate: Int = chromecastMaxBitrate) -> DeviceProfile {
        DeviceProfile(
            name: "Finlet Chromecast",
            maxStreamingBitrate: maxStreamingBitrate,
            directPlayProfiles: [
                DirectPlayProfile(
                    container: "mp4",
                    type: "Video",
                    videoCodec: "h264",
                    audioCodec: "aac,mp3"
                ),
                DirectPlayProfile(
                    container: "webm",
                    type: "Video",
                    videoCodec: "vp8",
                    audioCodec: "vorbis"
                ),
            ],
            transcodingProfiles: [
                // HLS ts/h264/aac — the one format every Chromecast plays.
                // h264 listed alone lets the server copy h264 streams (remux)
                // and re-encode everything else.
                TranscodingProfile(
                    container: "ts",
                    type: "Video",
                    videoCodec: "h264",
                    audioCodec: "aac",
                    protocolName: "hls",
                    context: "Streaming",
                    maxAudioChannels: "2",
                    minSegments: 2,
                    breakOnNonKeyFrames: true
                ),
            ],
            codecProfiles: [
                // h264 high@4.2 (1080p) is the floor every generation decodes;
                // SDR only — h264 HDR doesn't exist sanely and we can't know
                // whether the display chain handles HDR at all.
                CodecProfile(type: "Video", codec: "h264", conditions: [
                    ProfileCondition(
                        condition: "EqualsAny",
                        property: "VideoProfile",
                        value: "high|main|baseline|constrained baseline"
                    ),
                    ProfileCondition(condition: "LessThanEqual", property: "VideoLevel", value: "42"),
                    ProfileCondition(condition: "EqualsAny", property: "VideoRangeType", value: "SDR"),
                ]),
            ],
            subtitleProfiles: [
                // The default receiver renders side-loaded WebVTT tracks; the
                // sender passes them as GCKMediaTracks pointing at the
                // server's Stream.vtt endpoint. Nothing else — no burn-in
                // (that would silently transcode), no embedded text.
                SubtitleProfile(format: "vtt", method: "External"),
            ]
        )
    }
}

// MARK: - Bitrate step-down

/// The caps the player steps down through when a streamed title keeps
/// stalling. "Auto" asks for up to 120 Mbps, which a weak Wi-Fi link to the
/// TV can't sustain; each watchdog fresh resolve drops one rung so the
/// server sends a stream the link can carry. Session-only: the next title
/// starts back at the user's setting.
public enum BitrateLadder {
    public static let rungs = [40_000_000, 20_000_000, 10_000_000, 4_000_000]

    /// The next cap strictly below `current`, or nil at the bottom.
    public static func stepDown(from current: Int) -> Int? {
        rungs.first { $0 < current }
    }
}
