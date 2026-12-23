import Foundation

// MARK: - Media segments (intro/credits skip, Jellyfin 10.10+)
// GET /MediaSegments/{itemId} returns typed time ranges (Intro, Outro,
// Recap, Preview, Commercial). The player shows a "Skip intro"/"Skip
// credits" pill while inside one — or auto-seeks when the setting is on.
// All decision logic is pure and lives here.

public struct MediaSegment: Codable, Equatable, Identifiable {
    public enum SegmentType: String, Codable, Equatable {
        case intro = "Intro"
        case outro = "Outro"
        case recap = "Recap"
        case preview = "Preview"
        case commercial = "Commercial"
        case unknown = "Unknown"

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = SegmentType(rawValue: raw) ?? .unknown
        }
    }

    public var id: String
    public var type: SegmentType
    public var startTicks: Int64
    public var endTicks: Int64

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case type = "Type"
        case startTicks = "StartTicks"
        case endTicks = "EndTicks"
    }

    public init(id: String, type: SegmentType, startTicks: Int64, endTicks: Int64) {
        self.id = id
        self.type = type
        self.startTicks = startTicks
        self.endTicks = endTicks
    }

    public var startSeconds: Double { JellyfinTicks.seconds(from: startTicks) }
    public var endSeconds: Double { JellyfinTicks.seconds(from: endTicks) }
}

/// The /MediaSegments/{itemId} response envelope.
public struct MediaSegmentsResult: Codable {
    public var items: [MediaSegment]

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }

    public init(items: [MediaSegment]) {
        self.items = items
    }
}

public enum MediaSegments {

    /// What the player does about a segment.
    public enum SkipKind: Equatable {
        /// "Skip intro" → seek to the segment's end.
        case intro
        /// "Skip credits" → fast-path to Up Next when a next episode exists,
        /// otherwise seek to the segment's end (which finishes playback).
        case credits
    }

    /// Segments too short to bother skipping (also avoids pill flicker on
    /// chapter-marker-style zero-length segments).
    public static let minimumSkippableSeconds: Double = 3

    /// Don't show the pill (or auto-skip) when the segment is nearly over —
    /// seeking 1s forward is just noise.
    public static let minimumRemainingSeconds: Double = 1.5

    public static func skipKind(for type: MediaSegment.SegmentType) -> SkipKind? {
        switch type {
        case .intro, .recap, .preview, .commercial: return .intro
        case .outro: return .credits
        case .unknown: return nil
        }
    }

    /// The skippable segment containing `seconds`, if any. Segments that are
    /// not skippable types, too short, or almost over yield nil.
    public static func activeSegment(at seconds: Double, in segments: [MediaSegment]) -> MediaSegment? {
        segments.first { segment in
            guard skipKind(for: segment.type) != nil else { return false }
            guard segment.endSeconds - segment.startSeconds >= minimumSkippableSeconds else { return false }
            return seconds >= segment.startSeconds
                && seconds < segment.endSeconds - minimumRemainingSeconds
        }
    }

    /// Whether the player should auto-seek past `segment` without asking:
    /// only intros (never credits — that would eat the episode's ending
    /// moment and the Up Next flow handles it), only when the setting is on,
    /// and only once per segment per playback (`alreadySkipped`).
    public static func shouldAutoSkip(
        _ segment: MediaSegment,
        autoSkipEnabled: Bool,
        alreadySkipped: Set<String>
    ) -> Bool {
        guard autoSkipEnabled else { return false }
        guard skipKind(for: segment.type) == .intro else { return false }
        return !alreadySkipped.contains(segment.id)
    }
}
