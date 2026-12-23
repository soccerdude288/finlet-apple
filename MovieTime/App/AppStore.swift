import Foundation
import Combine
import CryptoKit
#if os(iOS) && canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Home rows

public enum RowKind: Codable, Equatable {
    case keepWatching
    /// Fresh next episodes of series in progress (Shows/NextUp) — distinct
    /// from Keep Watching, which resumes mid-episode.
    case nextUp
    /// The profile's hearted items.
    case favorites
    /// The server's latest additions (`/Users/{id}/Items/Latest`).
    case recentlyAdded
    case library(collectionType: String)
    case tag(String)
    case genre(String)
}

public struct HomeRow: Equatable, Codable {
    public var title: String
    public var kind: RowKind
    public var items: [MediaItem]

    public init(title: String, kind: RowKind, items: [MediaItem]) {
        self.title = title
        self.kind = kind
        self.items = items
    }
}

public extension RowKind {
    /// Rows derived from the user's own activity (resume, next-up hearts) —
    /// the Home hero never features these; it picks from library content so
    /// "Today's pick" stays a discovery, not a mirror.
    var isActivityRow: Bool {
        switch self {
        case .keepWatching, .nextUp, .favorites: return true
        // Recently Added is library content (a fine "Today's pick"), so it
        // stays hero-eligible.
        case .recentlyAdded, .library, .tag, .genre: return false
        }
    }
}

public extension HomeRow {
    /// Stable identity for Home's row ForEach. Keyed on kind+title — a
    /// library named "Space" and a genre named "Space" are different rows
    /// and must never collide on title alone.
    var key: String {
        switch kind {
        case .keepWatching: return "keepWatching"
        case .nextUp: return "nextUp"
        case .favorites: return "favorites"
        case .recentlyAdded: return "recentlyAdded"
        case .library(let collectionType): return "library-\(collectionType)-\(title)"
        case .tag(let tag): return "tag-\(tag)"
        case .genre(let genre): return "genre-\(genre)"
        }
    }
}

// MARK: - Persistence keys

public enum PersistenceKeys {
    public static let servers = "servers"
    public static let activeServerID = "activeServerID"
    public static let profile = "profile"
    public static let users = "cachedUsers"
    public static let settings = "settings"
    public static let favorites = "favorites"
    /// The server favorites this profile last synced: the merge
    /// baseline that tells "unhearted on another device" from "hearted here
    /// and not pushed yet".
    public static let serverFavoritesBaseline = "serverFavoritesBaseline"
    /// Series id → its OfficialRating ("" = known unrated), per server. The
    /// kid gate judges an unrated episode/season by its series, and
    /// must still know it offline for downloaded episodes.
    public static let seriesRatings = "seriesRatings"
    public static let autoNext = "autoNext"
    /// Series id → "keep the next episode downloaded". Separate from
    /// `autoNext` (which is Up Next autoplay) so stopping a series' downloads
    /// never switches autoplay off with it.
    public static let autoSaveNext = "autoSaveNext"
    public static let continueStates = "continueStates"
    public static let kidRatings = "kidRatings"
    public static let homeRows = "cachedHomeRows"
    public static let views = "cachedViews"
    public static let filters = "cachedFilters"
    public static let avatars = "avatarCharacters"
    /// Each profile's chosen avatar icon id;
    /// `avatars` keeps the emoji fallback alongside it.
    public static let avatarIDs = "avatarIconIDs"
    public static let pendingProgress = "pendingProgressSync"
    public static let lockedProfiles = "lockedProfiles"
    public static let trackPreferences = "trackPreferences"
    /// Which version (2D / 3D …) of a multi-version title this profile plays.
    public static let preferredVersions = "preferredVersions"
    public static let profileAutoplayNext = "profileAutoplayNext"
    public static let playbackRate = "playbackRate"
    /// Per-kid bedtime curfew windows, keyed by profile id (parent config,
    /// like `kidRatings`).
    public static let kidCurfews = "kidCurfews"
    /// Per-profile Home row curations, keyed by profile id (local cache of
    /// the DisplayPreferences mirror, like `avatars`).
    public static let rowCurations = "homeRowCurations"
    /// Prefix of the per-profile viewing-ledger keys
    /// ("viewingLedger.<serverID>|<profileID>") — a dynamic key FAMILY, so
    /// durability is declared by prefix (see `durablePrefixes`).
    public static let viewingLedgerPrefix = "viewingLedger."

    /// Small, hard-to-recreate state mirrored into the Keychain on tvOS so
    /// the OS evicting Application Support can't strand the user at setup.
    /// Excludes large, re-fetchable caches (home rows, views, filters).
    public static let durable: Set<String> = [
        servers, activeServerID, profile, users, settings, avatars, avatarIDs, kidRatings,
        lockedProfiles, kidCurfews, rowCurations,
    ]

    /// Durable key PREFIXES (dynamic key families). Viewing ledgers are
    /// locally-recorded parent data that can't be re-fetched — on tvOS they
    /// must survive an Application Support eviction like the config does.
    public static let durablePrefixes: Set<String> = [viewingLedgerPrefix]
}

// MARK: - AppStore

/// The central state store. Owns navigation, the server/profile session,
/// cached content, downloads mirroring, parental filtering, and the
/// reachability/failover logic. Every network call degrades gracefully to
/// cached/offline data — nothing here should ever crash without a network.
@MainActor
public final class AppStore: ObservableObject {

    // MARK: Dependencies

    public let api: JellyfinAPI
    public let downloads: DownloadManaging
    public let discovery: ServerDiscovering
    public let prober: ConnectionProbing
    public let persistence: PersistenceStore
    public let keychain: KeychainStore
    private var isRestoringFromDisk = false

    private func restoreFromDisk(_ body: () -> Void) {
        let wasRestoring = isRestoringFromDisk
        isRestoringFromDisk = true
        defer { isRestoringFromDisk = wasRestoring }
        body()
    }

    private let probeTimeout: TimeInterval = 2.5

    /// How many of the server's genres become rows on Home. Empty rows are
    /// dropped, so this is a ceiling, not a promise.
    public static let maxHomeGenreRows = 5

    /// Items fetched for the Recently Added Home row.
    public static let recentlyAddedRowLimit = 20

    // MARK: Navigation & overlays

    /// The iOS 16 navigation stack. Lives on its own object so an AppStore
    /// with no route stack is buildable — see AppRouter and
    /// `AppStore+Navigation.swift`.
    public let router = AppRouter()
    /// How the host app shows an item's detail screen. Deep links (Top Shelf,
    /// widget, Siri, Spotlight) need to present something, but AppStore must
    /// not know HOW: the 16 app pushes onto its route stack, the iOS 26 fork
    /// appends to a NavigationStack path. Defaulted in `init` to the route
    /// stack so the 16 app behaves exactly as before; the fork overrides it.
    public var showDetail: ((MediaItem) -> Void)?
    /// Republishes the router's changes as our own: views observe `store`,
    /// not `store.router`, and must redraw when the stack moves.
    private var routerObservation: AnyCancellable?
    @Published public var playerTarget: PlayerTarget?
    /// Experimental 3D rental store takeover.
    /// Overlay like the player, mounted BELOW it so Play-from-store keeps the
    /// store parked underneath. Session-scoped: cleared on profile switch and
    /// sign-out alongside the other overlay state.
    @Published public var showRentalStore = false

    /// OS gate for the rental store (RealityKit renderer floor). The settings
    /// row disables itself below this; the Home card and overlay never mount.
    public var rentalStoreAvailable: Bool {
        if #available(iOS 26.0, tvOS 26.0, *) { return true }
        return false
    }

    /// UI-test hook (`--mt-store-seed=<n>`): pins the store layout seed so
    /// tests and screenshots get a byte-identical store regardless of which
    /// server/profile is signed in.
    public var storeLayoutSeedOverride: UInt64?

    /// Where the walker stood when the store handed off to Detail/playback —
    /// restored on re-entry so "back" returns you to the same aisle spot.
    /// Session state (not persisted); dies with the store overlay at every
    /// session boundary. Not @Published: nothing binds it, it's a park slot.
    public var storeParkedWalker: WalkerState?
    /// The exact route the store pushed on hand-off. Popping THAT route
    /// re-raises the store (pose restored via storeParkedWalker) — "back"
    /// from a movie you took off the shelf returns you to the aisle, not
    /// the Home screen. Cleared by explicit section navigation (the user
    /// walked away from the errand) and at every session boundary.
    public var storeReturnRoute: Route?
    @Published public var showProfilePicker = false {
        didSet {
            // Raising the picker leaves the settings surface — the grown-up
            // unlock window must not ride along (Settings → picker would
            // otherwise keep gated actions open).
            if showProfilePicker && !oldValue { lockSettings() }
            // Any raise/dismiss resets the "raised by the Back cascade" bit;
            // the tvOS cascade re-sets it AFTER raising (see TVShell).
            profilePickerRaisedByBack = false
            // The picker deferred any stashed deep link — every dismissal
            // path (session entry, re-tap, close chrome) replays it. The
            // replay guards re-check readiness, so this is safe to fire
            // even when another overlay follows.
            if !showProfilePicker && oldValue {
                Task { [weak self] in await self?.replayPendingDeepLink() }
            }
        }
    }
    /// tvOS: true when the profile picker was raised by the Menu/Back
    /// cascade rather than an explicit profile-chip tap. At a cascade-raised
    /// picker, Menu must fall through to the SYSTEM so repeated presses
    /// reach the Apple TV Home Screen — a Menu press that walked you "out"
    /// of the app must not bounce you back into the session.
    @Published public var profilePickerRaisedByBack = false
    @Published public var showServerSetup = false
    /// A password-protected user awaiting the password gate.
    @Published public var pendingAuthUser: JellyfinUser?
    /// A grown-up profile awaiting the parent-PIN gate (a PIN exists for this
    /// server). No PIN yet → the password gate (`pendingAuthUser`) is used
    /// instead, and a successful sign-in offers PIN setup.
    @Published public var pendingPINUser: JellyfinUser?
    /// True right after a grown-up authenticated with their password on a
    /// device with no parent PIN yet — the UI offers to create one.
    @Published public var showPINSetup = false
    /// An opt-in-locked kid profile awaiting the math gate ("Ask a grown-up").
    /// Raised by `selectProfile` so every picker shares one decision.
    @Published public var pendingKidGateUser: JellyfinUser?
    /// Non-nil while the avatar picker overlay is up for this user.
    @Published public var avatarPickerUser: JellyfinUser?
    /// True while any overlay-hosted gate/entry surface owns the screen
    /// (PIN entry, parent proof, PIN setup, or the profile picker). The
    /// Settings inline math gate hands off its hardware-keyboard bridge
    /// while one of these is up — exactly one live keypad may register the
    /// unmodified digit/Return shortcuts (see GateKeypad.hardwareKeysActive).
    public var overlayGateUp: Bool {
        pendingPINUser != nil
            || parentProofRequest != nil
            || showPINSetup
            || showProfilePicker
    }
    /// When the current grown-up unlock expires. The gate stays open for a
    /// window (see `gateUnlockSeconds`) rather than re-locking the instant you
    /// leave a screen — re-solving on every navigation is what made it feel
    /// hostile. Reset on profile switch / sign-out. nil = locked.
    @Published private var settingsUnlockExpires: Date?
    private var settingsUnlockExpiryTask: Task<Void, Never>?

    /// True while the grown-up unlock window is still open.
    public var settingsUnlocked: Bool {
        guard let settingsUnlockExpires else { return false }
        return settingsUnlockExpires > Date()
    }
    @Published public var authError: String?
    @Published public var connectError: String?


    // MARK: Servers & session (persisted)

    @Published public var servers: [ServerRecord] = [] {
        didSet { if !isRestoringFromDisk { persistence.save(servers, key: PersistenceKeys.servers) } }
    }
    @Published public var activeServerID: String? {
        didSet {
            guard !isRestoringFromDisk else { return }
            if let activeServerID {
                persistence.save(activeServerID, key: PersistenceKeys.activeServerID)
            } else {
                persistence.remove(PersistenceKeys.activeServerID)
            }
        }
    }
    @Published public var users: [JellyfinUser] = [] {
        didSet { if !isRestoringFromDisk { persistence.save(users, key: PersistenceKeys.users) } }
    }
    @Published public var profile: JellyfinUser? {
        didSet {
            guard !isRestoringFromDisk else { return }
            if let profile {
                persistence.save(profile, key: PersistenceKeys.profile)
            } else {
                persistence.remove(PersistenceKeys.profile)
            }
        }
    }

    public var activeServer: ServerRecord? {
        servers.first { $0.id == activeServerID }
    }

    // MARK: UI mode (kid vs grown-up presentation)

    /// The active presentation mode: the settings override wins; `auto`
    /// follows the profile (parent/grown-up → grownup, kid → kid). Both
    /// inputs are @Published, so views recompute automatically.
    public var uiMode: UIMode {
        UIMode.resolve(
            override: settings.uiModeOverride,
            profileIsGrownUp: profile?.isGrownUp == true
        )
    }

    /// Read-aloud speaks only in kid mode — grown-up mode disables it
    /// outright, regardless of the parental setting.
    public var readAloudActive: Bool {
        settings.readAloud && uiMode == .kid
    }

    /// The gate every grown-up AFFORDANCE keys off (mark watched, playback
    /// speed, cast & crew): the active profile's IDENTITY, never
    /// presentation — the "Grown-up look" override (`uiMode`) is purely
    /// cosmetic and must not grant a kid profile any privileged control
    /// (same rule as `settingsAccessGranted`).
    public var profileIsGrownUp: Bool { profile?.isGrownUp == true }

    // MARK: Content

    /// Library views (Movies / TV Shows / Home Videos), cached for offline.
    /// Per-user: each profile sees only what its Jellyfin user is allowed, so
    /// the cache is namespaced to avoid one profile's views showing for another.
    @Published public var views: [MediaItem] = [] {
        didSet { saveUserScoped(views, base: PersistenceKeys.views) }
    }
    /// What Home displays. When offline this is the cached rows filtered to
    /// downloaded items; the full unfiltered rows stay persisted separately
    /// (per-user, via refreshContent / loadUserState).
    @Published public var homeRows: [HomeRow] = []
    /// Session-only facet samples, namespaced by server and profile. Keep raw
    /// items so a changed kid rating is checked again at render time.
    @Published private var browseFacetSamples: [String: MediaItem] = [:]
    private var browsedFacetKeys: Set<String> = []
    private var browseSampleTask: Task<Void, Never>?
    private var browseSampleGeneration = 0

    private func browseFacetKey(_ kind: GridKind) -> String {
        let cap = kidRatings[profile?.id ?? ""]?.rawValue ?? KidRating.pg.rawValue
        return "\(userKey(PersistenceKeys.homeRows))|\(settings.ratingLimitOn)|\(cap)|\(kind.keyToken)"
    }

    /// Build the representatives once for a Browse render. Home DTOs do not
    /// carry playlist membership; those need a verified server sample.
    public func browseRepresentatives(for kinds: [GridKind]) -> [String: MediaItem] {
        let wanted = Set(kinds.map(\.keyToken))
        var matches: [String: MediaItem] = [:]
        for item in visibleItems(homeRows.flatMap(\.items))
        where [.movie, .series, .video].contains(item.type) {
            for name in item.genres ?? [] {
                let token = GridKind.genre(name).keyToken
                if wanted.contains(token), matches[token] == nil { matches[token] = item }
            }
            for name in item.tags ?? [] {
                let token = GridKind.tag(name).keyToken
                if wanted.contains(token), matches[token] == nil { matches[token] = item }
            }
        }
        for kind in kinds where matches[kind.keyToken] == nil {
            if let item = browseFacetSamples[browseFacetKey(kind)].flatMap({ visibleItems([$0]).first }) {
                matches[kind.keyToken] = item
            }
        }
        return matches
    }

    private func sampleBrowseFacet(_ kind: GridKind) async -> (String, MediaItem)? {
        guard !profileIsGrownUp, !offline, !Task.isCancelled else { return nil }
        let key = browseFacetKey(kind)
        guard !browsedFacetKeys.contains(key) else { return nil }
        let query: ItemQuery
        switch kind {
        case .genre(let name):
            query = ItemQuery(includeItemTypes: [.movie, .series, .video], genres: [name], limit: 20)
        case .tag(let name):
            query = ItemQuery(includeItemTypes: [.movie, .series, .video], tags: [name], limit: 20)
        case .playlist(let id):
            query = ItemQuery(parentID: id, recursive: false, sortBy: nil, limit: 20)
        default:
            return nil
        }
        do {
            let items = try await api.items(query)
            guard !Task.isCancelled, key == browseFacetKey(kind) else { return nil }
            if let item = visibleItems(items).first {
                browsedFacetKeys.insert(key)
                return (key, item)
            }
            if items.count < 20 { browsedFacetKeys.insert(key) }
        } catch {
            // Retry a network failure on the next visit.
        }
        return nil
    }

    /// Replacing a candidate list waits for its old workers to stop, so a
    /// profile/filter refresh never raises the two-request ceiling.
    public func sampleBrowseFacets(_ kinds: [GridKind]) async {
        browseSampleGeneration += 1
        let generation = browseSampleGeneration
        browseSampleTask?.cancel()
        await browseSampleTask?.value
        guard !Task.isCancelled, generation == browseSampleGeneration else { return }
        let representatives = browseRepresentatives(for: kinds)
        var initialBatch: [String: MediaItem] = [:]
        for kind in kinds {
            let key = browseFacetKey(kind)
            guard let item = representatives[kind.keyToken] else { continue }
            browsedFacetKeys.insert(key)
            if browseFacetSamples[key]?.id != item.id { initialBatch[key] = item }
        }
        if !initialBatch.isEmpty { browseFacetSamples.merge(initialBatch) { _, new in new } }
        let pending = kinds.filter { !browsedFacetKeys.contains(browseFacetKey($0)) }
        let task = Task { [self] in
            await withTaskGroup(of: (String, MediaItem)?.self) { group in
                var next = 0
                var batch: [String: MediaItem] = [:]
                for _ in 0..<min(2, pending.count) {
                    let kind = pending[next]
                    next += 1
                    group.addTask { await sampleBrowseFacet(kind) }
                }
                for await result in group {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    if let (key, item) = result { batch[key] = item }
                    if batch.count >= 4 {
                        browseFacetSamples.merge(batch) { _, new in new }
                        batch.removeAll()
                    }
                    if next < pending.count {
                        let kind = pending[next]
                        next += 1
                        group.addTask { await sampleBrowseFacet(kind) }
                    }
                }
                if !Task.isCancelled, !batch.isEmpty {
                    browseFacetSamples.merge(batch) { _, new in new }
                }
            }
        }
        browseSampleTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == browseSampleGeneration { browseSampleTask = nil }
    }

    /// Cheap playlist names for Browse; kid membership is verified by the
    /// same bounded sampler as genres and tags before any name appears.
    public func browsePlaylistCandidates() async -> [MediaItem] {
        guard !offline else { return [] }
        return (try? await api.items(ItemQuery(includeItemTypes: [.playlist])))?
            .filter { $0.childCount != 0 } ?? []
    }
    /// The in-flight Home refresh and the profile cache it fills. A run is
    /// identified by `contentRefreshID`, never by its owner, so a superseded
    /// run (kid A → B → A) can't clear the newer run's handle. A same-owner
    /// call while a run is in flight sets `contentRefreshRerunRequested` and
    /// gets one more pass instead of a stale result.
    private var contentRefreshTask: Task<Void, Never>?
    private var contentRefreshOwner: String?
    private var contentRefreshID: UInt64 = 0
    private var contentRefreshRerunRequested = false
    /// The genre/tag facets the server reports, cached for offline. Drives
    /// the Browse category chips and the genre rows on Home.
    @Published public var libraryFilters = QueryFilters() {
        didSet { saveUserScoped(libraryFilters, base: PersistenceKeys.filters) }
    }
    /// Each profile's chosen avatar emoji, by user id. Backed by a local
    /// cache (instant + offline) and mirrored to the server via
    /// DisplayPreferences for the signed-in user, so a pick follows them
    /// across devices. See `setAvatarCharacter` / `syncAvatarFromServer`.
    @Published public var avatarCharacters: [String: String] = [:] {
        didSet { if !isRestoringFromDisk { persistence.save(avatarCharacters, key: PersistenceKeys.avatars) } }
    }

    /// Each profile's chosen avatar ICON id, by user id. Only meaningful
    /// together with `avatarCharacters`: the emoji there is the arbiter
    /// (see `AvatarCatalog.resolve`), so a write that only changed the
    /// emoji makes a stale id fall away by itself.
    @Published public var avatarIconIDs: [String: String] = [:] {
        didSet { if !isRestoringFromDisk { persistence.save(avatarIconIDs, key: PersistenceKeys.avatarIDs) } }
    }

    /// The avatar catalog (bundled `avatars.json`). Injectable for tests.
    public var avatarCatalog: AvatarCatalog = .bundled

    /// CustomPrefs key under which the avatar emoji is stored server-side.
    static let avatarPrefKey = AvatarCatalog.emojiPrefKey
    /// CustomPrefs key under which the avatar icon id is stored server-side.
    static let avatarIDPrefKey = AvatarCatalog.idPrefKey

    /// Profiles a grown-up has opted to lock. Entering a locked profile needs
    /// the grown-up check (math gate on tvOS / password on iOS); unlocked
    /// profiles enter directly with a stored token. Empty by default — nothing
    /// is locked unless you choose to.
    @Published public var lockedProfileIDs: Set<String> = [] {
        didSet { if !isRestoringFromDisk { persistence.save(lockedProfileIDs, key: PersistenceKeys.lockedProfiles) } }
    }

    public func isProfileLocked(_ userID: String) -> Bool {
        lockedProfileIDs.contains(userID)
    }

    /// Grown-up profiles are locked by default: entering one re-proves with
    /// the parent PIN or the account password (a stored token alone opens it
    /// only offline with no PIN set, where nothing can be verified — see
    /// `selectProfile`). Kid profiles need the grown-up check only when a
    /// grown-up opted to lock them (`lockedProfileIDs`).
    public func requiresAuthToEnter(_ user: JellyfinUser) -> Bool {
        user.isGrownUp || lockedProfileIDs.contains(user.id)
    }

    public func setProfileLocked(_ locked: Bool, for userID: String) {
        if locked { lockedProfileIDs.insert(userID) }
        else { lockedProfileIDs.remove(userID) }
    }

    /// The emoji to draw for a profile (also the fallback for image icons).
    public func avatarCharacter(for userID: String?) -> String? {
        guard let userID else { return nil }
        return avatarCharacters[userID]
    }

    /// A profile's pick after the staleness rule: icon id (if any) + emoji.
    public func avatarSelection(for userID: String?) -> AvatarSelection? {
        guard let userID else { return nil }
        return avatarCatalog.resolve(iconID: avatarIconIDs[userID], emoji: avatarCharacters[userID])
    }

    /// What to draw for a profile, or nil when it has no pick (callers
    /// then fall back to the server picture, then the initial).
    /// `imageAvailable` is the UI layer's "is this asset bundled?".
    public func avatarArt(
        for userID: String?,
        imageAvailable: (String) -> Bool
    ) -> AvatarArt? {
        guard let selection = avatarSelection(for: userID) else { return nil }
        return avatarCatalog.art(for: selection, imageAvailable: imageAvailable)
    }

    /// The server's profile picture for a user — the avatar FALLBACK: only
    /// offered when the profile has no chosen local character (an explicit
    /// pick always wins), the server reports an image, and we're online.
    public func serverAvatarURL(for user: JellyfinUser, maxWidth: Int = 300) -> URL? {
        guard !offline,
              avatarSelection(for: user.id) == nil,
              let tag = user.primaryImageTag, !tag.isEmpty
        else { return nil }
        return api.userImageURL(userID: user.id, tag: tag, maxWidth: maxWidth)
    }

    /// Picks a catalog icon for a profile: stores the id and its emoji
    /// fallback locally, then mirrors both to the server in one write.
    public func setAvatar(_ icon: AvatarIcon, for userID: String) {
        avatarIconIDs[userID] = icon.id
        avatarCharacters[userID] = icon.emoji
        pushAvatar(iconID: icon.id, emoji: icon.emoji, for: userID)
    }

    /// Legacy emoji pick. Maps onto the catalog when the glyph is one of its
    /// emoji icons; otherwise stores the bare emoji and blanks the id so a
    /// previous image pick can't linger on the server.
    public func setAvatarCharacter(_ character: String, for userID: String) {
        if let icon = avatarCatalog.emojiIcon(for: character) {
            setAvatar(icon, for: userID)
            return
        }
        avatarIconIDs[userID] = nil
        avatarCharacters[userID] = character
        pushAvatar(iconID: nil, emoji: character, for: userID)
    }

    /// The credentials that can write (or read) `userID`'s own prefs:
    /// - the signed-in user: the active session (nil token = active);
    /// - another profile with a token stored on this device: that token
    ///   (a kid's token is refused on anyone else's bag, but always
    ///   accepted on its own);
    /// - otherwise, an admin session can reach any user's bag.
    /// nil when nothing can: the pick stays local until that profile
    /// next signs in here.
    func avatarCredentials(for userID: String) -> (userID: String?, token: String?)? {
        if userID == profile?.id { return (nil, nil) }
        if let serverID = activeServerID,
           let token = keychain.token(serverID: serverID, userID: userID) {
            return (userID, token)
        }
        if profile?.policy?.isAdministrator == true { return (userID, nil) }
        return nil
    }

    /// Best-effort mirror of a pick (a network blip never loses the local
    /// choice). Both keys go in one POST: older apps read `avatarEmoji`
    /// only, so it is written on every pick.
    private func pushAvatar(iconID: String?, emoji: String, for userID: String) {
        guard let credentials = avatarCredentials(for: userID) else { return }
        let values: [String: String?] = [
            Self.avatarIDPrefKey: iconID,
            Self.avatarPrefKey: emoji,
        ]
        Task { [weak self] in
            try? await self?.api.setCustomPrefs(
                values, userID: credentials.userID, token: credentials.token
            )
        }
    }

