import Foundation

// MARK: - App-side models (servers, downloads, settings)

public enum AddressType: String, Codable {
    case lan
    case remote
}

/// One way to reach a server — LAN and Tailscale addresses are two
/// `ServerAddress`es on the same `ServerRecord`.
public struct ServerAddress: Codable, Equatable, Identifiable {
    public var id: UUID
    public var label: String
    public var url: URL
    public var type: AddressType

    public init(id: UUID = UUID(), label: String, url: URL, type: AddressType) {
        self.id = id
        self.label = label
        self.url = url
        self.type = type
    }
}

public struct ServerRecord: Codable, Equatable, Identifiable {
    /// The Jellyfin server's own Id from /System/Info/Public.
    public var id: String
    public var name: String
    public var addresses: [ServerAddress]
    public var activeAddressID: UUID?

    public init(id: String, name: String, addresses: [ServerAddress], activeAddressID: UUID? = nil) {
        self.id = id
        self.name = name
        self.addresses = addresses
        self.activeAddressID = activeAddressID
    }
}

// MARK: - Downloads

public enum DownloadPhase: String, Codable, Equatable {
    case queued
    case downloading
    /// User-paused: the task was cancelled `byProducingResumeData` and the
    /// blob kept on disk, so Resume continues instead of starting over.
    case paused
    case done
    case failed
}

public enum DownloadFailureReason: String, Codable, Equatable {
    case insufficientStorage
}

/// One row of the download manifest — the single source of truth for the
/// Downloads screen and for all offline browsing. Carries enough metadata to
/// render with no network at all.
public struct DownloadRecord: Codable, Equatable, Identifiable {
    public var id: String { itemID }
    public var itemID: String
    public var phase: DownloadPhase
    /// 0...1 while downloading.
    public var progress: Double
    /// File name (relative to the downloads directory) once complete.
    public var fileName: String?
    public var totalBytes: Int64?
    /// Snapshot of the item's metadata for offline rendering.
    public var item: MediaItem
    /// Set when an episode belongs to a series download.
    public var seriesID: String?
    public var createdAt: Date
    /// The in-flight task's file extension, remembered when the user pauses
    /// so Resume can restart from the resume-data blob without re-planning.
    public var pausedFileExtension: String?
    public var failureReason: DownloadFailureReason?
    /// Which version of a multi-version title this saves (2D / 3D …). Nil is
    /// the item's own — and every record written before versions existed.
    public var mediaSourceID: String?
    /// For an episode: its series' effective rating when it was saved, so
    /// the kid gate can judge the download offline without `seriesRatings`
    /// having been filled online first. Nil on
    /// records written before this field existed (synthesized Codable
    /// decodes a missing key as nil), on movies, and when unknown; the gate
    /// then falls back to `seriesRatings` and otherwise fails closed. ""
    /// means the series is known to be unrated.
    public var seriesRating: String?

    public init(
        itemID: String,
        phase: DownloadPhase,
        progress: Double = 0,
        fileName: String? = nil,
        totalBytes: Int64? = nil,
        item: MediaItem,
        seriesID: String? = nil,
        createdAt: Date = Date(),
        pausedFileExtension: String? = nil,
        failureReason: DownloadFailureReason? = nil,
        mediaSourceID: String? = nil,
        seriesRating: String? = nil
    ) {
        self.itemID = itemID
        self.phase = phase
        self.progress = progress
        self.fileName = fileName
        self.totalBytes = totalBytes
        self.item = item
        self.seriesID = seriesID
        self.createdAt = createdAt
        self.pausedFileExtension = pausedFileExtension
        self.failureReason = failureReason
        self.mediaSourceID = mediaSourceID
        self.seriesRating = seriesRating
    }
}

public enum DownloadQuality: String, Codable, CaseIterable {
    case original
    case high
    case standard
    /// A small copy for limited storage (older iPads): about 1 Mbps and
    /// no larger than 480p. Declared last so menus read big to small.
    case low

    public var displayName: String {
        switch self {
        case .original: return "Original"
        case .high: return "High"
        case .standard: return "Standard"
        case .low: return "Low"
        }
    }

    /// True for the exact source file (no transcode) — size is the source's
    /// own size, not a bitrate estimate.
    public var isOriginal: Bool { self == .original }

