import Foundation

// MARK: - CastLoadPlan
// Everything a Google Cast load request needs, computed as pure data from a
// ResolvedPlayback. Kept SDK-free (and out of MovieTime/Cast/) so it compiles
// on every platform and is unit-testable without linking GoogleCast —
// CastManager just adapts this to GCKMediaInformation.

public struct CastLoadPlan: Equatable {
    /// What kind of GCKMediaMetadata to build.
    public enum Kind: Equatable {
        case movie
        case tvEpisode
    }

    /// One side-loadable text subtitle: the default media receiver renders
    /// WebVTT tracks pointed at the server's Stream.vtt endpoint.
    public struct SubtitleTrack: Equatable, Identifiable {
        /// The GCKMediaTrack identifier — the Jellyfin stream index + 1, so
        /// it is always a positive, source-unique integer.
        public var trackID: Int
        public var name: String
        public var languageCode: String?
        /// Absolute URL the cast device fetches the VTT from (ApiKey inline).
        public var url: URL

        public var id: Int { trackID }

        public init(trackID: Int, name: String, languageCode: String? = nil, url: URL) {
            self.trackID = trackID
            self.name = name
            self.languageCode = languageCode
            self.url = url
        }
    }

    public var contentURL: URL
    /// MIME type the receiver is told ("application/x-mpegURL" for HLS,
    /// "video/mp4"/"video/webm" for direct play).
    public var contentType: String
    public var kind: Kind
    /// Movie name, or the episode name for TV.
    public var title: String
    public var seriesName: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var imageURL: URL?
    public var subtitles: [SubtitleTrack]
    /// Resume position the load starts from.
    public var startPositionSeconds: Double
    /// Known runtime, for the remote scrubber before the receiver reports one.
    public var durationSeconds: Double
    public var playSessionID: String?
    public var mediaSourceID: String?

    /// Builds the plan from an already-resolved playback (resolved with
    /// `DeviceProfile.chromecast`, so the URL is something the default
    /// receiver actually plays and text subtitles are deliverable as VTT).
    public static func make(
        item: MediaItem,
        resolution: ResolvedPlayback,
        serverBaseURL: URL?,
        apiKey: String?,
        imageURL: URL? = nil,
        startPositionSeconds: Double = 0
    ) -> CastLoadPlan {
        let subtitles: [SubtitleTrack]
        if let base = serverBaseURL {
            // Image subs (PGS/VobSub) can't be rendered by the receiver and
            // the cast profile never asks for burn-in — text tracks only.
            subtitles = resolution.subtitleTracks
                .filter { !$0.isImageBased }
                .compactMap { track in
                    guard let url = subtitleVTTURL(
                        itemID: item.id,
                        mediaSourceID: resolution.mediaSourceID,
                        streamIndex: track.index,
                        baseURL: base,
                        apiKey: apiKey
                    ) else { return nil }
                    return SubtitleTrack(
                        trackID: track.index + 1,
                        name: track.displayName,
                        languageCode: track.languageCode,
                        url: url
                    )
                }
        } else {
            subtitles = []
        }

        return CastLoadPlan(
            contentURL: resolution.url,
            contentType: contentType(for: resolution.url),
            kind: item.type == .episode ? .tvEpisode : .movie,
            title: item.name,
            seriesName: item.seriesName,
            seasonNumber: item.type == .episode ? item.parentIndexNumber : nil,
            episodeNumber: item.type == .episode ? item.indexNumber : nil,
            imageURL: imageURL,
            subtitles: subtitles,
            startPositionSeconds: startPositionSeconds,
            durationSeconds: item.runTimeTicks.map { JellyfinTicks.seconds(from: $0) } ?? 0,
            playSessionID: resolution.playSessionID,
            mediaSourceID: resolution.mediaSourceID
        )
    }

    /// MIME type from the stream URL's path: a transcodingUrl is an HLS
    /// manifest (`…/master.m3u8?…`); direct play is the static file endpoint
    /// (`…/stream.mp4` / `…/stream.webm` under the chromecast profile).
    static func contentType(for url: URL) -> String {
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") { return "application/x-mpegURL" }
        if path.hasSuffix(".webm") { return "video/webm" }
        return "video/mp4"
    }

    /// `GET /Videos/{item}/{source}/Subtitles/{index}/0/Stream.vtt` — the
    /// server extracts/converts any text subtitle stream to WebVTT here.
    /// ApiKey rides inline because the cast device sends no headers.
    static func subtitleVTTURL(
        itemID: String,
        mediaSourceID: String?,
        streamIndex: Int,
        baseURL: URL,
        apiKey: String?
    ) -> URL? {
        var url = baseURL
        for segment in [
            "Videos", itemID, mediaSourceID ?? itemID,
            "Subtitles", String(streamIndex), "0", "Stream.vtt",
        ] {
            url.appendPathComponent(segment)
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        if let apiKey, !apiKey.isEmpty {
            components.queryItems = [URLQueryItem(name: "ApiKey", value: apiKey)]
        }
        return components.url
    }
}