    /// Pulls server-stored avatars and merges them into the local cache, so
    /// a pick made on another device (or app) shows up here: the signed-in
    /// user, plus every profile with a token stored on this device (their
    /// own token reads their own bag). Concurrent, best-effort, online-only;
    /// the local cache backs everything else.
    func syncAvatarFromServer() async {
        guard !offline else { return }
        var targets: [String] = []
        if let uid = profile?.id { targets.append(uid) }
        for user in users where user.id != profile?.id && avatarCredentials(for: user.id) != nil {
            targets.append(user.id)
        }
        guard !targets.isEmpty else { return }
        let api = self.api
        let requests = targets.compactMap { uid in
            avatarCredentials(for: uid).map { (uid, $0) }
        }
        let results = await withTaskGroup(of: (String, [String: String]?).self) { group in
            for (uid, credentials) in requests {
                group.addTask {
                    let prefs = try? await api.customPrefs(
                        userID: credentials.userID, token: credentials.token
                    )
                    return (uid, prefs)
                }
            }
            var collected: [(String, [String: String]?)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        for case let (uid, prefs?) in results {
            applyServerAvatar(prefs, for: uid)
        }
    }

    /// Merges one profile's server bag. No emoji on the server means no
    /// server pick: the local one stays.
    func applyServerAvatar(_ prefs: [String: String], for userID: String) {
        guard let emoji = prefs[Self.avatarPrefKey], !emoji.isEmpty else { return }
        let id = prefs[Self.avatarIDPrefKey].flatMap { $0.isEmpty ? nil : $0 }
        if avatarCharacters[userID] != emoji { avatarCharacters[userID] = emoji }
        if avatarIconIDs[userID] != id { avatarIconIDs[userID] = id }
    }

    // MARK: Home row curation (parent-curated rows, avatar-sync pattern)

    /// The curation Home should honor for one profile; nil/empty falls
    /// back to the default rows.
    public func rowCuration(for userID: String) -> HomeRowCuration? {
        rowCurations[userID]
    }

    /// Stores a profile's curation locally (instant + offline) and mirrors
    /// it to the server via DisplayPreferences when it belongs to the
    /// SIGNED-IN user (the API is scoped to the authenticated user — the
    /// same reach avatars have). Every edit is STAMPED (`updatedAt`) so
    /// sync is local-newer-wins; an empty curation is kept (stamped) rather
    /// than removed, so a parent's "reset to defaults" also wins over a
    /// stale server copy at the kid's next entry. An empty curation renders
    /// as the default rows either way (see HomeRowPlanner).
    public func setRowCuration(_ curation: HomeRowCuration, for userID: String, now: Date = Date()) {
        var stamped = curation
        stamped.updatedAt = now
        rowCurations[userID] = stamped
        if userID == profile?.id, let encoded = stamped.encodedString() {
            Task { [weak self] in
                try? await self?.api.setCustomPref(
                    key: HomeRowCuration.customPrefKey,
                    value: encoded
                )
            }
        }
        // The active profile's Home reflects the new plan on next refresh;
        // kick one when the edit is for the profile on screen.
        if userID == profile?.id {
            Task { [weak self] in await self?.refreshContent() }
        }
    }

    /// Two-way best-effort sync of the signed-in user's curation with the
    /// server copy, local-newer-wins (run on every session entry):
    /// - server stamp newer → adopt it (a pick made on another device
    ///   follows them here);
    /// - LOCAL stamp newer → PUSH it. This is what completes the
    ///   parent-edit loop: a parent editing a kid's rows can't push from
    ///   their own session (DisplayPreferences is scoped to the
    ///   authenticated user), so the pending edit rides along when the KID
    ///   next enters — the device then holds the kid's token.
    /// A failed read bails without pushing (never stomp a server copy we
    /// couldn't compare against). Online-only, like `syncAvatarFromServer`.
    func syncRowCurationFromServer() async {
        guard let uid = profile?.id, !offline else { return }
        let raw: String?
        do {
            raw = try await api.customPref(key: HomeRowCuration.customPrefKey)
        } catch {
            return
        }
        let server = raw.flatMap { $0.isEmpty ? nil : HomeRowCuration(encodedString: $0) }
        let local = rowCurations[uid]
        let localStamp = local?.updatedAt ?? .distantPast
        let serverStamp = server?.updatedAt ?? .distantPast
        if let local, localStamp > serverStamp {
            // Pending local edit (e.g. made by a parent while this profile
            // was signed out) — push it now that we hold this user's token.
            if let encoded = local.encodedString() {
                try? await api.setCustomPref(key: HomeRowCuration.customPrefKey, value: encoded)
            }
        } else if let server, local == nil || serverStamp > localStamp {
            rowCurations[uid] = server
        }
    }

    // MARK: Downloads mirror

    /// Mirrored from `downloads.recordsPublisher` (which must emit on main).
    @Published public var downloadsByID: [String: DownloadRecord] = [:]

    // MARK: Per-user state (persisted, namespaced by server|profile)

    @Published public var continueStates: [String: ResumeState] = [:] {
        didSet { saveUserScoped(continueStates, base: PersistenceKeys.continueStates) }
    }
    @Published public var favorites: Set<String> = [] {
        didSet { saveUserScoped(favorites, base: PersistenceKeys.favorites) }
    }
    /// See `PersistenceKeys.serverFavoritesBaseline`. Nil until the first
    /// successful server sync for this profile.
    var serverFavoritesBaseline: Set<String>? {
        didSet {
            if let serverFavoritesBaseline {
                saveUserScoped(serverFavoritesBaseline, base: PersistenceKeys.serverFavoritesBaseline)
            }
        }
    }
    /// Favorite toggles whose server write hasn't finished, id → wanted state,
    /// plus when each toggle last happened. A server answer older than a
    /// toggle must never undo it. Session-only.
    private var pendingFavoriteWrites: [String: Bool] = [:]
    private var favoriteToggledAt: [String: Date] = [:]

    /// See `PersistenceKeys.seriesRatings`. Published so a surface that
    /// filters at render time re-renders once a series' rating arrives.
    @Published public private(set) var seriesRatings: [String: String] = [:]
    /// Series ids the server didn't return to THIS profile (blocked by the
    /// server or gone): not asked again this session. Their unrated episodes
    /// stay hidden from kids.
    private var seriesRatingMisses: Set<String> = []
    /// Unrated box sets a kid may see: an unrated box set is
    /// judged by what is inside it, so it shows only once one of its members
    /// is known to pass the kid's gate. Keyed by `boxSetVisibilityKey`
    /// (server, profile, cap and box set), so an answer never crosses a
    /// profile, a server or a cap change. Missing = not known yet = hidden.
    /// Filled by `resolveBoxSetVisibility`, which `resolveSeriesRatings`
    /// runs. Published so a grid filtered at render time updates.
    @Published public internal(set) var boxSetVisibility: [String: Bool] = [:]
    /// Series ratings stamped on download records at save time
    /// (`DownloadRecord.seriesRating`), series id → rating, derived from
    /// the manifest. The kid gate's offline fallback when `seriesRatings`
    /// doesn't know a downloaded episode's series.
    @Published public private(set) var downloadedSeriesRatings: [String: String] = [:]
    @Published public var autoNext: [String: Bool] = [:] {
        didSet { saveUserScoped(autoNext, base: PersistenceKeys.autoNext) }
    }
    /// Per-series "Auto-save next". A series is only ever saved ahead of you
    /// when it is switched on here — saving one episode must not quietly turn
    /// into saving the whole show.
    @Published public var autoSaveNext: [String: Bool] = [:] {
        didSet { saveUserScoped(autoSaveNext, base: PersistenceKeys.autoSaveNext) }
    }
    /// Resume positions recorded while offline that still need a best-effort
    /// push to the server once it's reachable again.
    @Published public var pendingProgressSync: [String: ResumeState] = [:] {
        didSet { saveUserScoped(pendingProgressSync, base: PersistenceKeys.pendingProgress) }
    }
    /// The profile's remembered audio/subtitle languages — applied on every
    /// playback resolve (and thus across episodes, sessions, and Up Next).
    @Published public var trackPreferences = TrackPreferences() {
        didSet { saveUserScoped(trackPreferences, base: PersistenceKeys.trackPreferences) }
    }
    /// The version of a multi-version title this profile chose, by item id →
    /// media source id. Absent means the server's first (primary) version.
    /// Per PROFILE, like resume and track languages: a family's kid profile
    /// and a parent's can reasonably want different cuts of the same movie.
    /// Read by every play path through `preferredMediaSourceID(for:)`, never
    /// threaded from the screen that happened to start playback — so Keep
    /// Watching, the hero, deep links and Up Next all play what was chosen.
    @Published public var preferredVersions: [String: String] = [:] {
        didSet { saveUserScoped(preferredVersions, base: PersistenceKeys.preferredVersions) }
    }
    /// Per-profile "Autoplay next episode": nil follows the global
    /// `settings.autoNextGlobal`; per-series `autoNext` still wins over both.
    /// Governs Up Next CHAINING only — auto-downloads follow
    /// `autoDownloadNextEnabled`, which never consults this.
    @Published public var profileAutoplayNext: Bool? {
        didSet {
            guard !isRestoringFromDisk, activeServerID != nil, profile != nil else { return }
            if let profileAutoplayNext {
                persistence.save(profileAutoplayNext, key: userKey(PersistenceKeys.profileAutoplayNext))
            } else {
                persistence.remove(userKey(PersistenceKeys.profileAutoplayNext))
            }
        }
    }
    /// The profile's playback speed for the custom players (grown-up
    /// control; kids' profiles simply stay at 1). Persisted per profile.
    @Published public var playbackRate: Double = 1 {
        didSet {
            guard !isRestoringFromDisk, activeServerID != nil, profile != nil else { return }
            persistence.save(playbackRate, key: userKey(PersistenceKeys.playbackRate))
        }
    }
    /// Watched-state flips made THIS session, by item id — cached rows and
    /// already-loaded episode lists carry stale `userData`, so reads go
    /// through `isPlayed` (override first, dto second). Cleared on profile
    /// switch and sign-out; a server-answered refresh prunes the entries
    /// whose fresh dtos already agree (`prunedOverrides`).
    @Published public private(set) var playedOverrides: [String: Bool] = [:]
    /// Non-nil while an action failed in a way the user should see (e.g.
    /// "Save all" couldn't fetch the episode list, or an app-icon switch
    /// failed). Rendered by the roots' shared error alert; cleared by the
    /// UI.
    @Published public var downloadError: String?
    @Published public var settings = AppSettings() {
        didSet {
            if !isRestoringFromDisk { persistence.save(settings, key: PersistenceKeys.settings) }
            api.maxStreamingBitrate = settings.streamQuality.maxBitrate
            // Flipping the rating limit changes what device search may
            // hold — the throttle must not keep a now-wrong index alive
            // for up to 15 minutes.
            if oldValue.ratingLimitOn != settings.ratingLimitOn {
                invalidateSpotlightIndexThrottle()
            }
        }
    }
    @Published public var kidRatings: [String: KidRating] = [:] {
        didSet {
            if !isRestoringFromDisk { persistence.save(kidRatings, key: PersistenceKeys.kidRatings) }
            // A changed kid cap changes both kid visibility and the
            // grown-up clamp — reindex now, not after the throttle window.
            if oldValue != kidRatings {
                invalidateSpotlightIndexThrottle()
            }
        }
    }
    /// Per-kid bedtime curfew windows, by profile id. Off by default —
    /// enforcement lives in `play()` (see `curfewAllowsPlayback`).
    @Published public var kidCurfews: [String: CurfewWindow] = [:] {
        didSet { if !isRestoringFromDisk { persistence.save(kidCurfews, key: PersistenceKeys.kidCurfews) } }
    }
    /// Per-profile Home row curations, by profile id. Local cache backed by
    /// the same DisplayPreferences mirror pattern as avatars — see
    /// `setRowCuration` / `syncRowCurationFromServer`.
    @Published public var rowCurations: [String: HomeRowCuration] = [:] {
        didSet { if !isRestoringFromDisk { persistence.save(rowCurations, key: PersistenceKeys.rowCurations) } }
    }

    /// Namespaces a persistence key by the active server + profile so one
    /// kid's favorites/resume points never leak into a sibling's profile.
    /// With no session it falls back to the legacy un-namespaced key —
    /// which is why WRITES must go through `saveUserScoped` instead: reads
    /// need the legacy fallback for one-time migration, but writing it
    /// would leak the outgoing profile's state to every other profile.
    private func userKey(_ base: String) -> String {
        guard let serverID = activeServerID, let profile else { return base }
        return "\(base).\(serverID)|\(profile.id)"
    }

    /// Persists a per-user value only while a session is active. With no
    /// active profile there is no owner: e.g. `handleAuthFailure` nils the
    /// profile before the player's async teardown persists its last resume
    /// state — writing then would land in the legacy global key and leak
    /// into other profiles.
    private func saveUserScoped<T: Encodable>(_ value: T, base: String) {
        guard !isRestoringFromDisk, activeServerID != nil, profile != nil else { return }
        persistence.save(value, key: userKey(base))
    }

    /// Loads the per-user state for the current profile, falling back to the
    /// legacy global values (pre-namespacing) the first time.
    // MARK: - Content caches (see ContentCache.swift)

    /// Item reads that used to hit the server on every screen appearance.
    /// Raw server answers only — rating filters are applied on READ, never
    /// baked in, so a parental change takes effect without waiting out a TTL.
    private var episodesCache = MemoCache<[MediaItem]>()
    private var collectionCache = MemoCache<[MediaItem]>()
    private var similarCache = MemoCache<[MediaItem]>()
    private var peopleCache = MemoCache<[PersonInfo]>()
    private var extrasCache = MemoCache<[MediaItem]>()
    private var mediaSourcesCache = MemoCache<[MediaSourceInfo]>()
    private var gridCache = MemoCache<[MediaItem]>()
    /// Person / studio filmographies and local trailers (raw server answers;
    /// filtered on read like every cache here).
    private var discoveryCache = MemoCache<[MediaItem]>()

    /// Everything cached is scoped to one profile on one server. Anything
    /// that changes either has to drop the lot: a kid must never be handed a
    /// grown-up's cached episode list, and a different server's ids mean
    /// nothing here.
    /// Stable key for one grid query. Not `GridSpec` — that carries a
    /// display title, and the same library reached from two places with two
    /// titles is one query.
    static func gridCacheKey(_ kind: GridKind) -> String {
        switch kind {
        case let .library(viewID, collectionType):
            return "library|\(viewID)|\(collectionType ?? "")"
        case let .tag(value): return "tag|\(value)"
        case let .genre(value): return "genre|\(value)"
        case .favorites: return "favorites"
        case .everything: return "everything"
        case let .playlist(id): return "playlist|\(id)"
        }
    }

    public func invalidateContentCaches() {
        episodesCache.removeAll()
        collectionCache.removeAll()
        similarCache.removeAll()
        peopleCache.removeAll()
        extrasCache.removeAll()
        mediaSourcesCache.removeAll()
        gridCache.removeAll()
        discoveryCache.removeAll()
    }

    private func loadUserState(
        preloaded: Bool = false,
        cachedViews: [MediaItem]? = nil,
        cachedRows: [HomeRow]? = nil,
        cachedFilters: QueryFilters? = nil
    ) {
        // Profile switch: the content caches are per-profile and must not
        // survive one. Called here rather than at each call site because
        // this is the one funnel every profile change already goes through.
        invalidateContentCaches()

        browseSampleGeneration += 1
        browseSampleTask?.cancel()
        browseFacetSamples.removeAll()
        browsedFacetKeys.removeAll()
        pendingFavoriteWrites = [:]
        favoriteToggledAt = [:]
        seriesRatingMisses = []
        restoreFromDisk {
            favorites = persistence.load(userKey(PersistenceKeys.favorites))
                ?? persistence.load(PersistenceKeys.favorites) ?? []
            serverFavoritesBaseline = persistence.load(userKey(PersistenceKeys.serverFavoritesBaseline))
            seriesRatings = activeServerID.flatMap { serverID -> [String: String]? in
                persistence.load(Self.seriesRatingsKey(serverID: serverID))
            } ?? [:]
            autoNext = persistence.load(userKey(PersistenceKeys.autoNext))
                ?? persistence.load(PersistenceKeys.autoNext) ?? [:]
            autoSaveNext = persistence.load(userKey(PersistenceKeys.autoSaveNext)) ?? [:]
            continueStates = persistence.load(userKey(PersistenceKeys.continueStates))
                ?? persistence.load(PersistenceKeys.continueStates) ?? [:]
            pendingProgressSync = persistence.load(userKey(PersistenceKeys.pendingProgress)) ?? [:]
            trackPreferences = persistence.load(userKey(PersistenceKeys.trackPreferences)) ?? TrackPreferences()
            preferredVersions = persistence.load(userKey(PersistenceKeys.preferredVersions)) ?? [:]
            profileAutoplayNext = persistence.load(userKey(PersistenceKeys.profileAutoplayNext))
            playbackRate = persistence.load(userKey(PersistenceKeys.playbackRate)) ?? 1
            // Session-scoped: the incoming profile starts from the server's truth.
            playedOverrides = [:]
            // The surprise pool is fetched as THIS profile's user — never let a
            // sibling roll from it.
            surprisePool = nil
            // Library content is per-user too: a kid and a grown-up resolve to
            // different views/rows/facets. Views and filters retain their
            // legacy fallback; Home rows require a profile-owned cache.
            views = cachedViews ?? (preloaded ? nil : persistence.load(userKey(PersistenceKeys.views)))
                ?? (preloaded ? nil : persistence.load(PersistenceKeys.views)) ?? []
            // Legacy global Home rows have no owner and may belong to a
            // different profile. Only profile-scoped rows are safe to show.
            homeRows = profile == nil ? [] :
                (cachedRows ?? (preloaded ? nil : persistence.load(userKey(PersistenceKeys.homeRows))) ?? [])
            libraryFilters = cachedFilters ?? (preloaded ? nil : persistence.load(userKey(PersistenceKeys.filters)))
                ?? (preloaded ? nil : persistence.load(PersistenceKeys.filters)) ?? QueryFilters()
        }
    }

    // MARK: Connectivity

    /// Set from outside (NWPathMonitor wiring is integration's job).
    @Published public var networkAvailable = true
    /// The resolved base address for the active server, nil when unreachable.
    @Published public var effectiveAddress: ServerAddress?
    /// Per-address reachability, for the Settings connections list.
    @Published public var connectionStates: [UUID: Bool] = [:]
    /// Dev toggle: treat LAN addresses as unreachable so failover is observable.
    @Published public var awaySimulation = false

    public var offline: Bool { !networkAvailable || effectiveAddress == nil }

    /// True while a USER- or network-initiated recheck (`recheckConnection`)
    /// is running. The quiet auto-recovery loop does not set it, so a
    /// banner reading this does not flicker through "Checking…" every few
    /// seconds while the server is down.
    @Published public private(set) var isCheckingConnection = false
    private var connectionChecksInFlight = 0

    // MARK: Init

    public init(
        api: JellyfinAPI,
        downloads: DownloadManaging,
        discovery: ServerDiscovering,
        prober: ConnectionProbing,
        persistence: PersistenceStore,
        keychain: KeychainStore
    ) {
        self.api = api
        self.downloads = downloads
        self.discovery = discovery
        self.prober = prober
        self.persistence = persistence
        self.keychain = keychain

        downloads.recordsPublisher.assign(to: &$downloadsByID)
        downloads.recordsPublisher
            .map { Self.downloadedSeriesRatings(from: $0.values) }
            .removeDuplicates()
            .assign(to: &$downloadedSeriesRatings)

        // Policy stays here; the router only owns the stack. `onNavigated`
        // carries the settings-gate invariant — every stack mutation
        // re-checks the unlock window.
        routerObservation = router.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        router.onNavigated = { [weak self] in self?.relockIfLeftSettings() }
        router.onPopped = { [weak self] popped in
            guard let self else { return }
            // Store hand-off return: leaving the exact route the store pushed
            // drops you back in the aisle where you stood. Deeper pushes (a
            // similar-movies detail chain) don't trigger until the original
            // detail itself pops.
            if let returnRoute = self.storeReturnRoute, popped == returnRoute {
                self.storeReturnRoute = nil
                self.showRentalStore = true
            }
        }
        router.onSectionSwitch = { [weak self] in self?.storeReturnRoute = nil }
        router.onSessionReset = { [weak self] in self?.clearSectionUIState() }
        showDetail = { [weak self] item in self?.router.go(.detail(item)) }
    }

    // MARK: Per-section UI state (survives tab switches)

    /// The Browse/Search screens' query + results live HERE, not in view
    /// @State: parking a section's stack unmounts its screens, and a restored
    /// trail whose search died with the view comes back hollow. Hoisted state
    /// makes a Browse → search → detail trail survive a trip to Home and
    /// back. Cleared on session boundaries with the parked stacks.
    @Published public var browseSearchQuery = ""
    @Published public var browseSearchResults: [MediaItem] = []
    /// The iPad's dedicated Search section (phone search lives in Browse).
    @Published public var searchQuery = ""
    @Published public var searchResults: [MediaItem] = []
    /// ⌘F (hardware keyboard) wants the search field focused. Set by the
    /// shell's key-command layer, consumed by SearchScreen — a flag rather
    /// than a direct FocusState because ⌘F can fire before SearchScreen is
    /// even mounted (section switch + focus in one keystroke).
    @Published public var pendingSearchFocus = false

    private func clearSectionUIState() {
        browseSearchQuery = ""
        browseSearchResults = []
        searchQuery = ""
        searchResults = []
    }

    /// Builds a PlayerTarget, preferring the local file when downloaded.
    /// Rating limits are enforced here too, not just in list filtering, so a
    /// blocked item can never play no matter which screen asked.
    ///
    /// Group items (series / box sets) never reach the player directly —
    /// they resolve to their next-up child first (`groupPlayTarget`), so a
    /// hero "Play" on a series starts the right episode instead of handing
    /// AVPlayer an unplayable folder id.
    public func play(_ item: MediaItem, now: Date = Date()) {
        guard !isBlocked(item) else { return }
        // Bedtime curfew: enforced HERE and only here — the single choke
        // point every entry path (hero play, cards, deep links, Surprise
        // me, Up Next chaining via PlayerModel.playUpNextNow) routes
        // through. An episode started inside the window always finishes;
        // the next play outside it lands on the wind-down panel instead.
        guard curfewAllowsPlayback(now: now) else {
            // An Up Next chain arrives with the old player already torn
            // down — close it so the panel isn't behind a dead screen.
            if playerTarget != nil { closePlayer() }
            curfewBlockedItem = item
            showCurfewPanel = true
            let copy = AppCopy(mode: uiMode)
            Announce.post(copy.curfewAnnouncement)
            if readAloudActive { ReadAloud.shared.speak(copy.curfewAnnouncement) }
            return
        }
        if item.isGroup {
            Task { [weak self] in
                guard let self else { return }
                guard let target = await self.groupPlayTarget(for: item) else {
                    // A hero "Play" that silently does nothing reads as a
                    // broken button — say why (reuses the download-failure
                    // alert surface hosted by RootView).
                    self.downloadError = AppCopy(mode: self.uiMode).groupPlayFailed
                    return
                }
                self.play(target)
            }
            return
        }
        mergeServerResume([item])
        playerTarget = PlayerTarget(
            item: item,
            localURL: playableLocalURL(for: item),
            streamURL: nil
        )
    }

    // MARK: Versions (2D / 3D …)

    /// The media source id this profile chose for `item`; nil means the
    /// primary version.
    public func preferredMediaSourceID(for item: MediaItem) -> String? {
        preferredVersions[item.id]
    }

    public func setPreferredVersion(_ sourceID: String?, for item: MediaItem) {
        if let sourceID {
            preferredVersions[item.id] = sourceID
        } else {
            preferredVersions.removeValue(forKey: item.id)
        }
    }

    /// The saved file to play for `item`, if it may stand in for what was
    /// asked: it must be the chosen VERSION (a saved 2D must not play when 3D
    /// was picked), except offline, where the saved copy is the only thing
    /// that can play at all and a different version beats a dead Play button.
    func playableLocalURL(for item: MediaItem) -> URL? {
        guard let local = downloads.localVideoURL(for: item.id) else { return nil }
        if offline { return local }
        return MediaVersions.savedCopyMatches(
            savedSourceID: downloads.records[item.id]?.mediaSourceID,
            requestedSourceID: preferredMediaSourceID(for: item),
            itemID: item.id
        ) ? local : nil
    }

    /// The playable child a group item's "Play" should start. Series: the
    /// first episode with a resume position, else the first unplayed, else
    /// the first (the detail screens' rule, now shared by every entry
    /// point). Box sets: the first unwatched member, else the first.
    /// Offline falls back to completed downloads; blocked items never win.
    public func groupPlayTarget(for item: MediaItem) async -> MediaItem? {
        if item.isSeries {
            var episodes: [MediaItem] = []
            if !offline {
                episodes = ((try? await api.episodes(seriesID: item.id)) ?? [])
                    .filter { $0.type == .episode }
                mergeServerResume(episodes)
            }
            if episodes.isEmpty {
                episodes = downloadsByID.values
                    .filter { ($0.seriesID ?? $0.item.seriesId) == item.id && $0.phase == .done }
                    .map(\.item)
            }
            await resolveSeriesRatings(for: [item] + episodes)
            let eligible = episodes.filter { !isBlocked($0) }
            return Self.seriesPlayTarget(in: eligible) { [weak self] id in
                self?.resumeFraction(for: id)
            }
        }
        if item.isCollection {
            var members = await collectionItems(for: item)
            if members.isEmpty {
                // Match the series branch's field fallback — box-set member
                // records may only carry the link in item.seriesId.
                members = downloadsByID.values
                    .filter { ($0.seriesID ?? $0.item.seriesId) == item.id && $0.phase == .done }
                    .map(\.item)
            }
            let eligible = members.filter { !$0.isGroup && !isBlocked($0) }
            return Self.collectionPlayTarget(in: eligible)
        }
        return nil
    }

    /// Resume fractions at/above this are "parked in the credits" — they
    /// must not beat the next episode when picking a series play target
    /// (parity with the player's ≥95% stop-report finish gate).
    static let seriesResumeIgnoreFraction = 0.9

    /// Pure series rule: first episode with a meaningful resume position
    /// (past the first 1%, but not parked in the credits — see
    /// `seriesResumeIgnoreFraction`), else first unplayed, else first — by
    /// episode order.
    static func seriesPlayTarget(
        in episodes: [MediaItem],
        resumeFraction: (String) -> Double?
    ) -> MediaItem? {
        // Season, then episode: by episode number alone, S5 E2 sorted ahead
        // of S2 E4. Specials (season 0) last.
        func rank(_ item: MediaItem) -> (Int, Int) {
            let season = item.parentIndexNumber.map { $0 == 0 ? Int.max - 1 : $0 } ?? Int.max
            return (season, item.indexNumber ?? Int.max)
        }
        let sorted = episodes.sorted { rank($0) < rank($1) }
        if let resumed = sorted.first(where: {
            let fraction = resumeFraction($0.id) ?? 0
            return fraction > 0.01 && fraction < seriesResumeIgnoreFraction
        }) {
            return resumed
        }
        if let unplayed = sorted.first(where: { $0.userData?.played != true }) {
            return unplayed
        }
        return sorted.first
    }

    /// Pure box-set rule: first unwatched member in the collection's order,
    /// else the first member.
    static func collectionPlayTarget(in members: [MediaItem]) -> MediaItem? {
        members.first { $0.userData?.played != true } ?? members.first
    }

    public func closePlayer() {
        playerTarget = nil
        // The sleep timer is an in-player, session-scoped tool: leaving the
        // player (naturally or by hand) clears it. Up Next chaining never
        // comes through here (`play` swaps the target directly), so a timer
        // set during episode 3 still governs episode 4.
        sleepTimerMode = .off
        sleepTimerOption = .off
    }

    // MARK: - Sleep timer (bedtime tool)

    /// The active sleep timer. Store-level (not PlayerModel) on purpose: the
    /// player engine is torn down and rebuilt per episode across Up Next
    /// chaining, and the timer must outlive that — "after this episode" set
    /// during ep 3 stops the chain into ep 4, and a 30-minute timer keeps
    /// counting across the boundary (its deadline is absolute wall-clock).
    /// Session-scoped: never persisted; cleared when the player closes.
    @Published public private(set) var sleepTimerMode: SleepTimer.Mode = .off
    /// The option that armed the timer — the player menus' checkmarks read
    /// this (a `.timed` deadline alone can't say whether "30" or "60" was
    /// picked).
    @Published public private(set) var sleepTimerOption: SleepTimer.Option = .off

    /// Player menus set the timer here. Not parent-gated — it's a
    /// self-limiting tool, available to every profile.
    public func setSleepTimer(_ option: SleepTimer.Option, now: Date = Date()) {
        sleepTimerOption = option
        sleepTimerMode = SleepTimer.mode(for: option, now: now)
        Announce.post(AppCopy(mode: uiMode).sleepTimerSet(option))
    }

    /// The player consumed a fired timer (paused + showed the bedtime
    /// panel) — one firing per set, so dismissing the panel and pressing
    /// play doesn't re-trip it.
    public func consumeSleepTimer() {
        sleepTimerMode = .off
        sleepTimerOption = .off
    }

    // MARK: - Bedtime curfew (per-kid allowed watch window)

    /// True while the wind-down panel owns the screen (a play was blocked
    /// by the curfew). Hosted by RootView.
    @Published public var showCurfewPanel = false
    /// The item whose play was blocked — a parent-proofed override plays it
    /// straight away instead of making the kid find it again.
    @Published public private(set) var curfewBlockedItem: MediaItem?

    /// Session-scoped "Let them watch anyway" exemptions, by profile id.
    /// Never persisted — a fresh launch re-enforces the window. Internal
    /// for tests.
    var curfewExemptionsUntil: [String: Date] = [:]

    /// Whether the active profile may start playback right now. Grown-ups
    /// are never curfewed; kids only when a parent configured (and enabled)
    /// a window for them; a live override exemption wins.
    public func curfewAllowsPlayback(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let profile, !profile.isGrownUp else { return true }
        guard let window = kidCurfews[profile.id], window.enabled else { return true }
        if let until = curfewExemptionsUntil[profile.id], until > now { return true }
        return window.allowsWatching(at: now, calendar: calendar)
    }

    /// Parent-proofed override: a 1-hour, session-scoped exemption for the
    /// active profile. Callers route through `requestParentProof` first.
    /// Plays the blocked item immediately so the kid isn't sent hunting.
    public func grantCurfewException(now: Date = Date()) {
        guard let profileID = profile?.id else { return }
        curfewExemptionsUntil[profileID] = now.addingTimeInterval(CurfewWindow.exemptionSeconds)
        showCurfewPanel = false
        if let item = curfewBlockedItem {
            curfewBlockedItem = nil
            play(item, now: now)
        }
    }

    public func dismissCurfewPanel() {
        showCurfewPanel = false
        curfewBlockedItem = nil
    }

    // MARK: - Viewing ledger (parent viewing report)

    /// Last progress-tick baseline (item + position + wall clock) — the
    /// delta between consecutive ticks is what increments the ledger,
    /// capped by the wall-clock time that actually passed.
    private var lastWatchTick: (itemID: String, position: Double, at: Date)?

    /// Ledger persistence key for one profile on one server. Deliberately
    /// NOT `userKey`-scoped through the session: the parent report reads
    /// every profile's ledger from this device, whoever is signed in.
    /// (Prefix lives in PersistenceKeys so the tvOS Keychain mirror can
    /// treat the whole family as durable.)
    static func viewingLedgerKey(serverID: String, profileID: String) -> String {
        "\(PersistenceKeys.viewingLedgerPrefix)\(serverID)|\(profileID)"
    }

    /// Fed by the ~10s progress tick (see `reportPlaybackProgress`): admits
    /// the position delta since the last tick as watch time when it looks
    /// like continuous playback, CAPPED at the wall-clock interval that
    /// actually elapsed — the ledger records real time in front of the
    /// screen, so a grown-up at 2× books 10s per 10s, not 20. Then
    /// re-baselines. Pausing resets the baseline so paused wall-clock time
    /// never counts.
    func recordWatchTick(item: MediaItem, positionSeconds: Double, isPaused: Bool, now: Date = Date()) {
        defer {
            lastWatchTick = isPaused ? nil : (item.id, positionSeconds, now)
        }
        guard !isPaused,
              let last = lastWatchTick, last.itemID == item.id
        else { return }
        let seconds = ViewingLedger.tickSeconds(
            previousPosition: last.position,
            currentPosition: positionSeconds,
            wallSeconds: now.timeIntervalSince(last.at)
        )
        guard seconds > 0 else { return }
        addWatchSeconds(seconds, item: item, now: now)
    }

    /// Cheap increment: load → bump the day bucket → prune the rolling
    /// window → save. The file is a few KB (8 weeks of day buckets), same
    /// write cadence continueStates already sustains per tick.
    func addWatchSeconds(_ seconds: Double, item: MediaItem, now: Date = Date()) {
        guard let serverID = activeServerID, let profile else { return }
        let key = Self.viewingLedgerKey(serverID: serverID, profileID: profile.id)
        var ledger: ViewingLedger = persistence.load(key) ?? ViewingLedger()
        ledger.record(seconds: seconds, itemID: item.id, title: Self.ledgerTitle(for: item), on: now)
        ledger.prune(now: now)
        persistence.save(ledger, key: key)
    }

    /// "Bluey · Ep 3: Keepy Uppy" for episodes, the plain name otherwise —
    /// the report's most-watched list groups by what a parent recognizes.
    static func ledgerTitle(for item: MediaItem) -> String {
        if item.type == .episode, let series = item.seriesName, !series.isEmpty {
            return "\(series) · \(item.name)"
        }
        return item.name
    }

    /// One profile's ledger on the active server (nil when never recorded).
    /// Readable across profiles — the report screen (behind the parent
    /// proof) iterates the known users. Prunes on read too (and persists
    /// the trim), so a profile that stopped watching months ago never
    /// renders — or keeps — buckets past the rolling window.
    public func viewingLedger(profileID: String, now: Date = Date()) -> ViewingLedger? {
        guard let serverID = activeServerID else { return nil }
        let key = Self.viewingLedgerKey(serverID: serverID, profileID: profileID)
        guard var ledger: ViewingLedger = persistence.load(key) else { return nil }
        let before = ledger
        ledger.prune(now: now)
        if ledger != before {
            persistence.save(ledger, key: key)
        }
        return ledger
    }

    // MARK: - Bootstrap

    /// Load persisted state, resolve the connection, restore the session, and
    /// route to setup / picker / content as appropriate.
    public func bootstrap() async {
        var loadedSettings: AppSettings?
        restoreFromDisk {
            servers = persistence.load(PersistenceKeys.servers) ?? []
            activeServerID = persistence.load(PersistenceKeys.activeServerID)
            profile = persistence.load(PersistenceKeys.profile)
            users = persistence.load(PersistenceKeys.users) ?? []
            loadedSettings = persistence.load(PersistenceKeys.settings)
            settings = loadedSettings ?? AppSettings()
            kidRatings = persistence.load(PersistenceKeys.kidRatings) ?? [:]
            kidCurfews = persistence.load(PersistenceKeys.kidCurfews) ?? [:]
            rowCurations = persistence.load(PersistenceKeys.rowCurations) ?? [:]
            avatarCharacters = persistence.load(PersistenceKeys.avatars) ?? [:]
            avatarIconIDs = persistence.load(PersistenceKeys.avatarIDs) ?? [:]
            lockedProfileIDs = persistence.load(PersistenceKeys.lockedProfiles) ?? []
        }
        if activeServer == nil, let firstServer = servers.first {
            activeServerID = firstServer.id
        }
        // One-time migration: "Read titles aloud" used to default ON, so
        // every early install has it persisted on without anyone choosing
        // it. Reset it to opt-in once; re-enabling sticks normally after.
        let readAloudMigrated: Bool? = persistence.load("readAloudDefaultMigrated")
        if readAloudMigrated != true {
            // A failed settings load must not replace its file with defaults.
            if loadedSettings != nil {
                settings.readAloud = false
                persistence.save(true, key: "readAloudDefaultMigrated")
            } else if !FileManager.default.fileExists(
                atPath: persistence.fileURL(for: PersistenceKeys.settings).path
            ) {
                persistence.save(true, key: "readAloudDefaultMigrated")
            }
        }
        // Decode the large, independent per-profile caches off the launch
        // actor. The Home cache has no global fallback: ownership matters.
        let cacheOwner = userKey(PersistenceKeys.homeRows)
        async let loadedViews: [MediaItem]? = persistence.loadAsync(userKey(PersistenceKeys.views))
        async let loadedRows: [HomeRow]? = persistence.loadAsync(cacheOwner)
        async let loadedFilters: QueryFilters? = persistence.loadAsync(userKey(PersistenceKeys.filters))
        let (cachedViews, cachedRows, cachedFilters) = await (loadedViews, loadedRows, loadedFilters)
        let resolvedViews: [MediaItem]?
        if let cachedViews { resolvedViews = cachedViews }
        else { resolvedViews = await persistence.loadAsync(PersistenceKeys.views) }
        let resolvedFilters: QueryFilters?
        if let cachedFilters { resolvedFilters = cachedFilters }
        else { resolvedFilters = await persistence.loadAsync(PersistenceKeys.filters) }
        // A profile picked while the caches decoded has already entered its
        // own session (through its own gate) and loaded its own state: don't
        // overwrite it or re-gate it, but still resolve the connection below.
        let sessionChangedDuringLoad = cacheOwner != userKey(PersistenceKeys.homeRows)
        if !sessionChangedDuringLoad {
            loadUserState(preloaded: true, cachedViews: resolvedViews, cachedRows: cachedRows,
                          cachedFilters: resolvedFilters)
        }

        guard let server = activeServer else {
            showServerSetup = true
            return
        }

        await resolveConnection()

        if !sessionChangedDuringLoad, let restored = profile {
            if let token = keychain.token(serverID: server.id, userID: restored.id) {
                if restored.isGrownUp && !settings.rememberGrownUps
                    && (parentPINIsSet || !offline) {
                    // Never re-enter a grown-up session silently: a relaunch
                    // re-proves with the parent PIN (or the account password
                    // before a PIN exists). Offline with no PIN there is
                    // nothing to check against — fall through to the stored
                    // token so a parent on a plane isn't locked out.
                    // rememberGrownUps (proof-gated opt-in) waives exactly
                    // this re-entry check — kid→grown-up switches still gate.
                    profile = nil
                    showProfilePicker = true
                    if parentPINIsSet {
                        pendingPINUser = restored
                    } else {
                        pendingAuthUser = restored
                    }
                } else {
                    api.accessToken = token
                    api.userID = restored.id
                }
            } else {
                // A profile with no token is a dead half-session — every call
                // would 401 forever. Drop back to the picker instead.
                profile = nil
            }
        }

        if profile == nil {
            showProfilePicker = true
            await refreshUsers()
            // The picker shows every profile's avatar: refresh the ones
            // this device holds tokens for.
            await syncAvatarFromServer()
        } else {
            // A cached Home is ready to show, so network sync continues
            // without holding launch behind its round trips. With no cached
            // Home (first launch, fresh install) launch waits for the first
            // sync as it always did, so start hooks and Home see real rows.
            let sync = Task { [weak self] in
                guard let self else { return }
                await self.refreshActiveUserRecord()
                await self.syncAvatarFromServer()
                await self.syncRowCurationFromServer()
                await self.refreshContent()
                await self.replayPendingDeepLink()
            }
            if homeRows.isEmpty {
                await sync.value
            }
        }
    }

    // MARK: - App lifecycle (scenePhase)

    /// How long a grown-up session survives in the background before re-entry
    /// demands the gate again. Short trips (a parent checking a text) stay
    /// seamless; a kid picking the device up later finds the profile locked.
    public static let grownUpBackgroundGraceSeconds: TimeInterval = 300

    private var backgroundedAt: Date?

    /// scenePhase left `.active`: the grown-up unlock window never survives
    /// leaving the app, and an active session starts its background clock.
    public func noteBackgrounded(now: Date = Date()) {
        lockSettings()
        // .inactive then .background both land here — keep the first stamp.
        if backgroundedAt == nil {
            backgroundedAt = now
        }
    }

    /// scenePhase returned to `.active`: a grown-up session that sat in the
    /// background past the grace window drops to the picker with the gate up.
    public func noteForegrounded(now: Date = Date()) {
        defer { backgroundedAt = nil }
        refreshUsersIfStale(now: now)
        // Same waiver as bootstrap: the opt-in covers RE-ENTRY of a session
        // that was already proved, on this device.
        guard !settings.rememberGrownUps else { return }
        guard let since = backgroundedAt,
              now.timeIntervalSince(since) > Self.grownUpBackgroundGraceSeconds,
              let current = profile, current.isGrownUp
        else { return }
        // No PIN and unreachable: re-proving is impossible (the password
        // needs the server) — keep the session rather than dead-end a parent.
        if !parentPINIsSet && offline { return }
        // Unmount the player too (matching handleAuthFailure): an aged-out
        // session must not keep playing audibly behind the picker/gate.
        playerTarget = nil
        showRentalStore = false
        storeParkedWalker = nil
        storeReturnRoute = nil
        sleepTimerMode = .off
        sleepTimerOption = .off
        api.accessToken = nil
        api.userID = nil
        profile = nil
        router.resetForNewSession()
        showProfilePicker = true
        if parentPINIsSet {
            pendingPINUser = current
        } else {
            pendingAuthUser = current
        }
    }

    // MARK: - Auth failure (401 mid-session)

    /// The server rejected our token (401) — e.g. the session was revoked
    /// from the dashboard. Close the player, drop the dead credentials
    /// (including the stored Keychain token — otherwise the PIN gate's
    /// stored-token entry would re-enter with the dead token forever), and
    /// land on the profile picker with the normal entry gates so the user
    /// re-proves: PIN/password for grown-ups, a plain tap (re-auth with
    /// empty password) for kids.
    public func handleAuthFailure() {
        guard let current = profile else { return }
        playerTarget = nil
        showRentalStore = false
        storeParkedWalker = nil
        storeReturnRoute = nil
        sleepTimerMode = .off
        sleepTimerOption = .off
        api.accessToken = nil
        api.userID = nil
        if let serverID = activeServerID {
            keychain.deleteToken(serverID: serverID, userID: current.id)
        }
        // Session hygiene, matching signOut: no curfew exemption outlives
        // the session a parent granted it in.
        curfewExemptionsUntil = [:]
        profile = nil
        // A link stashed for the dead session must not replay into whoever
        // signs in next.
        clearPendingDeepLink()
        // The grown-up unlock window must not survive the session it was
        // proved in.
        lockSettings()
        router.resetForNewSession()
        showProfilePicker = true
        if current.isGrownUp {
            if parentPINIsSet {
                pendingPINUser = current
            } else {
                pendingAuthUser = current
            }
        }
    }

    // MARK: - Connection resolution & failover

    /// Monotonic counter so a slow, stale probe can never overwrite the
    /// result of a newer one (e.g. wifi flaps during a resolve).
    private var resolveGeneration = 0

    /// Probes the active server's addresses concurrently (skipping LAN when
    /// `awaySimulation` is on), prefers the selected address, then LAN, then
    /// remote, and points the API at the winner. No winner → offline mode.
    public func resolveConnection() async {
        resolveGeneration += 1
        let generation = resolveGeneration
        guard let server = activeServer else {
            effectiveAddress = nil
            connectionStates = [:]
            api.baseURL = nil
            return
        }
        var states: [UUID: Bool] = [:]
        let candidates = server.addresses.filter { address in
            if awaySimulation && address.type == .lan {
                states[address.id] = false
                return false
            }
            return true
        }
        let prober = self.prober
        let timeout = probeTimeout
        // Each probe answers with the URL to actually use: the saved
        // address itself, or the IP literal a `.local` name pinned to (see
        // `ConnectionProber`). The record on screen stays the name.
        let endpoints = await withTaskGroup(of: (UUID, URL?).self) { group in
            for address in candidates {
                group.addTask {
                    (address.id, await prober.reachableEndpoint(for: address.url, timeout: timeout))
                }
            }
            var results: [UUID: URL?] = [:]
            for await (id, endpoint) in group { results[id] = endpoint }
            return results
        }
        states.merge(endpoints.mapValues { $0 != nil }) { _, new in new }

        // A newer resolve started while we were probing — let it win.
        guard generation == resolveGeneration else { return }
        connectionStates = states

        let selected = server.addresses.first { $0.id == server.activeAddressID }
        let resolved: ServerAddress?
        if let selected, states[selected.id] == true {
            resolved = selected
        } else {
            resolved = server.addresses.first { $0.type == .lan && states[$0.id] == true }
                ?? server.addresses.first { states[$0.id] == true }
        }
        effectiveAddress = resolved
        api.baseURL = resolved.flatMap { endpoints[$0.id] ?? nil } ?? resolved?.url
        if resolved == nil, networkAvailable {
            scheduleAutoRecovery()
        }
        if resolved != nil {
            // Offline → online with a live session: a shelf tap that arrived
            // while unreachable replays now (guards inside skip it whenever
            // a session/overlay isn't ready — the stash survives for later).
            await replayPendingDeepLink()
        }
    }

    /// The one verb behind every "try again": the offline banner, pull to
    /// refresh while offline, Settings' Check Again, the network coming
    /// back, and the app returning to the foreground. Re-probes every saved
    /// address (`resolveConnection`), and when one answers with a signed-in
    /// profile, refreshes content so the screen leaves downloads-only mode
    /// on its own. Overlapping calls are safe: `resolveConnection` lets the
    /// newest probe win and the flag clears when the last check ends.
    public func recheckConnection() async {
        connectionChecksInFlight += 1
        isCheckingConnection = true
        defer {
            connectionChecksInFlight -= 1
            if connectionChecksInFlight == 0 { isCheckingConnection = false }
        }
        await resolveConnection()
        if effectiveAddress != nil, profile != nil {
            await refreshContent()
        }
    }

    /// Pull to refresh. Online it refreshes content as before; offline it
    /// first asks whether the server is back — `refreshContent` alone only
    /// reloads the cache while `offline`, so a pull could never recover.
    public func refreshFromUser() async {
        if offline {
            await recheckConnection()
        } else {
            await refreshContent()
        }
    }

    // MARK: - Automatic connection recovery

    /// Backoff schedule for quiet reconnect attempts (seconds); the last
    /// value repeats until the server answers or the session goes away.
    private static let recoveryBackoff: [TimeInterval] = [2, 4, 8, 15, 30]
    private var recoveryTask: Task<Void, Never>?
    /// Whether the last online refresh actually heard from the server — the
    /// recovery loop keeps retrying until this flips back to true. Home screens
    /// read this to tell a true empty library from an unreachable server.
    public private(set) var lastRefreshServerAnswered = true

    /// The server stopped answering even though the OS says the network is
    /// fine (wifi flap, sleepy server). Instead of parking on a "Look again"
    /// button until someone taps it, quietly re-probe with backoff and snap
    /// back online — content refreshed — the moment an address answers.
    private func scheduleAutoRecovery() {
        guard recoveryTask == nil, activeServer != nil else { return }
        recoveryTask = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                let backoff = Self.recoveryBackoff[min(attempt, Self.recoveryBackoff.count - 1)]
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
                guard let self, !Task.isCancelled, self.activeServer != nil else { break }
                // No network at all: the RootView path monitor re-resolves
                // when it returns — just keep the loop alive quietly.
                guard self.networkAvailable else { continue }
                await self.resolveConnection()
                if self.effectiveAddress != nil {
                    await self.refreshContent()
                    if self.lastRefreshServerAnswered { break }
                }
            }
            self?.recoveryTask = nil
        }
    }

