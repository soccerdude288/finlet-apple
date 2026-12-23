import Foundation

// MARK: - Jellyfin DTOs (subset used by Movie Time)
// Jellyfin's API uses PascalCase keys; every Codable here maps via CodingKeys.
// Times are in ticks: 1 second = 10_000_000 ticks.

public enum JellyfinTicks {
    public static let perSecond: Int64 = 10_000_000

    public static func seconds(from ticks: Int64) -> Double {
        Double(ticks) / Double(perSecond)
    }

    public static func ticks(fromSeconds seconds: Double) -> Int64 {
        Int64(seconds * Double(perSecond))
    }
}

public struct PublicSystemInfo: Codable, Equatable {
    public var id: String
    public var serverName: String?
    public var version: String?
    public var localAddress: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case serverName = "ServerName"
        case version = "Version"
        case localAddress = "LocalAddress"
    }

    public init(id: String, serverName: String? = nil, version: String? = nil, localAddress: String? = nil) {
        self.id = id
        self.serverName = serverName
        self.version = version
        self.localAddress = localAddress
    }
}

public struct JellyfinUser: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var hasPassword: Bool
    public var primaryImageTag: String?
    public var policy: Policy?

    public struct Policy: Codable, Equatable {
        public var isAdministrator: Bool?
        public var maxParentalRating: Int?

        enum CodingKeys: String, CodingKey {
            case isAdministrator = "IsAdministrator"
            case maxParentalRating = "MaxParentalRating"
        }

        public init(isAdministrator: Bool? = nil, maxParentalRating: Int? = nil) {
            self.isAdministrator = isAdministrator
            self.maxParentalRating = maxParentalRating
        }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case hasPassword = "HasPassword"
        case primaryImageTag = "PrimaryImageTag"
        case policy = "Policy"
    }

    public init(id: String, name: String, hasPassword: Bool = false, primaryImageTag: String? = nil, policy: Policy? = nil) {
        self.id = id
        self.name = name
        self.hasPassword = hasPassword
        self.primaryImageTag = primaryImageTag
        self.policy = policy
    }

    /// Grown-up profiles get the lock badge and require a password gate.
    ///
    /// The server's own policy decides when it has said anything:
    /// - an administrator is a grown-up, always;
    /// - an account with a **Max Parental Rating** is a kid, whatever its
    ///   password flag says. Jellyfin 12 reports `HasPassword: true` for every
    ///   account (kids with no password included), so the flag can no longer
    ///   tell a kid from a grown-up, and a rating cap is also real server-side
    ///   policy that the server itself enforces;
    /// - with no cap, the old rule: a password means a grown-up. Older servers,
    ///   the mock and the tests keep working exactly as before.
    public var isGrownUp: Bool {
        if policy?.isAdministrator == true { return true }
        if policy?.maxParentalRating != nil { return false }
        return hasPassword
    }
}

public struct AuthenticationResult: Codable {
    public var accessToken: String
    public var user: JellyfinUser
    public var serverId: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken"
        case user = "User"
        case serverId = "ServerId"
    }
}

/// One Quick Connect attempt's server-side state (POST /QuickConnect/Initiate
/// and GET /QuickConnect/Connect share this shape). `code` is what the user
/// types into another signed-in Jellyfin client; `secret` is this device's
/// private handle for polling and the final token exchange.
public struct QuickConnectResult: Codable, Equatable {
    public var secret: String
    public var code: String
    public var authenticated: Bool

    enum CodingKeys: String, CodingKey {
        case secret = "Secret"
        case code = "Code"
        case authenticated = "Authenticated"
    }

    public init(secret: String, code: String, authenticated: Bool = false) {
        self.secret = secret
        self.code = code
        self.authenticated = authenticated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        secret = try c.decode(String.self, forKey: .secret)
        code = try c.decode(String.self, forKey: .code)
        // Initiate responses may omit the flag — absent means "not yet".
        authenticated = try c.decodeIfPresent(Bool.self, forKey: .authenticated) ?? false
    }
}

