import Foundation
import os

// MARK: - Playback path resolution
// Pure logic for "given a PlaybackInfo response, how do we actually play
// this?" — kept out of AppStore so the decision is unit-testable. The
// possible paths, best to worst:
//   localFile     a completed download on disk
//   directPlay    AVPlayer fetches the original file untouched
//   directStream  server repackages (HLS), copying the video stream and at
//                 most transcoding audio — the MKV/EAC3 remux path
//   transcode     server re-encodes the video (slow, lossy, last resort)

enum PlaybackLog {
    static let logger = Logger(subsystem: "app.finlet.finlet", category: "playback")
}

public enum PlaybackMethod: String, Equatable {
    case localFile
    case directPlay
    case directStream
    case transcode
}

/// One audio track of a media source, parsed from its MediaStreams — the
/// model behind the audio-track pickers for server-driven (HLS) playback.
public struct PlaybackAudioTrack: Equatable, Identifiable {
    /// The stream index within the media source (`AudioStreamIndex`).
    public var index: Int
    public var displayName: String
    public var languageCode: String?
    public var isDefault: Bool

    public var id: Int { index }

    public init(index: Int, displayName: String, languageCode: String? = nil, isDefault: Bool = false) {
        self.index = index
        self.displayName = displayName
        self.languageCode = languageCode
        self.isDefault = isDefault
    }

    /// Every audio stream of the source, in stream order. Display name
    /// preference: DisplayTitle → Title → localized language → "Track N".
    public static func tracks(from source: MediaSourceInfo) -> [PlaybackAudioTrack] {
        let audioStreams = (source.mediaStreams ?? [])
            .filter { $0.type?.lowercased() == "audio" }
        return audioStreams.enumerated().compactMap { offset, stream in
            guard let index = stream.index else { return nil }
            let name = stream.displayTitle
                ?? stream.title
                ?? stream.language.flatMap { localizedLanguageName($0) }
                ?? "Track \(offset + 1)"
            return PlaybackAudioTrack(
                index: index,
                displayName: name,
                languageCode: stream.language,
                isDefault: stream.isDefault ?? false
            )
        }
    }

    /// "eng" → "English" (Jellyfin reports ISO 639 codes); nil when the code
    /// doesn't resolve to a human name.
    static func localizedLanguageName(_ code: String) -> String? {
        guard !code.isEmpty else { return nil }
        return Locale.current.localizedString(forLanguageCode: code)
    }
}

/// Normalizes language identifiers so Jellyfin's ISO 639-2 codes ("eng")
/// and AVFoundation's BCP-47 tags ("en", "en-US") compare equal.
public enum LanguageCodes {
    /// ISO 639-2 bibliographic → terminological aliases (the standard 20
    /// B/T pairs). Locale only speaks the /T codes, so a media file tagged
    /// "ger" would otherwise never match a preference stored as "de"/"deu".
    static let bibliographicAliases: [String: String] = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho",
        "cze": "ces", "dut": "nld", "fre": "fra", "geo": "kat", "ger": "deu",
        "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa",
        "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]

    /// The lowercase alpha-3 code for any language tag, or nil for
    /// empty/unresolvable input. "en" → "eng", "en-US" → "eng", "eng" →
    /// "eng", and 639-2/B codes normalize to their /T form ("ger" → "deu").
    public static func alpha3(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let base = raw
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? raw
        guard !base.isEmpty else { return nil }
        let lowered = base.lowercased()
        let normalized = bibliographicAliases[lowered] ?? lowered
        if #available(iOS 16, tvOS 16, *) {
            if let alpha3 = Locale.LanguageCode(normalized).identifier(.alpha3) {
                return alpha3.lowercased()
            }
        }
        return normalized
    }
}

/// One subtitle stream of a media source, parsed from its MediaStreams —
/// the model behind the server-side entries of the subtitle pickers
/// (external srt/vtt, PGS burn-in, embedded tracks on HLS playback).
public struct PlaybackSubtitleTrack: Equatable, Identifiable {
    /// The stream index within the media source (`SubtitleStreamIndex`).
    public var index: Int
    public var displayName: String
    public var languageCode: String?
    public var isDefault: Bool
    /// Sidecar file next to the media (srt/vtt on the server).
    public var isExternal: Bool
    /// Image-based subs (PGS/VobSub) — playable only via server burn-in.
    public var isImageBased: Bool