    private func cancelAutoRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    /// Convenience for the Settings dev toggle — flips and re-resolves.
    public func setAwaySimulation(_ on: Bool) async {
        awaySimulation = on
        await resolveConnection()
    }

    // MARK: - Server setup & connections

    public func discoverServers(timeout: TimeInterval = 4) async -> [DiscoveredServer] {
        await discovery.discover(timeout: timeout)
    }

    /// Verify a host, create/update its ServerRecord, make it active, and
    /// move on to the profile picker. Returns false (and sets `connectError`)
    /// when the host doesn't answer. Cancellation-aware: the setup screens
    /// run this in a Task they can cancel from a "Cancel" button — a
    /// cancelled connect returns false with NO error (the user changed their
    /// mind; that's not a failure). Cancellation is re-checked after EVERY
    /// suspension point: the server/address install is snapshot-and-rolled-
    /// back if a cancel lands mid-resolve, and the destructive session
    /// mutations (profile/token wipe, shelf clear, overlay flips) only run
    /// after the LAST await, so a cancelled connect never signs the live
    /// session out or raises the picker.
    @discardableResult
    public func connect(to url: URL) async -> Bool {
        connectError = nil
        do {
            let info = try await api.publicInfo(at: url, timeout: 6)
            guard !Task.isCancelled else { return false }
            let type = Self.addressType(for: url)
            let label = type == .lan ? "Local" : "Remote"
            let switchingServers = activeServerID != info.id

            // Build the updated record list off to the side first…
            var newServers = servers
            if let index = newServers.firstIndex(where: { $0.id == info.id }) {
                var server = newServers[index]
                if let existing = server.addresses.first(where: { $0.url == url }) {
                    server.activeAddressID = existing.id
                } else {
                    let address = ServerAddress(label: label, url: url, type: type)
                    server.addresses.append(address)
                    server.activeAddressID = address.id
                }
                if let name = info.serverName { server.name = name }
                newServers[index] = server
            } else {
                let address = ServerAddress(label: label, url: url, type: type)
                newServers.append(ServerRecord(
                    id: info.id,
                    name: info.serverName ?? url.host ?? "Jellyfin",
                    addresses: [address],
                    activeAddressID: address.id
                ))
            }

            // …then install it (resolveConnection probes the ACTIVE server,
            // so the install must land before the resolve), snapshotting the
            // pre-connect state so a mid-resolve cancel can roll back.
            let snapshot = (servers: servers, activeServerID: activeServerID, users: users)
            func rollBack() {
                servers = snapshot.servers
                activeServerID = snapshot.activeServerID
                users = snapshot.users
                // Re-point the connection at the (restored) active server in
                // a fresh task — this one is cancelled and its awaits would
                // die immediately.
                Task { [weak self] in await self?.resolveConnection() }
            }
            servers = newServers
            activeServerID = info.id

            await resolveConnection()
            guard !Task.isCancelled else {
                rollBack()
                return false
            }
            await refreshUsers()
            guard !Task.isCancelled else {
                rollBack()
                return false
            }

            // Past the last suspension point — the destructive mutations are
            // now safe from cancellation tearing them in half.
            if switchingServers {
                // Switching servers invalidates the old session.
                profile = nil
                api.accessToken = nil
                api.userID = nil
                lockSettings()
                // Never leave the old server's titles on the shared shelf
                // (or the iOS widget).
                clearTopShelf()
                // Nor in device search (the new server reindexes on its
                // first refresh). Cancel any in-flight reindex first — a
                // task fetched under the old server must not land its
                // entries after the delete.
                spotlightIndexTask?.cancel()
                if let oldServerID = snapshot.activeServerID {
                    spotlight?.deleteAll(
                        serverDomain: SpotlightIndexPlan.serverDomain(serverID: oldServerID)
                    )
                }
                lastSpotlightIndex = nil
                themeSongURLCache = [:]
                // A link stashed under the old server/profile must never
                // replay into the new one.
                pendingDeepLink = nil
            }
            showServerSetup = false
            showProfilePicker = true
            return true
        } catch {
            // A user-cancelled attempt is not a failure — no error banner.
            if !Task.isCancelled && !(error is CancellationError) {
                connectError = "Couldn't reach that address. Check it and try again."
            }
            return false
        }
    }