    /// Bitrate ceiling used when the server must transcode for download.
    /// Original copies the source, so its "ceiling" is only a sentinel.
    public var maxBitrate: Int {
        switch self {
        case .original: return 120_000_000
        case .high: return 12_000_000
        case .standard: return 4_000_000
        case .low: return 1_000_000
        }
    }

    /// What a transcoded copy really costs per second: the video cap plus the
    /// audio that rides along. `maxBitrate` limits the VIDEO stream only, and
    /// the audio is kept at close to its source rate (272 kbps for a 5.1 AAC
    /// track, measured against my server on 2026-11-05: video 998 kbps, audio
    /// 272 kbps, 1.28 Mbps in all). Counting video alone put the Low estimate
    /// about 25% under the file. A flat allowance, not a decoded audio
    /// bitrate, because the quote is already marked "~" and a constant cannot
    /// go stale. Original has no cap, so it keeps the sentinel.
    public static let audioAllowanceBitsPerSecond = 256_000

    public var estimatedBitrate: Int {
        isOriginal ? maxBitrate : maxBitrate + Self.audioAllowanceBitsPerSecond
    }

    /// Frame ceiling sent with the bitrate cap, or nil for none. A bitrate
    /// ceiling alone lets the server keep a 1080p frame and starve it, which
    /// looks worse than a smaller frame at the same size. Width AND height
    /// are both capped so a scope film (1920x800) is scaled by its width, not
    /// left at the height alone.
    public var maxFrame: (width: Int, height: Int)? {
        switch self {
        case .low: return (854, 480)
        case .original, .high, .standard: return nil
        }
    }

    /// Whether this tier would produce a smaller file than the source:
    /// true or false when the runtime and source size are both known, nil
    /// when they are not and there is nothing to compare. A tier at or above
    /// the source's own size is the same download as Original, so the menu
    /// should not list it and the plan should not pay for a re-encode that
    /// changes nothing. Original never shrinks anything.
    public func shrinks(runtimeTicks: Int64?, sourceSize: Int64?) -> Bool? {
        guard !isOriginal else { return false }
        guard let ticks = runtimeTicks, ticks > 0,
              let sourceSize, sourceSize > 0
        else { return nil }
        let seconds = Double(ticks) / 10_000_000
        return Int64(Double(estimatedBitrate) / 8.0 * seconds) < sourceSize
    }
}

// MARK: - Streaming quality

/// Ceiling the server is told for streaming. Auto means "the iPad can take
/// whatever you have" (direct play whenever possible); the lower tiers make
/// the server transcode down for slow remote connections.
public enum StreamQuality: String, Codable, CaseIterable {
    case auto
    case high
    case standard

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .high: return "High"
        case .standard: return "Data saver"
        }
    }

    public var maxBitrate: Int {
        switch self {
        case .auto: return 120_000_000
        case .high: return 12_000_000
        case .standard: return 4_000_000
        }
    }
}

// MARK: - Parental ratings

/// The per-kid max-rating choices exposed in Settings (TV-Y / TV-Y7 / PG).
public enum KidRating: String, Codable, CaseIterable {
    case tvY = "TV-Y"
    case tvY7 = "TV-Y7"
    case pg = "PG"

    /// Rank on the shared parental-rating scale.
    public var rank: Int { ParentalRating.rank(for: rawValue) ?? 0 }
}

public enum ParentalRating {
    /// Ordering for common US ratings; unknown ratings are treated as
    /// most-restricted (blocked when a limit is on).
    private static let ranks: [String: Int] = [
        "TV-Y": 0,
        "TV-Y7": 1, "TV-Y7-FV": 1,
        "G": 2, "TV-G": 2,
        "PG": 3, "TV-PG": 3,
        "PG-13": 4, "TV-14": 4,
        "R": 5, "TV-MA": 5, "NC-17": 6,
    ]

    public static func rank(for rating: String) -> Int? {
        ranks[rating.uppercased()]
    }

