import Foundation

// MARK: - Live TV models and pure guide logic
//
// Jellyfin Live TV (tuner channels + an XMLTV/Schedules Direct guide). The
// client calls live in `JellyfinClient+LiveTV.swift`; everything here is
// pure so FinletTVTests can pin it. Live TV is a GROWN-UP surface gated by
// profile identity (`LiveTVPolicy`): programmes carry no reliable rating,
// and an empty rating passes the kid filter, so `visibleItems` alone can
// never be what keeps a kid out.

// MARK: Policy

public enum LiveTVPolicy {
    /// Jellyfin item types that belong to Live TV. Any of these reaching a
    /// kid profile — search, deep link, a stale row — is blocked by
    /// identity in `AppStore.isBlocked`.
    public static let itemTypes: Set<JellyfinItemType> = [
        .tvChannel, .liveTvChannel, .program, .liveTvProgram, .recording,
    ]

    public static func isLiveTV(_ type: JellyfinItemType) -> Bool {
        itemTypes.contains(type)
    }

    /// The Live TV destination shows only for a grown-up, and only when the
    /// server offers this user a Live TV view (`CollectionType` "livetv").
    /// A server without a tuner or guide never shows the tab at all.
    public static func isAvailable(views: [MediaItem], profileIsGrownUp: Bool) -> Bool {
        guard profileIsGrownUp else { return false }
        return views.contains { $0.collectionType == "livetv" }
    }
}

// MARK: Dates

/// Jellyfin's guide dates carry seven fractional digits
/// ("2026-11-08T21:00:00.0000000Z"), which `ISO8601DateFormatter` refuses.
/// Sub-second precision is meaningless for a guide, so the fraction is
/// dropped before parsing.
public enum LiveTVDate {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    private static let lock = NSLock()

    public static func parse(_ raw: String?) -> Date? {
        guard var text = raw, !text.isEmpty else { return nil }
        if let dot = text.firstIndex(of: ".") {
            var end = text.index(after: dot)
            while end < text.endIndex, text[end].isNumber { end = text.index(after: end) }
            text.removeSubrange(dot..<end)
        }
        // A bare local timestamp (no zone) is read as UTC, which is what
        // Jellyfin stores.
        if !(text.hasSuffix("Z") || text.dropFirst(19).contains("+") || text.dropFirst(19).contains("-")) {
            text += "Z"
        }
        return lock.withLock { formatter.date(from: text) }
    }

    public static func format(_ date: Date) -> String {
        lock.withLock { formatter.string(from: date) }
    }
}

// MARK: Channel

public struct LiveTVChannel: Equatable, Identifiable, Hashable, Decodable {
    public var id: String
    public var name: String
    /// "4.1", "702". Free text on the server; sorted numerically here.
    public var number: String?
    public var imageTag: String?
    public var imageBlurHash: String?
    /// Read only: the server's favourite flag. The client never writes it.
    public var isFavorite: Bool

    public init(
        id: String,
        name: String,
        number: String? = nil,
        imageTag: String? = nil,
        imageBlurHash: String? = nil,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.imageTag = imageTag
        self.imageBlurHash = imageBlurHash
        self.isFavorite = isFavorite
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case number = "Number"
        case channelNumber = "ChannelNumber"
        case imageTags = "ImageTags"
        case imageBlurHashes = "ImageBlurHashes"
        case userData = "UserData"
    }

    private struct FavoriteFlag: Decodable {
        var isFavorite: Bool?
        enum CodingKeys: String, CodingKey { case isFavorite = "IsFavorite" }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        number = try c.decodeIfPresent(String.self, forKey: .channelNumber)
            ?? c.decodeIfPresent(String.self, forKey: .number)
        let tags = try c.decodeIfPresent([String: String].self, forKey: .imageTags)
        imageTag = tags?["Primary"]
        let hashes = try c.decodeIfPresent([String: [String: String]].self, forKey: .imageBlurHashes)
        imageBlurHash = imageTag.flatMap { hashes?["Primary"]?[$0] }
        isFavorite = (try c.decodeIfPresent(FavoriteFlag.self, forKey: .userData))?.isFavorite ?? false
    }

