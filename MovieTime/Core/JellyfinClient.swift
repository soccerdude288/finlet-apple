import Foundation

// MARK: - Errors

public enum JellyfinError: Error, Equatable {
    /// No base URL / user is configured for a call that needs one.
    case notConnected
    /// A URL could not be built from the configured base.
    case invalidURL
    /// The server answered with a non-2xx status code.
    case http(Int)
    /// The response body could not be decoded.
    case decoding(String)
    /// The implementation in use doesn't support this call — the protocol
    /// extension default for endpoints only the real client provides.
    case notSupported
}

// MARK: - JellyfinClient

/// The HTTP client behind every online feature of Movie Time. Conforms to
/// `JellyfinAPI` (Contracts.swift).
public final class JellyfinClient: JellyfinAPI {

    // MARK: State
    // Session state is read from background tasks (download planning,
    // detached playback reports) while the main actor swaps it on failover,
    // so guard it with a lock rather than relying on luck.

    private let stateLock = NSLock()
    private var _baseURL: URL?
    private var _accessToken: String?
    private var _userID: String?
    private var _maxStreamingBitrate = StreamQuality.auto.maxBitrate

    /// The active connection's base URL — swapped on failover.
    public var baseURL: URL? {
        get { stateLock.withLock { _baseURL } }
        set { stateLock.withLock { _baseURL = newValue } }
    }
    public var accessToken: String? {
        get { stateLock.withLock { _accessToken } }
        set { stateLock.withLock { _accessToken = newValue } }
    }
    public var userID: String? {
        get { stateLock.withLock { _userID } }
        set { stateLock.withLock { _userID = newValue } }
    }
    public var maxStreamingBitrate: Int {
        get { stateLock.withLock { _maxStreamingBitrate } }
        set { stateLock.withLock { _maxStreamingBitrate = newValue } }
    }

    private let session: URLSession
    private let deviceID: String

    private static let deviceIDDefaultsKey = "MovieTime.deviceID"

    /// The Fields= value sent with every /Items-style listing request.
    private static let defaultFields =
        "Overview,Genres,Tags,OfficialRating,RunTimeTicks,UserData,PrimaryImageAspectRatio,ChildCount,RecursiveItemCount,DateCreated,Taglines"

    /// API calls fail after 15s instead of URLSession.shared's 60s — a hung
    /// network must become a retryable failure while anyone still cares.
    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    public init(session: URLSession = JellyfinClient.defaultSession, defaults: UserDefaults = .standard) {
        self.session = session
        if let existing = defaults.string(forKey: Self.deviceIDDefaultsKey) {
            self.deviceID = existing
        } else {
            let fresh = UUID().uuidString
            defaults.set(fresh, forKey: Self.deviceIDDefaultsKey)
            self.deviceID = fresh
        }
    }

    // MARK: Auth header

    /// `MediaBrowser Client="MovieTime", Device="Apple TV", DeviceId="…", Version="1.0.10"[, Token="…"]`
    var authorizationHeaderValue: String {
        authorizationHeaderValue(includeToken: true)
    }

    /// The Quick Connect endpoints are unauthenticated by design — they pass
    /// `includeToken: false` so a STALE stored token can't 401 an Initiate
    /// (client/device identity is still required and always attached).
    private func authorizationHeaderValue(includeToken: Bool) -> String {
        authorizationHeaderValue(token: includeToken ? accessToken : nil)
    }

    /// The header with an explicit token: another profile's stored token,
    /// for writing that profile's own prefs without switching sessions.
    private func authorizationHeaderValue(token: String?) -> String {
        var value = "MediaBrowser Client=\"MovieTime\", Device=\"\(Self.deviceName)\", "
            + "DeviceId=\"\(deviceID)\", Version=\"\(Self.appVersion)\""
        if let token, !token.isEmpty {
            value += ", Token=\"\(token)\""
        }
        return value
    }

    /// What the server's Devices and Activity pages show. Apple TVs used to
    /// report "iPad" too, which made device-only playback failures untraceable.
    static var deviceName: String {
        #if os(tvOS)
        "Apple TV"
        #else
        "iPad"
        #endif
    }

