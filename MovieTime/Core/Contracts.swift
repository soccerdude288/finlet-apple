import Foundation
import Combine

// MARK: - Shared service contracts
// These protocols are the seams between the API layer, the download engine,
// discovery/reachability, and the app store. Implementations live in their
// own files; this file defines the shapes they agree on.

public enum ImageKind: String, Codable {
    case primary = "Primary"
    case backdrop = "Backdrop"
    case thumb = "Thumb"
    case logo = "Logo"
}

/// How to fetch one item's video for offline storage.
public struct DownloadPlan {
    public var videoURL: URL
    public var fileExtension: String
    public var expectedBytes: Int64?

    public init(videoURL: URL, fileExtension: String, expectedBytes: Int64? = nil) {
        self.videoURL = videoURL
        self.fileExtension = fileExtension
        self.expectedBytes = expectedBytes
    }
}

/// Parameters for GET /Items.
public struct ItemQuery {
    public var parentID: String?
    public var includeItemTypes: [JellyfinItemType]
    public var recursive: Bool
    public var searchTerm: String?
    public var genres: [String]
    public var tags: [String]
    /// Exact item ids to fetch (`Ids=` on /Items) — the favorites surfaces
    /// use this so a hearted set never requires a full-library walk.
    public var ids: [String]
    public var sortBy: String?
    /// `SortOrder=`. One value per `sortBy` field, comma-joined
    /// ("Descending,Ascending" for "DateCreated,SortName": newest first,
    /// A–Z among ties). Nil leaves the server default (ascending).
    public var sortOrder: String?
    public var limit: Int?
    /// `PersonIds=` — a person's filmography (cast/crew pages).
    public var personIDs: [String]
    /// `StudioIds=` — everything from one studio.
    public var studioIDs: [String]
    /// `IsFavorite=true` — the user's SERVER favorites (set in any client).
    public var isFavorite: Bool?

    public init(
        parentID: String? = nil,
        includeItemTypes: [JellyfinItemType] = [],
        recursive: Bool = true,
        searchTerm: String? = nil,
        genres: [String] = [],
        tags: [String] = [],
        ids: [String] = [],
        sortBy: String? = "SortName",
        sortOrder: String? = nil,
        limit: Int? = nil,
        personIDs: [String] = [],
        studioIDs: [String] = [],
        isFavorite: Bool? = nil
    ) {
        self.parentID = parentID
        self.includeItemTypes = includeItemTypes
        self.recursive = recursive
        self.searchTerm = searchTerm
        self.genres = genres
        self.tags = tags
        self.ids = ids
        self.sortBy = sortBy
        self.sortOrder = sortOrder
        self.limit = limit
        self.personIDs = personIDs
        self.studioIDs = studioIDs
        self.isFavorite = isFavorite
    }

    /// Newest additions first, A–Z among items added together — Home's
    /// library rows ("New in Movies").
    public static let recentlyAddedSortBy = "DateCreated,SortName"
    public static let recentlyAddedSortOrder = "Descending,Ascending"
}

public protocol JellyfinAPI: AnyObject {
    /// The active connection's base URL — swapped on failover.
    var baseURL: URL? { get set }
    var accessToken: String? { get set }
    var userID: String? { get set }
    /// Streaming bitrate ceiling declared to the server in PlaybackInfo
    /// requests — set from the "Streaming quality" setting.
    var maxStreamingBitrate: Int { get set }

    /// Probe any host (not just the active one) — used for reachability checks.
    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo
    func publicUsers() async throws -> [JellyfinUser]
    func allUsers() async throws -> [JellyfinUser]
    /// The signed-in user's own fresh record (GET /Users/Me) — the one user
    /// any token may always fetch. Sessions entered with a stored token
    /// never re-authenticate, so this is how their cached record gets
    /// corrected. Defaulted below so test doubles need no extra code.
    func currentUser() async throws -> JellyfinUser
    /// The account `token` belongs to, or an `http(401/403/404)` error when it
    /// no longer exists. Defaulted below so test doubles need nothing.
    func user(forToken token: String) async throws -> JellyfinUser
    func authenticate(username: String, password: String) async throws -> AuthenticationResult