    /// "4.30" → [4, 30]; "4.3" → [4, 3]. The server sorts these as text, so
    /// 4.30 lands before 4.3 there.
    var numberParts: [Int] {
        (number ?? "")
            .split(whereSeparator: { $0 == "." || $0 == "-" || $0 == " " })
            .map { Int($0) ?? Int.max }
    }

    /// Favourites first (as the server marks them), then channel number,
    /// then name.
    public static func guideOrder(_ channels: [LiveTVChannel]) -> [LiveTVChannel] {
        channels.sorted { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            let pa = a.numberParts, pb = b.numberParts
            if pa != pb {
                if pa.isEmpty { return false }
                if pb.isEmpty { return true }
                return pa.lexicographicallyPrecedes(pb)
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

// MARK: Programme

public struct LiveTVProgram: Equatable, Identifiable, Hashable, Decodable {
    public var id: String
    public var channelID: String
    public var name: String
    public var episodeTitle: String?
    public var overview: String?
    public var start: Date
    public var end: Date
    public var imageTag: String?
    public var genres: [String]
    public var officialRating: String?
    public var productionYear: Int?
    public var isLive: Bool
    public var isNew: Bool
    public var isRepeat: Bool
    public var isMovie: Bool
    public var isSports: Bool
    public var isNews: Bool
    public var isKids: Bool

    public init(
        id: String,
        channelID: String,
        name: String,
        episodeTitle: String? = nil,
        overview: String? = nil,
        start: Date,
        end: Date,
        imageTag: String? = nil,
        genres: [String] = [],
        officialRating: String? = nil,
        productionYear: Int? = nil,
        isLive: Bool = false,
        isNew: Bool = false,
        isRepeat: Bool = false,
        isMovie: Bool = false,
        isSports: Bool = false,
        isNews: Bool = false,
        isKids: Bool = false
    ) {
        self.id = id
        self.channelID = channelID
        self.name = name
        self.episodeTitle = episodeTitle
        self.overview = overview
        self.start = start
        self.end = end
        self.imageTag = imageTag
        self.genres = genres
        self.officialRating = officialRating
        self.productionYear = productionYear
        self.isLive = isLive
        self.isNew = isNew
        self.isRepeat = isRepeat
        self.isMovie = isMovie
        self.isSports = isSports
        self.isNews = isNews
        self.isKids = isKids
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case channelID = "ChannelId"
        case name = "Name"
        case episodeTitle = "EpisodeTitle"
        case overview = "Overview"
        case start = "StartDate"
        case end = "EndDate"
        case imageTags = "ImageTags"
        case genres = "Genres"
        case officialRating = "OfficialRating"
        case productionYear = "ProductionYear"
        case isLive = "IsLive"
        case isNew = "IsNew"
        case isPremiere = "IsPremiere"
        case isRepeat = "IsRepeat"
        case isMovie = "IsMovie"
        case isSports = "IsSports"
        case isNews = "IsNews"
        case isKids = "IsKids"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        channelID = try c.decodeIfPresent(String.self, forKey: .channelID) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        episodeTitle = try c.decodeIfPresent(String.self, forKey: .episodeTitle)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        guard let start = LiveTVDate.parse(try c.decodeIfPresent(String.self, forKey: .start)),
              let end = LiveTVDate.parse(try c.decodeIfPresent(String.self, forKey: .end))
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .start, in: c, debugDescription: "programme without start/end"
            )
        }
        self.start = start
        self.end = max(end, start)
        imageTag = (try c.decodeIfPresent([String: String].self, forKey: .imageTags))?["Primary"]
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        officialRating = try c.decodeIfPresent(String.self, forKey: .officialRating)
        productionYear = try c.decodeIfPresent(Int.self, forKey: .productionYear)
        isLive = try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false
        let flaggedNew = try c.decodeIfPresent(Bool.self, forKey: .isNew) ?? false
        let premiere = try c.decodeIfPresent(Bool.self, forKey: .isPremiere) ?? false
        isNew = flaggedNew || premiere
        isRepeat = try c.decodeIfPresent(Bool.self, forKey: .isRepeat) ?? false
        isMovie = try c.decodeIfPresent(Bool.self, forKey: .isMovie) ?? false
        isSports = try c.decodeIfPresent(Bool.self, forKey: .isSports) ?? false
        isNews = try c.decodeIfPresent(Bool.self, forKey: .isNews) ?? false
        isKids = try c.decodeIfPresent(Bool.self, forKey: .isKids) ?? false
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }

    public func isAiring(at date: Date) -> Bool { start <= date && date < end }

    /// 0…1 through the programme at `date`.
    public func progress(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(start) / duration))
    }

