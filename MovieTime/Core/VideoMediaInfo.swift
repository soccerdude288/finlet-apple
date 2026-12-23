import Foundation

// MARK: - VideoMediaInfo
// A small, display-ready summary of a video's primary media source — file
// type, size, resolution, and codecs — surfaced on the detail screen and in
// the download quality menu. Built from a MediaSourceInfo (see AppStore.mediaInfo).

public struct VideoMediaInfo: Equatable {
    public var container: String?      // "mkv", "mp4"
    public var sizeBytes: Int64?
    public var width: Int?
    public var height: Int?
    public var videoCodec: String?     // "h264", "hevc"
    public var audioCodec: String?     // "aac", "eac3"
    public var audioChannels: Int?     // 2, 6, 8

    public init(
        container: String? = nil,
        sizeBytes: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        videoCodec: String? = nil,
        audioCodec: String? = nil,
        audioChannels: Int? = nil
    ) {
        self.container = container
        self.sizeBytes = sizeBytes
        self.width = width
        self.height = height
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.audioChannels = audioChannels
    }

    public var fileTypeText: String? {
        VideoMediaInfo.primaryContainer(container)?.uppercased()
    }

    /// Jellyfin's PlaybackInfo often reports the container as the FFmpeg
    /// demuxer probe list (e.g. "mov,mp4,m4a,3gp,3g2,mj2"); collapse it to a
    /// single sensible extension for display and for the download filename.
    public static func primaryContainer(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        let preferred = ["mp4", "mkv", "mov", "m4v", "webm", "avi", "ts", "m2ts"]
        return preferred.first { parts.contains($0) } ?? parts.first
    }

    public var sizeText: String? { sizeBytes.map(ByteFormat.string) }

    /// Classified by width first: scope-ratio encodes are stored with the
    /// black bars cropped (1920x800), so height alone calls a 1080p film 720p.
    /// Height still decides for narrower frames (4:3, pillarboxed, SD).
    public var resolutionText: String? {
        let w = width ?? 0, h = height ?? 0
        guard w > 0 || h > 0 else { return nil }
        if w >= 3200 || h >= 2000 { return "4K" }
        if w >= 2400 || h >= 1400 { return "1440p" }
        if w >= 1800 || h >= 1000 { return "1080p" }
        if w >= 1200 || h >= 700 { return "720p" }
        if h >= 540 { return "576p" }
        return "480p"
    }

    public var videoCodecText: String? { videoCodec.map(VideoMediaInfo.codecName) }

    public var audioText: String? {
        guard let audioCodec, !audioCodec.isEmpty else { return nil }
        let name = VideoMediaInfo.codecName(audioCodec)
        guard let layout = VideoMediaInfo.channelLayout(audioChannels) else { return name }
        return "\(name) \(layout)"
    }

    /// Ordered, non-empty chips for the detail info line:
    /// e.g. ["MKV", "2.3 GB", "1080p", "H.264", "AAC 5.1"].
    public var chips: [String] {
        [fileTypeText, sizeText, resolutionText, videoCodecText, audioText].compactMap { $0 }
    }

    // MARK: Formatting helpers

    static func codecName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "h264", "avc": return "H.264"
        case "hevc", "h265": return "HEVC"
        case "mpeg2video": return "MPEG-2"
        case "vp9": return "VP9"
        case "av1": return "AV1"
        case "aac": return "AAC"
        case "ac3": return "Dolby"
        case "eac3": return "Dolby+"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        case "flac": return "FLAC"
        case "mp3": return "MP3"
        case "opus": return "Opus"
        default: return raw.uppercased()
        }
    }

    static func channelLayout(_ channels: Int?) -> String? {
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        case .some(let n) where n > 0: return "\(n)ch"
        default: return nil
        }
    }
}

// MARK: - Byte formatting

public enum ByteFormat {
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    /// "2.3 GB", "412 MB". Prefixed with "~" by callers for estimates.
    public static func string(_ bytes: Int64) -> String {
        formatter.string(fromByteCount: bytes)
    }
}