    /// Quick Connect (code login): whether the server has it enabled (GET
    /// /QuickConnect/Enabled — the sign-in surfaces hide the option when
    /// false), start an attempt (POST /QuickConnect/Initiate → code+secret),
    /// poll its state (GET /QuickConnect/Connect?secret=), and exchange an
    /// approved secret for a session (POST /Users/AuthenticateWithQuickConnect).
    /// All defaulted below so test doubles need no extra code.
    func quickConnectEnabled() async throws -> Bool
    func quickConnectInitiate() async throws -> QuickConnectResult
    func quickConnectState(secret: String) async throws -> QuickConnectResult
    func authenticateWithQuickConnect(secret: String) async throws -> AuthenticationResult

    func views() async throws -> [MediaItem]
    func items(_ query: ItemQuery) async throws -> [MediaItem]
    /// The genre/tag facets the server actually has (GET /Items/Filters2,
    /// falling back to the legacy /Items/Filters — see `QueryFilters`).
    func filters() async throws -> QueryFilters
    func item(id: String) async throws -> MediaItem
    func resumeItems() async throws -> [MediaItem]
    /// Recently added items across the user's libraries (GET
    /// /Users/{id}/Items/Latest). Defaulted to [] below so test doubles need
    /// no extra code; the real client overrides it.
    func latestItems(limit: Int) async throws -> [MediaItem]
    func nextUp(seriesID: String?) async throws -> [MediaItem]
    func episodes(seriesID: String) async throws -> [MediaItem]
    /// Server-local extras (behind-the-scenes, sing-alongs) of an item —
    /// ordinary playable items (GET /Items/{id}/SpecialFeatures). Defaulted
    /// to [] below so test doubles need no extra code.
    func specialFeatures(itemID: String) async throws -> [MediaItem]
    /// "More like this" (GET /Items/{id}/Similar). Defaulted to [] below.
    func similar(itemID: String, limit: Int) async throws -> [MediaItem]
    /// Trailers stored on the server next to an item (GET
    /// /Items/{id}/LocalTrailers): ordinary playable items. Gate them on
    /// the parent's rating like extras. Defaulted to [] below.
    func localTrailers(itemID: String) async throws -> [MediaItem]
    /// Theme songs of an item (GET /Items/{id}/ThemeMedia, inherited from
    /// the parent) — the tvOS detail ambience. Defaulted to [] below.
    func themeMedia(itemID: String) async throws -> [MediaItem]
    /// Audio stream URL for a music item (theme songs) via
    /// /Audio/{id}/universal. Defaulted to nil below.
    func audioStreamURL(itemID: String) -> URL?

    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL?
    /// A Jellyfin USER's profile picture (`/Users/{id}/Images/Primary`) —
    /// the server-side avatar fallback when a profile has no chosen local
    /// avatar character. Defaulted to nil below so test doubles need no
    /// extra code.
    func userImageURL(userID: String, tag: String?, maxWidth: Int) -> URL?
    /// `audioStreamIndex` re-requests the stream with a specific audio track
    /// (server-driven playback only — direct play switches client-side).
    /// `subtitleStreamIndex` selects a server-side subtitle stream; the
    /// request then also disables direct play so the server answers with an
    /// HLS stream that carries (or burns in) the subtitle.
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?
    ) async throws -> PlaybackInfoResponse
    /// `profile` resolves playback for a DIFFERENT device than this one —
    /// e.g. `DeviceProfile.chromecast()` when the stream's real consumer is a
    /// cast device. Nil means this device's own profile. (Has a default
    /// implementation that ignores the profile, so test doubles only need
    /// the three-argument variant.)
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?
    ) async throws -> PlaybackInfoResponse
    /// Same, for ONE version of a title that has several (2D / 3D …). The
    /// server then answers with just that media source. Nil asks for the
    /// item's own, as above. Defaulted below so test doubles need nothing.
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?,
        mediaSourceID: String?
    ) async throws -> PlaybackInfoResponse
    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL?
    /// One trickplay tile-sheet image (Jellyfin 10.9+).
    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL?
    /// Intro/credits segments (Jellyfin 10.10+); [] when the server has none.
    func mediaSegments(itemID: String) async throws -> [MediaSegment]
    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan
    /// The plan for one version of a multi-version title (see `playbackInfo`).
    /// Defaulted in the extension.
    func downloadPlan(
        for item: MediaItem,
        quality: DownloadQuality,
        mediaSourceID: String?
    ) async throws -> DownloadPlan

    func reportPlaybackStart(itemID: String, positionSeconds: Double) async
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async
    /// Context-carrying variants: `context` ties the report to the
    /// PlaybackInfo session (PlaySessionId/MediaSourceId/PlayMethod) so the
    /// server can attribute the session and clean up transcodes. Defaulted
    /// below to forward to the plain variants so test doubles need no code.
    func reportPlaybackStart(itemID: String, positionSeconds: Double, context: PlaybackReportContext?) async
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool, context: PlaybackReportContext?) async
    func reportPlaybackStopped(itemID: String, positionSeconds: Double, context: PlaybackReportContext?) async
    func setFavorite(itemID: String, isFavorite: Bool) async throws
    func markPlayed(itemID: String, played: Bool) async throws

    /// Fetch a small server image (e.g. a trickplay tile sheet) through the
    /// client's own session so header-authenticated servers work. Defaulted
    /// below to a plain URLSession fetch for test doubles.
    func imageData(at url: URL) async throws -> Data

    /// Per-user key/value persisted server-side via Jellyfin's
    /// DisplayPreferences `CustomPrefs` bag — lets a small setting (e.g. the
    /// chosen avatar emoji) follow the user across devices. Defaulted to a
    /// no-op below so test doubles need no extra code.
    func customPref(key: String) async throws -> String?
    func setCustomPref(key: String, value: String) async throws

    /// The whole CustomPrefs bag for `userID` (nil = the signed-in user),
    /// authenticated with `token` (nil = the active session's). Lets the
    /// app refresh another profile's avatar with that profile's stored
    /// token: a kid's token is refused (403) on anyone else's bag.
    func customPrefs(userID: String?, token: String?) async throws -> [String: String]
    /// Writes several keys in ONE read-modify-write POST, so related keys
    /// (`avatarId` + `avatarEmoji`) never land half-updated. A nil value
    /// blanks the key (Jellyfin has no delete).
    func setCustomPrefs(_ values: [String: String?], userID: String?, token: String?) async throws

    /// Ships a client-side diagnostics log to the server (POST
    /// /ClientLog/Document) so it lands next to the server's own logs.
    /// Returns the filename the server stored it under. Requires the server
    /// setting "Allow client log upload" (403 otherwise) — callers treat
    /// failure as non-fatal. Defaulted below to throw so every existing
    /// test double compiles unchanged.
    func uploadClientLog(filename: String, contents: String) async throws -> String
}