public enum JellyfinItemType: String, Codable {
    case movie = "Movie"
    case series = "Series"
    case season = "Season"
    case episode = "Episode"
    case video = "Video"
    case boxSet = "BoxSet"
    case playlist = "Playlist"
    case collectionFolder = "CollectionFolder"
    // Live TV (grown-up only by identity; see `LiveTVPolicy`).
    case tvChannel = "TvChannel"
    case liveTvChannel = "LiveTvChannel"
    case program = "Program"
    case liveTvProgram = "LiveTvProgram"
    case recording = "Recording"
    /// A cast/crew member as its own library item. Only grown-up Search asks
    /// for these (`IncludeItemTypes=Person`); they carry no rating, so the
    /// kid gate hides them anyway.
    case person = "Person"
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = JellyfinItemType(rawValue: raw) ?? .unknown
    }
}

public struct UserItemData: Codable, Equatable {
    public var playbackPositionTicks: Int64?
    public var playedPercentage: Double?
    public var played: Bool?
    public var isFavorite: Bool?
    /// ISO-8601 timestamp of the user's last playback on ANY device — the
    /// tiebreaker when merging the server's resume position with the local
    /// one. Kept as the raw string (Codable-stable); see `lastPlayed`.
    public var lastPlayedDate: String?

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case playedPercentage = "PlayedPercentage"
        case played = "Played"
        case isFavorite = "IsFavorite"
        case lastPlayedDate = "LastPlayedDate"
    }

    public init(
        playbackPositionTicks: Int64? = nil,
        playedPercentage: Double? = nil,
        played: Bool? = nil,
        isFavorite: Bool? = nil,
        lastPlayedDate: String? = nil
    ) {
        self.playbackPositionTicks = playbackPositionTicks
        self.playedPercentage = playedPercentage
        self.played = played
        self.isFavorite = isFavorite
        self.lastPlayedDate = lastPlayedDate
    }

    /// `lastPlayedDate` parsed. Jellyfin emits ISO-8601 with fractional
    /// seconds ("2024-05-01T20:11:04.1234567Z"); plain ISO-8601 is accepted
    /// too for robustness across server versions.
    public var lastPlayed: Date? {
        JellyfinDate.parse(lastPlayedDate)
    }

}

/// Shared parser for Jellyfin's .NET-flavored ISO-8601 timestamps
/// ("2024-05-01T20:11:04.1234567Z" — 7-digit fractions the strict ISO-8601
/// formatters reject). Plain ISO-8601 is accepted too for robustness across
/// server versions.
public enum JellyfinDate {
    public static func parse(_ string: String?) -> Date? {
        guard let string else { return nil }
        if let date = fractionalFormatter.date(from: string)
            ?? plainFormatter.date(from: string) {
            return date
        }
        // Clamp the .NET 7-digit fraction to the 3 digits ISO-8601 allows.
        if let dotIndex = string.firstIndex(of: ".") {
            let head = string[..<dotIndex]
            let tail = string[string.index(after: dotIndex)...]
            let digits = tail.prefix(while: \.isNumber)
            let suffix = tail.dropFirst(digits.count)
            let clamped = "\(head).\(digits.prefix(3))\(suffix)"
            return fractionalFormatter.date(from: clamped)
        }
        return nil
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter = ISO8601DateFormatter()
}

/// One chapter marker of an item (full dto only — listing responses omit it).
public struct ChapterInfo: Codable, Equatable {
    public var name: String?
    public var startPositionTicks: Int64?
    public var imageIndex: Int?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case startPositionTicks = "StartPositionTicks"
        case imageIndex = "ImageIndex"
    }

    public init(name: String? = nil, startPositionTicks: Int64? = nil, imageIndex: Int? = nil) {
        self.name = name
        self.startPositionTicks = startPositionTicks
        self.imageIndex = imageIndex
    }

    public var startSeconds: Double {
        JellyfinTicks.seconds(from: startPositionTicks ?? 0)
    }
}