    public var id: Int { index }

    /// Codecs that are bitmaps rather than text.
    static let imageCodecs: Set<String> = ["pgssub", "pgs", "dvdsub", "dvbsub", "vobsub"]

    public init(
        index: Int,
        displayName: String,
        languageCode: String? = nil,
        isDefault: Bool = false,
        isExternal: Bool = false,
        isImageBased: Bool = false
    ) {
        self.index = index
        self.displayName = displayName
        self.languageCode = languageCode
        self.isDefault = isDefault
        self.isExternal = isExternal
        self.isImageBased = isImageBased
    }

    /// Every subtitle stream of the source, in stream order. Display name
    /// preference mirrors the audio tracks: DisplayTitle → Title → localized
    /// language → "Subtitle N".
    public static func tracks(from source: MediaSourceInfo) -> [PlaybackSubtitleTrack] {
        let subtitleStreams = (source.mediaStreams ?? [])
            .filter { $0.type?.lowercased() == "subtitle" }
        return subtitleStreams.enumerated().compactMap { offset, stream in
            guard let index = stream.index else { return nil }
            let name = stream.displayTitle
                ?? stream.title
                ?? stream.language.flatMap { PlaybackAudioTrack.localizedLanguageName($0) }
                ?? "Subtitle \(offset + 1)"
            let codec = stream.codec?.lowercased() ?? ""
            return PlaybackSubtitleTrack(
                index: index,
                displayName: name,
                languageCode: stream.language,
                isDefault: stream.isDefault ?? false,
                isExternal: stream.isExternal ?? false,
                isImageBased: imageCodecs.contains(codec)
            )
        }
    }
}

/// Session identity attached to playback reports so the server can tie
/// start/progress/stop to the PlaybackInfo session it handed out — without
/// these, Jellyfin can't reliably clean up transcodes or show the session
/// in the dashboard.
public struct PlaybackReportContext: Equatable {
    public var playSessionID: String?
    public var mediaSourceID: String?
    /// Jellyfin PlayMethod: "DirectPlay" | "DirectStream" | "Transcode".
    public var playMethod: String?

    public init(playSessionID: String? = nil, mediaSourceID: String? = nil, playMethod: String? = nil) {
        self.playSessionID = playSessionID
        self.mediaSourceID = mediaSourceID
        self.playMethod = playMethod
    }
}

public extension PlaybackMethod {
    /// The PlayMethod string Jellyfin expects in playback reports. Local
    /// files play the original media untouched — report as DirectPlay.
    var reportPlayMethod: String {
        switch self {
        case .localFile, .directPlay: return "DirectPlay"
        case .directStream: return "DirectStream"
        case .transcode: return "Transcode"
        }
    }
}

/// Everything the player needs to start: the URL, which path it represents,
/// and the server-side audio tracks (for the picker on HLS playback).
public struct ResolvedPlayback: Equatable {
    public var url: URL
    public var method: PlaybackMethod
    public var mediaSourceID: String?
    public var playSessionID: String?
    public var audioTracks: [PlaybackAudioTrack]
    /// The AudioStreamIndex this stream was requested with (transcode/remux
    /// switching re-requests the stream with a different index).
    public var selectedAudioStreamIndex: Int?
    /// Server-side subtitle streams of the source (external, PGS, embedded).
    public var subtitleTracks: [PlaybackSubtitleTrack]
    /// The SubtitleStreamIndex this stream was requested with — non-nil
    /// means the server is delivering/burning that subtitle.
    public var selectedSubtitleStreamIndex: Int?

    public init(
        url: URL,
        method: PlaybackMethod,
        mediaSourceID: String? = nil,
        playSessionID: String? = nil,
        audioTracks: [PlaybackAudioTrack] = [],
        selectedAudioStreamIndex: Int? = nil,
        subtitleTracks: [PlaybackSubtitleTrack] = [],
        selectedSubtitleStreamIndex: Int? = nil
    ) {
        self.url = url
        self.method = method
        self.mediaSourceID = mediaSourceID
        self.playSessionID = playSessionID
        self.audioTracks = audioTracks
        self.selectedAudioStreamIndex = selectedAudioStreamIndex
        self.subtitleTracks = subtitleTracks
        self.selectedSubtitleStreamIndex = selectedSubtitleStreamIndex
    }

