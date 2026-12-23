import Foundation

// MARK: - Avatar collections
// The catalog of avatar icons, loaded from the bundled `avatars.json` (the
// same manifest the Android port copies). Pure Foundation so every target
// can resolve a pick; drawing it is the UI layer's job (`AvatarArtView`).

public struct AvatarIcon: Codable, Hashable, Identifiable {
    /// `<collection>.<slug>`. Permanent: it is stored on the server.
    public let id: String
    /// Spoken label ("Choose Fox"); images carry no text of their own.
    public let name: String
    /// Fallback glyph, and the legacy `avatarEmoji` value older apps read.
    public let emoji: String
    /// Image icons only: the per-icon line of the generation prompt.
    public let subject: String?
    /// Retired: still resolves for devices that picked it, never offered.
    public let hidden: Bool?

    public init(id: String, name: String, emoji: String, subject: String? = nil, hidden: Bool? = nil) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.subject = subject
        self.hidden = hidden
    }
}

public struct AvatarCollection: Codable, Hashable, Identifiable {
    public enum Art: String, Codable { case emoji, image }

    public let id: String
    public let name: String
    public let art: Art
    /// Image collections only: key into the style table in the doc.
    public let style: String?
    /// Retired collections: still resolve, never offered in the picker.
    public let hidden: Bool?
    public let icons: [AvatarIcon]

    public init(
        id: String, name: String, art: Art, style: String? = nil,
        hidden: Bool? = nil, icons: [AvatarIcon]
    ) {
        self.id = id
        self.name = name
        self.art = art
        self.style = style
        self.hidden = hidden
        self.icons = icons
    }
}

/// What a profile's avatar resolves to after the staleness rule.
public struct AvatarSelection: Equatable {
    /// The icon id, if any. May name an icon this build doesn't know yet.
    public var iconID: String?
    /// Always present: what to draw when there is no image.
    public var emoji: String
}

/// What to draw. `image` only when the icon's art is actually bundled.
public enum AvatarArt: Equatable {
    case image(assetName: String, name: String)
    case emoji(String)
}

public struct AvatarCatalog: Codable {
    public let version: Int
    public let collections: [AvatarCollection]

    public init(version: Int = 1, collections: [AvatarCollection]) {
        self.version = version
        self.collections = collections
    }

    // MARK: Server keys (DisplayPreferences CustomPrefs, client=MovieTime)

    /// Icon id. New with collections; only collection-aware apps read it.
    public static let idPrefKey = "avatarId"
    /// Fallback emoji. Every app reads and writes it, so it's always written.
    public static let emojiPrefKey = "avatarEmoji"

    // MARK: Loading

    /// The manifest bundled into the app. Empty (emoji-only legacy picks
    /// still work) if the resource is missing or malformed.
    public static let bundled: AvatarCatalog = load(from: .main) ?? AvatarCatalog(collections: [])