/// One cast/crew member of an item (full dto only — listing responses omit
/// `People` unless asked for). `id` is the person's own item id, so their
/// Primary image resolves through the normal item-image endpoint.
public struct PersonInfo: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// Character or job ("Elsa", "Director").
    public var role: String?
    /// "Actor", "Director", "Writer", …
    public var type: String?
    public var primaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case role = "Role"
        case type = "Type"
        case primaryImageTag = "PrimaryImageTag"
    }

    public init(
        id: String,
        name: String,
        role: String? = nil,
        type: String? = nil,
        primaryImageTag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.type = type
        self.primaryImageTag = primaryImageTag
    }

    /// "Elsa" for an actor's character, else the job ("Director").
    public var roleLabel: String? {
        if let role, !role.isEmpty { return role }
        if let type, !type.isEmpty { return type }
        return nil
    }
}

/// A `{Name, Id}` pair, as Jellyfin lists studios (and Filters2 genres).
/// `id` is the studio's own item id — what `StudioIds=` on /Items takes.
public struct NameIDPair: Codable, Equatable, Identifiable, Hashable {
    public var id: String
    public var name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One remote trailer link (`RemoteTrailers` on the full dto). On the test
/// server every one is a YouTube page, which AVKit cannot play —
/// check `isDirectlyPlayable` before offering it to the player.
public struct RemoteTrailer: Codable, Equatable, Hashable {
    public var url: String
    public var name: String?

    enum CodingKeys: String, CodingKey {
        case url = "Url"
        case name = "Name"
    }

    public init(url: String, name: String? = nil) {
        self.url = url
        self.name = name
    }

    public var parsedURL: URL? { URL(string: url) }

    /// True for a YouTube watch/short link (the app hands those off, never
    /// plays them itself).
    public var isYouTube: Bool {
        guard let host = parsedURL?.host?.lowercased() else { return false }
        return host == "youtu.be" || host.hasSuffix("youtube.com")
    }

    /// True when the link is a media file AVPlayer can open directly
    /// (http(s) with a video/HLS extension). Page links are not.
    public var isDirectlyPlayable: Bool {
        guard let url = parsedURL, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return ["mp4", "m4v", "mov", "m3u8"].contains(url.pathExtension.lowercased())
    }
}

/// Where to load one kind of artwork for an item: the item that owns the
/// image (the item itself, or its series for an episode) and that image's
/// tag. Pass both to `imageURL(itemID:kind:tag:maxWidth:)`.
public struct ImageSource: Equatable {
    public var itemID: String
    public var tag: String?

    public init(itemID: String, tag: String?) {
        self.itemID = itemID
        self.tag = tag
    }
}

public struct MediaItem: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var type: JellyfinItemType
    public var overview: String?
    public var genres: [String]?
    public var tags: [String]?
    public var officialRating: String?
    public var runTimeTicks: Int64?
    public var productionYear: Int?
    public var userData: UserItemData?
    public var imageTags: [String: String]?
    public var backdropImageTags: [String]?
    /// Blurhash placeholders keyed by image kind ("Primary", "Backdrop",
    /// "Thumb"), then by image tag — decoded into instant card placeholders
    /// while the real JPEG loads.
    public var imageBlurHashes: [String: [String: String]]?
    public var seriesId: String?
    public var seriesName: String?
    public var seasonId: String?
    public var indexNumber: Int?
    public var parentIndexNumber: Int?
    public var childCount: Int?
    public var recursiveItemCount: Int?
    public var collectionType: String?
    public var primaryImageAspectRatio: Double?
    /// ISO-8601 timestamp of when the server added the item — feeds the
    /// rental store's New Releases wall. Raw string (Codable-stable); see
    /// `created`.
    public var dateCreated: String?
    /// Chapter markers — present on the full item dto, not list responses.
    public var chapters: [ChapterInfo]?
    /// Trickplay manifests keyed by media source id, then by tile width
    /// (Jellyfin 10.9+). Present on the full item dto.
    public var trickplay: [String: [String: TrickplayInfo]]?
    /// Cast & crew — present on the full item dto, not list responses.
    public var people: [PersonInfo]?