    /// True when a title rated `itemRating` must be hidden from a kid
    /// capped at `limit`: a rating above the cap, an unknown string ("NR",
    /// "Unrated", "13+"), or NO rating at all.
    ///
    /// No rating used to pass. Now kids never see unrated titles. Callers that know the item should use
    /// `isBlocked(item:seriesRating:limit:)`, which lets an episode or season
    /// borrow its series' rating and exempts containers.
    public static func isBlocked(itemRating: String?, limit: KidRating) -> Bool {
        guard let rating = normalized(itemRating) else { return true }
        guard let itemRank = rank(for: rating) else { return true }
        return itemRank > limit.rank
    }

    /// The kid gate for one item.
    ///
    /// - The item's own rating decides when it has one.
    /// - An episode or season without one is judged by its series' rating
    ///   (`seriesRating`; nil when not known yet). On the test server 123
    ///   kids' episodes and every season are unrated while their series are
    ///   rated; without this, kids' shows would vanish an episode at a time.
    /// - Containers (`exemptsUnrated`: playlists, library folders) without
    ///   a rating stay visible: their members are each gated on their own.
    ///   An unrated box set is NOT exempt here; `AppStore.isBlocked` lets
    ///   one through only once a member is known to be visible.
    /// - Anything else with no usable rating is hidden.
    public static func isBlocked(item: MediaItem, seriesRating: String?, limit: KidRating) -> Bool {
        if let rating = effectiveRating(of: item, seriesRating: seriesRating) {
            return isBlocked(itemRating: rating, limit: limit)
        }
        return !exemptsUnrated(item.type)
    }

    /// The rating the kid gate judges `item` by: its own, else for an
    /// episode or season its series' (`seriesRating`), else nil.
    public static func effectiveRating(of item: MediaItem, seriesRating: String?) -> String? {
        if let own = normalized(item.officialRating) { return own }
        if inheritsSeriesRating(item.type) { return normalized(seriesRating) }
        return nil
    }

    /// Types whose rating, when missing, is their series'.
    public static func inheritsSeriesRating(_ type: JellyfinItemType) -> Bool {
        type == .episode || type == .season
    }

    /// Grouping containers that carry no rating of their own on Jellyfin
    /// (playlists, library folders). Their members are gated individually,
    /// so a missing rating doesn't hide the container; a rating that is
    /// present still applies.
    ///
    /// Box sets are judged by what is inside them instead: an unrated box set fails closed here, and
    /// `AppStore.isBlocked` admits it once one member is known to be
    /// visible to the kid (`AppStore.boxSetVisibility`). Playlists reach a
    /// kid only through `fetchPlaylists`, which applies the same member rule.
    public static func exemptsUnrated(_ type: JellyfinItemType) -> Bool {
        switch type {
        case .playlist, .collectionFolder: return true
        default: return false
        }
    }

    /// Trimmed rating, nil when blank.
    static func normalized(_ rating: String?) -> String? {
        guard let trimmed = rating?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

// MARK: - UI mode (kid vs grown-up presentation)

/// Which presentation the UI renders with. Mode is a presentation layer —
/// navigation, data, and the download system are identical in both.
public enum UIMode: String, Codable, Equatable {
    case kid
    case grownup

    /// The single source of truth for mode resolution: an explicit override
    /// wins; `auto` follows the active profile (parent → grown-up).
    public static func resolve(override: UIModeOverride, profileIsGrownUp: Bool) -> UIMode {
        switch override {
        case .kid: return .kid
        case .grownup: return .grownup
        case .auto: return profileIsGrownUp ? .grownup : .kid
        }
    }
}

/// The Settings control: `auto` (default) resolves from the active profile;
/// the other two force a mode regardless of who is signed in.
public enum UIModeOverride: String, Codable, CaseIterable, Equatable {
    case auto
    case kid
    case grownup

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .kid: return "Kids"
        case .grownup: return "Grown-up"
        }
    }
}

// MARK: - Settings

/// Grown-up theme accent alternates: brass is
/// the default; slate and terracotta are the quiet alternates. Kid themes
/// are unaffected.
public enum GrownUpAccent: String, Codable, CaseIterable, Equatable {
    case brass
    case slate
    case terracotta

    public var displayName: String {
        switch self {
        case .brass: return "Brass"
        case .slate: return "Slate"
        case .terracotta: return "Terracotta"
        }
    }
}

