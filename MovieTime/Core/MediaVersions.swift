import Foundation

// MARK: - Versions of one title
//
// Jellyfin merges several files of the same movie (2D and 3D cuts, a theatrical
// and a director's cut, 1080p and 4K) into ONE library item with several media
// sources. The item id is the first source's id; the others have ids of their
// own that exist only as `MediaSourceId`. Everything here is the pure part of
// choosing between them, kept apart from the store so it is testable.

/// One selectable version, ready for a picker.
public struct MediaVersion: Equatable, Identifiable {
    /// The media source id (`MediaSourceId`).
    public var id: String
    /// "2D", "3D", "Director's Cut" — the server's name, or a description
    /// built from the file when it has none.
    public var label: String
    /// "720p · MP4 · 744 MB" — what tells two same-named versions apart.
    public var detail: String

    public init(id: String, label: String, detail: String) {
        self.id = id
        self.label = label
        self.detail = detail
    }
}

public extension MediaSourceInfo {
    /// The source `id` names, else the first (the primary version). A stale
    /// preference — the file was removed from the server — must degrade to
    /// the default version, never to nothing.
    static func select(_ sources: [MediaSourceInfo], id: String?) -> MediaSourceInfo? {
        if let id, let match = sources.first(where: { $0.id == id }) { return match }
        return sources.first
    }

    /// "720p · MP4 · 744 MB", from whatever the source reports.
    var versionDetail: String {
        var parts: [String] = []
        if let height = mediaStreams?.first(where: { $0.type?.lowercased() == "video" })?.height {
            parts.append("\(height)p")
        }
        if let container = VideoMediaInfo.primaryContainer(container) {
            parts.append(container.uppercased())
        }
        if let size, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    /// The server's name for this version, trimmed; nil when it has none.
    var trimmedName: String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

public enum MediaVersions {
    /// Versions to offer, in server order. Fewer than two sources is not a
    /// choice — the picker stays out of the way of every ordinary title.
    /// A source without an id cannot be requested, so it cannot be offered.
    /// Two versions with the same name get their detail appended so the
    /// picker never shows two identical rows.
    public static func offered(from sources: [MediaSourceInfo]) -> [MediaVersion] {
        let usable = sources.filter { $0.id != nil }
        guard usable.count > 1 else { return [] }
        let labels = usable.enumerated().map { index, source in
            source.trimmedName ?? source.versionDetail.nonEmpty ?? "Version \(index + 1)"
        }
        return usable.enumerated().map { index, source in
            let duplicated = labels.filter { $0 == labels[index] }.count > 1
            let label = duplicated && !source.versionDetail.isEmpty
                ? "\(labels[index]) (\(source.versionDetail))"
                : labels[index]
            return MediaVersion(id: source.id ?? "", label: label, detail: source.versionDetail)
        }
    }

    /// "The saved copy is 2D. Remove it to save this version instead." — only
    /// when a copy is saved, it is not the version selected, and the version
    /// it IS can be named. Nil otherwise, so a matching or absent copy says
    /// nothing.
    public static func savedCopyNote(
        hasSavedCopy: Bool,
        savedSourceID: String?,
        selectedSourceID: String,
        itemID: String,
        versions: [MediaVersion]
    ) -> String? {
        guard hasSavedCopy,
              !savedCopyMatches(
                savedSourceID: savedSourceID,
                requestedSourceID: selectedSourceID,
                itemID: itemID
              ),
              let saved = versions.first(where: {
                  savedCopyMatches(savedSourceID: savedSourceID, requestedSourceID: $0.id, itemID: itemID)
              })
        else { return nil }
        return "The saved copy is \(saved.label). Remove it to save this version instead."
    }

    /// May the saved copy stand in for the version the viewer asked for?
    /// `nil` on either side means "the primary version", whose source id is
    /// the item's own id — so a download from before versions existed
    /// (no recorded source) matches a request for the primary.
    public static func savedCopyMatches(
        savedSourceID: String?,
        requestedSourceID: String?,
        itemID: String
    ) -> Bool {
        (savedSourceID ?? itemID) == (requestedSourceID ?? itemID)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