    // Detail / hero metadata. Community and critic scores and
    // the Parent* image fields come on list responses too; taglines come
    // when `Fields=Taglines` is asked (the client asks on listings);
    // studios, remote trailers and the local trailer count are on the full
    // dto (`item(id:)`) only.

    /// Marketing taglines; the first is the one to show.
    public var taglines: [String]?
    /// Audience score, 0–10 (TMDb-style, e.g. 6.864).
    public var communityRating: Double?
    /// Critic score, 0–100 (Rotten Tomatoes-style).
    public var criticRating: Double?
    public var studios: [NameIDPair]?
    public var remoteTrailers: [RemoteTrailer]?
    /// Trailers stored on the server next to the media — playable like any
    /// item through `JellyfinAPI.localTrailers(itemID:)`.
    public var localTrailerCount: Int?
    /// ISO-8601 first air / release date. Raw string; see `premiered`.
    public var premiereDate: String?
    /// An episode's (or season's) inherited art: the item that owns the
    /// series logo / backdrop / thumb, and their tags. Jellyfin fills these
    /// on episodes; a movie or series carries its own art in `imageTags`.
    public var parentLogoItemId: String?
    public var parentLogoImageTag: String?
    public var parentBackdropItemId: String?
    public var parentBackdropImageTags: [String]?
    public var parentThumbItemId: String?
    public var parentThumbImageTag: String?
    public var seriesPrimaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case overview = "Overview"
        case genres = "Genres"
        case tags = "Tags"
        case officialRating = "OfficialRating"
        case runTimeTicks = "RunTimeTicks"
        case productionYear = "ProductionYear"
        case userData = "UserData"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
        case imageBlurHashes = "ImageBlurHashes"
        case seriesId = "SeriesId"
        case seriesName = "SeriesName"
        case seasonId = "SeasonId"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
        case childCount = "ChildCount"
        case recursiveItemCount = "RecursiveItemCount"
        case collectionType = "CollectionType"
        case primaryImageAspectRatio = "PrimaryImageAspectRatio"
        case dateCreated = "DateCreated"
        case chapters = "Chapters"
        case trickplay = "Trickplay"
        case people = "People"
        case taglines = "Taglines"
        case communityRating = "CommunityRating"
        case criticRating = "CriticRating"
        case studios = "Studios"
        case remoteTrailers = "RemoteTrailers"
        case localTrailerCount = "LocalTrailerCount"
        case premiereDate = "PremiereDate"
        case parentLogoItemId = "ParentLogoItemId"
        case parentLogoImageTag = "ParentLogoImageTag"
        case parentBackdropItemId = "ParentBackdropItemId"
        case parentBackdropImageTags = "ParentBackdropImageTags"
        case parentThumbItemId = "ParentThumbItemId"
        case parentThumbImageTag = "ParentThumbImageTag"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag"
    }

    public init(
        id: String,
        name: String,
        type: JellyfinItemType,
        overview: String? = nil,
        genres: [String]? = nil,
        tags: [String]? = nil,
        officialRating: String? = nil,
        runTimeTicks: Int64? = nil,
        productionYear: Int? = nil,
        userData: UserItemData? = nil,
        imageTags: [String: String]? = nil,
        backdropImageTags: [String]? = nil,
        imageBlurHashes: [String: [String: String]]? = nil,
        seriesId: String? = nil,
        seriesName: String? = nil,
        seasonId: String? = nil,
        indexNumber: Int? = nil,
        parentIndexNumber: Int? = nil,
        childCount: Int? = nil,
        recursiveItemCount: Int? = nil,
        collectionType: String? = nil,
        primaryImageAspectRatio: Double? = nil,
        dateCreated: String? = nil,
        chapters: [ChapterInfo]? = nil,
        trickplay: [String: [String: TrickplayInfo]]? = nil,
        people: [PersonInfo]? = nil,
        taglines: [String]? = nil,
        communityRating: Double? = nil,
        criticRating: Double? = nil,
        studios: [NameIDPair]? = nil,
        remoteTrailers: [RemoteTrailer]? = nil,
        localTrailerCount: Int? = nil,
        premiereDate: String? = nil,
        parentLogoItemId: String? = nil,
        parentLogoImageTag: String? = nil,
        parentBackdropItemId: String? = nil,
        parentBackdropImageTags: [String]? = nil,
        parentThumbItemId: String? = nil,
        parentThumbImageTag: String? = nil,
        seriesPrimaryImageTag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.overview = overview
        self.genres = genres
        self.tags = tags
        self.officialRating = officialRating
        self.runTimeTicks = runTimeTicks
        self.productionYear = productionYear
        self.userData = userData
        self.imageTags = imageTags
        self.backdropImageTags = backdropImageTags
        self.imageBlurHashes = imageBlurHashes
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seasonId = seasonId
        self.indexNumber = indexNumber
        self.parentIndexNumber = parentIndexNumber
        self.childCount = childCount
        self.recursiveItemCount = recursiveItemCount
        self.collectionType = collectionType
        self.primaryImageAspectRatio = primaryImageAspectRatio
        self.dateCreated = dateCreated
        self.chapters = chapters
        self.trickplay = trickplay
        self.people = people
        self.taglines = taglines
        self.communityRating = communityRating
        self.criticRating = criticRating
        self.studios = studios
        self.remoteTrailers = remoteTrailers
        self.localTrailerCount = localTrailerCount
        self.premiereDate = premiereDate
        self.parentLogoItemId = parentLogoItemId
        self.parentLogoImageTag = parentLogoImageTag
        self.parentBackdropItemId = parentBackdropItemId
        self.parentBackdropImageTags = parentBackdropImageTags
        self.parentThumbItemId = parentThumbItemId
        self.parentThumbImageTag = parentThumbImageTag
        self.seriesPrimaryImageTag = seriesPrimaryImageTag
    }

    // MARK: Detail / hero metadata helpers

    /// The tagline to show (the first non-blank one), or nil.
    public var tagline: String? {
        taglines?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    /// `premiereDate` parsed.
    public var premiered: Date? {
        JellyfinDate.parse(premiereDate)
    }

    /// The title logo: the item's own Logo, else (episodes, seasons) the
    /// series logo via `ParentLogoItemId`. Nil when neither exists — show
    /// the text title then.
    public var logoImageSource: ImageSource? {
        if let tag = imageTags?[ImageKind.logo.rawValue], !tag.isEmpty {
            return ImageSource(itemID: id, tag: tag)
        }
        if let parent = parentLogoItemId, !parent.isEmpty {
            return ImageSource(itemID: parent, tag: parentLogoImageTag)
        }
        return nil
    }

    /// Full-bleed backdrop: the item's own, else its series' (an episode's
    /// own "backdrop" is usually missing, and its Primary is a small still).
    public var backdropImageSource: ImageSource? {
        if let tag = backdropImageTags?.first, !tag.isEmpty {
            return ImageSource(itemID: id, tag: tag)
        }
        if let parent = parentBackdropItemId, !parent.isEmpty {
            return ImageSource(itemID: parent, tag: parentBackdropImageTags?.first)
        }
        return nil
    }

    /// Seconds left to play: the runtime minus the saved resume position
    /// (nil without a runtime).
    public var remainingSeconds: Double? {
        guard let runTimeTicks, runTimeTicks > 0 else { return nil }
        let position = max(0, userData?.playbackPositionTicks ?? 0)
        return max(0, JellyfinTicks.seconds(from: runTimeTicks - min(position, runTimeTicks)))
    }

    /// When playback would end if started (or resumed) at `now` — the
    /// "Ends at 9:41 PM" line. Nil without a runtime, and for groups
    /// (a series' runtime is one episode's, not the show's).
    public func endsAt(startingAt now: Date = Date()) -> Date? {
        guard !isGroup, let remaining = remainingSeconds, remaining > 0 else { return nil }
        return now.addingTimeInterval(remaining)
    }

    public var runtimeMinutes: Int? {
        runTimeTicks.map { Int(JellyfinTicks.seconds(from: $0) / 60) }
    }

    /// The blurhash for one image kind ("Primary" / "Backdrop" / "Thumb"),
    /// preferring the exact tag's entry, else any hash of that kind.
    public func blurHash(kind: String, tag: String? = nil) -> String? {
        guard let map = imageBlurHashes?[kind], !map.isEmpty else { return nil }
        if let tag, let exact = map[tag] { return exact }
        return map.values.first
    }

    /// Blurhash for the poster (Primary) image.
    public var primaryBlurHash: String? {
        blurHash(kind: "Primary", tag: imageTags?["Primary"])
    }

    /// `dateCreated` parsed (see JellyfinDate for the .NET-fraction nuance).
    public var created: Date? {
        JellyfinDate.parse(dateCreated)
    }

    /// How long a title keeps its "New" badge after the server first saw it.
    public static let newArrivalWindow: TimeInterval = 14 * 24 * 60 * 60

    /// True for a movie, series or video the server added within
    /// `newArrivalWindow`. Episodes never qualify (a new episode of an old
    /// show is "Next Up", not a new title), and a `dateCreated` in the
    /// future (clock skew, bad metadata) is not trusted — a day of slack
    /// covers real skew. Whether the viewer has already watched it is the
    /// store's call (`AppStore.showsNewBadge`), not the model's.
    public func isNewArrival(now: Date = Date(), window: TimeInterval = MediaItem.newArrivalWindow) -> Bool {
        switch type {
        case .movie, .series, .video, .boxSet: break
        default: return false
        }
        guard let created else { return false }
        let age = now.timeIntervalSince(created)
        return age >= -24 * 60 * 60 && age < window
    }

    /// Blurhash for landscape thumb art (Thumb → Backdrop → Primary), the
    /// same preference order as `AppStore.thumbImageKind`.
    public var thumbBlurHash: String? {
        blurHash(kind: "Thumb", tag: imageTags?["Thumb"])
            ?? blurHash(kind: "Backdrop", tag: backdropImageTags?.first)
            ?? primaryBlurHash
    }

    /// Blurhash for the backdrop image (hero/detail backgrounds).
    public var backdropBlurHash: String? {
        blurHash(kind: "Backdrop", tag: backdropImageTags?.first) ?? primaryBlurHash
    }

    public var isSeries: Bool { type == .series }
    public var isCollection: Bool { type == .boxSet }
    /// Items that are a bundle of other playable items (series episodes,
    /// collection movies) — downloads and download state aggregate over the
    /// children instead of the item itself.
    public var isGroup: Bool { isSeries || isCollection }
}