/// In-app caption/subtitle size preference. Applied to sidecar
/// text tracks via AVPlayerItem text style rules; the system caption
/// settings (when customized) still win — AVPlayer gives them precedence.
public enum CaptionSize: String, Codable, CaseIterable, Equatable {
    case small
    case medium
    case large

    public var displayName: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    /// The relative font-size percentage handed to AVTextStyleRule
    /// (100 = the player's default caption size).
    public var fontSizePercentage: Double {
        switch self {
        case .small: return 80
        case .medium: return 100
        case .large: return 160
        }
    }
}

public struct AppSettings: Codable, Equatable {
    public var wifiOnly: Bool
    public var autoNextGlobal: Bool
    public var quality: DownloadQuality
    public var streamQuality: StreamQuality
    public var ratingLimitOn: Bool
    public var lockKidsMode: Bool
    public var readAloud: Bool
    public var themeName: String
    /// Presentation-mode override (auto / kid / grownup). Auto follows the
    /// active profile; see `UIMode.resolve`.
    public var uiModeOverride: UIModeOverride
    /// Auto-seek past intro segments (Media Segments API). Off = show the
    /// "Skip intro" button instead.
    public var autoSkipIntros: Bool
    /// Grown-up theme accent (brass default; slate / terracotta alternates).
    public var grownUpAccent: GrownUpAccent
    /// Caption/subtitle size for playback (small / medium / large).
    public var captionSize: CaptionSize
    /// tvOS detail-screen theme-song ambience. Default ON —
    /// harmless, so the row isn't proof-gated.
    public var themeMusic: Bool
    /// Experimental 3D rental-store view. Opt-in,
    /// not proof-gated (content stays visibleItems-filtered); the row is
    /// disabled below iOS 26 / tvOS 26 where the renderer can't exist.
    public var rentalStoreEnabled: Bool
    /// Opt-in: skip the grown-up RE-ENTRY proofs on this device (cold-launch
    /// restore and the background-grace re-lock). Kid→grown-up profile
    /// switches and parental-config actions still prove — this only stops
    /// the app re-asking someone who was already signed in. Proof-gated to
    /// ENABLE (it relaxes a parental control); default off = old behavior.
    public var rememberGrownUps: Bool

    public init(
        wifiOnly: Bool = true,
        autoNextGlobal: Bool = true,
        quality: DownloadQuality = .standard,
        streamQuality: StreamQuality = .auto,
        ratingLimitOn: Bool = true,
        lockKidsMode: Bool = false,
        readAloud: Bool = false,
        themeName: String = "playful",
        uiModeOverride: UIModeOverride = .auto,
        autoSkipIntros: Bool = false,
        grownUpAccent: GrownUpAccent = .brass,
        captionSize: CaptionSize = .medium,
        themeMusic: Bool = true,
        rentalStoreEnabled: Bool = false,
        rememberGrownUps: Bool = false
    ) {
        self.wifiOnly = wifiOnly
        self.autoNextGlobal = autoNextGlobal
        self.quality = quality
        self.streamQuality = streamQuality
        self.ratingLimitOn = ratingLimitOn
        self.lockKidsMode = lockKidsMode
        self.readAloud = readAloud
        self.themeName = themeName
        self.uiModeOverride = uiModeOverride
        self.autoSkipIntros = autoSkipIntros
        self.grownUpAccent = grownUpAccent
        self.captionSize = captionSize
        self.themeMusic = themeMusic
        self.rentalStoreEnabled = rentalStoreEnabled
        self.rememberGrownUps = rememberGrownUps
    }