    /// "Live", "New" — the badge a guide cell shows, if any.
    public var badge: String? {
        if isLive { return "Live" }
        if isNew { return "New" }
        return nil
    }
}

/// A server page of guide data.
struct LiveTVItemsPage<Element: Decodable>: Decodable {
    var items: [Element]
    enum CodingKeys: String, CodingKey { case items = "Items" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One malformed programme must not blank the whole guide.
        let lossy = try c.decodeIfPresent([LiveTVLossy<Element>].self, forKey: .items) ?? []
        items = lossy.compactMap(\.value)
    }
}

struct LiveTVLossy<Element: Decodable>: Decodable {
    var value: Element?
    init(from decoder: Decoder) throws {
        value = try? Element(from: decoder)
    }
}

// MARK: Schedule math

public enum LiveTVSchedule {
    /// Granularity the guide's time axis snaps to.
    public static let slot: TimeInterval = 30 * 60
    /// How much guide one fetch covers. 6 h of all 137 channels on
    /// my server is ~1,100 programmes and answers in ~0.35 s.
    public static let page: TimeInterval = 6 * 60 * 60
    /// The server's guide horizon.
    public static let horizon: TimeInterval = 7 * 24 * 60 * 60
    /// Channels per programme request, so the first screenful lands first
    /// and the rest load concurrently.
    public static let channelChunk = 40

    /// `date` floored to the half hour.
    public static func slotStart(for date: Date) -> Date {
        let seconds = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (seconds / slot).rounded(.down) * slot)
    }

    public static func chunks<T>(_ values: [T], size: Int = channelChunk) -> [[T]] {
        guard size > 0, !values.isEmpty else { return values.isEmpty ? [] : [values] }
        return stride(from: 0, to: values.count, by: size).map {
            Array(values[$0..<min($0 + size, values.count)])
        }
    }

    /// The programme on now and the one after it, from one channel's
    /// programmes (any order).
    public static func nowAndNext(
        _ programs: [LiveTVProgram],
        at date: Date
    ) -> (now: LiveTVProgram?, next: LiveTVProgram?) {
        let sorted = programs.sorted { $0.start < $1.start }
        let now = sorted.first { $0.isAiring(at: date) }
        let next = sorted.first { $0.start >= (now?.end ?? date) }
        return (now, next)
    }

    /// Merges a new page into what is held, keyed by programme id, sorted
    /// by start, dropping programmes that ended before `keepAfter`.
    public static func merge(
        _ existing: [LiveTVProgram],
        with incoming: [LiveTVProgram],
        keepAfter: Date
    ) -> [LiveTVProgram] {
        var byID: [String: LiveTVProgram] = [:]
        for program in existing + incoming where program.end > keepAfter {
            byID[program.id] = program
        }
        return byID.values.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
    }
}

// MARK: Guide grid layout