/// Facets the server offers for filtering the library. This is where the
/// Browse category chips and Home genre rows come from — real genres and tags
/// that exist on this server, never a hardcoded guess.
///
/// Two wire shapes decode into it:
/// - `GET /Items/Filters2` (what the client asks first): `Genres` is a list of
///   `{Name, Id}` objects, `Tags` a list of strings. Jellyfin 12.4 answers the
///   legacy route with empty lists, so this is the one that works there.
/// - `GET /Items/Filters` (legacy fallback, the mock, older servers): both
///   are plain string lists.
/// Either list may hold either shape; entries without a usable name are
/// dropped. It always ENCODES as plain strings (the on-disk cache shape).
public struct QueryFilters: Codable, Equatable {
    public var genres: [String]
    public var tags: [String]

    enum CodingKeys: String, CodingKey {
        case genres = "Genres"
        case tags = "Tags"
    }

    public init(genres: [String] = [], tags: [String] = []) {
        self.genres = genres
        self.tags = tags
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        genres = try Self.names(in: container, forKey: .genres)
        tags = try Self.names(in: container, forKey: .tags)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(genres, forKey: .genres)
        try container.encode(tags, forKey: .tags)
    }

    /// True when the server offered nothing to filter by — the signal to try
    /// the other route.
    public var isEmpty: Bool { genres.isEmpty && tags.isEmpty }