    // decodeIfPresent everywhere: a settings blob saved by an older build
    // must never fail to decode (that would silently reset every setting).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        wifiOnly = try c.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? defaults.wifiOnly
        autoNextGlobal = try c.decodeIfPresent(Bool.self, forKey: .autoNextGlobal) ?? defaults.autoNextGlobal
        quality = try c.decodeIfPresent(DownloadQuality.self, forKey: .quality) ?? defaults.quality
        streamQuality = try c.decodeIfPresent(StreamQuality.self, forKey: .streamQuality) ?? defaults.streamQuality
        ratingLimitOn = try c.decodeIfPresent(Bool.self, forKey: .ratingLimitOn) ?? defaults.ratingLimitOn
        lockKidsMode = try c.decodeIfPresent(Bool.self, forKey: .lockKidsMode) ?? defaults.lockKidsMode
        readAloud = try c.decodeIfPresent(Bool.self, forKey: .readAloud) ?? defaults.readAloud
        themeName = try c.decodeIfPresent(String.self, forKey: .themeName) ?? defaults.themeName
        uiModeOverride = try c.decodeIfPresent(UIModeOverride.self, forKey: .uiModeOverride)
            ?? defaults.uiModeOverride
        autoSkipIntros = try c.decodeIfPresent(Bool.self, forKey: .autoSkipIntros) ?? defaults.autoSkipIntros
        // try? on top of decodeIfPresent: an unrecognized accent string from
        // a future build falls back to brass instead of failing the blob.
        grownUpAccent = (try? c.decodeIfPresent(GrownUpAccent.self, forKey: .grownUpAccent))
            .flatMap { $0 } ?? defaults.grownUpAccent
        captionSize = (try? c.decodeIfPresent(CaptionSize.self, forKey: .captionSize))
            .flatMap { $0 } ?? defaults.captionSize
        themeMusic = try c.decodeIfPresent(Bool.self, forKey: .themeMusic) ?? defaults.themeMusic
        rentalStoreEnabled = try c.decodeIfPresent(Bool.self, forKey: .rentalStoreEnabled)
            ?? defaults.rentalStoreEnabled
        rememberGrownUps = try c.decodeIfPresent(Bool.self, forKey: .rememberGrownUps)
            ?? defaults.rememberGrownUps
    }
}

// MARK: - Playback speed

/// The grown-up player's speed choices. Raw value is the AVPlayer rate;
/// persisted per profile via `AppStore.playbackRate`.
public enum PlaybackSpeed: Double, CaseIterable, Equatable {
    case threeQuarters = 0.75
    case normal = 1.0
    case oneAndQuarter = 1.25
    case oneAndHalf = 1.5
    case double = 2.0

    /// "0.75×" / "1×" / "1.5×" — trailing zeros dropped.
    public var displayName: String {
        let value = rawValue == rawValue.rounded()
            ? String(Int(rawValue))
            : String(rawValue)
        return "\(value)×"
    }

    /// The closest speed for a stored rate (defensive against a hand-edited
    /// or future-build value) — 1× when nothing matches sensibly.
    public static func closest(to rate: Double) -> PlaybackSpeed {
        allCases.min { abs($0.rawValue - rate) < abs($1.rawValue - rate) } ?? .normal
    }
}

/// The per-profile "Autoplay next episode" row's tri-state: follow the
/// global default, or override it on/off for this profile. Maps to
/// `AppStore.profileAutoplayNext` (nil / true / false).
public enum AutoplayNextChoice: String, CaseIterable, Hashable {
    case followGlobal
    case on
    case off
}

/// Per-profile track language preferences: the last audio/subtitle LANGUAGE
/// the profile chose in the player, applied to every later resolve (new
/// items, next sessions, Up Next chaining). Languages, not stream indexes —
/// indexes are per-file and meaningless across items.
public struct TrackPreferences: Codable, Equatable {
    /// ISO-639 code of the preferred audio track ("eng"); nil = no choice.
    public var audioLanguage: String?
    /// ISO-639 code of the preferred subtitle track; nil = no choice
    /// recorded; `TrackPreferences.subtitlesOff` = explicitly none.
    public var subtitleLanguage: String?

    /// Sentinel for "the user explicitly turned subtitles off" (can't
    /// collide with ISO-639 codes in practice — stored, never displayed).
    public static let subtitlesOff = "off"

    public init(audioLanguage: String? = nil, subtitleLanguage: String? = nil) {
        self.audioLanguage = audioLanguage
        self.subtitleLanguage = subtitleLanguage
    }
}

/// Resume state for one item, kept locally and reconciled with the server.
public struct ResumeState: Codable, Equatable {
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var updatedAt: Date

    public init(positionSeconds: Double, durationSeconds: Double, updatedAt: Date = Date()) {
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
    }

    public var fraction: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(1, max(0, positionSeconds / durationSeconds))
    }
}