    public static func load(from bundle: Bundle) -> AvatarCatalog? {
        guard let url = bundle.url(forResource: "avatars", withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? decode(data)
    }

    public static func decode(_ data: Data) throws -> AvatarCatalog {
        try JSONDecoder().decode(AvatarCatalog.self, from: data)
    }

    // MARK: Lookup

    public func icon(id: String) -> AvatarIcon? {
        for collection in collections {
            if let icon = collection.icons.first(where: { $0.id == id }) { return icon }
        }
        return nil
    }

    public func collection(containing iconID: String) -> AvatarCollection? {
        collections.first { $0.icons.contains { $0.id == iconID } }
    }

    /// The emoji-collection icon drawn with this glyph, so a legacy
    /// `avatarEmoji` pick ("🦊") maps onto the catalog ("animals.fox").
    /// Image icons are never matched: they share glyphs on purpose.
    public func emojiIcon(for emoji: String) -> AvatarIcon? {
        let target = Self.normalized(emoji)
        for collection in collections where collection.art == .emoji {
            if let icon = collection.icons.first(where: { Self.normalized($0.emoji) == target }) {
                return icon
            }
        }
        return nil
    }

    // MARK: Resolution

    /// Combines a stored icon id with the stored emoji. The emoji is the
    /// arbiter: an older app that only knows `avatarEmoji` can change it
    /// without touching `avatarId`, and then the id is stale.
    public func resolve(iconID: String?, emoji: String?) -> AvatarSelection? {
        guard let emoji, !emoji.isEmpty else { return nil }
        guard let iconID, !iconID.isEmpty else {
            return AvatarSelection(iconID: emojiIcon(for: emoji)?.id, emoji: emoji)
        }
        guard let icon = icon(id: iconID) else {
            // Not in this build (art not shipped yet): keep the id so a
            // later build can draw it, show the emoji meanwhile.
            return AvatarSelection(iconID: iconID, emoji: emoji)
        }
        if Self.normalized(icon.emoji) == Self.normalized(emoji) {
            return AvatarSelection(iconID: icon.id, emoji: emoji)
        }
        return AvatarSelection(iconID: emojiIcon(for: emoji)?.id, emoji: emoji)
    }

    /// What to draw for a selection. `imageAvailable` says whether an asset
    /// with that name is bundled (the UI layer answers it).
    public func art(
        for selection: AvatarSelection,
        imageAvailable: (String) -> Bool
    ) -> AvatarArt {
        if let id = selection.iconID,
           let collection = collection(containing: id),
           collection.art == .image,
           imageAvailable(id),
           let icon = icon(id: id) {
            return .image(assetName: id, name: icon.name)
        }
        return .emoji(selection.emoji)
    }

    /// What the picker offers: visible collections and icons, image icons only when
    /// their art is bundled, empty collections dropped.
    public func pickerCollections(imageAvailable: (String) -> Bool) -> [AvatarCollection] {
        collections.compactMap { collection in
            guard collection.hidden != true else { return nil }
            let icons = collection.icons.filter {
                $0.hidden != true && (collection.art == .emoji || imageAvailable($0.id))
            }
            guard !icons.isEmpty else { return nil }
            return AvatarCollection(
                id: collection.id, name: collection.name, art: collection.art,
                style: collection.style, hidden: collection.hidden, icons: icons
            )
        }
    }

    // MARK: Validation

    /// Problems a manifest edit could introduce; empty when it's sound.
    public func validationErrors() -> [String] {
        var errors: [String] = []
        var seenCollections = Set<String>()
        var seenIcons = Set<String>()
        for collection in collections {
            if !Self.isSlug(collection.id) { errors.append("bad collection id \(collection.id)") }
            if !seenCollections.insert(collection.id).inserted {
                errors.append("duplicate collection \(collection.id)")
            }
            if collection.name.isEmpty { errors.append("\(collection.id): no name") }
            if collection.art == .image, (collection.style ?? "").isEmpty {
                errors.append("\(collection.id): image collection without style")
            }
            for icon in collection.icons {
                let parts = icon.id.split(separator: ".", omittingEmptySubsequences: false)
                if parts.count != 2 || parts[0] != Substring(collection.id) || !Self.isSlug(String(parts[1])) {
                    errors.append("bad icon id \(icon.id) in \(collection.id)")
                }
                if !seenIcons.insert(icon.id).inserted { errors.append("duplicate icon \(icon.id)") }
                if icon.name.isEmpty { errors.append("\(icon.id): no name") }
                if icon.emoji.isEmpty { errors.append("\(icon.id): no emoji") }
                if collection.art == .image, (icon.subject ?? "").isEmpty {
                    errors.append("\(icon.id): image icon without subject")
                }
            }
        }
        return errors
    }

    // MARK: Helpers

    /// Drops the emoji presentation selector so "⭐️" and "⭐" compare equal.
    static func normalized(_ emoji: String) -> String {
        String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0.value != 0xFE0F }))
    }

    static func isSlug(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }
}