    /// A facet entry: a bare string, or an object with a `Name`.
    private enum Facet: Decodable {
        case name(String?)

        private enum Keys: String, CodingKey { case name = "Name" }

        init(from decoder: Decoder) throws {
            if let string = try? decoder.singleValueContainer().decode(String.self) {
                self = .name(string)
            } else {
                let object = try decoder.container(keyedBy: Keys.self)
                self = .name(try object.decodeIfPresent(String.self, forKey: .name))
            }
        }

        var value: String? {
            guard case .name(let name) = self,
                  let trimmed = name?.trimmingCharacters(in: .whitespaces),
                  !trimmed.isEmpty else { return nil }
            return trimmed
        }
    }

    private static func names(
        in container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> [String] {
        let facets = try container.decodeIfPresent([Facet].self, forKey: key) ?? []
        return facets.compactMap(\.value)
    }
}

/// `GET /Items/{id}/ThemeMedia` — theme songs/videos for an item. Only the
/// songs are consumed (tvOS detail ambience).
public struct AllThemeMediaResult: Codable {
    public var themeSongsResult: ItemsResult?

    enum CodingKeys: String, CodingKey {
        case themeSongsResult = "ThemeSongsResult"
    }

    public init(themeSongsResult: ItemsResult? = nil) {
        self.themeSongsResult = themeSongsResult
    }
}

public struct ItemsResult: Codable {
    public var items: [MediaItem]
    public var totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }

    public init(items: [MediaItem], totalRecordCount: Int? = nil) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }
}

public struct MediaSourceInfo: Codable, Equatable {
    public var id: String?
    /// The version's name as the server shows it. For a title stored as
    /// several files merged into one item ("Movie - 2D.mp4", "Movie - 3D.mp4")
    /// this is the part after the dash: "2D", "3D", "Director's Cut".
    public var name: String?
    public var container: String?
    public var size: Int64?
    public var supportsDirectPlay: Bool?
    public var supportsDirectStream: Bool?
    public var supportsTranscoding: Bool?
    public var transcodingUrl: String?
    /// Why the server decided to transcode (e.g. "ContainerNotSupported",
    /// "VideoCodecNotSupported"). Distinguishes a remux (video copied) from
    /// a real re-encode for logging and path classification.
    public var transcodeReasons: [String]?
    public var mediaStreams: [MediaStream]?

    public struct MediaStream: Codable, Equatable {
        public var type: String?
        public var codec: String?
        /// The stream's index within the media source — what
        /// `AudioStreamIndex`/`SubtitleStreamIndex` refer to when
        /// re-requesting a transcode.
        public var index: Int?
        public var language: String?
        public var displayTitle: String?
        public var title: String?
        public var isDefault: Bool?
        /// Subtitle streams: true for sidecar files next to the media.
        public var isExternal: Bool?
        /// Subtitle streams: how the server will deliver this stream for the
        /// resolved playback ("External", "Hls", "Embed", "Encode", "Drop").
        public var deliveryMethod: String?
        /// Video streams: pixel dimensions (for the resolution label).
        public var width: Int?
        public var height: Int?
        /// Audio streams: channel count (2 = stereo, 6 = 5.1, …).
        public var channels: Int?

        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case codec = "Codec"
            case index = "Index"
            case language = "Language"
            case displayTitle = "DisplayTitle"
            case title = "Title"
            case isDefault = "IsDefault"
            case isExternal = "IsExternal"
            case deliveryMethod = "DeliveryMethod"
            case width = "Width"
            case height = "Height"
            case channels = "Channels"
        }