/// One cell in a channel's guide row: a programme, or a gap the guide has
/// no listing for (kept as a cell so Up/Down never skips a row).
public struct LiveTVGuideCell: Equatable, Identifiable {
    public var id: String
    public var program: LiveTVProgram?
    /// Visible span, clipped to the guide window.
    public var start: Date
    public var end: Date

    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

public enum LiveTVGuideLayout {
    /// Lays out one channel's programmes across `[from, to)`: clipped to
    /// the window, with filler cells for gaps. Cells are contiguous, so the
    /// row's width is exactly the window's.
    public static func cells(
        channelID: String,
        programs: [LiveTVProgram],
        from: Date,
        to: Date
    ) -> [LiveTVGuideCell] {
        guard to > from else { return [] }
        var cells: [LiveTVGuideCell] = []
        var cursor = from
        let sorted = programs
            .filter { $0.end > from && $0.start < to && $0.duration > 0 }
            .sorted { $0.start < $1.start }
        for program in sorted {
            let start = max(program.start, cursor)
            let end = min(program.end, to)
            guard end > start else { continue }
            if start > cursor {
                cells.append(gap(channelID: channelID, from: cursor, to: start))
            }
            cells.append(LiveTVGuideCell(id: program.id, program: program, start: start, end: end))
            cursor = end
        }
        if cursor < to {
            cells.append(gap(channelID: channelID, from: cursor, to: to))
        }
        return cells
    }

    private static func gap(channelID: String, from: Date, to: Date) -> LiveTVGuideCell {
        LiveTVGuideCell(
            id: "gap-\(channelID)-\(Int(from.timeIntervalSinceReferenceDate))",
            program: nil,
            start: from,
            end: to
        )
    }

    /// Half-hour ticks for the time header.
    public static func ticks(from: Date, to: Date) -> [Date] {
        var ticks: [Date] = []
        var tick = LiveTVSchedule.slotStart(for: from)
        if tick < from { tick += LiveTVSchedule.slot }
        while tick < to {
            ticks.append(tick)
            tick += LiveTVSchedule.slot
        }
        return ticks
    }
}

// MARK: Playback

/// What `PlaybackInfo` answers for a channel — the live-only fields
/// `MediaSourceInfo` doesn't carry.
public struct LiveTVPlaybackInfo: Decodable, Equatable {
    public var mediaSources: [Source]
    public var playSessionID: String?
    public var errorCode: String?

    public struct Source: Decodable, Equatable {
        public var id: String?
        public var path: String?
        public var container: String?
        public var supportsDirectPlay: Bool?
        public var supportsDirectStream: Bool?
        public var transcodingURL: String?
        public var transcodeReasons: [String]?
        public var liveStreamID: String?
        public var mediaStreams: [Stream]?

        public struct Stream: Decodable, Equatable {
            public var type: String?
            public var codec: String?
            enum CodingKeys: String, CodingKey {
                case type = "Type"
                case codec = "Codec"
            }
            public init(type: String?, codec: String?) {
                self.type = type
                self.codec = codec
            }
        }

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case path = "Path"
            case container = "Container"
            case supportsDirectPlay = "SupportsDirectPlay"
            case supportsDirectStream = "SupportsDirectStream"
            case transcodingURL = "TranscodingUrl"
            case transcodeReasons = "TranscodeReasons"
            case liveStreamID = "LiveStreamId"
            case mediaStreams = "MediaStreams"
        }

        public init(
            id: String? = nil,
            path: String? = nil,
            container: String? = nil,
            supportsDirectPlay: Bool? = nil,
            supportsDirectStream: Bool? = nil,
            transcodingURL: String? = nil,
            transcodeReasons: [String]? = nil,
            liveStreamID: String? = nil,
            mediaStreams: [Stream]? = nil
        ) {
            self.id = id
            self.path = path
            self.container = container
            self.supportsDirectPlay = supportsDirectPlay
            self.supportsDirectStream = supportsDirectStream
            self.transcodingURL = transcodingURL
            self.transcodeReasons = transcodeReasons
            self.liveStreamID = liveStreamID
            self.mediaStreams = mediaStreams
        }
    }

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionID = "PlaySessionId"
        case errorCode = "ErrorCode"
    }

    public init(mediaSources: [Source], playSessionID: String? = nil, errorCode: String? = nil) {
        self.mediaSources = mediaSources
        self.playSessionID = playSessionID
        self.errorCode = errorCode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mediaSources = try c.decodeIfPresent([Source].self, forKey: .mediaSources) ?? []
        playSessionID = try c.decodeIfPresent(String.self, forKey: .playSessionID)
        errorCode = try c.decodeIfPresent(String.self, forKey: .errorCode)
    }
}