    public func addConnection(label: String, url: URL) async {
        guard let index = servers.firstIndex(where: { $0.id == activeServerID }) else { return }
        let type = Self.addressType(for: url)
        let name = label.isEmpty ? (type == .lan ? "Local" : "Remote") : label
        servers[index].addresses.append(ServerAddress(label: name, url: url, type: type))
        await resolveConnection()
    }

    public func removeConnection(addressID: UUID) async {
        guard let index = servers.firstIndex(where: { $0.id == activeServerID }) else { return }
        servers[index].addresses.removeAll { $0.id == addressID }
        if servers[index].activeAddressID == addressID {
            servers[index].activeAddressID = servers[index].addresses.first?.id
        }
        await resolveConnection()
    }

    public func selectConnection(addressID: UUID) async {
        // A different address can be a different server (LAN vs remote is the
        // same box, but the record allows otherwise) — and a re-probe is
        // exactly when a stale answer would be least welcome.
        invalidateContentCaches()
        guard let index = servers.firstIndex(where: { $0.id == activeServerID }),
              servers[index].addresses.contains(where: { $0.id == addressID })
        else { return }
        servers[index].activeAddressID = addressID
        await resolveConnection()
    }

    /// "Add another server" — reopens ServerSetup as an overlay.
    public func beginAddServer() {
        showServerSetup = true
    }

    /// Clears this server's tokens and returns to setup/picker.
    public func signOut() {
        cancelAutoRecovery()
        // Nothing cached survives leaving a server: the ids mean nothing on
        // the next one, and the next person to sign in may be a different
        // profile entirely.
        invalidateContentCaches()
        if let serverID = activeServerID {
            keychain.deleteTokens(serverID: serverID)
            // Viewing ledgers are parent-valuable, so they survive profile
            // switches and server switches; only a FULL sign-out from a
            // server — the parent dismantling this setup — deletes that
            // server's ledgers.
            persistence.removeAll(keyPrefix: "\(PersistenceKeys.viewingLedgerPrefix)\(serverID)|")
            // De-index device search: a signed-out server's titles must not
            // linger in Spotlight (all profiles — hierarchical domain). An
            // in-flight reindex is cancelled FIRST so it can't finish after
            // the delete and re-populate the index.
            spotlightIndexTask?.cancel()
            spotlight?.deleteAll(serverDomain: SpotlightIndexPlan.serverDomain(serverID: serverID))
            lastSpotlightIndex = nil
        }
        themeSongURLCache = [:]
        // Session hygiene: parent-granted curfew exemptions die with the
        // session they were granted in.
        curfewExemptionsUntil = [:]
        api.accessToken = nil
        api.userID = nil
        profile = nil
        pendingAuthUser = nil
        pendingPINUser = nil
        pendingKidGateUser = nil
        parentProofRequest = nil
        pinResetPending = false
        showPINSetup = false
        showRentalStore = false
        storeParkedWalker = nil
        storeReturnRoute = nil
        clearPendingDeepLink()
        lockSettings()
        homeRows = []
        // Session-scoped watched flips die with the session (the next
        // profile must start from its own server truth).
        playedOverrides = [:]
        surprisePool = nil
        router.resetForNewSession()
        // The Home-Screen previews outlive the session (separate process) —
        // never leave the signed-out server's titles on the shared shelf
        // (or the iOS widget).
        clearTopShelf()
        if activeServer == nil {
            showServerSetup = true
        } else {
            showProfilePicker = true
        }
    }

    // MARK: - Profiles & auth

    /// What a cached account that is not on the server's public list turned
    /// out to be.
    enum CachedUserStanding: Equatable {
        case exists(JellyfinUser)
        case gone
        case unknown
    }

    /// Reconciles the family picker with the server. A cached account missing
    /// from `/Users/Public` is either HIDDEN (real, just not listed — servers
    /// that hide users depend on the cache) or DELETED; the list alone cannot
    /// say which. A session that may list everyone gets the authoritative
    /// answer; otherwise each such account is asked with its own stored
    /// token, and a refusal means it is gone. Offline or on any other error
    /// the cache is kept — the picker still works with no network.
    public func refreshUsers() async {
        let publicUsers: [JellyfinUser]
        do {
            publicUsers = try await api.publicUsers()
        } catch {
            return
        }
        lastUsersSync = Date()

        // A signed-in grown-up can list every account, hidden ones included.
        if profile != nil, let everyone = try? await api.allUsers(), !everyone.isEmpty {
            dropTokens(of: users.filter { cached in !everyone.contains { $0.id == cached.id } })
            users = everyone
            return
        }

        var merged = publicUsers
        var departed: [JellyfinUser] = []
        for cached in users where !merged.contains(where: { $0.id == cached.id }) {
            switch await standing(of: cached, publicListEmpty: publicUsers.isEmpty) {
            case .exists(let fresh): merged.append(fresh)
            case .gone: departed.append(cached)
            case .unknown: merged.append(cached)
            }
        }
        dropTokens(of: departed)
        users = merged
    }

    /// Whether a cached account still exists, judged by its own stored token.
    ///
    /// Without a token there is no way to ask. What that means depends on the
    /// server: one that LISTS its users publicly is the truth for every
    /// account that never signed in here (the common stale profile — seen on
    /// the list, never entered, then deleted), so an unlisted account is gone.
    /// One that hides everyone (`publicListEmpty`) leaves the cache as the only
    /// source of accounts, so what cannot be checked is kept.
    private func standing(of cached: JellyfinUser, publicListEmpty: Bool) async -> CachedUserStanding {
        guard let serverID = activeServerID else { return .unknown }
        guard let token = keychain.token(serverID: serverID, userID: cached.id) else {
            return publicListEmpty ? .unknown : .gone
        }
        do {
            return .exists(try await api.user(forToken: token))
        } catch let error as JellyfinError {
            if case .http(let code) = error, [401, 403, 404].contains(code) { return .gone }
            return .unknown
        } catch {
            return .unknown
        }
    }

    private func dropTokens(of removed: [JellyfinUser]) {
        guard let serverID = activeServerID else { return }
        for user in removed {
            keychain.deleteToken(serverID: serverID, userID: user.id)
        }
    }

    /// Re-syncs the family list when the app comes back after a while, so a
    /// profile deleted on the server stops showing without a relaunch.
    private func refreshUsersIfStale(now: Date = Date()) {
        guard activeServer != nil,
              now.timeIntervalSince(lastUsersSync) > Self.usersSyncIntervalSeconds
        else { return }
        Task { await refreshUsers() }
    }

    private static let usersSyncIntervalSeconds: TimeInterval = 10 * 60
    private var lastUsersSync = Date.distantPast

    /// A fresh server record for one user (an auth result) replaces the
    /// cached entry. On servers that hide users (`/Users/Public` returns
    /// `[]`) the cache is the picker's only source — without this, a
    /// server-side change like removing a kid's password never reaches
    /// `isGrownUp`, and the profile stays PIN-gated forever.
    private func rememberUser(_ user: JellyfinUser) {
        if let index = users.firstIndex(where: { $0.id == user.id }) {
            users[index] = user
        } else {
            users.append(user)
        }
    }

    /// Sessions entered with a stored token (the PIN gate, silent restore)
    /// never re-authenticate, so `rememberUser` alone would leave their
    /// cached record stale forever. GET /Users/Me is the refresh those
    /// paths get — it also corrects the live `profile` (and with it the
    /// kid/grown-up presentation) when the record changed server-side.
    /// Best-effort: offline keeps the cached record.
    private func refreshActiveUserRecord() async {
        guard let fresh = try? await api.currentUser() else { return }
        rememberUser(fresh)
        if profile?.id == fresh.id, profile != fresh {
            profile = fresh
        }
    }

    /// Kid (password-less) users enter immediately, with an offline fallback
    /// to a stored token; a kid a grown-up opted to lock asks for the math
    /// gate first (`pendingKidGateUser`). Grown-up profiles are locked by
    /// default: entering one re-proves with the parent PIN (or the account
    /// password before a PIN exists) — never a silent stored-token reuse
    /// while the server is reachable. The one exception: offline with no PIN
    /// the password can't be checked against anything, so the stored token
    /// gets a parent on a plane into their profile instead of a dead wall.
    public func selectProfile(_ user: JellyfinUser) async {
        authError = nil
        pendingKidGateUser = nil
        if user.id == profile?.id {
            // Re-tapping the active profile just goes back to where the kid
            // was — instant, works offline, keeps their place.
            showProfilePicker = false
            return
        }
        if user.isGrownUp {
            if parentPINIsSet {
                pendingPINUser = user
            } else if offline,
                      let serverID = activeServerID,
                      keychain.token(serverID: serverID, userID: user.id) != nil {
                // Offline + no PIN: nothing to verify against, but an active
                // kid must still prove they're a grown-up — the math gate,
                // same as an opt-in-locked kid. Grown-up → grown-up keeps the
                // direct entry, and so does a picker with no active profile
                // (cold launch on a plane; AppStoreTests pins that).
                // (Gate on identity, never on presentation:
                // `settingsAccessGranted` keys off the profile.)
                if profile == nil || settingsAccessGranted {
                    await selectProfileWithStoredToken(user)
                } else {
                    pendingKidGateUser = user
                }
            } else {
                pendingAuthUser = user
            }
            return
        }
        // Opt-in-locked kid: the grown-up check gates entry unless a parent
        // already proved themselves (grown-up profile active or the gate
        // window open). tvOS and iOS pickers share this one decision.
        if requiresAuthToEnter(user) && !settingsAccessGranted {
            pendingKidGateUser = user
            return
        }
        await authenticate(user: user, password: "", allowOfflineFallback: true)
    }

    public func cancelKidGate() {
        pendingKidGateUser = nil
        authError = nil
    }

    public func submitPassword(_ password: String) async {
        guard let user = pendingAuthUser else { return }
        await authenticate(user: user, password: password, allowOfflineFallback: false)
    }