public extension JellyfinAPI {
    /// Default-track convenience — most callers don't pick an audio stream.
    func playbackInfo(itemID: String) async throws -> PlaybackInfoResponse {
        try await playbackInfo(itemID: itemID, audioStreamIndex: nil, subtitleStreamIndex: nil)
    }

    func playbackInfo(itemID: String, audioStreamIndex: Int?) async throws -> PlaybackInfoResponse {
        try await playbackInfo(itemID: itemID, audioStreamIndex: audioStreamIndex, subtitleStreamIndex: nil)
    }

    /// Default: ignore the custom profile and answer with the device-profile
    /// variant — keeps test doubles to one implementation. The real client
    /// overrides this to actually send the given profile.
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?
    ) async throws -> PlaybackInfoResponse {
        try await playbackInfo(
            itemID: itemID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex
        )
    }

    /// Default: a double that predates versions answers for the item's own.
    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?,
        mediaSourceID: String?
    ) async throws -> PlaybackInfoResponse {
        try await playbackInfo(
            itemID: itemID,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            profile: profile
        )
    }

    /// Default: plan for the item's own file.
    func downloadPlan(
        for item: MediaItem,
        quality: DownloadQuality,
        mediaSourceID: String?
    ) async throws -> DownloadPlan {
        try await downloadPlan(for: item, quality: quality)
    }

    /// Default: no server-side storage (test doubles / offline). The real
    /// client overrides these to hit DisplayPreferences.
    func customPref(key: String) async throws -> String? { nil }
    func setCustomPref(key: String, value: String) async throws {}
    func customPrefs(userID: String?, token: String?) async throws -> [String: String] { [:] }
    func setCustomPrefs(_ values: [String: String?], userID: String?, token: String?) async throws {}

    /// Default: log upload unsupported (test doubles / offline). Throws
    /// rather than silently succeeding so a caller never believes a log
    /// reached the server when it didn't. The real client overrides this.
    func uploadClientLog(filename: String, contents: String) async throws -> String {
        throw JellyfinError.notSupported
    }

    /// Defaults: Quick Connect unavailable (test doubles / degraded). The
    /// real client overrides these with the actual endpoints.
    func quickConnectEnabled() async throws -> Bool { false }
    func quickConnectInitiate() async throws -> QuickConnectResult {
        throw JellyfinError.notConnected
    }
    func quickConnectState(secret: String) async throws -> QuickConnectResult {
        throw JellyfinError.notConnected
    }
    func authenticateWithQuickConnect(secret: String) async throws -> AuthenticationResult {
        throw JellyfinError.notConnected
    }

    /// Default: no fresh self-record (test doubles / offline). The real
    /// client overrides this with GET /Users/Me.
    func currentUser() async throws -> JellyfinUser {
        throw JellyfinError.notConnected
    }

    func user(forToken token: String) async throws -> JellyfinUser {
        throw JellyfinError.notSupported
    }

    /// Default: no latest items (test doubles). The real client overrides this.
    func latestItems(limit: Int) async throws -> [MediaItem] { [] }

    /// Default: no server profile pictures (test doubles). The real client
    /// overrides this with the /Users/{id}/Images/Primary URL.
    func userImageURL(userID: String, tag: String?, maxWidth: Int) -> URL? { nil }

    /// Defaults: no extras / similar titles (test doubles). The real client
    /// overrides these.
    func specialFeatures(itemID: String) async throws -> [MediaItem] { [] }
    func similar(itemID: String, limit: Int) async throws -> [MediaItem] { [] }
    func localTrailers(itemID: String) async throws -> [MediaItem] { [] }

    /// Defaults: no theme media / audio streams (test doubles). The real
    /// client overrides these.
    func themeMedia(itemID: String) async throws -> [MediaItem] { [] }
    func audioStreamURL(itemID: String) -> URL? { nil }

    /// Defaults: drop the context and forward to the plain report variants —
    /// keeps every existing test double to three implementations. The real
    /// client overrides these to send the session identity.
    func reportPlaybackStart(itemID: String, positionSeconds: Double, context: PlaybackReportContext?) async {
        await reportPlaybackStart(itemID: itemID, positionSeconds: positionSeconds)
    }

    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool, context: PlaybackReportContext?) async {
        await reportPlaybackProgress(itemID: itemID, positionSeconds: positionSeconds, isPaused: isPaused)
    }

    func reportPlaybackStopped(itemID: String, positionSeconds: Double, context: PlaybackReportContext?) async {
        await reportPlaybackStopped(itemID: itemID, positionSeconds: positionSeconds)
    }

    /// Default: plain fetch (test doubles). The real client overrides this to
    /// attach its Authorization header and shared session.
    func imageData(at url: URL) async throws -> Data {
        try await URLSession.shared.data(for: URLRequest(url: url)).0
    }
}