        public init(
            type: String? = nil,
            codec: String? = nil,
            index: Int? = nil,
            language: String? = nil,
            displayTitle: String? = nil,
            title: String? = nil,
            isDefault: Bool? = nil,
            isExternal: Bool? = nil,
            deliveryMethod: String? = nil,
            width: Int? = nil,
            height: Int? = nil,
            channels: Int? = nil
        ) {
            self.type = type
            self.codec = codec
            self.index = index
            self.language = language
            self.displayTitle = displayTitle
            self.title = title
            self.isDefault = isDefault
            self.isExternal = isExternal
            self.deliveryMethod = deliveryMethod
            self.width = width
            self.height = height
            self.channels = channels
        }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case container = "Container"
        case size = "Size"
        case supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream"
        case supportsTranscoding = "SupportsTranscoding"
        case transcodingUrl = "TranscodingUrl"
        case transcodeReasons = "TranscodeReasons"
        case mediaStreams = "MediaStreams"
    }

    public init(
        id: String? = nil,
        name: String? = nil,
        container: String? = nil,
        size: Int64? = nil,
        supportsDirectPlay: Bool? = nil,
        supportsDirectStream: Bool? = nil,
        supportsTranscoding: Bool? = nil,
        transcodingUrl: String? = nil,
        transcodeReasons: [String]? = nil,
        mediaStreams: [MediaStream]? = nil
    ) {
        self.id = id
        self.name = name
        self.container = container
        self.size = size
        self.supportsDirectPlay = supportsDirectPlay
        self.supportsDirectStream = supportsDirectStream
        self.supportsTranscoding = supportsTranscoding
        self.transcodingUrl = transcodingUrl
        self.transcodeReasons = transcodeReasons
        self.mediaStreams = mediaStreams
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        supportsDirectPlay = try c.decodeIfPresent(Bool.self, forKey: .supportsDirectPlay)
        supportsDirectStream = try c.decodeIfPresent(Bool.self, forKey: .supportsDirectStream)
        supportsTranscoding = try c.decodeIfPresent(Bool.self, forKey: .supportsTranscoding)
        transcodingUrl = try c.decodeIfPresent(String.self, forKey: .transcodingUrl)
        mediaStreams = try c.decodeIfPresent([MediaStream].self, forKey: .mediaStreams)
        // TranscodeReasons is an array of strings on modern servers, but a
        // single comma-joined string on some older builds — accept both.
        if let list = try? c.decodeIfPresent([String].self, forKey: .transcodeReasons) {
            transcodeReasons = list
        } else if let joined = try? c.decodeIfPresent(String.self, forKey: .transcodeReasons) {
            transcodeReasons = joined
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            transcodeReasons = nil
        }
    }
}

public struct PlaybackInfoResponse: Codable {
    public var mediaSources: [MediaSourceInfo]
    public var playSessionId: String?

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionId = "PlaySessionId"
    }

    public init(mediaSources: [MediaSourceInfo], playSessionId: String? = nil) {
        self.mediaSources = mediaSources
        self.playSessionId = playSessionId
    }
}

// MARK: - DisplayPreferences

/// Jellyfin's per-user/per-client preferences object. We only care about
/// `customPrefs` — an arbitrary string dictionary the server persists for the
/// client — but the other fields are kept so a read-modify-write POST round-
/// trips the object without dropping anything the server already stored.
public struct DisplayPreferencesDto: Codable {
    public var id: String?
    public var sortBy: String?
    public var sortOrder: String?
    public var rememberIndexing: Bool?
    public var rememberSorting: Bool?
    public var primaryImageHeight: Int?
    public var primaryImageWidth: Int?
    public var scrollDirection: String?
    public var showBackdrop: Bool?
    public var showSidebar: Bool?
    public var client: String?
    public var customPrefs: [String: String]?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case sortBy = "SortBy"
        case sortOrder = "SortOrder"
        case rememberIndexing = "RememberIndexing"
        case rememberSorting = "RememberSorting"
        case primaryImageHeight = "PrimaryImageHeight"
        case primaryImageWidth = "PrimaryImageWidth"
        case scrollDirection = "ScrollDirection"
        case showBackdrop = "ShowBackdrop"
        case showSidebar = "ShowSidebar"
        case client = "Client"
        case customPrefs = "CustomPrefs"
    }
}