public enum LiveTVTuneError: Error, Equatable {
    /// The tuner is busy (every tuner recording or watched) or offline.
    case tunerUnavailable
    /// The server refused this user Live TV.
    case notAllowed
    /// The server offered nothing the player can open.
    case noPlayableStream
    /// The server could not be reached.
    case network
    /// The stream failed or dropped after the tune.
    case playbackFailed

    public var message: String {
        switch self {
        case .tunerUnavailable:
            return "This channel can't be tuned right now. The tuners may all be in use, or the tuner is offline. Try again in a moment, or pick another channel."
        case .notAllowed:
            return "This profile isn't allowed to watch Live TV on this server."
        case .noPlayableStream:
            return "The server didn't offer a stream Finlet can play for this channel."
        case .network:
            return "Couldn't reach the server to tune this channel."
        case .playbackFailed:
            return "The channel's signal dropped, or the server stopped sending it. Try again, or pick another channel. If every channel does this, check the tuner in the server's Live TV settings."
        }
    }

    /// Maps a failed `PlaybackInfo`. Jellyfin answers a busy tuner with a
    /// 500 ("No tuners available") or 409/503 depending on the tuner host.
    public static func from(_ error: Error) -> LiveTVTuneError {
        if let tune = error as? LiveTVTuneError { return tune }
        if let jellyfin = error as? JellyfinError {
            switch jellyfin {
            case .http(401), .http(403): return .notAllowed
            case .http(404): return .noPlayableStream
            case .http: return .tunerUnavailable
            case .notConnected, .invalidURL: return .network
            case .decoding, .notSupported: return .noPlayableStream
            }
        }
        return .network
    }
}

/// How the client plays a tuned channel. Built from `PlaybackInfo` by
/// `resolve`; carries what the session reports need.
public struct LiveTVPlaybackPlan: Equatable {
    public var channelID: String
    public var url: URL
    public var mediaSourceID: String?
    public var liveStreamID: String?
    public var playSessionID: String?
    /// "Transcode" / "DirectStream" / "DirectPlay" — Jellyfin's PlayMethod.
    public var playMethod: String
    public var transcodeReasons: [String]
    /// "mpeg2video/ac3" — what the tuner sends, for the report.
    public var sourceCodecs: String

    public init(
        channelID: String,
        url: URL,
        mediaSourceID: String? = nil,
        liveStreamID: String? = nil,
        playSessionID: String? = nil,
        playMethod: String,
        transcodeReasons: [String] = [],
        sourceCodecs: String = ""
    ) {
        self.channelID = channelID
        self.url = url
        self.mediaSourceID = mediaSourceID
        self.liveStreamID = liveStreamID
        self.playSessionID = playSessionID
        self.playMethod = playMethod
        self.transcodeReasons = transcodeReasons
        self.sourceCodecs = sourceCodecs
    }

    public var isTranscoding: Bool { playMethod == "Transcode" }