@MainActor
public protocol DownloadManaging: AnyObject {
    var records: [String: DownloadRecord] { get }
    var recordsPublisher: AnyPublisher<[String: DownloadRecord], Never> { get }
    var totalBytesUsed: Int64 { get }

    func enqueue(item: MediaItem, seriesID: String?, quality: DownloadQuality, wifiOnly: Bool)
    /// Saves ONE version of a multi-version title. Nil is the item's own.
    /// Defaulted below to the plain enqueue so test doubles need nothing.
    func enqueue(
        item: MediaItem,
        seriesID: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    )
    /// The full enqueue: also records `seriesRating`, the episode's series'
    /// effective rating, on the manifest record so the kid gate can judge
    /// the download offline (`DownloadRecord.seriesRating`). Defaulted below
    /// to the enqueue without it so test doubles need nothing.
    func enqueue(
        item: MediaItem,
        seriesID: String?,
        seriesRating: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    )
    func hasCapacity(forExpectedBytes bytes: Int64) -> Bool
    func cancel(itemID: String)
    func delete(itemID: String)
    func deleteAll()

    /// Pause an in-flight download, keeping its resume data so Resume
    /// continues instead of starting over. Defaulted to a no-op below so
    /// test doubles need no extra code.
    func pause(itemID: String)
    /// Resume a paused download from its stored resume data. Returns false
    /// when there is no blob to continue from — the caller then falls back
    /// to a fresh enqueue. Defaulted below.
    @discardableResult
    func resume(itemID: String) -> Bool

