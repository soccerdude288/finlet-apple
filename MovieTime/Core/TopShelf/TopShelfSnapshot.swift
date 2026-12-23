import Foundation

// MARK: - Top Shelf snapshot
// The Apple TV Home-Screen "previews" (Top Shelf) run in a SEPARATE process
// (the TV Top Shelf extension), which can't see the app's in-memory AppStore,
// Keychain token, or network session. So the app writes a tiny JSON snapshot
// of what to show into a shared App Group container, and the extension just
// reads it. Both the tvOS app target and the extension compile this file.

public struct TopShelfSnapshot: Codable, Equatable {
    public struct Item: Codable, Equatable {
        public var id: String
        public var title: String
        /// Absolute artwork URL on the Jellyfin server (images need no auth).
        public var imageURL: String?
        /// Deep link back into the app, e.g. `finlet://item/<id>`.
        public var displayURL: String
        /// Deep link that starts playback, e.g. `finlet://play/<id>` — the
        /// shelf's play action. Optional so pre-existing snapshots (written
        /// before this field) still decode; the extension then falls back
        /// to `displayURL`.
        public var playURL: String?

        public init(
            id: String,
            title: String,
            imageURL: String?,
            displayURL: String,
            playURL: String? = nil
        ) {
            self.id = id
            self.title = title
            self.imageURL = imageURL
            self.displayURL = displayURL
            self.playURL = playURL
        }
    }

    public struct Section: Codable, Equatable {
        public var title: String
        public var items: [Item]

        public init(title: String, items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    public var sections: [Section]
    public var updatedAt: Date

    public init(sections: [Section], updatedAt: Date) {
        self.sections = sections
        self.updatedAt = updatedAt
    }
}

public extension TopShelfSnapshot {
    /// The iOS Keep Watching widget's picks: the first non-empty section's
    /// items (Keep Watching when the profile has any — the app writes it
    /// first — else Recently Added), capped to what the widget family can
    /// show. The snapshot itself is already kid-safe (fail-closed rating
    /// clamp — see AppStore.topShelfItems), so the widget never re-filters.
    func widgetItems(limit: Int) -> [Item] {
        guard limit > 0 else { return [] }
        guard let section = sections.first(where: { !$0.items.isEmpty }) else { return [] }
        return Array(section.items.prefix(limit))
    }
}

// MARK: - Shared store

/// Reads/writes the snapshot in the App Group container shared between the
/// MovieTime app and its Home Screen widget.
public enum TopShelfStore {
    /// Must match the `com.apple.security.application-groups` entitlement on
    /// BOTH the app and the widget. The build writes it to Info.plist from
    /// `APP_GROUP_ID` in Config/App.xcconfig. Nil in Finlet and FinletTV,
    /// which have no widget.
    public static let appGroupID = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String
    private static let fileName = "topshelf.json"

    /// Test seam: unit tests have no App Group entitlement, so they point the
    /// store at a temp directory to observe writes/clears. Internal — only
    /// the `@testable` test bundle may touch it; never set in app code.
    static var containerURLOverride: URL?

    private static var fileURL: URL? {
        let container = containerURLOverride
            ?? appGroupID.flatMap {
                FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
            }
        return container?.appendingPathComponent(fileName)
    }

    /// False when no App Group container is available (e.g. FinletTV, which
    /// has no widget and no group entitlement) — callers skip the work.
    public static var isAvailable: Bool { fileURL != nil }

    public static func write(_ snapshot: TopShelfSnapshot) {
        guard let url = fileURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    public static func read() -> TopShelfSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(TopShelfSnapshot.self, from: data)
    }

    public static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