    /// Marketing version plus build number, so a server-side report names the
    /// exact build ("1.0.10").
    static let appVersion: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short).\(build)"
    }()

    // MARK: System / users / auth

    public func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo {
        let request = try makeRequest(base: url, path: "System/Info/Public", timeout: timeout)
        return try decode(PublicSystemInfo.self, from: try await send(request))
    }

    public func publicUsers() async throws -> [JellyfinUser] {
        let request = try makeRequest(path: "Users/Public")
        return try decode([JellyfinUser].self, from: try await send(request))
    }

    public func allUsers() async throws -> [JellyfinUser] {
        let request = try makeRequest(path: "Users")
        return try decode([JellyfinUser].self, from: try await send(request))
    }

    /// GET /Users/Me as the holder of `token`, which need not be this
    /// client's own. 401/403/404 means the account or its sign-in is gone —
    /// deleting a user revokes its tokens.
    public func user(forToken token: String) async throws -> JellyfinUser {
        var request = try makeRequest(path: "Users/Me", omitToken: true)
        request.setValue(authorizationHeaderValue(token: token), forHTTPHeaderField: "Authorization")
        return try decode(JellyfinUser.self, from: try await send(request))
    }

    public func currentUser() async throws -> JellyfinUser {
        let request = try makeRequest(path: "Users/Me")
        return try decode(JellyfinUser.self, from: try await send(request))
    }

    public func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        struct Body: Encodable {
            var username: String
            var pw: String
            enum CodingKeys: String, CodingKey {
                case username = "Username"
                case pw = "Pw"
            }
        }
        let body = try JSONEncoder().encode(Body(username: username, pw: password))
        let request = try makeRequest(path: "Users/AuthenticateByName", method: "POST", body: body)
        return try decode(AuthenticationResult.self, from: try await send(request))
    }

    // MARK: Quick Connect (code login)

    /// GET /QuickConnect/Enabled — a bare JSON boolean. The sign-in surfaces
    /// hide the Quick Connect option when the server has it off.
    public func quickConnectEnabled() async throws -> Bool {
        let request = try makeRequest(path: "QuickConnect/Enabled", omitToken: true)
        return try decode(Bool.self, from: try await send(request))
    }

    /// POST /QuickConnect/Initiate — starts an attempt. Unauthenticated, but
    /// the MediaBrowser Authorization header (client/device identity) is
    /// required; `makeRequest` always attaches it. `omitToken` because a
    /// STALE stored token on the header would 401 the whole flow.
    public func quickConnectInitiate() async throws -> QuickConnectResult {
        let request = try makeRequest(
            path: "QuickConnect/Initiate", method: "POST", omitToken: true
        )
        return try decode(QuickConnectResult.self, from: try await send(request))
    }

    /// GET /QuickConnect/Connect?secret= — polls the attempt. An expired or
    /// unknown secret answers 404, which surfaces as `JellyfinError.http`.
    public func quickConnectState(secret: String) async throws -> QuickConnectResult {
        let request = try makeRequest(
            path: "QuickConnect/Connect",
            query: [URLQueryItem(name: "secret", value: secret)],
            omitToken: true
        )
        return try decode(QuickConnectResult.self, from: try await send(request))
    }

    /// POST /Users/AuthenticateWithQuickConnect {Secret} — exchanges an
    /// approved secret for a normal session (token + user).
    public func authenticateWithQuickConnect(secret: String) async throws -> AuthenticationResult {
        struct Body: Encodable {
            var secret: String
            enum CodingKeys: String, CodingKey {
                case secret = "Secret"
            }
        }
        let body = try JSONEncoder().encode(Body(secret: secret))
        let request = try makeRequest(
            path: "Users/AuthenticateWithQuickConnect",
            method: "POST",
            body: body,
            omitToken: true
        )
        return try decode(AuthenticationResult.self, from: try await send(request))
    }

    // MARK: Library browsing

    public func views() async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(path: "Users/\(uid)/Views")
        return try decode(ItemsResult.self, from: try await send(request)).items
    }

    public func items(_ query: ItemQuery) async throws -> [MediaItem] {
        let uid = try requireUserID()
        var q: [URLQueryItem] = []
        if let parentID = query.parentID {
            q.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        q.append(URLQueryItem(name: "userId", value: uid))
        q.append(URLQueryItem(name: "Recursive", value: query.recursive ? "true" : "false"))
        if !query.includeItemTypes.isEmpty {
            let types = query.includeItemTypes.map(\.rawValue).joined(separator: ",")
            q.append(URLQueryItem(name: "IncludeItemTypes", value: types))
        }
        if let sortBy = query.sortBy, !sortBy.isEmpty {
            q.append(URLQueryItem(name: "SortBy", value: sortBy))
            if let sortOrder = query.sortOrder, !sortOrder.isEmpty {
                q.append(URLQueryItem(name: "SortOrder", value: sortOrder))
            }
        }
        if let term = query.searchTerm, !term.isEmpty {
            q.append(URLQueryItem(name: "searchTerm", value: term))
        }
        if !query.genres.isEmpty {
            q.append(URLQueryItem(name: "Genres", value: query.genres.joined(separator: "|")))
        }
        if !query.tags.isEmpty {
            q.append(URLQueryItem(name: "Tags", value: query.tags.joined(separator: "|")))
        }
        if !query.ids.isEmpty {
            q.append(URLQueryItem(name: "Ids", value: query.ids.joined(separator: ",")))
        }
        if !query.personIDs.isEmpty {
            q.append(URLQueryItem(name: "PersonIds", value: query.personIDs.joined(separator: ",")))
        }
        if !query.studioIDs.isEmpty {
            q.append(URLQueryItem(name: "StudioIds", value: query.studioIDs.joined(separator: ",")))
        }
        if let isFavorite = query.isFavorite {
            q.append(URLQueryItem(name: "IsFavorite", value: isFavorite ? "true" : "false"))
        }
        if let limit = query.limit {
            q.append(URLQueryItem(name: "Limit", value: String(limit)))
        }
        // Show every movie in flat grids. When a library has "Group movies into
        // collections" enabled, Jellyfin otherwise collapses box-set members
        // into their collection and omits them from the flat list (e.g. the
        // Movies grid returned 33 of 125). Finlet has a dedicated Collections
        // library, so it always wants the full, uncollapsed list here.
        q.append(URLQueryItem(name: "CollapseBoxSetItems", value: "false"))
        q.append(URLQueryItem(name: "Fields", value: Self.defaultFields))

        let request = try makeRequest(path: "Items", query: q)
        return try decode(ItemsResult.self, from: try await send(request)).items
    }

    /// Genre and tag facets. Asks `Items/Filters2` first: Jellyfin 12.4
    /// answers the legacy `Items/Filters` with EMPTY lists (Browse lost
    /// its genres and Home its genre rows, silently, because empty is a
    /// success). The legacy route is the fallback when Filters2 fails (older
    /// servers, the mock without it) or comes back empty; an empty Filters2
    /// answer still wins over a failed fallback.
    public func filters() async throws -> QueryFilters {
        let uid = try requireUserID()
        let query = [
            URLQueryItem(name: "userId", value: uid),
            URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series,Video"),
            URLQueryItem(name: "Recursive", value: "true"),
        ]
        var modern: QueryFilters?
        var modernError: Error?
        do {
            let request = try makeRequest(path: "Items/Filters2", query: query)
            modern = try decode(QueryFilters.self, from: try await send(request))
        } catch {
            modernError = error
        }
        if let modern, !modern.isEmpty { return modern }
        do {
            let request = try makeRequest(path: "Items/Filters", query: query)
            return try decode(QueryFilters.self, from: try await send(request))
        } catch {
            if let modern { return modern }
            throw modernError ?? error
        }
    }

    public func item(id: String) async throws -> MediaItem {
        let uid = try requireUserID()
        let request = try makeRequest(path: "Users/\(uid)/Items/\(id)")
        return try decode(MediaItem.self, from: try await send(request))
    }

    public func resumeItems() async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Users/\(uid)/Items/Resume",
            query: [URLQueryItem(name: "Fields", value: Self.defaultFields)]
        )
        return try decode(ItemsResult.self, from: try await send(request)).items
    }

    public func latestItems(limit: Int) async throws -> [MediaItem] {
        let uid = try requireUserID()
        // /Items/Latest returns a bare array (not an ItemsResult wrapper).
        let request = try makeRequest(
            path: "Users/\(uid)/Items/Latest",
            query: [
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                URLQueryItem(name: "Fields", value: Self.defaultFields),
            ]
        )
        return try decode([MediaItem].self, from: try await send(request))
    }

    public func nextUp(seriesID: String?) async throws -> [MediaItem] {
        let uid = try requireUserID()
        var q = [URLQueryItem(name: "userId", value: uid)]
        if let seriesID {
            q.append(URLQueryItem(name: "seriesId", value: seriesID))
        }
        q.append(URLQueryItem(name: "Fields", value: Self.defaultFields))
        let request = try makeRequest(path: "Shows/NextUp", query: q)
        return try decode(ItemsResult.self, from: try await send(request)).items
    }

    /// Server-local extras of an item (behind-the-scenes, sing-alongs).
    /// Returns a bare array of ordinary playable items — they resolve and
    /// play exactly like any other item.
    public func specialFeatures(itemID: String) async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Items/\(itemID)/SpecialFeatures",
            query: [URLQueryItem(name: "userId", value: uid)]
        )
        return try decode([MediaItem].self, from: try await send(request))
    }

    /// "More like this" — the server's similarity picks for an item.
    public func similar(itemID: String, limit: Int) async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Items/\(itemID)/Similar",
            query: [
                URLQueryItem(name: "userId", value: uid),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: Self.defaultFields),
            ]
        )
        return try decode(ItemsResult.self, from: try await send(request)).items
    }

    /// Trailers stored on the server for an item — a bare array of playable
    /// items (they resolve and play like extras).
    public func localTrailers(itemID: String) async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Items/\(itemID)/LocalTrailers",
            query: [URLQueryItem(name: "userId", value: uid)]
        )
        return try decode([MediaItem].self, from: try await send(request))
    }

    public func episodes(seriesID: String) async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Shows/\(seriesID)/Episodes",
            query: [
                URLQueryItem(name: "userId", value: uid),
                URLQueryItem(name: "Fields", value: "Overview,RunTimeTicks,UserData"),
            ]
        )
        return try decode(ItemsResult.self, from: try await send(request)).items
    }

    /// Theme songs of an item (`GET /Items/{id}/ThemeMedia`), inherited
    /// from the parent (an episode/season answers with the series theme).
    /// The tvOS detail ambience plays the first one quietly.
    public func themeMedia(itemID: String) async throws -> [MediaItem] {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Items/\(itemID)/ThemeMedia",
            query: [
                URLQueryItem(name: "userId", value: uid),
                URLQueryItem(name: "InheritFromParent", value: "true"),
            ]
        )
        let result = try decode(AllThemeMediaResult.self, from: try await send(request))
        return result.themeSongsResult?.items ?? []
    }

    // MARK: Images

    public func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? {
        guard let baseURL else { return nil }
        var q: [URLQueryItem] = [
            URLQueryItem(name: "fillWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90"),
        ]
        if let tag, !tag.isEmpty {
            q.append(URLQueryItem(name: "tag", value: tag))
        }
        return try? buildURL(base: baseURL, path: "Items/\(itemID)/Images/\(kind.rawValue)", query: q)
    }

    /// A user's profile picture (`/Users/{id}/Images/Primary`) — the server
    /// serves these without auth (the login screen shows them pre-sign-in),
    /// so a plain AsyncImage fetch through the URLCache-backed shared
    /// session works.
    public func userImageURL(userID: String, tag: String?, maxWidth: Int) -> URL? {
        guard let baseURL else { return nil }
        var q: [URLQueryItem] = [
            URLQueryItem(name: "fillWidth", value: String(maxWidth)),
            URLQueryItem(name: "quality", value: "90"),
        ]
        if let tag, !tag.isEmpty {
            q.append(URLQueryItem(name: "tag", value: tag))
        }
        return try? buildURL(base: baseURL, path: "Users/\(userID)/Images/Primary", query: q)
    }

    // MARK: Playback

    public func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?
    ) async throws -> PlaybackInfoResponse {
        try await playbackInfo(
            itemID: itemID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            profile: nil
        )
    }

    public func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?
    ) async throws -> PlaybackInfoResponse {
        try await playbackInfo(
            itemID: itemID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            profile: profile,
            mediaSourceID: nil
        )
    }

    public func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?,
        mediaSourceID: String?
    ) async throws -> PlaybackInfoResponse {
        let uid = try requireUserID()
        struct Body: Encodable {
            var deviceProfile: DeviceProfile
            enum CodingKeys: String, CodingKey {
                case deviceProfile = "DeviceProfile"
            }
        }
        // A custom profile (e.g. chromecast) carries its own bitrate ceiling;
        // the device profile uses the "Streaming quality" setting.
        let bitrate = profile?.maxStreamingBitrate ?? maxStreamingBitrate
        let body = try JSONEncoder().encode(Body(
            deviceProfile: profile ?? .movieTime(maxStreamingBitrate: bitrate)
        ))
        var query = [
            URLQueryItem(name: "userId", value: uid),
            // Sent as a query param too — some server versions only honor
            // the explicit MaxStreamingBitrate when deciding direct play.
            URLQueryItem(name: "MaxStreamingBitrate", value: String(bitrate)),
        ]
        // Without this the server answers with every version and the first
        // one wins — for a 2D/3D title, always the 2D.
        if let mediaSourceID, !mediaSourceID.isEmpty {
            query.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceID))
        }
        if let audioStreamIndex {
            query.append(URLQueryItem(name: "AudioStreamIndex", value: String(audioStreamIndex)))
        }
        if let subtitleStreamIndex {
            query.append(URLQueryItem(name: "SubtitleStreamIndex", value: String(subtitleStreamIndex)))
            // AVPlayer can't sideload external srt/PGS onto a direct-played
            // file. Disabling direct play makes the server answer with HLS
            // that carries the subtitle (text → segment/HLS delivery, image
            // → burn-in), which IS how this client plays chosen subtitles.
            // Index -1 is the explicit "no subtitles" sentinel — there is
            // nothing to deliver, so direct play stays allowed.
            if subtitleStreamIndex >= 0 {
                query.append(URLQueryItem(name: "EnableDirectPlay", value: "false"))
            }
        }
        let request = try makeRequest(
            path: "Items/\(itemID)/PlaybackInfo",
            method: "POST",
            query: query,
            body: body
        )
        return try decode(PlaybackInfoResponse.self, from: try await send(request))
    }

    public func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? {
        guard let baseURL else { return nil }
        let fileName = container.map { "stream.\($0)" } ?? "stream"
        var q = [URLQueryItem(name: "static", value: "true")]
        if let mediaSourceID, !mediaSourceID.isEmpty {
            q.append(URLQueryItem(name: "mediaSourceId", value: mediaSourceID))
        }
        if let token = accessToken, !token.isEmpty {
            q.append(URLQueryItem(name: "ApiKey", value: token))
        }
        return try? buildURL(base: baseURL, path: "Videos/\(itemID)/\(fileName)", query: q)
    }

    /// Audio stream for a music item (theme songs) via the universal
    /// endpoint: direct-plays containers AVPlayer handles, else the server
    /// answers with an HLS/AAC transcode.
    public func audioStreamURL(itemID: String) -> URL? {
        guard let baseURL else { return nil }
        var q: [URLQueryItem] = [
            URLQueryItem(name: "DeviceId", value: deviceID),
            URLQueryItem(name: "Container", value: "mp3,aac,m4a|aac,m4b|aac,flac,wav"),
            URLQueryItem(name: "TranscodingContainer", value: "mp4"),
            URLQueryItem(name: "TranscodingProtocol", value: "hls"),
            URLQueryItem(name: "AudioCodec", value: "aac"),
        ]
        if let userID, !userID.isEmpty {
            q.append(URLQueryItem(name: "UserId", value: userID))
        }
        if let token = accessToken, !token.isEmpty {
            q.append(URLQueryItem(name: "ApiKey", value: token))
        }
        return try? buildURL(base: baseURL, path: "Audio/\(itemID)/universal", query: q)
    }

    /// `GET /Videos/{itemId}/Trickplay/{width}/{index}.jpg` — one tile sheet.
    public func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? {
        guard let baseURL else { return nil }
        var q: [URLQueryItem] = []
        if let mediaSourceID, !mediaSourceID.isEmpty {
            q.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceID))
        }
        if let token = accessToken, !token.isEmpty {
            q.append(URLQueryItem(name: "ApiKey", value: token))
        }
        return try? buildURL(
            base: baseURL,
            path: "Videos/\(itemID)/Trickplay/\(width)/\(index).jpg",
            query: q
        )
    }

    /// The segment types asked for, one `includeSegmentTypes` query item
    /// EACH. Jellyfin binds the parameter as an array; 12.4 answers one
    /// comma-joined value with 400 ("The value … is invalid"), which callers
    /// swallowed as "no segments" and Skip Intro silently never appeared.
    static let mediaSegmentTypes = ["Intro", "Outro", "Recap", "Preview", "Commercial"]

    /// Intro/credits/etc. segments. Servers older than 10.10 404 here —
    /// callers treat any failure as "no segments".
    public func mediaSegments(itemID: String) async throws -> [MediaSegment] {
        let request = try makeRequest(
            path: "MediaSegments/\(itemID)",
            query: Self.mediaSegmentTypes.map {
                URLQueryItem(name: "includeSegmentTypes", value: $0)
            }
        )
        return try decode(MediaSegmentsResult.self, from: try await send(request)).items
    }

    // MARK: Downloads

    public func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan {
        try await downloadPlan(for: item, quality: quality, mediaSourceID: nil)
    }

    public func downloadPlan(
        for item: MediaItem,
        quality: DownloadQuality,
        mediaSourceID: String?
    ) async throws -> DownloadPlan {
        guard let baseURL else { throw JellyfinError.notConnected }
        var mediaSourceID = mediaSourceID
        var info = try await playbackInfo(
            itemID: item.id,
            audioStreamIndex: nil,
            subtitleStreamIndex: nil,
            profile: nil,
            mediaSourceID: mediaSourceID
        )
        // The server answers a version id it no longer has with no sources at
        // all (ids change when it updates or rescans). Fall back to the
        // item's own file rather than building a plan from nothing.
        if let requested = mediaSourceID, !info.mediaSources.contains(where: { $0.id == requested }) {
            mediaSourceID = nil
            info = try await playbackInfo(
                itemID: item.id,
                audioStreamIndex: nil,
                subtitleStreamIndex: nil,
                profile: nil,
                mediaSourceID: nil
            )
        }
        // The one version being saved. Everything below reads this, never
        // `info.mediaSources.first`, which is the primary version whichever
        // one was asked for.
        let chosen = MediaSourceInfo.select(info.mediaSources, id: mediaSourceID)
        // `Items/{id}/Download` serves the file of the ITEM it is given, and
        // ignores a `mediaSourceId` query (verified against Jellyfin 10.11.6).
        // A version's own source id is a valid item id there, so the saved
        // file is the version that was chosen. The primary's id is the item's.
        // Only a version that was asked for AND came back moves the path; with
        // no choice the item's own id stays, exactly as before versions.
        let downloadID = mediaSourceID.flatMap { $0 == chosen?.id ? $0 : nil } ?? item.id

        let directContainers: Set<String> = ["mp4", "m4v", "mov"]
        let directSource = (chosen.map { [$0] } ?? []).first { source in
            guard source.supportsDirectPlay == true,
                  let container = source.container?.lowercased()
            else { return false }
            return directContainers.contains(container)
        }

        var apiKey: [URLQueryItem] = []
        if let token = accessToken, !token.isEmpty {
            apiKey.append(URLQueryItem(name: "ApiKey", value: token))
        }

        // Original: download the exact source file as-is (whatever container),
        // never transcoding — the user explicitly asked for full quality.
        if quality.isOriginal {
            let source = chosen
            let container = VideoMediaInfo.primaryContainer(source?.container) ?? "mp4"
            PlaybackLog.logger.info("download plan \(item.id, privacy: .public): original file (\(container, privacy: .public)) source=\(downloadID, privacy: .public)")
            let url = try buildURL(base: baseURL, path: "Items/\(downloadID)/Download", query: apiKey)
            return DownloadPlan(videoURL: url, fileExtension: container, expectedBytes: source?.size)
        }

        // A tier the file is already under is just Original; one it is NOT
        // under has to be re-encoded, which the direct-file and remux
        // shortcuts below would silently skip (they ignore `quality`). With
        // no runtime or size to compare, keep the old shortcuts.
        let mustTranscode = quality.shrinks(
            runtimeTicks: item.runTimeTicks,
            sourceSize: chosen?.size
        ) == true

        if !mustTranscode, let source = directSource, let container = source.container?.lowercased() {
            // Direct-play compatible original file → download it as-is.
            PlaybackLog.logger.info("download plan \(item.id, privacy: .public): original file (\(container, privacy: .public)) source=\(downloadID, privacy: .public)")
            let url = try buildURL(base: baseURL, path: "Items/\(downloadID)/Download", query: apiKey)
            return DownloadPlan(videoURL: url, fileExtension: container, expectedBytes: source.size)
        }

        let source = chosen
        var sourceQuery: [URLQueryItem] = []
        if let id = source?.id, !id.isEmpty {
            sourceQuery.append(URLQueryItem(name: "mediaSourceId", value: id))
        }

        // Remux tier: the video codec already plays on this device (just the
        // container/audio doesn't) → ask for an MP4 with the video stream
        // copied, transcoding only audio. Full quality, far faster, and far
        // lighter on the server than a re-encode. No bitrate cap — copying
        // keeps the original stream by definition.
        let videoCodec = source?.mediaStreams?
            .first { $0.type?.lowercased() == "video" }?
            .codec?.lowercased()
        if !mustTranscode, let videoCodec, PlaybackSelector.videoCopyCodecs.contains(videoCodec) {
            PlaybackLog.logger.info("download plan \(item.id, privacy: .public): remux (copy \(videoCodec, privacy: .public) video)")
            let q = apiKey + sourceQuery + [
                URLQueryItem(name: "VideoCodec", value: "h264,hevc"),
                URLQueryItem(name: "AudioCodec", value: "aac,ac3,eac3"),
                URLQueryItem(name: "AllowVideoStreamCopy", value: "true"),
                URLQueryItem(name: "AllowAudioStreamCopy", value: "true"),
                URLQueryItem(name: "static", value: "false"),
            ]
            let url = try buildURL(base: baseURL, path: "Videos/\(item.id)/stream.mp4", query: q)
            return DownloadPlan(videoURL: url, fileExtension: "mp4", expectedBytes: nil)
        }

        // Last resort: ask the server for a static, iOS-compatible MP4.
        PlaybackLog.logger.info("download plan \(item.id, privacy: .public): transcode (video=\(videoCodec ?? "unknown", privacy: .public))")
        let q = apiKey + sourceQuery + [
            URLQueryItem(name: "VideoCodec", value: "h264"),
            URLQueryItem(name: "AudioCodec", value: "aac"),
            // `VideoBitRate` is the name Jellyfin's stream endpoint reads;
            // `MaxVideoBitRate` is not one of its parameters, so on its own
            // the server saw no bitrate at all ("-b:v 0", verified against
            // 12.4.0 on my server) and fell back to a 416-wide frame whatever
            // the tier. Both are sent: the first is honoured, the second is
            // kept for servers that read it.
            URLQueryItem(name: "VideoBitRate", value: String(quality.maxBitrate)),
            URLQueryItem(name: "MaxVideoBitRate", value: String(quality.maxBitrate)),
            URLQueryItem(name: "static", value: "false"),
        ] + (quality.maxFrame.map {
            [URLQueryItem(name: "MaxWidth", value: String($0.width)),
             URLQueryItem(name: "MaxHeight", value: String($0.height))]
        } ?? [])
        let url = try buildURL(base: baseURL, path: "Videos/\(item.id)/stream.mp4", query: q)
        return DownloadPlan(videoURL: url, fileExtension: "mp4", expectedBytes: nil)
    }

    // MARK: Playback reporting (best-effort, never throws)

    public func reportPlaybackStart(itemID: String, positionSeconds: Double) async {
        await reportPlaybackStart(itemID: itemID, positionSeconds: positionSeconds, context: nil)
    }

    public func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {
        await reportPlaybackProgress(itemID: itemID, positionSeconds: positionSeconds, isPaused: isPaused, context: nil)
    }

    public func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {
        await reportPlaybackStopped(itemID: itemID, positionSeconds: positionSeconds, context: nil)
    }

    public func reportPlaybackStart(
        itemID: String, positionSeconds: Double, context: PlaybackReportContext?
    ) async {
        await report(path: "Sessions/Playing", itemID: itemID, positionSeconds: positionSeconds, isPaused: nil, context: context)
    }

    public func reportPlaybackProgress(
        itemID: String, positionSeconds: Double, isPaused: Bool, context: PlaybackReportContext?
    ) async {
        await report(path: "Sessions/Playing/Progress", itemID: itemID, positionSeconds: positionSeconds, isPaused: isPaused, context: context)
    }

    public func reportPlaybackStopped(
        itemID: String, positionSeconds: Double, context: PlaybackReportContext?
    ) async {
        await report(path: "Sessions/Playing/Stopped", itemID: itemID, positionSeconds: positionSeconds, isPaused: nil, context: context)
    }

    private struct PlaybackReportBody: Encodable {
        var itemID: String
        var positionTicks: Int64
        var isPaused: Bool?
        var playSessionID: String?
        var mediaSourceID: String?
        var playMethod: String?

        enum CodingKeys: String, CodingKey {
            case itemID = "ItemId"
            case positionTicks = "PositionTicks"
            case isPaused = "IsPaused"
            case playSessionID = "PlaySessionId"
            case mediaSourceID = "MediaSourceId"
            case playMethod = "PlayMethod"
        }
    }

    private func report(
        path: String,
        itemID: String,
        positionSeconds: Double,
        isPaused: Bool?,
        context: PlaybackReportContext?
    ) async {
        do {
            let body = try JSONEncoder().encode(PlaybackReportBody(
                itemID: itemID,
                positionTicks: JellyfinTicks.ticks(fromSeconds: positionSeconds),
                isPaused: isPaused,
                playSessionID: context?.playSessionID,
                mediaSourceID: context?.mediaSourceID,
                playMethod: context?.playMethod
            ))
            let request = try makeRequest(path: path, method: "POST", body: body)
            _ = try await send(request)
        } catch {
            // Best-effort: resume state is reconciled later; swallow errors.
        }
    }

    // MARK: Image data (trickplay tile sheets etc.)

    /// Fetches through the client's own session with the Authorization
    /// header attached, so servers behind header-auth proxies work.
    public func imageData(at url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(authorizationHeaderValue, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JellyfinError.http(http.statusCode)
        }
        return data
    }

    // MARK: Favorites / played

    public func setFavorite(itemID: String, isFavorite: Bool) async throws {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Users/\(uid)/FavoriteItems/\(itemID)",
            method: isFavorite ? "POST" : "DELETE"
        )
        _ = try await send(request)
    }

    public func markPlayed(itemID: String, played: Bool) async throws {
        let uid = try requireUserID()
        let request = try makeRequest(
            path: "Users/\(uid)/PlayedItems/\(itemID)",
            method: played ? "POST" : "DELETE"
        )
        _ = try await send(request)
    }

    // MARK: - Client log upload

    /// POST /ClientLog/Document — ships a diagnostics report into the
    /// server's log directory so it can be read alongside the server logs.
    /// NOTE: the server setting "Allow client log upload" (Dashboard →
    /// General) must be enabled, or the server returns 403 — callers treat
    /// failure as non-fatal (diagnostics are best-effort by nature).
    public func uploadClientLog(filename: String, contents: String) async throws -> String {
        // makeRequest stamps Content-Type application/json for bodies; this
        // endpoint wants the raw text, so override after.
        var request = try makeRequest(
            path: "ClientLog/Document",
            method: "POST",
            body: Data(contents.utf8)
        )
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        let data = try await send(request)
        // The server names the file itself (the request filename is only a
        // local label); fall back to it when the body yields nothing.
        return Self.clientLogFileName(fromResponse: data) ?? filename
    }

    /// Parses ClientLogDocumentResponseDto (`{"FileName": "..."}`) from an
    /// upload response. Tolerates empty or non-JSON success bodies (older /
    /// proxied servers) by returning nil. Static + pure so it is testable
    /// without a network.
    static func clientLogFileName(fromResponse data: Data) -> String? {
        guard !data.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        // Jellyfin serializes PascalCase; accept camelCase defensively.
        return (object["FileName"] as? String) ?? (object["fileName"] as? String)
    }

    // MARK: - DisplayPreferences (server-side per-user key/value)

    /// Our private prefs bag. `client` namespaces it so we never collide with
    /// the Jellyfin web client's own "usersettings".
    private static let displayPrefsID = "usersettings"
    private static let displayPrefsClient = "MovieTime"

    private func displayPreferencesQuery(uid: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "userId", value: uid),
            URLQueryItem(name: "client", value: Self.displayPrefsClient),
        ]
    }

    private func fetchDisplayPreferences(
        userID: String? = nil,
        token: String? = nil
    ) async throws -> DisplayPreferencesDto {
        let uid = try userID ?? requireUserID()
        var request = try makeRequest(
            path: "DisplayPreferences/\(Self.displayPrefsID)",
            query: displayPreferencesQuery(uid: uid)
        )
        if let token { request.setValue(authorizationHeaderValue(token: token), forHTTPHeaderField: "Authorization") }
        return try decode(DisplayPreferencesDto.self, from: try await send(request))
    }

    public func customPrefs(userID: String?, token: String?) async throws -> [String: String] {
        try await fetchDisplayPreferences(userID: userID, token: token).customPrefs ?? [:]
    }

    public func setCustomPrefs(
        _ values: [String: String?],
        userID: String?,
        token: String?
    ) async throws {
        let uid = try userID ?? requireUserID()
        // Read-modify-write so sibling prefs survive; all `values` go up in
        // one POST. The DTO's map is non-optional, so a blanked key is sent
        // as "" (the readers treat empty as absent).
        var dto = (try? await fetchDisplayPreferences(userID: uid, token: token)) ?? DisplayPreferencesDto()
        var prefs = dto.customPrefs ?? [:]
        for (key, value) in values { prefs[key] = value ?? "" }
        dto.customPrefs = prefs
        dto.id = dto.id ?? Self.displayPrefsID
        dto.client = dto.client ?? Self.displayPrefsClient
        var request = try makeRequest(
            path: "DisplayPreferences/\(Self.displayPrefsID)",
            method: "POST",
            query: displayPreferencesQuery(uid: uid),
            body: try JSONEncoder().encode(dto)
        )
        if let token { request.setValue(authorizationHeaderValue(token: token), forHTTPHeaderField: "Authorization") }
        _ = try await send(request)
    }

    public func customPref(key: String) async throws -> String? {
        try await fetchDisplayPreferences().customPrefs?[key]
    }

    public func setCustomPref(key: String, value: String) async throws {
        let uid = try requireUserID()
        // Read-modify-write so a sibling pref is never clobbered. If the GET
        // fails (no prefs yet) start from a fresh object.
        var dto = (try? await fetchDisplayPreferences()) ?? DisplayPreferencesDto()
        var prefs = dto.customPrefs ?? [:]
        prefs[key] = value
        dto.customPrefs = prefs
        dto.id = dto.id ?? Self.displayPrefsID
        dto.client = dto.client ?? Self.displayPrefsClient
        let request = try makeRequest(
            path: "DisplayPreferences/\(Self.displayPrefsID)",
            method: "POST",
            query: displayPreferencesQuery(uid: uid),
            body: try JSONEncoder().encode(dto)
        )
        _ = try await send(request)
    }

    // MARK: - Request plumbing

    private func requireUserID() throws -> String {
        guard let userID, !userID.isEmpty else { throw JellyfinError.notConnected }
        return userID
    }

    private func buildURL(base: URL, path: String, query: [URLQueryItem]) throws -> URL {
        var url = base
        for segment in path.split(separator: "/") {
            url.appendPathComponent(String(segment))
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw JellyfinError.invalidURL
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let final = components.url else { throw JellyfinError.invalidURL }
        return final
    }

    private func makeRequest(
        base: URL? = nil,
        path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        timeout: TimeInterval? = nil,
        omitToken: Bool = false
    ) throws -> URLRequest {
        guard let resolvedBase = base ?? baseURL else { throw JellyfinError.notConnected }
        var request = URLRequest(url: try buildURL(base: resolvedBase, path: path, query: query))
        request.httpMethod = method
        request.setValue(
            authorizationHeaderValue(includeToken: !omitToken),
            forHTTPHeaderField: "Authorization"
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let timeout {
            request.timeoutInterval = timeout
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.http(-1)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw JellyfinError.http(http.statusCode)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw JellyfinError.decoding(String(describing: error))
        }
    }
}