    /// Manual sign-in for servers that hide every user from the login screen
    /// (`/Users/Public` returns `[]`). Once signed in, fetch the full user
    /// list if this account may list users, so the family picker works from
    /// then on (and offline, via the cached list).
    public func signIn(username: String, password: String) async {
        authError = nil
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            authError = "Type the username."
            return
        }
        do {
            let result = try await api.authenticate(username: name, password: password)
            if let serverID = activeServerID {
                keychain.setToken(result.accessToken, serverID: serverID, userID: result.user.id)
            }
            enterSession(user: result.user, token: result.accessToken)
            // Remember this account so the picker offers it next time.
            if let all = try? await api.allUsers(), !all.isEmpty {
                users = all
            } else {
                rememberUser(result.user)
            }
            await refreshContent()
            await replayPendingDeepLink()
        } catch {
            authError = "Couldn't sign in. Check the name and password."
        }
    }

    /// Gate-passed entry (the PIN gate on any platform; the math gate for
    /// opt-in-locked kid profiles on tvOS): a token stored by a previous
    /// sign-in enters directly. Returns false when this user has never signed
    /// in on this device, in which case the caller falls back to asking for
    /// the password once.
    @discardableResult
    public func selectProfileWithStoredToken(_ user: JellyfinUser) async -> Bool {
        guard let serverID = activeServerID,
              let token = keychain.token(serverID: serverID, userID: user.id)
        else { return false }
        authError = nil
        enterSession(user: user, token: token)
        await refreshActiveUserRecord()
        await refreshContent()
        await replayPendingDeepLink()
        return true
    }

    public func cancelPasswordGate() {
        pendingAuthUser = nil
        // Abandoning the password gate abandons a pending "Forgot PIN?"
        // reset too — the stored PIN stays exactly as it was.
        pinResetPending = false
        authError = nil
    }

    // MARK: - Quick Connect (code sign-in)

    /// Where a Quick Connect attempt stands. `waitingForApproval` is the
    /// long middle: the big code is on screen and we poll until another
    /// signed-in Jellyfin client approves it (or it times out).
    public enum QuickConnectPhase: Equatable {
        case idle
        case starting
        case waitingForApproval(code: String)
        case failed(message: String)
    }

    @Published public private(set) var quickConnectPhase: QuickConnectPhase = .idle

    /// Whether the active server has Quick Connect enabled. nil until
    /// checked; false hides the option everywhere (per-server switch).
    @Published public private(set) var quickConnectAvailable: Bool?

    /// Poll cadence + attempt lifetime. Vars (not lets) as test seams —
    /// unit tests shrink them so the poll loop runs in milliseconds.
    var quickConnectPollInterval: TimeInterval = 2.5
    var quickConnectTimeout: TimeInterval = 300

    private var quickConnectTask: Task<Void, Never>?

    /// Monotonic attempt token. Cancel/restart is racy without it: a
    /// cancelled task's continuations still resume LATER on the main actor,
    /// after a new attempt may have started — the stale unwind must not
    /// stomp the new attempt's phase, nil the NEW task handle, or (worst)
    /// complete a sign-in with no Quick Connect UI on screen. Every
    /// externally visible effect of `runQuickConnect` is gated on the
    /// captured generation still being current.
    private var quickConnectGeneration = 0

    /// Consecutive poll errors a single attempt shrugs off before failing —
    /// one flaky Wi-Fi blip must not burn the code (a 404 still means the
    /// code expired server-side and fails immediately).
    static let quickConnectTransientErrorTolerance = 3

    /// Refreshes `quickConnectAvailable` from GET /QuickConnect/Enabled.
    /// Any failure (old server without the endpoint, unreachable) reads as
    /// "not available" — the option simply doesn't show.
    public func refreshQuickConnectAvailability() async {
        guard !offline else {
            quickConnectAvailable = false
            return
        }
        quickConnectAvailable = (try? await api.quickConnectEnabled()) ?? false
    }

    /// Starts an attempt: initiate → publish the code → poll until approved,
    /// then exchange the secret for a session. A successful sign-in routes
    /// through the SAME `enterSession` path as every other auth (kid-safety:
    /// a Quick Connect grown-up gets the identical PIN-setup offer and
    /// session bookkeeping — never a side door).
    public func beginQuickConnect() {
        guard quickConnectTask == nil else { return }
        quickConnectGeneration += 1
        let generation = quickConnectGeneration
        quickConnectPhase = .starting
        quickConnectTask = Task { [weak self] in
            await self?.runQuickConnect(generation: generation)
            // Only the CURRENT attempt may release the handle — a stale
            // task unwinding here must not nil a newer attempt's task
            // (which would leave that attempt uncancellable).
            guard let self, self.quickConnectGeneration == generation else { return }
            self.quickConnectTask = nil
        }
    }

    /// Cancels an in-flight attempt (the overlay's Cancel / Back). Bumps the
    /// generation so the cancelled task's late continuations become inert.
    public func cancelQuickConnect() {
        quickConnectGeneration += 1
        quickConnectTask?.cancel()
        quickConnectTask = nil
        quickConnectPhase = .idle
    }

    private func runQuickConnect(generation: Int) async {
        let copy = AppCopy(mode: uiMode)
        /// Phase writes only land while this attempt is still the current
        /// one — a cancelled attempt resuming late must not stomp a newer
        /// attempt's UI state.
        func publish(_ phase: QuickConnectPhase) {
            guard generation == quickConnectGeneration else { return }
            quickConnectPhase = phase
        }
        func stale() -> Bool {
            Task.isCancelled || generation != quickConnectGeneration
        }
        do {
            let attempt = try await api.quickConnectInitiate()
            guard !stale() else { return }
            publish(.waitingForApproval(code: attempt.code))
            Announce.post(copy.quickConnectCodeReady(attempt.code))

            let deadline = Date().addingTimeInterval(quickConnectTimeout)
            var transientErrors = 0
            while Date() < deadline {
                try await Task.sleep(
                    nanoseconds: UInt64(max(0.001, quickConnectPollInterval) * 1_000_000_000)
                )
                guard !stale() else { return }
                let state: QuickConnectResult
                do {
                    state = try await api.quickConnectState(secret: attempt.secret)
                    transientErrors = 0
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // 404 = the code expired server-side; that one is
                    // definitive. Anything else (a Wi-Fi blip, a server
                    // hiccup) gets a few retries before the attempt fails.
                    if case JellyfinError.http(404) = error { throw error }
                    transientErrors += 1
                    guard transientErrors <= Self.quickConnectTransientErrorTolerance else {
                        throw error
                    }
                    continue
                }
                guard !stale() else { return }
                if state.authenticated {
                    let result = try await api.authenticateWithQuickConnect(secret: attempt.secret)
                    // A cancelled/superseded attempt must NEVER enter a
                    // session — that would be a silent parent sign-in with
                    // no Quick Connect UI on screen.
                    guard !stale() else { return }
                    publish(.idle)
                    await completeQuickConnectSignIn(result)
                    return
                }
            }
            publish(.failed(message: copy.quickConnectTimedOut))
        } catch is CancellationError {
            publish(.idle)
        } catch {
            guard !stale() else {
                publish(.idle)
                return
            }
            // A 404 mid-poll means the code expired server-side — same
            // user-facing story as our own timeout.
            if case JellyfinError.http(404) = error {
                publish(.failed(message: copy.quickConnectTimedOut))
            } else {
                publish(.failed(message: copy.quickConnectFailed))
            }
        }
    }

    /// Mirrors `signIn`'s post-auth bookkeeping: store the token, enter the
    /// session (PIN-setup offer et al. included), remember the account for
    /// the picker, refresh, and replay any stashed deep link.
    private func completeQuickConnectSignIn(_ result: AuthenticationResult) async {
        authError = nil
        if let serverID = activeServerID {
            keychain.setToken(result.accessToken, serverID: serverID, userID: result.user.id)
        }
        enterSession(user: result.user, token: result.accessToken)
        if let all = try? await api.allUsers(), !all.isEmpty {
            users = all
        } else {
            rememberUser(result.user)
        }
        await refreshContent()
        await replayPendingDeepLink()
    }

    // MARK: - Parent PIN

    /// The PIN is the real auth boundary for grown-up profile entry (the
    /// math gate stays a kid-friendly speed bump for Settings). Stored in the
    /// Keychain per server as a salted SHA-256 hash, in the blob namespace so
    /// `deleteTokens` (sign out) never wipes it — signing back into the same
    /// server keeps the PIN. Verification is purely local (a Keychain read +
    /// hash compare), so the PIN keeps working with no network at all.

    public static let parentPINLength = 4

    private func parentPINKey(serverID: String) -> String { "parentPIN|\(serverID)" }
    private func pinSetupDeclinedKey(serverID: String) -> String { "pinSetupDeclined|\(serverID)" }

    /// Salted-hash envelope for the stored PIN.
    private struct StoredPIN: Codable {
        var salt: Data
        var hash: Data
    }

    private static func hashPIN(_ pin: String, salt: Data) -> Data {
        Data(SHA256.hash(data: salt + Data(pin.utf8)))
    }

    private static func encodePIN(_ pin: String) -> Data? {
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
        return try? JSONEncoder().encode(StoredPIN(salt: salt, hash: hashPIN(pin, salt: salt)))
    }

    public var parentPINIsSet: Bool {
        guard let serverID = activeServerID else { return false }
        return keychain.data(key: parentPINKey(serverID: serverID)) != nil
    }

    /// Stores (or replaces) the PIN. Returns false — leaving any existing
    /// PIN untouched — when there is no active server or the value isn't
    /// exactly four digits.
    @discardableResult
    public func setParentPIN(_ pin: String) -> Bool {
        guard let serverID = activeServerID,
              pin.count == Self.parentPINLength,
              pin.allSatisfy(\.isNumber),
              let encoded = Self.encodePIN(pin)
        else { return false }
        keychain.setData(encoded, key: parentPINKey(serverID: serverID))
        return true
    }

    public func clearParentPIN() {
        guard let serverID = activeServerID else { return }
        keychain.removeData(key: parentPINKey(serverID: serverID))
    }

    /// Checks a PIN guess against the salted hash (a pre-hashing plaintext
    /// blob is re-stored hashed the first time it's seen). Shares the math
    /// gate's 3-strike lockout so a patient kid can't brute-force either
    /// gate by mashing guesses.
    @discardableResult
    public func verifyParentPIN(_ pin: String) -> Bool {
        guard gateLockoutRemaining == 0 else { return false }
        guard let serverID = activeServerID,
              let data = keychain.data(key: parentPINKey(serverID: serverID))
        else { return false }
        let matches: Bool
        if let stored = try? JSONDecoder().decode(StoredPIN.self, from: data) {
            matches = Self.hashPIN(pin, salt: stored.salt) == stored.hash
        } else if let plain = String(data: data, encoding: .utf8),
                  plain.count == Self.parentPINLength,
                  plain.allSatisfy(\.isNumber) {
            // Migration: hash the early plaintext blob in place.
            setParentPIN(plain)
            matches = pin == plain
        } else {
            // Unreadable blob: neither a match nor a strike.
            return false
        }
        if matches {
            resetGateFailures()
            return true
        }
        registerGateFailure()
        return false
    }

    /// PIN-gate submission for `pendingPINUser`: verifies, then enters with
    /// the stored token — or falls back to a one-time password prompt when
    /// this user has never signed in on this device.
    @discardableResult
    public func submitPIN(_ pin: String) async -> Bool {
        guard pendingPINUser != nil, verifyParentPIN(pin) else { return false }
        await confirmPINEntry()
        return true
    }

    /// The entry half of `submitPIN` (the PIN pad verifies synchronously for
    /// its shake feedback, then re-submits through `submitPIN`).
    private func confirmPINEntry() async {
        guard let user = pendingPINUser else { return }
        pendingPINUser = nil
        if !(await selectProfileWithStoredToken(user)) {
            pendingAuthUser = user
        }
    }

    public func cancelPINGate() {
        pendingPINUser = nil
        authError = nil
    }

    /// True while "Forgot PIN?" waits on a successful password sign-in. The
    /// stored PIN stays intact until the password proves a real parent —
    /// only then is it cleared and setup re-offered (see `enterSession`).
    private var pinResetPending = false

    /// "Forgot PIN?" — the account password becomes the fallback: the
    /// pending user moves to the password gate with the PIN LEFT IN PLACE.
    /// A successful password sign-in then clears the PIN and re-offers
    /// setup; cancelling (or failing) the password gate changes nothing.
    public func forgotParentPIN() {
        guard let user = pendingPINUser else { return }
        pinResetPending = true
        pendingPINUser = nil
        pendingAuthUser = user
    }

    /// Completes the setup modal. Returns false — keeping the modal up —
    /// when the PIN couldn't be stored.
    @discardableResult
    public func completePINSetup(_ pin: String) -> Bool {
        guard setParentPIN(pin) else { return false }
        if let serverID = activeServerID {
            keychain.removeData(key: pinSetupDeclinedKey(serverID: serverID))
        }
        showPINSetup = false
        // The overlay that was deferring a stashed deep link is gone.
        Task { [weak self] in await self?.replayPendingDeepLink() }
        return true
    }

    public func dismissPINSetup() {
        showPINSetup = false
        // The overlay that was deferring a stashed deep link is gone.
        Task { [weak self] in await self?.replayPendingDeepLink() }
        // "Not now" sticks across sessions — the offer isn't re-raised on
        // every sign-in. The Parent PIN row in settings is the way back in.
        if let serverID = activeServerID {
            keychain.setData(Data([1]), key: pinSetupDeclinedKey(serverID: serverID))
        }
    }

    private var pinSetupDeclined: Bool {
        guard let serverID = activeServerID else { return false }
        return keychain.data(key: pinSetupDeclinedKey(serverID: serverID)) != nil
    }

    /// The settings "Parent PIN" row: opens the create/change modal (callers
    /// route through `requestParentProof` first).
    public func beginPINSetup() {
        showPINSetup = true
    }

    private func authenticate(user: JellyfinUser, password: String, allowOfflineFallback: Bool) async {
        authError = nil
        do {
            let result = try await api.authenticate(username: user.name, password: password)
            if let serverID = activeServerID {
                keychain.setToken(result.accessToken, serverID: serverID, userID: result.user.id)
            }
            rememberUser(result.user)
            enterSession(user: result.user, token: result.accessToken)
            await refreshContent()
            await replayPendingDeepLink()
        } catch {
            // The server ANSWERED and said no: this account opened without a
            // password before and now needs one (someone set one). That is a
            // change to say out loud, not to paper over with a stored sign-in
            // or a generic error — ask for the password, like any account that
            // has one. Only for the silent empty-password entry; a wrong typed
            // password is just wrong.
            if password.isEmpty, case .http(let code)? = error as? JellyfinError, code == 401 || code == 403 {
                pendingAuthUser = user
                authError = "\(user.name)'s account has a password now. Type it to continue."
                return
            }
            // Offline fallback for kid profiles: reuse a stored token so the
            // downloads area still works with no network at all.
            if allowOfflineFallback,
               let serverID = activeServerID,
               let token = keychain.token(serverID: serverID, userID: user.id) {
                enterSession(user: user, token: token)
                await refreshContent()
                // Same replay contract as every other session entry path —
                // still offline it defers (the guard keeps the stash), and
                // the reconnect hook picks it up when the server returns.
                await replayPendingDeepLink()
            } else {
                authError = "Couldn't sign in. Try again."
            }
        }
    }

    private func enterSession(user: JellyfinUser, token: String) {
        api.accessToken = token
        api.userID = user.id
        profile = user
        loadUserState()
        pendingAuthUser = nil
        pendingPINUser = nil
        pendingKidGateUser = nil
        parentProofRequest = nil
        showProfilePicker = false
        // The rental store is session-scoped like the player: the incoming
        // profile must not land inside the previous profile's store.
        showRentalStore = false
        storeParkedWalker = nil
        storeReturnRoute = nil
        lockSettings()
        router.resetForNewSession()
        // Profile switch: drop the previous profile's Home-Screen previews
        // before this profile's refresh writes its own (kid-safe) snapshot.
        clearTopShelf()
        // Same fail-closed rule for device search: an in-flight reindex for
        // the OLD profile must not land after the switch, and the old
        // profile's entries are deleted EAGERLY — the new profile's first
        // refresh rebuilds its own view, and until then Spotlight holds
        // nothing rather than someone else's titles.
        spotlightIndexTask?.cancel()
        if let serverID = activeServerID {
            spotlight?.deleteAll(serverDomain: SpotlightIndexPlan.serverDomain(serverID: serverID))
        }
        lastSpotlightIndex = nil
        // Theme-song lookups are session-scoped (per-profile visibility of
        // theme media can differ) — never reuse across a switch.
        themeSongURLCache = [:]
        if user.isGrownUp {
            if pinResetPending {
                // "Forgot PIN?" resolved by a real password sign-in: only
                // now is the old PIN destroyed, and setup offered fresh.
                clearParentPIN()
                showPINSetup = true
            } else if !parentPINIsSet && !pinSetupDeclined {
                // A grown-up who just proved themselves with a password on a
                // device with no parent PIN yet is offered to create one.
                showPINSetup = true
            }
        }
        pinResetPending = false
        // A watch-tick baseline from the previous session must never leak
        // a delta into the incoming profile's ledger.
        lastWatchTick = nil
        // Pull this user's server-stored avatar + row curation so they
        // follow them here.
        Task { [weak self] in
            await self?.syncAvatarFromServer()
            await self?.syncRowCurationFromServer()
        }
    }

    // MARK: - Content

    /// Rebuilds the Home rows. Online: Keep Watching + one row per library +
    /// curated tag rows, persisted as the offline cache. Offline: the cached
    /// rows filtered to completed downloads.
    public func refreshContent() async {
        let owner = userKey(PersistenceKeys.homeRows)
        if contentRefreshOwner == owner, let running = contentRefreshTask {
            // The run in flight may have fetched before whatever prompted
            // this call (a watched flip, a curation edit, the network coming
            // back). Ask it for one more pass and wait for that final pass.
            contentRefreshRerunRequested = true
            await running.value
            return
        }
        contentRefreshTask?.cancel()
        contentRefreshID &+= 1
        let id = contentRefreshID
        contentRefreshRerunRequested = false
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                if self.contentRefreshID == id { self.contentRefreshRerunRequested = false }
                await self.performContentRefresh(owner: owner)
            } while self.contentRefreshID == id && self.contentRefreshRerunRequested && !Task.isCancelled
            // Cleared in the same main-actor turn the loop ends, so a later
            // caller starts a fresh run instead of joining a finished one.
            if self.contentRefreshID == id {
                self.contentRefreshTask = nil
                self.contentRefreshOwner = nil
            }
        }
        contentRefreshOwner = owner
        contentRefreshTask = task
        await task.value
    }

    private func performContentRefresh(owner: String) async {
        // Every await below is a chance for the profile (or server) to
        // switch. Rows fetched for one profile must never publish into, or
        // persist under, another profile's Home, so each publish
        // re-checks the owner this pass started for. `refreshContent`
        // also cancels a superseded run, so a cancelled task stops here too.
        func stillOwner() -> Bool {
            !Task.isCancelled && owner == userKey(PersistenceKeys.homeRows)
        }

        guard stillOwner() else { return }
        guard !offline else {
            let cached: [HomeRow] = await persistence.loadAsync(owner) ?? homeRows
            guard stillOwner() else { return }
            homeRows = offlineFiltered(cached)
            return
        }

        await flushPendingProgressSync()

        // Track whether the server actually answered anything: when wifi is
        // up but the server is dead, every call fails and we must fall back
        // to the offline cache instead of persisting empty rows over it.
        var serverAnswered = false

        // CONCURRENT, in two phases. Every one of these used to be its own
        // `await` in a straight line, and on a real library that is what
        // "Home loads a row at a time" actually was: measured against
        // my server, the six library rows alone cost 2.80s serially and 0.37s
        // together. Nothing about WHAT is fetched changes here, only how long
        // the screen waits for it.
        //
        // The first phase is everything that depends on nothing. The second is the
        // content rows, which cannot start until `views` and `libraryFilters`
        // are in — `HomeRowPlanner.contentRowPlan` reads both.
        //
        // Ordering is preserved by ASSEMBLY, not by arrival: each result is
        // awaited and appended in a fixed sequence, so Keep Watching still
        // precedes Next Up and a slow library cannot reshuffle the screen.
        async let viewsFetch = try? api.views()
        async let filtersFetch = try? api.filters()
        async let resumeFetch = try? api.resumeItems()
        async let nextUpFetch = try? api.nextUp(seriesID: nil)
        async let latestFetch = try? api.latestItems(limit: Self.recentlyAddedRowLimit)
        // Server favorites: hearts set in other clients or on an
        // earlier install. A server answer older than a local toggle must
        // not undo it, so the merge is told when this fetch started.
        let favoritesFetchStartedAt = Date()
        async let serverFavoritesFetch = try? api.items(Self.serverFavoritesQuery)

        let fetchedViews = await viewsFetch
        let fetchedFilters = await filtersFetch
        let fetchedResume = await resumeFetch
        guard stillOwner() else { return }

        if let fetchedViews {
            views = fetchedViews
            serverAnswered = true
        }

        if let fetchedFilters {
            libraryFilters = fetchedFilters
            serverAnswered = true
        }

        var rows: [HomeRow] = []

        let serverResume = fetchedResume.map { items -> [MediaItem] in
            serverAnswered = true
            return items
        } ?? []
        // Fold the server's positions into local resume state (newer wins)
        // so Keep Watching ordering and Resume labels are cross-device.
        mergeServerResume(serverResume)
        let keepWatching = buildKeepWatching(serverResume: serverResume)
        if !keepWatching.isEmpty {
            rows.append(HomeRow(title: "Keep Watching", kind: .keepWatching, items: keepWatching))
        }

        // Persisted row titles come from the same copy source the screens
        // display with — never a second hardcoded string.
        let copy = AppCopy(mode: uiMode)

        // Next Up: fresh next episodes for in-progress series. Second, after
        // Keep Watching (mid-episode resumes win) and de-duped against it.
        if let nextUpItems = await nextUpFetch {
            guard stillOwner() else { return }
            serverAnswered = true
            let deduped = Self.dedupedNextUp(
                nextUpItems,
                keepWatchingIDs: Set(keepWatching.map(\.id))
            )
            if !deduped.isEmpty {
                rows.append(HomeRow(title: copy.nextUpRow, kind: .nextUp, items: deduped))
            }
        }

        // My favorites: the server's hearts merged into the local set
        // first. The dtos the favorites query returned are reused for the
        // row; only hearts the server doesn't have yet (set offline, a write
        // still in flight) cost a second, by-id request. An empty merged set
        // means no row.
        let serverFavorites = await serverFavoritesFetch
        guard stillOwner() else { return }
        if let serverFavorites {
            serverAnswered = true
            applyServerFavorites(Set(serverFavorites.map(\.id)), fetchStartedAt: favoritesFetchStartedAt)
        }
        if !favorites.isEmpty {
            let known = (serverFavorites ?? []).filter { favorites.contains($0.id) }
            let missing = favorites.subtracting(known.map(\.id))
            let extra = missing.isEmpty ? [] : ((try? await fetchFavoriteItems(ids: missing)) ?? [])
            guard stillOwner() else { return }
            let favorited = Self.favoritesRowItems(in: known + extra, favoriteIDs: favorites)
            if !favorited.isEmpty {
                rows.append(HomeRow(title: copy.favoritesRow, kind: .favorites, items: favorited))
            }
        }

        // Recently Added: the server's latest additions (both kid and
        // grown-up Homes get it; rating limits apply at render through
        // `visibleItems`, like every row). Failure-isolated: a throwing
        // Latest endpoint just drops the row.
        //
        // Placed with the activity rows — after Keep Watching, Next Up and
        // Favorites, BEFORE every library and genre row — so a new arrival is
        // one swipe from the top instead of below six libraries and five
        // genres. The fork heroes pick by row KIND, not position. The
        // shipping app's `heroPick` takes the first non-activity row, which
        // is now this one. `latestFetch`
        // has been in flight since the first phase, so this adds no round trip.
        if let latest = await latestFetch {
            guard stillOwner() else { return }
            serverAnswered = true
            if !latest.isEmpty {
                rows.append(HomeRow(title: copy.recentlyAddedRow, kind: .recentlyAdded, items: latest))
            }
        }

        // Progressive first paint. A Home with nothing to show yet gets the
        // activity rows the moment they are assembled, so its structure and
        // the first shelf's art stop waiting on every library and genre
        // query below (measured on my server: phase 1 lands ~0.13 s
        // after the refresh starts, the content group 0.18–0.40 s). A Home
        // that already has rows keeps them until the full set replaces
        // them in one go — a partial publish there would drop its library
        // rows for a beat on every refresh. Nothing is persisted here: the
        // offline cache only ever holds a complete set.
        //
        // Unrated episodes in Keep Watching / Next Up / Favorites are judged
        // by their series' rating for kids; learn any missing ones
        // first so the rows don't paint with those episodes hidden. One
        // bounded request, and only when a series is unknown. Downloaded
        // episodes ride along so they stay judgeable offline.
        await resolveSeriesRatings(for: rows.flatMap(\.items) + downloadsByID.values.map(\.item))
        guard stillOwner() else { return }
        if homeRows.isEmpty, !rows.isEmpty {
            homeRows = rows
        }

        // Content rows: the parent-curated plan when one exists for this
        // profile, else today's default (every eligible library, then the
        // first five genres). Empty fetches drop the row either way.
        let plan = HomeRowPlanner.contentRowPlan(
            curation: profile.flatMap { rowCurations[$0.id] },
            views: views,
            filters: libraryFilters,
            maxGenreRows: Self.maxHomeGenreRows
        )
        // The plan resolved to titles and queries first — all pure, no
        // awaits — so the only thing left to do concurrently is the fetching.
        let rowLimit = Self.homeRowFetchLimit(isKid: !profileIsGrownUp && settings.ratingLimitOn)
        let plannedRows: [(title: String, kind: RowKind, query: ItemQuery)] = plan.map { spec in
            switch spec {
            case .library(let view):
                let collectionType = view.collectionType ?? ""
                return (
                    Self.libraryRowTitle(view.name),
                    .library(collectionType: collectionType),
                    Self.libraryRowQuery(view: view, limit: rowLimit)
                )
            case .genre(let genre):
                return (
                    genre,
                    .genre(genre),
                    ItemQuery(
                        includeItemTypes: [.movie, .series, .video],
                        genres: [genre],
                        limit: rowLimit
                    )
                )
            case .tag(let tag):
                return (
                    tag,
                    .tag(tag),
                    ItemQuery(
                        includeItemTypes: [.movie, .series, .video],
                        tags: [tag],
                        limit: rowLimit
                    )
                )
            }
        }

        // At most four row requests in flight, so a Home with a dozen
        // curated rows can't flood the server, while the rows still land in
        // the plan's order: results are carried by INDEX. `nil` is a failed
        // fetch and drops the row; an empty-but-successful fetch still
        // counts as the server answering, which is the distinction
        // `serverAnswered` exists to make.
        let api = self.api
        let queries = plannedRows.map(\.query)
        let rowResults = await withTaskGroup(of: (Int, [MediaItem]?).self) { group in
            var results = Array<[MediaItem]?>(repeating: nil, count: queries.count)
            var next = 0
            for _ in 0..<min(Self.maxConcurrentRowFetches, queries.count) {
                let index = next
                next += 1
                group.addTask { (index, try? await api.items(queries[index])) }
            }
            for await (index, items) in group {
                results[index] = items
                if next < queries.count {
                    let upcoming = next
                    next += 1
                    group.addTask { (upcoming, try? await api.items(queries[upcoming])) }
                }
            }
            return results
        }
        for (index, planned) in plannedRows.enumerated() {
            guard let items = rowResults[index] else { continue }
            serverAnswered = true
            if !items.isEmpty {
                rows.append(HomeRow(title: planned.title, kind: planned.kind, items: items))
            }
        }

        guard stillOwner() else { return }
        guard serverAnswered else {
            // Server unreachable despite the network looking up: show the
            // cached rows in offline mode, re-probe for a working address,
            // and keep quietly retrying until the server answers.
            lastRefreshServerAnswered = false
            let cached: [HomeRow] = await persistence.loadAsync(owner) ?? homeRows
            guard stillOwner() else { return }
            homeRows = offlineFiltered(cached)
            Task { await resolveConnection() }
            scheduleAutoRecovery()
            return
        }

        lastRefreshServerAnswered = true
        await resolveSeriesRatings(for: rows.flatMap(\.items))
        guard stillOwner() else { return }
        homeRows = rows
        // Queued synchronously on the main actor, so cache writes keep
        // refresh order: a superseded run's write can't land after this one.
        await withCheckedContinuation { continuation in
            persistence.saveInBackground(rows, key: owner) { continuation.resume() }
        }
        guard stillOwner() else { return }

        // The server answered with fresh dtos: drop session watched-flips it
        // already agrees with, so a spent override can't shadow a LATER
        // change made from another device.
        playedOverrides = Self.prunedOverrides(playedOverrides, freshItems: rows.flatMap(\.items))

        // Refresh the Apple TV Home-Screen previews for this profile.
        await updateTopShelf()

        // Refresh the device-search index (iOS; throttled, fire-and-forget).
        scheduleSpotlightReindex()
    }

    /// Row requests `performContentRefresh` keeps in flight at once.
    static let maxConcurrentRowFetches = 4

    /// Items fetched per Home content row. A kid's rows are filtered after
    /// the fetch (`visibleItems`), so they over-fetch to stay full: on the
    /// test server about a third of a kid's newest movies are PG-13 or
    /// unrated and hidden.
    static func homeRowFetchLimit(isKid: Bool) -> Int { isKid ? 40 : 20 }

    /// A library row on Home is its newest additions, not the first 20 of
    /// A–Z: "Movies" → "New in Movies".
    static func libraryRowTitle(_ libraryName: String) -> String {
        "New in \(libraryName)"
    }

    static func libraryRowQuery(view: MediaItem, limit: Int) -> ItemQuery {
        ItemQuery(
            parentID: view.id,
            includeItemTypes: itemTypes(forCollectionType: view.collectionType),
            sortBy: ItemQuery.recentlyAddedSortBy,
            sortOrder: ItemQuery.recentlyAddedSortOrder,
            limit: limit
        )
    }

    /// Best-effort push of resume positions recorded while offline.
    private func flushPendingProgressSync() async {
        guard !offline, !pendingProgressSync.isEmpty else { return }
        let pending = pendingProgressSync
        pendingProgressSync = [:]
        let api = self.api
        Task.detached {
            for (itemID, state) in pending {
                await api.reportPlaybackStopped(itemID: itemID, positionSeconds: state.positionSeconds)
                if state.fraction >= 0.95 {
                    try? await api.markPlayed(itemID: itemID, played: true)
                }
            }
        }
    }

    /// Server resume items merged with local resume state; most recent first.
    private func buildKeepWatching(serverResume: [MediaItem]) -> [MediaItem] {
        var byID: [String: MediaItem] = [:]
        for item in serverResume { byID[item.id] = item }
        // Local-only resume (e.g. watched offline) for items we have metadata for.
        for itemID in continueStates.keys where byID[itemID] == nil {
            if let record = downloadsByID[itemID] {
                byID[itemID] = record.item
            }
        }
        return byID.values.sorted { a, b in
            let ta = continueStates[a.id]?.updatedAt ?? .distantPast
            let tb = continueStates[b.id]?.updatedAt ?? .distantPast
            return ta > tb
        }
    }

    /// Pure Next Up de-dupe: an episode already surfaced by Keep Watching
    /// (a mid-episode resume) must not repeat one row lower — Keep Watching
    /// wins. Order stays the server's (most recently watched series first).
    static func dedupedNextUp(_ items: [MediaItem], keepWatchingIDs: Set<String>) -> [MediaItem] {
        items.filter { !keepWatchingIDs.contains($0.id) }
    }

    /// The user's server favorites: every hearted title, episode or box set.
    static let serverFavoritesQuery = ItemQuery(
        includeItemTypes: [.movie, .series, .episode, .video, .boxSet],
        sortBy: "SortName",
        isFavorite: true
    )

    /// Three-way favorites merge, pure.
    ///
    /// - `local`: the hearts on this device.
    /// - `server`: the server's hearts now.
    /// - `baseline`: the server's hearts at the last sync (nil = never).
    /// - `protected`: ids toggled here whose state the server answer can't
    ///   be trusted for (a write in flight, or toggled after the fetch
    ///   began); they keep their local state.
    ///
    /// A server heart is added. A heart the server HAD at the last sync and
    /// no longer has was removed elsewhere, so it is removed here. A local
    /// heart the server never had (hearted offline, a failed write) stays.
    static func mergedFavorites(
        local: Set<String>,
        server: Set<String>,
        baseline: Set<String>?,
        protected: Set<String>
    ) -> Set<String> {
        var merged = local.union(server)
        if let baseline {
            merged.subtract(baseline.subtracting(server))
        }
        for id in protected {
            if local.contains(id) { merged.insert(id) } else { merged.remove(id) }
        }
        return merged
    }

    /// Folds a fresh server favorites answer into `favorites` and records
    /// the new baseline. `fetchStartedAt` is when the request began: a
    /// toggle at or after it, or still being written, wins over the answer.
    func applyServerFavorites(_ server: Set<String>, fetchStartedAt: Date) {
        let protected = Set(pendingFavoriteWrites.keys).union(
            favoriteToggledAt.filter { $0.value >= fetchStartedAt }.keys
        )
        let merged = Self.mergedFavorites(
            local: favorites,
            server: server,
            baseline: serverFavoritesBaseline,
            protected: protected
        )
        if merged != favorites {
            favorites = merged
            gridCache.remove(Self.gridCacheKey(.favorites))
        }
        // Exactly what the server said, in-flight writes NOT assumed: a heart
        // whose write fails then stays a local-only heart next sync instead
        // of reading as "removed elsewhere".
        serverFavoritesBaseline = server
    }

    /// Pure favorites row assembly: library items filtered to the hearted
    /// set, keeping the library's own order.
    static func favoritesRowItems(in items: [MediaItem], favoriteIDs: Set<String>) -> [MediaItem] {
        items.filter { favoriteIDs.contains($0.id) }
    }

    /// Ids per `Items?Ids=` request — bounded so a huge hearted set can't
    /// produce an oversized URL.
    static let favoritesFetchChunkSize = 50

    /// The hearted items, fetched by id (the local `favorites` set stays the
    /// source of truth). An `Ids=` query returns exactly those dtos — no
    /// type filter, so hearted BoxSets come back too — and stays bounded by
    /// the set's size instead of walking the whole library.
    private func fetchFavoriteItems(ids wanted: Set<String>? = nil) async throws -> [MediaItem] {
        let ids = (wanted ?? favorites).sorted()
        var fetched: [MediaItem] = []
        for start in stride(from: 0, to: ids.count, by: Self.favoritesFetchChunkSize) {
            let chunk = Array(ids[start..<min(start + Self.favoritesFetchChunkSize, ids.count)])
            fetched += try await api.items(ItemQuery(ids: chunk))
        }
        return fetched
    }

    /// True when the item (or, for a series/collection, ANY of its children)
    /// has a completed download — i.e. tapping it offline shows something
    /// playable.
    public func hasOfflineContent(_ item: MediaItem) -> Bool {
        if item.isGroup {
            return downloadsByID.values.contains { $0.seriesID == item.id && $0.phase == .done }
        }
        return downloadsByID[item.id]?.phase == .done
    }

    private func offlineFiltered(_ rows: [HomeRow]) -> [HomeRow] {
        rows
            .map { row in
                HomeRow(
                    title: row.title,
                    kind: row.kind,
                    items: row.items.filter { hasOfflineContent($0) }
                )
            }
            .filter { !$0.items.isEmpty }
    }

    /// Items for a grid screen (library / tag / genre / favorites), falling
    /// back to completed downloads when offline or on error. Legacy shape —
    /// screens that can render a distinct failed state use `fetchItems`.
    public func items(for spec: GridSpec) async -> [MediaItem] {
        switch await fetchItems(for: spec) {
        case .success(let items): return items
        case .failure: return offlineItems(matching: spec.kind)
        }
    }

    /// Grid query with failure reporting: offline returns the completed
    /// downloads (a success — downloads-only mode is a working state); an
    /// online fetch that can't reach the server returns `.failure` so the
    /// screen can show a retry instead of silently pretending emptiness.
    public func fetchItems(
        for spec: GridSpec,
        policy: CachePolicy = .useCache
    ) async -> Result<[MediaItem], QueryError> {
        guard !offline else { return .success(offlineItems(matching: spec.kind)) }
        // Keyed on the KIND, never the title: two routes to the same library
        // can carry different display titles, and they are the same query.
        let key = Self.gridCacheKey(spec.kind)
        if policy == .useCache, let cached = gridCache.value(for: key) {
            return .success(cached)
        }
        do {
            let fetched: [MediaItem]
            switch spec.kind {
            case .library(let viewID, let collectionType):
                fetched = try await api.items(ItemQuery(
                    parentID: viewID,
                    includeItemTypes: Self.itemTypes(forCollectionType: collectionType)
                ))
            case .tag(let tag):
                fetched = try await api.items(ItemQuery(
                    includeItemTypes: [.movie, .series, .video],
                    tags: [tag]
                ))
            case .genre(let genre):
                fetched = try await api.items(ItemQuery(
                    includeItemTypes: [.movie, .series, .video],
                    genres: [genre]
                ))
            case .favorites:
                // Same bounded `Ids=` fetch as the Home row (hearted BoxSets
                // included); the local set stays the source of truth.
                let all = try await fetchFavoriteItems()
                fetched = all.filter { favorites.contains($0.id) }
            case .everything:
                fetched = try await api.items(ItemQuery(includeItemTypes: [.movie, .series, .video]))
            case .playlist(let id):
                // Members in the playlist's own order (`ParentId`, not
                // recursive, no re-sort) — read-only; no type filter so
                // mixed playlists (episodes + movies) come back whole.
                fetched = try await api.items(ItemQuery(
                    parentID: id,
                    recursive: false,
                    sortBy: nil
                ))
            }
            await resolveSeriesRatings(for: fetched)
            gridCache.store(fetched, for: key)
            return .success(fetched)
        } catch {
            return .failure(QueryError())
        }
    }

    private func offlineItems(matching kind: GridKind) -> [MediaItem] {
        let done = downloadsByID.values
            .filter { $0.phase == .done }
            .sorted { $0.createdAt > $1.createdAt }
            .map(\.item)
        switch kind {
        case .library(_, let collectionType):
            let types = Self.itemTypes(forCollectionType: collectionType)
            var items = done.filter { types.contains($0.type) }
            // Downloads are episode records; a TV-shows grid wants series
            // tiles, so collapse downloaded episodes into their series.
            if types.contains(.series) {
                items.append(contentsOf: offlineSeriesItems())
            }
            return items
        case .tag(let tag):
            return done.filter { ($0.tags ?? []).contains(tag) }
        case .genre(let genre):
            return done.filter { ($0.genres ?? []).contains(genre) }
        case .favorites:
            return done.filter { favorites.contains($0.id) }
        case .everything:
            return done.filter { $0.type != .episode } + offlineSeriesItems()
        case .playlist:
            // Playlists are online-only (membership lives on the server).
            return []
        }
    }

    // MARK: - Playlists (read-only)

    /// The user's server playlists. Offline is an empty success (the
    /// Playlists section simply doesn't render); an online failure is
    /// `.failure` so browse can show its retry chip.
    ///
    /// Visibility rules:
    /// - Everyone: playlists the server reports EMPTY (`ChildCount == 0`)
    ///   are hidden — a dead-end chip helps no one.
    /// - Kid profiles: a chip only shows when the kid can see at least one
    ///   member through the rating filter — the playlist NAME itself
    ///   ("Date night R movies") would otherwise leak to kids. Playlists
    ///   are few, so the members are fetched per playlist at section load;
    ///   a member list we can't verify stays hidden from kids.
    ///   (Accepted: grown-ups keep the cheap name-only list.)
    public func fetchPlaylists() async -> Result<[MediaItem], QueryError> {
        guard !offline else { return .success([]) }
        do {
            let lists = try await api.items(ItemQuery(includeItemTypes: [.playlist]))
            // nil ChildCount (server didn't report one) stays visible —
            // only an explicit zero is a known dead end.
            var visible = lists.filter { $0.childCount != 0 }
            if let profile, !profile.isGrownUp {
                // Probe members concurrently — playlists are few, but a
                // serial loop waits on every round-trip before Browse can
                // paint the Playlists section.
                var allowedIDs = Set<String>()
                await withTaskGroup(of: String?.self) { group in
                    for list in visible {
                        let listID = list.id
                        group.addTask { @MainActor in
                            guard let members = try? await self.api.items(ItemQuery(
                                parentID: listID,
                                recursive: false,
                                sortBy: nil
                            )) else { return nil }
                            return self.visibleItems(members).isEmpty ? nil : listID
                        }
                    }
                    for await id in group {
                        if let id { allowedIDs.insert(id) }
                    }
                }
                visible = visible.filter { allowedIDs.contains($0.id) }
            }
            return .success(visible)
        } catch {
            return .failure(QueryError())
        }
    }

    /// Series tiles synthesized from completed episode downloads, newest first.
    private func offlineSeriesItems() -> [MediaItem] {
        var bySeries: [String: [DownloadRecord]] = [:]
        for record in downloadsByID.values where record.phase == .done && record.item.type == .episode {
            guard let seriesID = record.seriesID ?? record.item.seriesId else { continue }
            bySeries[seriesID, default: []].append(record)
        }
        return bySeries
            .map { seriesID, records -> (Date, MediaItem) in
                let name = records.compactMap(\.item.seriesName).first ?? "Series"
                let newest = records.map(\.createdAt).max() ?? .distantPast
                // The tile carries the series' rating: an unrated
                // series is hidden from kids, so without it every offline
                // show tile vanished for them.
                var tile = MediaItem(id: seriesID, name: name, type: .series, childCount: records.count)
                tile.officialRating = ParentalRating.normalized(seriesRating(forSeriesID: seriesID))
                return (newest, tile)
            }
            .sorted { $0.0 > $1.0 }
            .map(\.1)
    }

    public func search(_ term: String) async -> [MediaItem] {
        switch await fetchSearch(term) {
        case .success(let results): return results
        case .failure: return offlineSearch(term)
        }
    }

    /// Search with failure reporting: offline matches downloaded items (a
    /// success); an online query that can't reach the server is `.failure`.
    public func fetchSearch(_ term: String) async -> Result<[MediaItem], QueryError> {
        let needle = term.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return .success([]) }
        guard !offline else { return .success(offlineSearch(term)) }
        do {
            let results = try await api.items(ItemQuery(
                includeItemTypes: [.movie, .series, .video],
                searchTerm: term
            ))
            noteSeriesRatings(from: results)
            return .success(results)
        } catch {
            return .failure(QueryError())
        }
    }

    /// Offline search: match downloaded items on title + tags + genres.
    private func offlineSearch(_ term: String) -> [MediaItem] {
        let needle = term.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        return downloadsByID.values
            .filter { $0.phase == .done }
            .map(\.item)
            .filter { item in
                item.name.lowercased().contains(needle)
                    || (item.tags ?? []).contains { $0.lowercased().contains(needle) }
                    || (item.genres ?? []).contains { $0.lowercased().contains(needle) }
            }
    }

    private static func itemTypes(forCollectionType collectionType: String?) -> [JellyfinItemType] {
        switch collectionType {
        case "movies": return [.movie]
        case "tvshows": return [.series]
        case "homevideos": return [.video]
        case "boxsets": return [.boxSet]
        default: return [.movie, .series, .video]
        }
    }

    /// The playable members of a collection (BoxSet), online only. Legacy
    /// shape — detail screens use `fetchCollectionItems` for a failed state.
    public func collectionItems(for item: MediaItem) async -> [MediaItem] {
        guard item.isCollection, !offline else { return [] }
        let query = ItemQuery(
            parentID: item.id,
            includeItemTypes: [.movie, .series, .video],
            recursive: false,
            sortBy: nil
        )
        return (try? await api.items(query)) ?? []
    }

    /// A collection's members with failure reporting. Offline rebuilds the
    /// list from the download manifest (a success — that's downloads-only
    /// mode working); an online error is `.failure` so the detail screen
    /// shows a retry instead of an eternal "Loading what's inside…".
    public func fetchCollectionItems(
        for item: MediaItem,
        policy: CachePolicy = .useCache
    ) async -> Result<[MediaItem], QueryError> {
        guard item.isCollection else { return .success([]) }
        guard !offline else { return .success(downloadedCollectionMembers(of: item.id)) }
        if policy == .useCache, let cached = collectionCache.value(for: item.id) {
            return .success(cached)
        }
        let query = ItemQuery(
            parentID: item.id,
            includeItemTypes: [.movie, .series, .video],
            recursive: false,
            sortBy: nil
        )
        do {
            let members = try await api.items(query)
            collectionCache.store(members, for: item.id)
            noteBoxSetMembers(item, members: members)
            // Servers that hide a box set's children from this account can
            // return [] while downloads exist — still show what's saved.
            if members.isEmpty {
                let downloaded = downloadedCollectionMembers(of: item.id)
                if !downloaded.isEmpty { return .success(downloaded) }
            }
            return .success(members)
        } catch {
            return .failure(QueryError())
        }
    }

    /// A series' episode list with failure reporting. Offline rebuilds it
    /// from the download manifest's snapshots (a success); an online error
    /// is `.failure` so the detail screen offers a retry and keeps Play
    /// disabled instead of silently rendering an empty list.
    public func fetchEpisodes(
        seriesID: String,
        policy: CachePolicy = .useCache
    ) async -> Result<[MediaItem], QueryError> {
        guard !offline else { return .success(downloadedEpisodes(of: seriesID)) }
        if policy == .useCache, let cached = episodesCache.value(for: seriesID) {
            return .success(cached)
        }
        do {
            let list = try await api.episodes(seriesID: seriesID)
                .filter { $0.type == .episode }
            // The detail screen gates these for kids by the series' rating.
            await resolveSeriesRatings(for: list)
            episodesCache.store(list, for: seriesID)
            return .success(list)
        } catch {
            // Failures are never cached: the next visit must try again.
            return .failure(QueryError())
        }
    }

    /// Downloaded episodes of a series, in episode order (manifest snapshots).
    private func downloadedEpisodes(of seriesID: String) -> [MediaItem] {
        downloadsByID.values
            .filter { ($0.seriesID ?? $0.item.seriesId) == seriesID && $0.itemID != seriesID }
            .map(\.item)
            .sorted { ($0.indexNumber ?? Int.max) < ($1.indexNumber ?? Int.max) }
    }

    /// Downloaded members of a box set, oldest save first (manifest order).
    func downloadedCollectionMembers(of collectionID: String) -> [MediaItem] {
        downloadsByID.values
            .filter { ($0.seriesID ?? $0.item.seriesId) == collectionID && $0.itemID != collectionID }
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.item)
    }

    // MARK: - Parental filtering

    /// True when the rating limit is on, the active profile is a kid, and the
    /// item fails that kid's cap (default PG): rated above it, an unknown
    /// rating, or no rating at all. An unrated episode or season is
    /// judged by its series' rating once `seriesRatings` knows it, and is
    /// hidden until then (`resolveSeriesRatings` fills it).
    public func isBlocked(_ item: MediaItem) -> Bool {
        // Live TV is grown-up only by IDENTITY, with or without the rating
        // limit: programmes carry no reliable rating (LiveTVPolicy).
        if LiveTVPolicy.isLiveTV(item.type), profile?.isGrownUp != true { return true }
        guard settings.ratingLimitOn, let profile, !profile.isGrownUp else { return false }
        let limit = kidRatings[profile.id] ?? .pg
        return isBlocked(item, limit: limit)
    }

    /// The gate at an explicit cap, for any profile (the shared-shelf clamp).
    ///
    /// - Live TV is never inside a kid cap: the Top Shelf clamp
    ///   calls this overload directly for a grown-up's rows, and must not
    ///   pass a TV-G recording on to the shared Home Screen.
    /// - An unrated box set passes only once one of its members is known to
    ///   be visible at this cap (`boxSetVisibility`, review H1).
    func isBlocked(_ item: MediaItem, limit: KidRating) -> Bool {
        if LiveTVPolicy.isLiveTV(item.type) { return true }
        if item.type == .boxSet, ParentalRating.normalized(item.officialRating) == nil {
            return boxSetVisibility[boxSetVisibilityKey(item.id, limit: limit)] != true
        }
        return ParentalRating.isBlocked(item: item, seriesRating: seriesRating(for: item), limit: limit)
    }

    /// The known rating of an episode's or season's series, nil when the
    /// item has no series or it isn't known yet ("" = known unrated).
    public func seriesRating(for item: MediaItem) -> String? {
        guard ParentalRating.inheritsSeriesRating(item.type),
              let seriesID = item.seriesId, !seriesID.isEmpty else { return nil }
        return seriesRating(forSeriesID: seriesID)
    }

    /// A series' known rating: the live answer (`seriesRatings`) when there
    /// is one, else the rating saved on its downloads, else nil.
    /// The live answer wins so a series re-rated on the server is judged by
    /// its current rating whenever the app has seen it.
    public func seriesRating(forSeriesID seriesID: String) -> String? {
        seriesRatings[seriesID] ?? downloadedSeriesRatings[seriesID]
    }

    static func seriesRatingsKey(serverID: String) -> String {
        "\(PersistenceKeys.seriesRatings).\(serverID)"
    }

    /// Records the rating of every series in `items` (sync, no network).
    /// Cheap enough to call on every fetched list.
    public func noteSeriesRatings(from items: [MediaItem]) {
        var updated = seriesRatings
        for item in items where item.type == .series {
            updated[item.id] = ParentalRating.normalized(item.officialRating) ?? ""
        }
        guard updated != seriesRatings else { return }
        seriesRatings = updated
        if let serverID = activeServerID {
            persistence.save(updated, key: Self.seriesRatingsKey(serverID: serverID))
        }
    }

    /// Series ids whose rating the gate still needs for `items`: unrated
    /// episodes/seasons whose series isn't known and wasn't already missed.
    func unresolvedSeriesIDs(in items: [MediaItem]) -> [String] {
        var ids = Set<String>()
        for item in items where ParentalRating.inheritsSeriesRating(item.type)
            && ParentalRating.normalized(item.officialRating) == nil {
            guard let seriesID = item.seriesId, !seriesID.isEmpty,
                  seriesRatings[seriesID] == nil,
                  !seriesRatingMisses.contains(seriesID) else { continue }
            ids.insert(seriesID)
        }
        return ids.sorted()
    }

    /// Makes sure the kid gate can judge every unrated episode/season in
    /// `items`: notes the series already in the list, then fetches the rest
    /// by id in one bounded request (`Ids=`). A no-op when nothing is
    /// missing, offline, or on failure (the episodes then stay hidden from
    /// kids — fail closed). Await it before publishing a list that holds
    /// episodes.
    ///
    /// Also resolves the box sets in `items` for a kid
    /// (`resolveBoxSetVisibility`, H1), so every surface that prepares a list
    /// for the gate through here judges box sets by their members too.
    public func resolveSeriesRatings(for items: [MediaItem]) async {
        await resolveSeriesRatingsOnly(for: items)
        await resolveBoxSetVisibility(for: items)
    }

    /// `resolveSeriesRatings` without the box-set pass, for the member lists
    /// that pass itself fetches.
    func resolveSeriesRatingsOnly(for items: [MediaItem]) async {
        noteSeriesRatings(from: items)
        let missing = unresolvedSeriesIDs(in: items)
        guard !missing.isEmpty, !offline else { return }
        for start in stride(from: 0, to: missing.count, by: Self.favoritesFetchChunkSize) {
            let chunk = Array(missing[start..<min(start + Self.favoritesFetchChunkSize, missing.count)])
            guard let fetched = try? await api.items(ItemQuery(ids: chunk, sortBy: nil)) else { continue }
            noteSeriesRatings(from: fetched)
            let returned = Set(fetched.map(\.id))
            seriesRatingMisses.formUnion(chunk.filter { !returned.contains($0) })
        }
    }

    /// Drops blocked items; when offline, keeps only completed downloads.
    public func visibleItems(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { item in
            if isBlocked(item) { return false }
            if offline { return hasOfflineContent(item) }
            return true
        }
    }

    // MARK: - Top Shelf (Apple TV Home-Screen previews) & iOS widget

    /// Nudges the iOS Home-Screen widget to re-read the shared snapshot
    /// after every write/clear. No-op elsewhere (WidgetKit is iOS-only).
    private func reloadWidgetTimelines() {
        #if os(iOS) && canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// The SECTIONS of the last snapshot this session wrote — the write/
    /// reload budget: `updateTopShelf` runs on every server-answered
    /// refresh, but a widget timeline reload (and the file write) is only
    /// worth it when the content actually changed. `updatedAt` is ignored
    /// on purpose; comparing it would defeat the skip.
    private var lastTopShelfSections: [TopShelfSnapshot.Section]?

    /// Clears the shared shelf snapshot AND the write-skip memo (so the
    /// next `updateTopShelf` always writes fresh), then nudges the widget.
    /// The single clear path for sign-out / profile switch / server switch.
    private func clearTopShelf() {
        TopShelfStore.clear()
        lastTopShelfSections = nil
        reloadWidgetTimelines()
    }

    /// Writes the current profile's Keep Watching + Recently Added into the
    /// shared App Group container — the Top Shelf extension renders it on
    /// tvOS, the Keep Watching widget on iOS (same snapshot, same rules).
    /// No-op offline or without the App Group. The Home Screen is shared by the
    /// whole family regardless of which profile was last active, so the
    /// snapshot FAILS CLOSED: an active kid writes only what that kid may
    /// see, and a grown-up's rows are clamped to the strictest kid rating
    /// cap — default PG when the kid roster is unknowable — even with the
    /// rating limit off (see `topShelfItems`).
    public func updateTopShelf() async {
        guard TopShelfStore.isAvailable, !offline else { return }
        var sections: [TopShelfSnapshot.Section] = []

        if let keepWatching = homeRows.first(where: { $0.kind == .keepWatching }) {
            let items = topShelfItems(keepWatching.items)
            if !items.isEmpty {
                sections.append(.init(title: "Keep Watching", items: items.map(topShelfItem)))
            }
        }

        // Recently Added comes from the row `refreshContent` just built —
        // never a second `latestItems` fetch for the same refresh.
        if let latest = homeRows.first(where: { $0.kind == .recentlyAdded })?.items {
            let items = topShelfItems(latest).prefix(16)
            if !items.isEmpty {
                sections.append(.init(title: "Recently Added", items: items.map(topShelfItem)))
            }
        }

        // Unchanged content: skip the write AND the widget reload (the
        // timeline budget is finite; burning it on identical snapshots
        // starves real updates). `updatedAt` alone changing doesn't count.
        guard sections != lastTopShelfSections else { return }
        TopShelfStore.write(TopShelfSnapshot(sections: sections, updatedAt: Date()))
        lastTopShelfSections = sections
        reloadWidgetTimelines()
    }

    /// The tightest configured rating cap across this server's KNOWN kid
    /// profiles; nil when none are known (hidden-users servers return `[]`
    /// from the public list, so the roster can be empty even in a family
    /// full of kids).
    var strictestKidRatingCap: KidRating? {
        let kids = users.filter { !$0.isGrownUp }
        guard !kids.isEmpty else { return nil }
        return kids
            .map { kidRatings[$0.id] ?? .pg }
            .min { $0.rank < $1.rank }
    }

    /// The shared-shelf clamp when the kid roster can't be determined.
    static let topShelfFallbackCap: KidRating = .pg

    /// Items safe to surface in the shared Top Shelf snapshot. An active kid
    /// profile's own visibility rules are the clamp; for a grown-up (or no)
    /// profile the rows are additionally capped to the strictest kid rating
    /// — falling back to PG — regardless of `ratingLimitOn`, so the family
    /// Home Screen never fails open.
    func topShelfItems(_ items: [MediaItem]) -> [MediaItem] {
        let visible = visibleItems(items)
        if let profile, !profile.isGrownUp { return visible }
        let cap = strictestKidRatingCap ?? Self.topShelfFallbackCap
        return visible.filter { !isBlocked($0, limit: cap) }
    }

    private func topShelfItem(_ item: MediaItem) -> TopShelfSnapshot.Item {
        TopShelfSnapshot.Item(
            id: item.id,
            title: item.name,
            imageURL: imageURL(for: item, kind: .primary, maxWidth: 500)
                .flatMap(portableURL)?.absoluteString,
            displayURL: "finlet://item/\(item.id)",
            playURL: "finlet://play/\(item.id)"
        )
    }

    /// A URL that outlives this session — the snapshot is read days later
    /// by an extension with no session to re-resolve — carries the SAVED
    /// address, not the IP literal `resolveConnection` pinned a `.local`
    /// name to: the DHCP lease moves, the name follows the machine.
    func portableURL(_ url: URL) -> URL? {
        guard let pinned = api.baseURL, let saved = effectiveAddress?.url, pinned != saved,
              let pinnedParts = URLComponents(url: pinned, resolvingAgainstBaseURL: false),
              let savedParts = URLComponents(url: saved, resolvingAgainstBaseURL: false),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == pinnedParts.scheme,
              parts.percentEncodedHost == pinnedParts.percentEncodedHost,
              parts.port == pinnedParts.port
        else { return url }
        parts.scheme = savedParts.scheme
        parts.percentEncodedHost = savedParts.percentEncodedHost
        parts.port = savedParts.port
        return parts.url
    }

    // MARK: - Spotlight indexing (iOS device search)

    /// The device-search seam. nil on tvOS (no CoreSpotlight) and in tests
    /// that don't inject a stub — every index path no-ops then. Set once by
    /// the iOS composition root.
    public var spotlight: SpotlightIndexing?

    /// Ceiling on indexed items — device search is an accelerator for the
    /// titles a family actually looks for, not a mirror of a huge library.
    public static let spotlightIndexCap = 500
    /// Poster thumbnails are fetched for only the first few entries —
    /// hundreds of image fetches per refresh would hammer the server for
    /// results most people never scroll to.
    static let spotlightThumbnailCount = 40
    /// Min seconds between reindexes of the SAME server|profile domain
    /// (refreshContent runs on every Home appearance). Var as a test seam.
    var spotlightReindexInterval: TimeInterval = 900

    private var lastSpotlightIndex: (domain: String, at: Date)?
    /// The in-flight index task — tests await it instead of polling; the UI
    /// never blocks on it.
    public private(set) var spotlightIndexTask: Task<Void, Never>?

    /// Kicks a background reindex of the active profile's visible items.
    /// Called after a server-answered refresh; throttled per domain so
    /// routine refreshes don't re-walk the library. A profile or server
    /// switch changes the domain, which always passes the throttle.
    func scheduleSpotlightReindex(now: Date = Date()) {
        guard spotlight != nil, let serverID = activeServerID, let profile, !offline else { return }
        let domain = SpotlightIndexPlan.profileDomain(serverID: serverID, profileID: profile.id)
        if let last = lastSpotlightIndex, last.domain == domain,
           now.timeIntervalSince(last.at) < spotlightReindexInterval {
            return
        }
        lastSpotlightIndex = (domain, now)
        spotlightIndexTask = Task { [weak self] in
            await self?.runSpotlightReindex(serverID: serverID, profileDomain: domain)
        }
    }

    /// Rating-config changes (a kid's cap, the rating-limit switch) change
    /// what the index may hold — the per-domain throttle must not keep a
    /// now-wrong index alive for up to `spotlightReindexInterval`. Drops
    /// the stamp and reindexes immediately (the schedule guards still
    /// apply: a no-op without spotlight/session/online).
    func invalidateSpotlightIndexThrottle() {
        lastSpotlightIndex = nil
        scheduleSpotlightReindex()
    }

    private func runSpotlightReindex(serverID: String, profileDomain: String) async {
        guard let spotlight else { return }
        // Bounded fetch — never a full-library walk.
        guard let fetched = try? await api.items(ItemQuery(
            includeItemTypes: [.movie, .series, .video],
            limit: Self.spotlightIndexCap
        )) else {
            // The fetch failed: clear the stamp so the next refresh retries.
            lastSpotlightIndex = nil
            return
        }
        // Cancelled while fetching (sign-out / profile switch / server
        // switch just deleted the index): indexing now would resurrect the
        // deleted entries — fail closed and stop.
        guard !Task.isCancelled else { return }
        // Device search is a SHARED surface, like the Top Shelf: results
        // appear on the family Home Screen no matter whose session wrote
        // them. So the same fail-closed rule applies — a kid session
        // indexes its own visible items; a grown-up (or roster-less)
        // session is clamped to the strictest kid rating cap (default PG),
        // even with the rating limit off. See `topShelfItems`.
        let visible = Array(topShelfItems(fetched).prefix(Self.spotlightIndexCap))
        var thumbnails: [String: Data] = [:]
        for item in visible.prefix(Self.spotlightThumbnailCount) {
            guard !Task.isCancelled else { return }
            guard let url = imageURL(for: item, kind: .primary, maxWidth: 180) else { continue }
            if let data = try? await api.imageData(at: url), !data.isEmpty {
                thumbnails[item.id] = data
            }
        }
        let entries = SpotlightIndexPlan.entries(
            from: visible,
            cap: Self.spotlightIndexCap,
            thumbnailData: { thumbnails[$0.id] }
        )
        // Last gate before touching the real index (the session teardown
        // that cancelled us already deleted it — leave it deleted).
        guard !Task.isCancelled else { return }
        spotlight.replaceIndex(
            entries: entries,
            serverDomain: SpotlightIndexPlan.serverDomain(serverID: serverID),
            profileDomain: profileDomain
        )
    }

    /// A deep link that arrived before the app was ready for it (bootstrap
    /// still running, no profile selected yet, or offline). Replayed once a
    /// session is fully entered — never sooner, so a Top Shelf tap can NEVER
    /// bypass profile selection or the entry gates.
    private(set) var pendingDeepLink: URL?

    /// Routes a Top Shelf deep link: `finlet://item/<id>` opens that item's
    /// detail screen; `finlet://play/<id>` starts playback (through the full
    /// group-resolution and rating checks in `play`). Rating limits apply
    /// here too — a stale shelf tile must not open a blocked title for the
    /// active kid. Links that arrive before bootstrap/profile selection are
    /// stashed and replayed after the session begins.
    /// True while an entry/parental overlay owns the screen — deep links
    /// must never start navigation or playback UNDER the profile picker,
    /// the PIN-setup modal, or a parent-proof gate. They stash instead and
    /// replay when the overlay resolves.
    private var deepLinkBlockingOverlayUp: Bool {
        showProfilePicker || showServerSetup || showPINSetup
            || parentProofRequest != nil || showCurfewPanel
    }

    /// The Siri "Continue watching" pick: the most recent Keep Watching
    /// item (the row is already most-recent-first), else the first Next Up
    /// episode. `isEligible` carries the caller's rating filter — the rows
    /// hold unfiltered items. Pure, exposed for tests.
    static func continueWatchingTarget(
        in rows: [HomeRow],
        isEligible: (MediaItem) -> Bool = { _ in true }
    ) -> MediaItem? {
        if let keep = rows.first(where: { $0.kind == .keepWatching })?
            .items.first(where: isEligible) {
            return keep
        }
        return rows.first(where: { $0.kind == .nextUp })?.items.first(where: isEligible)
    }

    public func openDeepLink(_ url: URL) async {
        guard url.scheme == "finlet", let host = url.host,
              host == "item" || host == "play" || host == "continue"
        else { return }
        let id = url.pathComponents.last(where: { $0 != "/" })
        guard host == "continue" || id != nil else { return }
        guard profile != nil, !offline, !deepLinkBlockingOverlayUp else {
            // Not ready yet (cold launch from the shelf lands here before
            // bootstrap finishes, or an overlay is up) — remember it and let
            // the normal flow run; `replayPendingDeepLink` picks it up after
            // session entry, overlay dismissal, or reconnect.
            pendingDeepLink = url
            return
        }
        if host == "continue" {
            // Siri's "Continue watching": resolved HERE, at replay time,
            // against the (post-refresh) rows — a cold Siri launch stashes
            // the link and picks the item only once the session is real.
            guard let target = Self.continueWatchingTarget(
                in: homeRows,
                isEligible: { !self.isBlocked($0) }
            ) else { return }
            showDetail?(target)
            sleepTimerMode = .off
            sleepTimerOption = .off
            play(target)
            return
        }
        guard let id else { return }
        let fetchedItem = try? await api.item(id: id)
        if let fetchedItem { await resolveSeriesRatings(for: [fetchedItem]) }
        guard let item = fetchedItem, !isBlocked(item) else {
            // A Spotlight/Siri/widget tile can outlive the truth: the title
            // may be blocked for the ACTIVE profile (stale index) or gone
            // from the server. A silent no-op reads as a broken tap — say
            // why, on the same alert surface as the group-play failure.
            downloadError = AppCopy(mode: uiMode).deepLinkUnavailable
            return
        }
        if host == "play" {
            // Land the detail behind the player so closing it doesn't dump
            // the viewer wherever the app last was.
            showDetail?(item)
            // An explicit deep-link play is a deliberate content CHANGE, not
            // Up Next chaining — a sleep timer armed for whatever was
            // playing before must not govern the new show.
            sleepTimerMode = .off
            sleepTimerOption = .off
            play(item)
        } else {
            showDetail?(item)
        }
    }

    /// Replays a stashed deep link once a session is active, online, and no
    /// entry/parental overlay is up (an ineligible replay leaves the stash
    /// in place for the next trigger). Called after every successful session
    /// entry path, on overlay dismissal, and when a resolve brings the
    /// connection back; a no-op with nothing stashed.
    func replayPendingDeepLink() async {
        guard let url = pendingDeepLink, profile != nil, !offline,
              !deepLinkBlockingOverlayUp
        else { return }
        pendingDeepLink = nil
        await openDeepLink(url)
    }

    /// Drops a stashed deep link at a session boundary — a stale link must
    /// never replay into a different profile/server session.
    private func clearPendingDeepLink() {
        pendingDeepLink = nil
    }

    // MARK: - Resume

    /// Merges each item's server-side resume position (`UserData`) into the
    /// local `continueStates`, preferring whichever side is NEWER —
    /// `LastPlayedDate` for the server vs `updatedAt` locally. This is what
    /// makes cross-device resume real: pause on the TV, pick up on the iPad.
    /// Called on play, on Keep Watching refresh, and when detail screens
    /// load episodes (so their Resume labels reflect the merged value).
    public func mergeServerResume(_ items: [MediaItem]) {
        for item in items {
            guard let userData = item.userData else { continue }
            let merged = Self.mergedResume(
                local: continueStates[item.id],
                serverPositionSeconds: userData.playbackPositionTicks
                    .map { JellyfinTicks.seconds(from: $0) },
                serverDurationSeconds: item.runTimeTicks
                    .map { JellyfinTicks.seconds(from: $0) },
                serverLastPlayed: userData.lastPlayed
            )
            if merged != continueStates[item.id] {
                if let merged {
                    continueStates[item.id] = merged
                } else {
                    continueStates.removeValue(forKey: item.id)
                }
            }
        }
    }

    /// How much newer the server's `LastPlayedDate` must be before it beats
    /// the local state — device/server clocks drift a little, and a merge
    /// that flip-flops on sub-second skew loses real local positions.
    static let serverResumeClockSkewTolerance: TimeInterval = 2

    /// Pure merge rule. The newer side wins:
    /// - No local state → the server position (when it has one AND a known
    ///   duration — a duration-less entry can't compute a fraction and
    ///   would poison Resume labels, so it is never written).
    /// - No server position and the server isn't provably newer → local.
    /// - Both → compare `serverLastPlayed` to `local.updatedAt` (with a
    ///   small clock-skew tolerance); a server side with no date can't
    ///   prove it's newer, so local wins.
    /// - A NEWER server side with no position (watched to the end elsewhere)
    ///   clears the local resume — returning nil means "remove". A newer
    ///   server position with UNKNOWN duration keeps local instead (the
    ///   unusable entry is skipped, not promoted into a delete).
    static func mergedResume(
        local: ResumeState?,
        serverPositionSeconds: Double?,
        serverDurationSeconds: Double?,
        serverLastPlayed: Date?
    ) -> ResumeState? {
        let serverState: ResumeState? = serverPositionSeconds.flatMap { position in
            let duration = serverDurationSeconds ?? local?.durationSeconds ?? 0
            guard position > 0, duration > 0 else { return nil }
            return ResumeState(
                positionSeconds: position,
                durationSeconds: duration,
                updatedAt: serverLastPlayed ?? .distantPast
            )
        }
        guard let local else { return serverState }
        guard let serverLastPlayed,
              serverLastPlayed > local.updatedAt.addingTimeInterval(Self.serverResumeClockSkewTolerance)
        else { return local }
        if let position = serverPositionSeconds, position > 0 {
            // Newer server position, but no usable duration → skip the
            // write and keep local rather than clobbering it.
            return serverState ?? local
        }
        return nil
    }

    public func setResume(itemID: String, positionSeconds: Double, durationSeconds: Double) {
        continueStates[itemID] = ResumeState(
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            updatedAt: Date()
        )
    }

    public func clearResume(itemID: String) {
        continueStates.removeValue(forKey: itemID)
    }

    public func resumeFraction(for itemID: String) -> Double? {
        continueStates[itemID]?.fraction
    }

    // MARK: - Favorites

    public func isFavorite(_ item: MediaItem) -> Bool {
        favorites.contains(item.id)
    }

    /// Flips locally (and persists) immediately; syncs to the server best-effort.
    public func toggleFavorite(_ item: MediaItem) {
        let nowFavorite = !favorites.contains(item.id)
        if nowFavorite {
            favorites.insert(item.id)
        } else {
            favorites.remove(item.id)
        }
        // The favourites GRID is a cached query whose membership just
        // changed. The badge everywhere else reads `favorites` directly and
        // is already right; this is the one cached answer that is not.
        gridCache.remove(Self.gridCacheKey(.favorites))
        // Held until the write settles so a refresh answer racing it can't
        // revert the heart; the timestamp covers an answer that was
        // already on its way when the write finished.
        let itemID = item.id
        pendingFavoriteWrites[itemID] = nowFavorite
        favoriteToggledAt[itemID] = Date()
        let api = self.api
        let name = item.name
        favoriteSyncTask = Task { [weak self] in
            do {
                try await api.setFavorite(itemID: itemID, isFavorite: nowFavorite)
                guard let self, self.pendingFavoriteWrites[itemID] == nowFavorite else { return }
                self.pendingFavoriteWrites[itemID] = nil
            } catch {
                // Review M3: a swallowed failure left the heart out of step
                // with the server, and the next refresh's merge silently
                // re-hearted (or never shared) it. Put the heart back the
                // way the server has it and say so, as `setPlayed` does. A
                // newer toggle of the same title owns the state instead.
                guard let self, self.pendingFavoriteWrites[itemID] == nowFavorite else { return }
                self.pendingFavoriteWrites[itemID] = nil
                if nowFavorite {
                    self.favorites.remove(itemID)
                } else {
                    self.favorites.insert(itemID)
                }
                self.gridCache.remove(Self.gridCacheKey(.favorites))
                let copy = AppCopy(mode: self.uiMode)
                Announce.post(copy.favoriteSyncFailed(name))
                self.downloadError = copy.favoriteSyncFailed(name)
            }
        }
    }

    /// The in-flight server write from the last `toggleFavorite`, for tests.
    public private(set) var favoriteSyncTask: Task<Void, Never>?

    // MARK: - Watched state

    /// Whether an item reads as watched: a flip made this session wins,
    /// else the server's `userData.played` on the dto in hand.
    public func isPlayed(_ item: MediaItem) -> Bool {
        Self.resolvedPlayed(override: playedOverrides[item.id], userData: item.userData)
    }

    /// The "NEW" badge rule: added to the server within
    /// `MediaItem.newArrivalWindow` and not yet started — not watched (by this
    /// device's override or the server's flag) and no resume progress, local or
    /// server-side (`PlayedPercentage` also covers a series with some episodes
    /// seen). A title halfway through is Keep Watching, not new. Pure over
    /// `item` + the store's play state, so every card in every row and grid
    /// asks the same question.
    public func showsNewBadge(_ item: MediaItem, now: Date = Date()) -> Bool {
        guard item.isNewArrival(now: now), !isPlayed(item) else { return false }
        if (resumeFraction(for: item.id) ?? 0) > 0 { return false }
        let data = item.userData
        return (data?.playbackPositionTicks ?? 0) <= 0 && (data?.playedPercentage ?? 0) <= 0
    }

    /// Pure watched-badge rule, exposed for tests.
    static func resolvedPlayed(override: Bool?, userData: UserItemData?) -> Bool {
        override ?? (userData?.played == true)
    }

    /// Prune rule for a server-answered refresh: an override whose fresh dto
    /// reports the same played state is spent — the server caught up, drop
    /// it so it can't shadow a later change made elsewhere. Overrides for
    /// items absent from the fresh fetch stay (their cached dtos may still
    /// be stale). Pure, exposed for tests.
    static func prunedOverrides(
        _ overrides: [String: Bool],
        freshItems: [MediaItem]
    ) -> [String: Bool] {
        var freshPlayed: [String: Bool] = [:]
        for item in freshItems { freshPlayed[item.id] = item.userData?.played == true }
        return overrides.filter { id, value in freshPlayed[id] != value }
    }

    /// The in-flight server sync from the last `setPlayed` — tests await it
    /// instead of polling; the UI never blocks on it.
    public private(set) var playedSyncTask: Task<Void, Never>?

    /// Mark watched/unwatched: flips locally (then announces) and syncs to
    /// the server best-effort — a failed sync gets a follow-up "couldn't
    /// sync" announcement. Marking watched also clears the resume position —
    /// a finished item must not keep offering "Resume".
    ///
    /// Identity-gated: only a grown-up PROFILE may bulk-flip
    /// watched state; the cosmetic "Grown-up look" grants nothing.
    ///
    /// `children`: for a series/box set, the currently-loaded episodes or
    /// members (the detail screen has them in hand) — their overrides flip
    /// too so already-rendered lists read coherently. The server needs only
    /// the group id (Jellyfin cascades the mark to children itself).
    public func setPlayed(_ item: MediaItem, played: Bool, children: [MediaItem] = []) {
        guard profileIsGrownUp else { return }
        var flipped: Set<String> = [item.id]
        playedOverrides[item.id] = played
        for child in children where !child.isGroup {
            playedOverrides[child.id] = played
            flipped.insert(child.id)
        }
        if played {
            for id in flipped { clearResume(itemID: id) }
            // Finished cards leave Keep Watching / Next Up immediately — the
            // post-sync refresh below is the authoritative pass.
            removeFromActivityRows(ids: flipped)
        }
        // Announce only after every local flip above has been applied.
        let copy = AppCopy(mode: uiMode)
        Announce.post(played ? copy.markedWatched(item.name) : copy.markedUnwatched(item.name))
        let api = self.api
        let itemID = item.id
        playedSyncTask = Task { [weak self] in
            do {
                try await api.markPlayed(itemID: itemID, played: played)
                // Light refresh so Keep Watching / Next Up / badges pick up
                // the server's now-agreeing truth (which also prunes the
                // spent overrides).
                await self?.refreshContent()
            } catch {
                // The optimistic flip was already announced — own the miss
                // (the shared alert surface RootView host shows it).
                Announce.post(copy.watchedSyncFailed)
                self?.downloadError = copy.watchedSyncFailed
            }
        }
    }

    /// Drops ids from the in-memory Keep Watching / Next Up rows (an item
    /// just marked watched must not keep offering itself). In-memory only —
    /// the persisted rows are rewritten by the next refresh.
    private func removeFromActivityRows(ids: Set<String>) {
        homeRows = homeRows.compactMap { row in
            switch row.kind {
            case .keepWatching, .nextUp:
                let remaining = row.items.filter { !ids.contains($0.id) }
                guard !remaining.isEmpty else { return nil }
                return HomeRow(title: row.title, kind: row.kind, items: remaining)
            case .favorites, .recentlyAdded, .library, .tag, .genre:
                return row
            }
        }
    }

    // MARK: - Surprise me

    /// Kids can hammer the die — repeat taps inside this window collapse
    /// into the first pick instead of a request storm.
    public static let surpriseDebounceSeconds: TimeInterval = 2
    private var lastSurpriseAt: Date?

    /// Pool bound: one server-shuffled page (`SortBy=Random`) instead of the
    /// whole library, cached for 5 minutes — repeat rolls re-shuffle locally.
    /// (Chosen over a random offset: a single query, no count round-trip.)
    static let surprisePoolLimit = 200
    static let surprisePoolTTL: TimeInterval = 300
    private var surprisePool: (items: [MediaItem], fetchedAt: Date)?

    /// Picks a random eligible item and plays it through the full `play()`
    /// path (rating checks, group resolution). Online: a bounded random
    /// sample of what the profile may see; offline: completed downloads.
    /// Announces the pick.
    public func surpriseMe(now: Date = Date()) async {
        if let last = lastSurpriseAt,
           now.timeIntervalSince(last) < Self.surpriseDebounceSeconds {
            return
        }
        let pool = visibleItems(await surprisePoolItems(now: now))
        guard let pick = pool.randomElement() else { return }
        // Only a successful roll stamps the debounce — an empty pool must
        // not swallow the retry a kid makes right after a download lands.
        lastSurpriseAt = now
        play(pick)
        // Announce after handing the pick to play(). (A group pick resolves
        // its child async; the title spoken is the group the kid will see.)
        let copy = AppCopy(mode: uiMode)
        Announce.post(copy.surprisePlaying(pick.name))
        if readAloudActive { ReadAloud.shared.speak(copy.surprisePlaying(pick.name)) }
    }

    /// The roll pool. Offline: completed downloads (via the grid fallback).
    /// Online: the bounded random page above, cached per profile.
    private func surprisePoolItems(now: Date) async -> [MediaItem] {
        guard !offline else {
            return await items(for: GridSpec(title: "", kind: .everything))
        }
        if let surprisePool,
           now.timeIntervalSince(surprisePool.fetchedAt) < Self.surprisePoolTTL {
            return surprisePool.items
        }
        let fetched = (try? await api.items(ItemQuery(
            includeItemTypes: [.movie, .series, .video],
            sortBy: "Random",
            limit: Self.surprisePoolLimit
        ))) ?? []
        if !fetched.isEmpty { surprisePool = (fetched, now) }
        return fetched
    }

    // MARK: - Theme-song ambience (tvOS detail)

    /// Session-scoped memo of resolved theme URLs BY ITEM ID — including
    /// negative results (`.some(nil)`): most libraries have themes for only
    /// a handful of shows, and without the negative memo every detail visit
    /// re-asks the server just to stay silent. Cleared on profile/server
    /// switches and sign-out (see `enterSession`/`signOut`). Transient
    /// failures (offline, request error) are NOT cached — only answers.
    private var themeSongURLCache: [String: URL?] = [:]

    /// Stream URL of the item's first theme song, or nil when the server
    /// has none / is unreachable. Best-effort — the detail screen simply
    /// stays silent. Memoized per item for the session (see cache above).
    public func themeSongURL(for item: MediaItem) async -> URL? {
        // Offline first, memo second: a cached stream URL is useless (and
        // wrong to hand out) without the server — offline stays silent.
        guard !offline else { return nil }
        if let cached = themeSongURLCache[item.id] { return cached }
        guard let songs = try? await api.themeMedia(itemID: item.id) else { return nil }
        let url = songs.first.flatMap { api.audioStreamURL(itemID: $0.id) }
        // `updateValue` (not subscript) so a nil URL is STORED as the
        // negative answer instead of read as a removal.
        themeSongURLCache.updateValue(url, forKey: item.id)
        return url
    }

    // MARK: - Detail enrichment (extras / similar / cast & crew)

    /// Everything a person is credited on (`PersonIds=`), newest first, for
    /// a cast/crew page. Filtered through `visibleItems`, so a kid
    /// never sees an R title in a filmography — keep showing the result as
    /// is; don't refetch around it. Offline: an empty success. An online
    /// failure is `.failure` so the screen can offer a retry.
    public func fetchPersonItems(
        personID: String,
        policy: CachePolicy = .useCache
    ) async -> Result<[MediaItem], QueryError> {
        await fetchDiscoveryItems(key: "person|\(personID)", policy: policy) {
            ItemQuery(
                includeItemTypes: [.movie, .series, .video],
                sortBy: "PremiereDate,SortName",
                sortOrder: "Descending,Ascending",
                personIDs: [personID]
            )
        }
    }

    /// Everything from one studio (`StudioIds=`, ids from
    /// `MediaItem.studios`), newest first. Same rules as `fetchPersonItems`.
    public func fetchStudioItems(
        studioID: String,
        policy: CachePolicy = .useCache
    ) async -> Result<[MediaItem], QueryError> {
        await fetchDiscoveryItems(key: "studio|\(studioID)", policy: policy) {
            ItemQuery(
                includeItemTypes: [.movie, .series, .video],
                sortBy: "PremiereDate,SortName",
                sortOrder: "Descending,Ascending",
                studioIDs: [studioID]
            )
        }
    }

    private func fetchDiscoveryItems(
        key: String,
        policy: CachePolicy,
        query: () -> ItemQuery
    ) async -> Result<[MediaItem], QueryError> {
        guard !offline else { return .success([]) }
        if policy == .useCache, let cached = discoveryCache.value(for: key) {
            return .success(visibleItems(cached))
        }
        do {
            let fetched = try await api.items(query())
            await resolveSeriesRatings(for: fetched)
            discoveryCache.store(fetched, for: key)
            return .success(visibleItems(fetched))
        } catch {
            return .failure(QueryError())
        }
    }

    /// Server-stored trailers of `item` (`/Items/{id}/LocalTrailers`):
    /// ordinary playable items, gated for kids like extras (an unrated
    /// trailer takes its title's rating). No request when the full dto says
    /// there are none (`localTrailerCount == 0`); [] offline or on failure.
    /// Remote (YouTube) trailers are `item.remoteTrailers` — AVKit can't
    /// play those, so they are not returned here.
    public func localTrailers(
        for item: MediaItem,
        policy: CachePolicy = .useCache
    ) async -> [MediaItem] {
        guard !offline, item.localTrailerCount != 0 else { return [] }
        let key = "trailers|\(item.id)"
        let list: [MediaItem]
        if policy == .useCache, let cached = discoveryCache.value(for: key) {
            list = cached
        } else {
            list = (try? await api.localTrailers(itemID: item.id)) ?? []
            discoveryCache.store(list, for: key)
        }
        return list.filter { !isExtraBlocked($0, parent: item) }
    }

    /// Server-local extras (sing-alongs, behind-the-scenes): ordinary
    /// playable items. [] offline or on any failure — the row simply
    /// doesn't render. Rating limits apply (see `isExtraBlocked`).
    public func specialFeatures(
        for item: MediaItem,
        policy: CachePolicy = .useCache
    ) async -> [MediaItem] {
        guard !offline else { return [] }
        let list: [MediaItem]
        if policy == .useCache, let cached = extrasCache.value(for: item.id) {
            list = cached
        } else {
            list = (try? await api.specialFeatures(itemID: item.id)) ?? []
            extrasCache.store(list, for: item.id)
        }
        // Stamped and filtered on READ, not before storing: both depend on
        // the profile, the rating limit and the series ratings, which can
        // change while an entry is still warm.
        //
        // Returned as the stamped copies: an unrated extra
        // carries its parent's effective rating, so `play`, the player's
        // replay and every render-time `visibleItems` judge it exactly as
        // this filter did. Returning the unrated original made a kid's tap
        // a silent no-op and hid FinletTV's Extras row.
        return list
            .map { playableExtra($0, parent: item) }
            .filter { !isBlocked($0) }
    }

    /// `extra` stamped with `parent`'s effective rating when it has none of
    /// its own (the way `FinletTVTrailerButton.playable` treats trailers).
    /// An extra with a rating keeps it. Internal for tests.
    func playableExtra(_ extra: MediaItem, parent: MediaItem) -> MediaItem {
        guard ParentalRating.normalized(extra.officialRating) == nil else { return extra }
        var copy = extra
        copy.officialRating = ParentalRating.effectiveRating(
            of: parent, seriesRating: seriesRating(for: parent)
        )
        return copy
    }

    /// Kid rating rule for extras: extras almost never carry their own
    /// rating, and unrated is hidden from kids, which would hide
    /// every extra. So for kid profiles an unrated extra INHERITS the parent
    /// item's (effective) rating — it is exactly as
    /// admissible as the feature it belongs to (an unrated extra of a
    /// blocked parent stays blocked; of a visible parent, visible). Extras
    /// with their own rating pass the normal filter on it. Grown-up
    /// profiles are unchanged. Internal for tests.
    func isExtraBlocked(_ extra: MediaItem, parent: MediaItem) -> Bool {
        isBlocked(playableExtra(extra, parent: parent))
    }

    /// "More like this" — respects the profile's rating filter.
    public func similarItems(
        for item: MediaItem,
        limit: Int = 12,
        policy: CachePolicy = .useCache
    ) async -> [MediaItem] {
        guard !offline else { return [] }
        let key = "\(item.id)|\(limit)"
        let list: [MediaItem]
        if policy == .useCache, let cached = similarCache.value(for: key) {
            list = cached
        } else {
            list = (try? await api.similar(itemID: item.id, limit: limit)) ?? []
            similarCache.store(list, for: key)
        }
        return visibleItems(list)
    }

    /// Cast & crew from the full item dto (listing responses omit People).
    public func people(
        for item: MediaItem,
        policy: CachePolicy = .useCache
    ) async -> [PersonInfo] {
        if let people = item.people, !people.isEmpty { return people }
        guard !offline else { return [] }
        if policy == .useCache, let cached = peopleCache.value(for: item.id) {
            return cached
        }
        let people = (try? await api.item(id: item.id))?.people ?? []
        peopleCache.store(people, for: item.id)
        return people
    }

    // MARK: - Downloads facade

    private var storageAlertedRequests: Set<String> = []

    public func handleDownloadFailed(_ record: DownloadRecord) {
        guard record.failureReason == .insufficientStorage else { return }
        let requestID = record.seriesID ?? record.itemID
        guard storageAlertedRequests.insert(requestID).inserted else { return }
        downloadError = AppCopy(mode: uiMode).notEnoughStorage(name: record.item.name)
    }

    private func canSaveAll(_ items: [MediaItem], quality: DownloadQuality, name: String) async -> Bool {
        // Plans are fetched together: one at a time, a long series would sit
        // for seconds after the tap before anything visibly started.
        let api = self.api
        let sizes = await withTaskGroup(of: Int64?.self) { group in
            for item in items {
                group.addTask { (try? await api.downloadPlan(for: item, quality: quality))?.expectedBytes }
            }
            var collected: [Int64] = []
            for await size in group {
                if let size, size > 0 { collected.append(size) }
            }
            return collected
        }
        var knownBytes: Int64 = 0
        for expected in sizes {
            let (sum, overflow) = knownBytes.addingReportingOverflow(expected)
            knownBytes = overflow ? Int64.max : sum
        }
        guard downloads.hasCapacity(forExpectedBytes: knownBytes) else {
            downloadError = AppCopy(mode: uiMode).notEnoughStorage(name: name)
            return false
        }
        return true
    }

    /// Per-item record; for a group (Series / BoxSet), an aggregate over its
    /// child records (done iff all done, otherwise downloading with mean
    /// progress).
    public func downloadState(for item: MediaItem) -> DownloadRecord? {
        guard item.isGroup else { return downloadsByID[item.id] }
        let children = downloadsByID.values.filter { $0.seriesID == item.id }
        guard !children.isEmpty else { return nil }
        let allDone = children.allSatisfy { $0.phase == .done }
        let meanProgress = children
            .reduce(0.0) { $0 + ($1.phase == .done ? 1.0 : $1.progress) }
            / Double(children.count)
        return DownloadRecord(
            itemID: item.id,
            phase: allDone ? .done : .downloading,
            progress: allDone ? 1 : meanProgress,
            item: item,
            seriesID: item.id
        )
    }

    /// Movie/episode: one task. Series/collection: fetch the children and
    /// enqueue each, linked by seriesID for the aggregate. A BoxSet itself is
    /// never enqueued — it has no media of its own, so the old single-item
    /// path 404'd against /Videos/{boxSetID}/stream.
    /// `quality` overrides the global default for this one request (the
    /// per-download menu); nil falls back to `settings.quality`.
    public func requestDownload(_ item: MediaItem, quality: DownloadQuality? = nil) async {
        guard !isBlocked(item) else { return }
        let quality = quality ?? settings.quality
        if item.isSeries {
            storageAlertedRequests.remove(item.id)
            guard let episodes = try? await api.episodes(seriesID: item.id) else {
                // "Save all" must never fail silently — the kid tapped a
                // button and nothing happened. Surface it.
                downloadError = AppCopy(mode: uiMode).saveAllFailed
                return
            }
            await resolveSeriesRatings(for: [item] + episodes)
            let eligible = episodes.filter { downloadsByID[$0.id] == nil && !isBlocked($0) }
            guard await canSaveAll(eligible, quality: quality, name: item.name) else { return }
            // Saved with each record so the kid gate can judge it offline.
            let savedRating = ParentalRating.normalized(item.officialRating)
                ?? seriesRating(forSeriesID: item.id)
            for episode in eligible {
                downloads.enqueue(
                    item: episode,
                    seriesID: item.id,
                    seriesRating: savedRating,
                    quality: quality,
                    wifiOnly: settings.wifiOnly,
                    mediaSourceID: nil
                )
            }
        } else if item.isCollection {
            storageAlertedRequests.remove(item.id)
            let members = await collectionItems(for: item)
            if members.isEmpty {
                downloadError = AppCopy(mode: uiMode).saveAllFailed
                return
            }
            let eligible = members.filter { !$0.isGroup && downloadsByID[$0.id] == nil && !isBlocked($0) }
            guard await canSaveAll(eligible, quality: quality, name: item.name) else { return }
            for member in eligible {
                downloads.enqueue(
                    item: member,
                    seriesID: item.id,
                    quality: quality,
                    wifiOnly: settings.wifiOnly
                )
            }
        } else {
            storageAlertedRequests.remove(item.seriesId ?? item.id)
            // Re-fetch the full item first: grid/collection listings carry
            // trimmed metadata and the record's snapshot is what offline
            // browsing renders from.
            let resolved = (try? await api.item(id: item.id)) ?? item
            // An episode's record keeps its series' rating.
            var seriesRating: String?
            if resolved.type == .episode, let seriesID = resolved.seriesId ?? item.seriesId, !seriesID.isEmpty {
                if self.seriesRating(forSeriesID: seriesID) == nil {
                    await resolveSeriesRatingsOnly(for: [resolved])
                }
                seriesRating = self.seriesRating(forSeriesID: seriesID)
            }
            downloads.enqueue(
                item: resolved,
                seriesID: item.seriesId,
                seriesRating: seriesRating,
                quality: quality,
                wifiOnly: settings.wifiOnly,
                mediaSourceID: preferredMediaSourceID(for: item)
            )
        }
    }

    /// File type / size / resolution / codecs for a single playable item's
    /// primary media source, for the detail info line and download menu.
    /// Online-only; nil for groups (series/collections have no media of their
    /// own) and when the server can't be reached.
    public func mediaInfo(
        for item: MediaItem,
        policy: CachePolicy = .useCache
    ) async -> VideoMediaInfo? {
        guard let sources = await playbackSources(for: item, policy: policy),
              let source = MediaSourceInfo.select(sources, id: preferredMediaSourceID(for: item))
        else { return nil }
        let streams = source.mediaStreams ?? []
        let video = streams.first { $0.type?.lowercased() == "video" }
        let audio = streams.first { $0.type?.lowercased() == "audio" && $0.isDefault == true }
            ?? streams.first { $0.type?.lowercased() == "audio" }
        return VideoMediaInfo(
            container: source.container,
            sizeBytes: source.size,
            width: video?.width,
            height: video?.height,
            videoCodec: video?.codec,
            audioCodec: audio?.codec,
            audioChannels: audio?.channels
        )
    }

    /// The versions of a single playable item to choose between (2D / 3D …);
    /// empty when it has one, which is nearly every title. Rides on the same
    /// PlaybackInfo call `mediaInfo` already makes — one fetch, cached.
    public func mediaVersions(
        for item: MediaItem,
        policy: CachePolicy = .useCache
    ) async -> [MediaVersion] {
        guard let sources = await playbackSources(for: item, policy: policy) else { return [] }
        return MediaVersions.offered(from: sources)
    }

    /// Every media source the server lists for `item`, cached per item.
    /// Online-only; nil for groups and when the server can't be reached.
    private func playbackSources(
        for item: MediaItem,
        policy: CachePolicy
    ) async -> [MediaSourceInfo]? {
        guard !offline, !item.isGroup else { return nil }
        if policy == .useCache, let cached = mediaSourcesCache.value(for: item.id) {
            return cached
        }
        guard let info = try? await api.playbackInfo(itemID: item.id),
              !info.mediaSources.isEmpty
        else { return nil }
        mediaSourcesCache.store(info.mediaSources, for: item.id)
        return info.mediaSources
    }

    /// Rough download size for a quality tier. Original = the source's own
    /// size; transcoded tiers ≈ bitrate × runtime. nil when unknown.
    public func estimatedDownloadBytes(
        for item: MediaItem,
        quality: DownloadQuality,
        sourceSize: Int64?
    ) -> Int64? {
        if quality.isOriginal { return sourceSize }
        guard let ticks = item.runTimeTicks, ticks > 0 else { return nil }
        let seconds = Double(ticks) / 10_000_000
        return Self.transcodeEstimate(
            maxBitrate: quality.estimatedBitrate,
            seconds: seconds,
            sourceSize: sourceSize
        )
    }

    /// Bitrate × runtime, CAPPED AT THE SOURCE.
    ///
    /// The cap is the whole rule. `maxBitrate` is a ceiling the server is
    /// asked to stay under, not a target it fills: a 1.97 Mbps file asked for
    /// "High" (12 Mbps) already satisfies the ceiling, so nothing is
    /// re-encoded and the download is the source. Without the cap the menu
    /// quoted the arithmetic anyway — a 109-minute film at 12 Mbps is 9.8 GB,
    /// offered next to an Original of 1.61 GB, which is not a choice anyone
    /// can make sense of and describes a download that cannot happen.
    ///
    /// Transcoding never adds detail, so the source size is a genuine upper
    /// bound rather than a heuristic.
    static func transcodeEstimate(
        maxBitrate: Int,
        seconds: Double,
        sourceSize: Int64?
    ) -> Int64? {
        let projected = Int64(Double(maxBitrate) / 8.0 * seconds)
        guard let sourceSize, sourceSize > 0 else { return projected }
        return min(projected, sourceSize)
    }

    /// The tiers worth putting in front of someone for this source.
    ///
    /// A tier whose projected size is not below the source cannot produce a
    /// smaller file, so it is the same download as Original wearing a
    /// different name and a made-up number. Offering three prices for one
    /// thing is the part that reads as unfinished.
    ///
    /// Original is always offered. Without a runtime or a source size there
    /// is nothing to compare against, so everything is offered — the old
    /// behaviour, for the case where we genuinely cannot tell.
    static func offeredDownloadQualities(
        runtimeTicks: Int64?,
        sourceSize: Int64?
    ) -> [DownloadQuality] {
        guard let ticks = runtimeTicks, ticks > 0,
              let sourceSize, sourceSize > 0
        else { return DownloadQuality.allCases }
        return DownloadQuality.allCases.filter { quality in
            quality.isOriginal
                || quality.shrinks(runtimeTicks: ticks, sourceSize: sourceSize) == true
        }
    }

    /// Why the menu has a single row. When every smaller tier was dropped,
    /// Original alone looks like a missing feature; one line says the file is
    /// already small. nil whenever there is a real choice.
    static func onlyOriginalNote(offered: [DownloadQuality]) -> String? {
        offered == [.original]
            ? "Already a small file, so there's no smaller copy to make."
            : nil
    }

    /// Cancels in-flight downloads / deletes completed ones. For a group
    /// (Series / BoxSet), applies to every child record linked to it.
    public func cancelOrDelete(_ item: MediaItem) {
        let records: [DownloadRecord]
        if item.isGroup {
            records = downloadsByID.values.filter { $0.seriesID == item.id }
        } else {
            records = downloadsByID[item.id].map { [$0] } ?? []
        }
        for record in records {
            if record.phase == .done {
                downloads.delete(itemID: record.itemID)
            } else {
                downloads.cancel(itemID: record.itemID)
            }
        }
    }

    // MARK: - Group downloads (series / collections)
    //
    // `cancelOrDelete` on a group removes EVERYTHING linked to it, finished
    // episodes included — the right call for "remove this show", the wrong one
    // for "stop downloading the rest". These act on the unfinished children
    // only and leave what is already saved alone.

    /// The child records linked to `group`.
    public func downloadRecords(forGroup group: MediaItem) -> [DownloadRecord] {
        downloadsByID.values.filter { $0.seriesID == group.id }
    }

    public func downloadSummary(forGroup group: MediaItem) -> GroupDownloadSummary {
        GroupDownloadSummary(records: downloadRecords(forGroup: group))
    }

    /// What the series' single download button should show.
    ///
    /// `downloadState(for:)` calls a group "done" as soon as every record that
    /// EXISTS is done — so saving one episode of a twenty-episode show flips
    /// the whole series to "Downloaded". `totalMembers` (the episodes the
    /// detail screen has loaded) lets a partially saved show read as not
    /// downloaded yet; nil (offline / not loaded) keeps the old rule, which is
    /// right when the manifest is the whole list.
    public func groupDownloadState(for group: MediaItem, totalMembers: Int?) -> DownloadRecord? {
        let children = downloadRecords(forGroup: group)
        guard !children.isEmpty else { return nil }
        let summary = GroupDownloadSummary(records: children)
        let progress = children
            .reduce(0.0) { $0 + ($1.phase == .done ? 1.0 : $1.progress) } / Double(children.count)

        func state(_ phase: DownloadPhase, _ progress: Double) -> DownloadRecord {
            DownloadRecord(itemID: group.id, phase: phase, progress: progress, item: group, seriesID: group.id)
        }
        if summary.inFlight > 0 { return state(.downloading, progress) }
        if summary.paused > 0 { return state(.paused, progress) }
        if summary.failed > 0 { return state(.failed, progress) }
        if let totalMembers, totalMembers > children.count { return nil }
        return state(.done, 1)
    }

    /// Cancels every unfinished child of `group` and KEEPS the finished ones.
    /// For a series it also switches auto-save-next off, so the episode that
    /// is about to finish cannot queue the next one behind the user's back.
    public func stopUnfinishedDownloads(forGroup group: MediaItem) {
        for record in downloadRecords(forGroup: group) where record.phase != .done {
            downloads.cancel(itemID: record.itemID)
        }
        if group.isSeries { autoSaveNext[group.id] = false }
    }

    /// Pauses the in-flight children of `group` (non-destructive).
    public func pauseDownloads(forGroup group: MediaItem) {
        let inFlight = downloadRecords(forGroup: group)
            .filter { $0.phase == .queued || $0.phase == .downloading }
        for record in inFlight { downloads.pause(itemID: record.itemID) }
        if !inFlight.isEmpty { Announce.post(AppCopy(mode: uiMode).downloadPaused(name: group.name)) }
    }

    /// Continues the paused children and retries the failed ones. A paused
    /// download picks up from its resume data; one without a usable blob (or a
    /// failed one) goes back through a fresh enqueue, which still reuses any
    /// resume file it finds. Records already done are never touched.
    public func resumeDownloads(forGroup group: MediaItem) {
        for record in downloadRecords(forGroup: group) {
            switch record.phase {
            case .paused:
                if !downloads.resume(itemID: record.itemID) { reenqueue(record) }
            case .failed:
                reenqueue(record)
            case .queued, .downloading, .done:
                break
            }
        }
        Announce.post(AppCopy(mode: uiMode).downloadResumed(name: group.name))
    }

    private func reenqueue(_ record: DownloadRecord) {
        downloads.enqueue(
            item: record.item,
            seriesID: record.seriesID,
            seriesRating: record.seriesRating,
            quality: settings.quality,
            wifiOnly: settings.wifiOnly,
            mediaSourceID: record.mediaSourceID
        )
    }

    /// Every download that is not finished, across all titles.
    public var unfinishedDownloads: [DownloadRecord] {
        downloadsByID.values.filter { $0.phase != .done }
    }

    /// "Stop all" on the Downloads screen: cancels everything unfinished and
    /// keeps what is saved. Auto-save-next goes off for each affected series.
    public func stopAllUnfinishedDownloads() {
        for record in unfinishedDownloads {
            downloads.cancel(itemID: record.itemID)
            if record.item.type == .episode, let seriesID = record.seriesID ?? record.item.seriesId {
                autoSaveNext[seriesID] = false
            }
        }
    }

    /// Pause an in-flight download (non-destructive — the partial bytes and
    /// resume data stay, so no confirmation is asked).
    public func pauseDownload(_ item: MediaItem) {
        downloads.pause(itemID: item.id)
        Announce.post(AppCopy(mode: uiMode).downloadPaused(name: item.name))
    }

    /// Continue a paused download: from its resume data when the blob is
    /// usable, else a fresh enqueue (which re-plans and still reuses any
    /// resume file it finds).
    public func resumeDownload(_ item: MediaItem) async {
        if !downloads.resume(itemID: item.id) {
            await requestDownload(item)
        }
        Announce.post(AppCopy(mode: uiMode).downloadResumed(name: item.name))
    }

    public func clearAllDownloads() {
        downloads.deleteAll()
    }

    public var storageBytesUsed: Int64 {
        downloads.totalBytesUsed
    }

    // MARK: - Auto-next

    public func setAutoNext(seriesID: String, on: Bool) {
        autoNext[seriesID] = on
    }

    public func setAutoSaveNext(seriesID: String, on: Bool) {
        autoSaveNext[seriesID] = on
    }

    /// Wired to `downloads`'s completion callback. When auto-save-next is on
    /// for the record's series — the per-series switch only — enqueues JUST
    /// the next not-yet-downloaded episode by IndexNumber.
    public func handleDownloadCompleted(_ record: DownloadRecord) async {
        guard let seriesID = record.seriesID,
              autoDownloadNextEnabled(forSeries: seriesID),
              let currentIndex = record.item.indexNumber,
              let episodes = try? await api.episodes(seriesID: seriesID)
        else { return }
        // A kid's auto-save must pass the same gate as a manual save.
        await resolveSeriesRatings(for: episodes)
        let next = episodes
            .filter { !isBlocked($0) }
            .filter { ($0.indexNumber ?? Int.max) > currentIndex }
            .sorted { ($0.indexNumber ?? Int.max) < ($1.indexNumber ?? Int.max) }
            .first { downloadsByID[$0.id] == nil }
        guard let next else { return }
        downloads.enqueue(
            item: next,
            seriesID: seriesID,
            seriesRating: seriesRating(forSeriesID: seriesID) ?? record.seriesRating,
            quality: settings.quality,
            wifiOnly: settings.wifiOnly,
            mediaSourceID: nil
        )
    }

    // MARK: - Next-episode autoplay / auto-download
    // Two mechanisms share the per-series toggle and the global default but
    // are otherwise independent:
    // - autoPlayNextEnabled governs Up Next CHAINING only (the player).
    // - autoDownloadNextEnabled governs auto-SAVING the next episode only
    //   (the download manager's completion hook).
    // The profile-level "Autoplay next episode" row affects playback only —
    // it must never silently switch downloads on or off.

    /// Whether the player should chain into the next episode: the
    /// per-series toggle wins when set, then the profile-level "Autoplay
    /// next episode" setting, then the global default.
    public func autoPlayNextEnabled(forSeries seriesID: String) -> Bool {
        autoNext[seriesID] ?? profileAutoplayNext ?? settings.autoNextGlobal
    }

    /// Whether a completed episode download should enqueue the next one.
    ///
    /// Opt-in, per series, and nothing else. This used to fall back to
    /// `settings.autoNextGlobal`, which defaults ON and is really the Up Next
    /// autoplay switch — so tapping download on ONE episode quietly saved the
    /// next, then the next, until the whole series was on the device. Neither
    /// the global autoplay setting nor the profile autoplay row says anything
    /// about storage, so neither is consulted.
    ///
    /// A series whose old per-series toggle was switched on (`autoNext`)
    /// keeps that choice until the new switch is touched.
    public func autoDownloadNextEnabled(forSeries seriesID: String) -> Bool {
        autoSaveNext[seriesID] ?? (autoNext[seriesID] == true)
    }

    /// The effective profile-level autoplay value the settings row shows.
    public var effectiveAutoplayNext: Bool {
        profileAutoplayNext ?? settings.autoNextGlobal
    }

    /// The tri-state the profile autoplay settings row edits (nil
    /// `profileAutoplayNext` = follow the global default).
    public var autoplayNextChoice: AutoplayNextChoice {
        switch profileAutoplayNext {
        case .none: return .followGlobal
        case .some(true): return .on
        case .some(false): return .off
        }
    }

    public func setAutoplayNextChoice(_ choice: AutoplayNextChoice) {
        switch choice {
        case .followGlobal: profileAutoplayNext = nil
        case .on: profileAutoplayNext = true
        case .off: profileAutoplayNext = false
        }
    }

    /// The episode the player should auto-play when `item` finishes, or nil
    /// when autoplay shouldn't happen (not an episode, auto-next off, no
    /// playable successor). Online: the series' episode list from the server.
    /// Offline: the completed downloads of the series. Rating limits always
    /// apply; offline additionally requires the file on disk.
    public func nextEpisode(after item: MediaItem) async -> MediaItem? {
        guard item.type == .episode, let seriesID = item.seriesId else { return nil }
        guard autoPlayNextEnabled(forSeries: seriesID) else { return nil }

        var episodes: [MediaItem] = []
        if !offline {
            episodes = (try? await api.episodes(seriesID: seriesID)) ?? []
        }
        if episodes.isEmpty {
            episodes = downloadsByID.values
                .filter { ($0.seriesID ?? $0.item.seriesId) == seriesID && $0.phase == .done }
                .map(\.item)
        }

        await resolveSeriesRatings(for: episodes)
        let needsLocalFile = offline
        return Self.nextEpisode(after: item, in: episodes) { candidate in
            guard !self.isBlocked(candidate) else { return false }
            if needsLocalFile {
                return self.downloads.localVideoURL(for: candidate.id) != nil
            }
            return true
        }
    }

    /// Pure ordering: episodes sort by (season, episode index); the next one
    /// is the first eligible episode strictly after `current`. Episodes
    /// without an index can't be ordered and are skipped.
    static func nextEpisode(
        after current: MediaItem,
        in episodes: [MediaItem],
        isEligible: (MediaItem) -> Bool
    ) -> MediaItem? {
        guard let currentIndex = current.indexNumber else { return nil }
        let currentKey = (current.parentIndexNumber ?? 1, currentIndex)
        return episodes
            .compactMap { episode -> (key: (Int, Int), episode: MediaItem)? in
                guard episode.id != current.id, let index = episode.indexNumber else { return nil }
                return ((episode.parentIndexNumber ?? 1, index), episode)
            }
            .filter { $0.key > currentKey }
            .sorted { $0.key < $1.key }
            .first { isEligible($0.episode) }?
            .episode
    }

    // MARK: - Settings gate

    /// After this many wrong guesses the gate locks; successive lockouts
    /// escalate through `gateLockoutDurations` (60s → 5min → 15min) until a
    /// correct answer resets the ladder. Failures, the lockout deadline, and
    /// the escalation level persist in the Keychain (per server, in the blob
    /// namespace) so force-quitting the app never resets the clock.
    public static let maxGateAttempts = 3
    public static let gateLockoutDurations: [TimeInterval] = [60, 300, 900]
    /// The first-lockout duration (kept for existing call sites and tests).
    public static let gateLockoutSeconds: TimeInterval = gateLockoutDurations[0]

    /// Pure escalation rule, exposed for tests.
    static func lockoutDuration(forLevel level: Int) -> TimeInterval {
        gateLockoutDurations[max(0, min(level, gateLockoutDurations.count - 1))]
    }

    /// How long a grown-up unlock stays open WHILE the parent remains on the
    /// settings surface (`keepGateAlive` stretches it there). It is not a
    /// roaming pass: leaving settings, raising the profile picker, or
    /// backgrounding the app relocks immediately.
    public static let gateUnlockSeconds: TimeInterval = 300

    @Published public private(set) var gateLockedUntil: Date?

    /// Persisted lockout bookkeeping (see `maxGateAttempts` doc above).
    private struct GateLockState: Codable {
        var failures = 0
        var lockoutLevel = 0
        var lockedUntil: Date?
    }

    private var gateLockState = GateLockState()
    private var gateLockStateLoaded = false
    private var gateLockStateServerID: String?

    private func gateLockKey(serverID: String) -> String { "gateLock|\(serverID)" }

    /// Lazily hydrates the persisted lockout for the active server on first
    /// gate use (and again after a server switch).
    private func loadGateLockStateIfNeeded() {
        if gateLockStateLoaded && gateLockStateServerID == activeServerID { return }
        gateLockStateLoaded = true
        gateLockStateServerID = activeServerID
        if let serverID = activeServerID,
           let data = keychain.data(key: gateLockKey(serverID: serverID)),
           let state = try? JSONDecoder().decode(GateLockState.self, from: data) {
            gateLockState = state
        } else {
            gateLockState = GateLockState()
        }
        if gateLockedUntil != gateLockState.lockedUntil {
            gateLockedUntil = gateLockState.lockedUntil
        }
    }

    private func persistGateLockState() {
        guard let serverID = activeServerID else { return }
        let key = gateLockKey(serverID: serverID)
        if gateLockState.failures == 0, gateLockState.lockoutLevel == 0,
           gateLockState.lockedUntil == nil {
            keychain.removeData(key: key)
        } else if let data = try? JSONEncoder().encode(gateLockState) {
            keychain.setData(data, key: key)
        }
    }

    /// Seconds until the gate accepts guesses again (0 when not locked out).
    public var gateLockoutRemaining: TimeInterval {
        loadGateLockStateIfNeeded()
        guard let gateLockedUntil else { return 0 }
        return max(0, gateLockedUntil.timeIntervalSinceNow)
    }

    /// When "Lock into Kids Mode" is on, leaving the kid experience
    /// (switching profiles, changing servers) needs the grown-up gate too.
    public var kidsModeLocked: Bool { settings.lockKidsMode && profile != nil }

    /// Whether the settings surface may open without the math gate: the
    /// ACTIVE PROFILE is a grown-up (they authenticated to enter it) or a
    /// parent's gate window is currently open. Gating keys off identity,
    /// never presentation — the "Grown-up look" override (`uiMode`) is
    /// purely cosmetic and must have zero effect here.
    public var settingsAccessGranted: Bool {
        profile?.isGrownUp == true || settingsUnlocked
    }

    /// "Change server" from the profile picker: gated whenever a session is
    /// active OR "Lock into Kids Mode" is on. The latter must hold even with
    /// no active profile (post-sign-out), or the kids-mode lock is trivially
    /// bypassed from the picker.
    public var changeServerNeedsGate: Bool {
        (profile != nil || settings.lockKidsMode) && !settingsUnlocked
    }

    /// The unlock window is scoped to the settings surface: any navigation
    /// that leaves `.settings` out of the route stack relocks immediately.
    /// (`keepGateAlive` only stretches the window while a parent stays ON
    /// settings.)
    private func relockIfLeftSettings() {
        if settingsUnlocked && !router.routeStack.contains(.settings) {
            lockSettings()
        }
    }

    /// "Ask a grown-up" — a single, instant arithmetic problem (add, subtract,
    /// or a small times-table). Trivial for an adult; the 3-strike lockout is
    /// what actually keeps a persistent kid out, not the difficulty.
    public func mathChallenge() -> (question: String, answer: Int) {
        switch Int.random(in: 0...2) {
        case 0:
            let a = Int.random(in: 2...9), b = Int.random(in: 2...9)
            return ("\(a) + \(b)", a + b)
        case 1:
            // Bigger first so the answer is never negative.
            let a = Int.random(in: 5...9), b = Int.random(in: 1...a)
            return ("\(a) − \(b)", a - b)
        default:
            let a = Int.random(in: 2...5), b = Int.random(in: 2...5)
            return ("\(a) × \(b)", a * b)
        }
    }

    @discardableResult
    public func unlockSettings(answer: Int, guess: Int) -> Bool {
        guard gateLockoutRemaining == 0 else { return false }
        let unlocked = answer == guess
        if unlocked {
            openGate()
            resetGateFailures()
        } else {
            registerGateFailure()
        }
        return unlocked
    }

    /// A successful gate/PIN entry resets failures AND the escalation level.
    private func resetGateFailures() {
        loadGateLockStateIfNeeded()
        gateLockState = GateLockState()
        gateLockedUntil = nil
        persistGateLockState()
    }

    /// Shared by the math gate and the PIN gate — both count toward the same
    /// 3-strike lockout, and successive lockouts escalate.
    private func registerGateFailure() {
        loadGateLockStateIfNeeded()
        gateLockState.failures += 1
        if gateLockState.failures >= Self.maxGateAttempts {
            gateLockState.lockedUntil = Date()
                .addingTimeInterval(Self.lockoutDuration(forLevel: gateLockState.lockoutLevel))
            gateLockState.lockoutLevel += 1
            gateLockState.failures = 0
            gateLockedUntil = gateLockState.lockedUntil
        }
        persistGateLockState()
    }

    /// Opens the grown-up gate for a fresh window. Used by the math gate and
    /// by tvOS password entry (which authenticates a real Jellyfin parent).
    public func openGate() {
        openGate(until: Date().addingTimeInterval(Self.gateUnlockSeconds))
    }

    func openGate(until expiry: Date) {
        settingsUnlockExpires = expiry
        scheduleSettingsUnlockExpiryPublish(for: expiry)
    }

    /// Pushes the unlock window forward while a grown-up keeps using the
    /// grown-up area, so it relocks on idle rather than on navigation.
    public func keepGateAlive() {
        guard settingsUnlocked else { return }
        openGate()
    }

    public func lockSettings() {
        settingsUnlockExpiryTask?.cancel()
        settingsUnlockExpiryTask = nil
        settingsUnlockExpires = nil
        parentProofExpires = nil
    }

    private func scheduleSettingsUnlockExpiryPublish(for expiry: Date) {
        settingsUnlockExpiryTask?.cancel()
        settingsUnlockExpiryTask = Task { [weak self] in
            let seconds = max(0, expiry.timeIntervalSinceNow)
            do {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } catch {
                return
            }
            await MainActor.run { [weak self] in
                guard let self,
                      self.settingsUnlockExpires == expiry,
                      expiry <= Date()
                else { return }
                self.settingsUnlockExpires = nil
                self.settingsUnlockExpiryTask = nil
            }
        }
    }

    // MARK: - Parent proof (destructive / parental-config actions)

    /// A pending "prove you're a grown-up" request: the parent PIN when one
    /// is set, else the math gate. `reason` finishes the prompt sentence
    /// ("…to sign out"). Hosted once by RootView.
    public struct ParentProofRequest: Identifiable, Equatable {
        public let id = UUID()
        public let reason: String
        let onProved: () -> Void

        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    @Published public var parentProofRequest: ParentProofRequest?

    /// When the last explicit parent proof expires. Deliberately separate
    /// from the settings window: a kid may open settings via the math gate,
    /// but with a PIN set, destructive actions still demand the PIN.
    private var parentProofExpires: Date?

    private var parentProofValid: Bool {
        guard let parentProofExpires else { return false }
        return parentProofExpires > Date()
    }

    /// Runs `action` behind the parent gate. With a PIN set, only a recent
    /// PIN proof skips the prompt (a grown-up PROFILE alone does not — an
    /// unattended session must not hand a kid the destructive switches).
    /// With no PIN, the math-gate window counts: it is the only wall this
    /// device has, so re-asking inside it would just be friction.
    public func requestParentProof(reason: String, then action: @escaping () -> Void) {
        if parentProofValid || (!parentPINIsSet && settingsAccessGranted) {
            keepGateAlive()
            action()
            return
        }
        parentProofRequest = ParentProofRequest(reason: reason, onProved: action)
    }

    /// The gate view calls this after a successful PIN or math answer.
    public func completeParentProof() {
        guard let request = parentProofRequest else { return }
        parentProofRequest = nil
        parentProofExpires = Date().addingTimeInterval(Self.gateUnlockSeconds)
        request.onProved()
        // The overlay that was deferring a stashed deep link is gone (the
        // replay guards re-check — onProved may have raised another one).
        Task { [weak self] in await self?.replayPendingDeepLink() }
    }

    public func cancelParentProof() {
        parentProofRequest = nil
        // The overlay that was deferring a stashed deep link is gone.
        Task { [weak self] in await self?.replayPendingDeepLink() }
    }

    // MARK: - Helpers

    /// Private IPv4 ranges, `.local`, and localhost are LAN; everything else
    /// (e.g. a Tailscale hostname) is remote. Prefix checks only apply to
    /// literal IPv4 hosts, so a hostname like "10.example.com" stays remote.
    public static func addressType(for url: URL) -> AddressType {
        guard let host = url.host?.lowercased() else { return .remote }
        if host == "localhost" || host.hasSuffix(".local") {
            return .lan
        }
        let octets = host.split(separator: ".")
        guard octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) else {
            return .remote
        }
        if host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") {
            return .lan
        }
        if host.hasPrefix("172."), let second = Int(octets[1]), (16...31).contains(second) {
            return .lan
        }
        return .remote
    }
}