    /// Picks the stream, in order: a source that is already HLS (an M3U
    /// tuner's `.m3u8`), else the tuner's own transport stream when the server
    /// offers it direct (VLCKit plays MPEG-2/AC-3 as broadcast), else the
    /// server's HLS transcode/remux URL.
    public static func resolve(
        _ info: LiveTVPlaybackInfo,
        channelID: String,
        baseURL: URL,
        token: String?
    ) throws -> LiveTVPlaybackPlan {
        if let code = info.errorCode, !code.isEmpty {
            throw code == "NotAllowed" ? LiveTVTuneError.notAllowed : LiveTVTuneError.noPlayableStream
        }
        guard let source = info.mediaSources.first else { throw LiveTVTuneError.noPlayableStream }
        let codecs = (source.mediaStreams ?? [])
            .filter { ["video", "audio"].contains($0.type?.lowercased() ?? "") }
            .compactMap(\.codec)
            .joined(separator: "/")
        let reasons = source.transcodeReasons ?? Self.reasons(fromTranscodingURL: source.transcodingURL)

        // A source that is already HLS (an M3U tuner's `.m3u8`): play it as is.
        if let path = source.path, let url = URL(string: path),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           url.pathExtension.lowercased() == "m3u8" {
            return LiveTVPlaybackPlan(
                channelID: channelID,
                url: url,
                mediaSourceID: source.id,
                liveStreamID: source.liveStreamID,
                playSessionID: info.playSessionID,
                playMethod: "DirectPlay",
                transcodeReasons: [],
                sourceCodecs: codecs
            )
        }
        // Direct: the tuner's transport stream as it is, which VLCKit plays.
        // Built against the active base rather than taken from `Path`: the
        // server writes its own LAN address there (http://192.168.1.50:8096
        // on my server), which is wrong behind a reverse proxy or off the LAN.
        if source.supportsDirectPlay == true || source.supportsDirectStream == true,
           let url = directStreamURL(
               channelID: channelID,
               source: source,
               playSessionID: info.playSessionID,
               baseURL: baseURL,
               token: token
           ) {
            return LiveTVPlaybackPlan(
                channelID: channelID,
                url: url,
                mediaSourceID: source.id,
                liveStreamID: source.liveStreamID,
                playSessionID: info.playSessionID,
                playMethod: "DirectStream",
                transcodeReasons: [],
                sourceCodecs: codecs
            )
        }

        if let relative = source.transcodingURL, !relative.isEmpty,
           let url = absolute(relative, baseURL: baseURL, token: token) {
            // Reasons limited to container/audio mean the video is copied.
            let videoReencoded = reasons.contains { $0.hasPrefix("Video") || $0.contains("Bitrate") || $0.contains("Level") || $0.contains("Profile") }
            return LiveTVPlaybackPlan(
                channelID: channelID,
                url: url,
                mediaSourceID: source.id,
                liveStreamID: source.liveStreamID,
                playSessionID: info.playSessionID,
                playMethod: (videoReencoded || reasons.isEmpty) ? "Transcode" : "DirectStream",
                transcodeReasons: reasons,
                sourceCodecs: codecs
            )
        }
        throw LiveTVTuneError.noPlayableStream
    }

    /// The server's relative `TranscodingUrl` against the active base (which
    /// may carry a reverse-proxy path), with the token attached if the
    /// server left it off.
    static func absolute(_ relative: String, baseURL: URL, token: String?) -> URL? {
        if let url = URL(string: relative), url.scheme != nil { return url }
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let path = relative.hasPrefix("/") ? relative : "/" + relative
        var text = base + path
        let lower = text.lowercased()
        if let token, !token.isEmpty, !lower.contains("apikey="), !lower.contains("api_key=") {
            text += (text.contains("?") ? "&" : "?") + "ApiKey=" + token
        }
        return URL(string: text)
    }

    /// `/Videos/{channel}/stream.ts?static=true&…` — Jellyfin's own route
    /// for a live stream's untouched bytes, authenticated like every other
    /// request (the `LiveStreamFiles` path in `Path` is not).
    static func directStreamURL(
        channelID: String,
        source: LiveTVPlaybackInfo.Source,
        playSessionID: String?,
        baseURL: URL,
        token: String?
    ) -> URL? {
        var query = [URLQueryItem(name: "static", value: "true")]
        if let id = source.id, !id.isEmpty { query.append(URLQueryItem(name: "MediaSourceId", value: id)) }
        if let live = source.liveStreamID, !live.isEmpty { query.append(URLQueryItem(name: "LiveStreamId", value: live)) }
        if let session = playSessionID, !session.isEmpty { query.append(URLQueryItem(name: "PlaySessionId", value: session)) }
        var components = URLComponents()
        components.queryItems = query
        let encodedChannel = channelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? channelID
        return absolute("/Videos/\(encodedChannel)/stream.ts?" + (components.percentEncodedQuery ?? ""), baseURL: baseURL, token: token)
    }

    static func reasons(fromTranscodingURL url: String?) -> [String] {
        guard let url, let components = URLComponents(string: url) else { return [] }
        let value = components.queryItems?.first { $0.name.lowercased() == "transcodereasons" }?.value
        return value?.split(separator: ",").map(String.init) ?? []
    }
}

public enum LiveTVPlaybackEvent: Equatable {
    case start
    case progress(isPaused: Bool)
    case stopped
}
