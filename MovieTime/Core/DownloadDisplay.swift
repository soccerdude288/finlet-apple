import Foundation

/// How a downloaded item is NAMED on the Downloads screens.
///
/// An episode is known by its own title ("The Missing Sock"), not by its
/// series — the series is context, and a list of twenty rows that all start
/// with the series name tells you nothing about which row is which. So the
/// episode's name leads, and the series and episode code follow in a quieter
/// second line. Movies and everything else are just their name.
public enum DownloadDisplay {

    /// The line that leads a row: the episode's own title, or the item's name.
    /// An episode with no usable title falls back to "Episode 3" rather than
    /// showing a blank row.
    public static func title(for item: MediaItem) -> String {
        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.type == .episode, name.isEmpty {
            if let index = item.indexNumber { return "Episode \(index)" }
            return item.seriesName ?? "Episode"
        }
        return name
    }

    /// "S2 · E5". The season is dropped when unknown; nil when the episode
    /// has no number at all. Specials (season 0) read as "Special".
    public static func episodeCode(for item: MediaItem) -> String? {
        guard item.type == .episode, let index = item.indexNumber else { return nil }
        guard let season = item.parentIndexNumber else { return "E\(index)" }
        if season == 0 { return "Special \(index)" }
        return "S\(season) · E\(index)"
    }

    /// The quieter line under the title: "Bluey · S1 · E5" for an episode,
    /// nil for anything that is already fully described by its name.
    public static func subtitle(for item: MediaItem) -> String? {
        guard item.type == .episode else { return nil }
        let parts = [item.seriesName, episodeCode(for: item)].compactMap { part -> String? in
            guard let part, !part.isEmpty else { return nil }
            return part
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Just the "S1 · E5" half, for places where the series is already the
    /// heading (the per-series episode list).
    public static func detailLine(for item: MediaItem, bytes: Int64?) -> String {
        var parts: [String] = []
        if let code = episodeCode(for: item) { parts.append(code) }
        if let minutes = item.runtimeMinutes { parts.append("\(minutes) min") }
        if let bytes, bytes > 0 { parts.append(ByteFormat.string(bytes)) }
        return parts.joined(separator: " · ")
    }

    /// Season-then-episode order. The old sort used the episode number alone,
    /// which interleaves season 1 and season 2 as soon as both are saved.
    /// Unnumbered episodes sort last, by name, so the order is stable.
    public static func episodeOrder(_ lhs: DownloadRecord, _ rhs: DownloadRecord) -> Bool {
        let l = (lhs.item.parentIndexNumber ?? Int.max, lhs.item.indexNumber ?? Int.max)
        let r = (rhs.item.parentIndexNumber ?? Int.max, rhs.item.indexNumber ?? Int.max)
        if l != r { return l < r }
        return lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name) == .orderedAscending
    }
}

/// What a series' (or collection's) child downloads add up to, so a screen can
/// say "3 saved · 1 downloading" and offer the right controls without each
/// one re-filtering the manifest.
public struct GroupDownloadSummary: Equatable {
    /// Finished and playable offline.
    public var saved = 0
    /// Queued or actively transferring.
    public var inFlight = 0
    public var paused = 0
    public var failed = 0

    public init(saved: Int = 0, inFlight: Int = 0, paused: Int = 0, failed: Int = 0) {
        self.saved = saved
        self.inFlight = inFlight
        self.paused = paused
        self.failed = failed
    }

    /// Everything that is not finished: what "Stop" would cancel.
    public var unfinished: Int { inFlight + paused + failed }

    public init(records: [DownloadRecord]) {
        for record in records {
            switch record.phase {
            case .done: saved += 1
            case .queued, .downloading: inFlight += 1
            case .paused: paused += 1
            case .failed: failed += 1
            }
        }
    }
}