    /// Local file URL for a completed download, nil otherwise.
    func localVideoURL(for itemID: String) -> URL?
    /// Locally cached artwork saved alongside the download.
    func localImageURL(for itemID: String, kind: ImageKind) -> URL?
}

public extension DownloadManaging {
    /// Defaults so existing test doubles keep compiling; the real manager
    /// overrides both.
    func pause(itemID: String) {}
    @discardableResult
    func resume(itemID: String) -> Bool { false }
    func hasCapacity(forExpectedBytes bytes: Int64) -> Bool { true }
    func enqueue(
        item: MediaItem,
        seriesID: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    ) {
        enqueue(item: item, seriesID: seriesID, quality: quality, wifiOnly: wifiOnly)
    }
    func enqueue(
        item: MediaItem,
        seriesID: String?,
        seriesRating: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    ) {
        enqueue(item: item, seriesID: seriesID, quality: quality, wifiOnly: wifiOnly, mediaSourceID: mediaSourceID)
    }
}

public struct DiscoveredServer: Equatable, Identifiable {
    public var id: String
    public var name: String
    public var url: URL

    public init(id: String, name: String, url: URL) {
        self.id = id
        self.name = name
        self.url = url
    }
}

public protocol ServerDiscovering {
    /// LAN discovery via UDP broadcast "who is JellyfinServer?" on port 7359.
    func discover(timeout: TimeInterval) async -> [DiscoveredServer]
}

public protocol ConnectionProbing {
    /// True when {url}/System/Info/Public answers within the timeout.
    func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool

    /// The URL the session should actually talk to, or `nil` when nothing
    /// answered within the timeout. Usually `url` itself; a prober that
    /// pins a `.local` name to the IP literal that answered first returns
    /// that literal instead (see `ConnectionProber`). Callers keep showing
    /// the saved address — only the API client's base changes.
    func reachableEndpoint(for url: URL, timeout: TimeInterval) async -> URL?
}

public extension ConnectionProbing {
    func reachableEndpoint(for url: URL, timeout: TimeInterval) async -> URL? {
        await isReachable(url, timeout: timeout) ? url : nil
    }
}
