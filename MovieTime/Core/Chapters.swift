import Foundation

// MARK: - Chapters (cheap version)
// The full item dto carries `Chapters` (name + start ticks). The players
// render tick marks on the scrubber and a simple jump list. Pure helpers
// here; no images, no fancy UI.

/// One renderable chapter marker.
public struct ChapterMarker: Equatable, Identifiable {
    /// Position within the chronologically sorted marker list (not the
    /// dto's chapter-array order — don't use it to address back into the
    /// dto, e.g. for chapter-image ImageIndex URLs).
    public var index: Int
    public var name: String
    public var startSeconds: Double

    public var id: Int { index }

    public init(index: Int, name: String, startSeconds: Double) {
        self.index = index
        self.name = name
        self.startSeconds = startSeconds
    }
}

public enum Chapters {

    /// Markers from the dto's chapter list, sorted by start time. Unnamed
    /// or blank chapters fall back to "Chapter N" numbered by chronological position.
    /// Items with 0–1 chapters yield [] — a single chapter at 0:00 marks
    /// nothing.
    public static func markers(from chapters: [ChapterInfo]?) -> [ChapterMarker] {
        guard let chapters, chapters.count > 1 else { return [] }
        return chapters
            .sorted { $0.startSeconds < $1.startSeconds }
            .enumerated()
            .map { offset, chapter in
                let name = chapter.name ?? ""
                let isBlank = name.allSatisfy(\.isWhitespace)
                return ChapterMarker(
                    index: offset,
                    name: isBlank ? "Chapter \(offset + 1)" : name,
                    startSeconds: max(0, chapter.startSeconds)
                )
            }
    }

    /// Markers worth a tick on a scrubber: skips starts within the first
    /// second (they mark nothing useful and crowd the track edge) and
    /// anything at or past the end of the track. Both players share this
    /// rule so iOS and tvOS scrubbers can't drift.
    public static func tickMarkers(_ markers: [ChapterMarker], duration: Double) -> [ChapterMarker] {
        guard duration > 0 else { return [] }
        return markers.filter { $0.startSeconds > 1 && $0.startSeconds < duration }
    }

    /// The chapter playing at `seconds` — the last marker that starts at or
    /// before the position. Nil before the first marker or with no markers.
    public static func current(at seconds: Double, in markers: [ChapterMarker]) -> ChapterMarker? {
        markers.last { $0.startSeconds <= seconds }
    }
}