    /// The report context for this resolution — what start/progress/stop
    /// reports should carry so the server session stays honest.
    public var reportContext: PlaybackReportContext {
        PlaybackReportContext(
            playSessionID: playSessionID,
            mediaSourceID: mediaSourceID,
            playMethod: method.reportPlayMethod
        )
    }
}

public enum PlaybackSelector {
    /// Video codecs the device profile lets the server copy through into HLS.
    public static let videoCopyCodecs: Set<String> = ["h264", "avc", "hevc", "h265"]

    /// TranscodeReasons that force a video re-encode. Anything else
    /// (container/audio/subtitle reasons) leaves the video stream copyable.
    static let videoReencodeReasons: Set<String> = [
        "VideoCodecNotSupported",
        "VideoCodecTagNotSupported",
        "VideoProfileNotSupported",
        "VideoLevelNotSupported",
        "VideoBitDepthNotSupported",
        "VideoFramerateNotSupported",
        "VideoResolutionNotSupported",
        "VideoBitrateNotSupported",
        "VideoRangeTypeNotSupported",
        "AnamorphicVideoNotSupported",
        "InterlacedVideoNotSupported",
        "RefFramesNotSupported",
        "ContainerBitrateExceedsLimit",
    ]

    /// Jellyfin's explicit "no subtitle stream" sentinel for
    /// SubtitleStreamIndex — requesting it tells the server to deliver/burn
    /// nothing, even where its own defaults would enable a track.
    public static let subtitleStreamOff = -1

    /// The stream indexes a resolve should request to honor the profile's
    /// remembered track languages. Audio: only when the source has multiple
    /// audio tracks and the preferred language is NOT already the default
    /// (requesting the default's index would force an unnecessary stream
    /// re-request). Subtitle: the first stream matching the preferred
    /// language; an explicit "off" preference requests the
    /// `subtitleStreamOff` sentinel (when the source has any subtitle
    /// stream to turn off) so the server can't re-enable a default track.
    /// Both nil = play the plain default stream.
    public static func preferredTrackIndexes(
        source: MediaSourceInfo,
        preferences: TrackPreferences
    ) -> (audio: Int?, subtitle: Int?) {
        var audioIndex: Int?
        if let wanted = LanguageCodes.alpha3(preferences.audioLanguage) {
            let tracks = PlaybackAudioTrack.tracks(from: source)
            if tracks.count > 1,
               let match = tracks.first(where: { LanguageCodes.alpha3($0.languageCode) == wanted }) {
                let fallback = tracks.first(where: \.isDefault) ?? tracks.first
                if match.index != fallback?.index {
                    audioIndex = match.index
                }
            }
        }
        var subtitleIndex: Int?
        if preferences.subtitleLanguage == TrackPreferences.subtitlesOff {
            // Explicit OFF must reach the server (a source with no subtitle
            // streams has nothing to turn off — skip the re-request there).
            if !PlaybackSubtitleTrack.tracks(from: source).isEmpty {
                subtitleIndex = subtitleStreamOff
            }
        } else if let wanted = LanguageCodes.alpha3(preferences.subtitleLanguage) {
            subtitleIndex = PlaybackSubtitleTrack.tracks(from: source)
                .first { LanguageCodes.alpha3($0.languageCode) == wanted }?
                .index
        }
        return (audioIndex, subtitleIndex)
    }

    /// Classifies how a media source will actually play.
    /// - directPlay: the server says the file is playable as-is.
    /// - directStream: there's a transcoding URL but the video stream will be
    ///   copied (codec is copyable and no reason forces a re-encode), or the
    ///   server flagged SupportsDirectStream without a URL.
    /// - transcode: everything else.
    public static func classify(_ source: MediaSourceInfo) -> PlaybackMethod {
        if source.supportsDirectPlay == true { return .directPlay }
        if source.transcodingUrl != nil {
            let reasons = Set(source.transcodeReasons ?? [])
            let videoCodec = source.mediaStreams?
                .first { $0.type?.lowercased() == "video" }?
                .codec?.lowercased()
            let copyable = videoCodec.map { videoCopyCodecs.contains($0) } ?? false
            if copyable && reasons.isDisjoint(with: videoReencodeReasons) {
                return .directStream
            }
            return .transcode
        }
        if source.supportsDirectStream == true { return .directStream }
        return .transcode
    }
}
