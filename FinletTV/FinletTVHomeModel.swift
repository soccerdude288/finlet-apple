import Foundation

// Pure Home logic: which titles the billboard features,
// what a shelf card says, and the hero's meta line. No SwiftUI, so the rules
// are unit-tested directly.

// MARK: - Featured titles

enum FinletTVHomeFeatured {
    /// How many titles the billboard rotates through.
    static let maxCount = 5
    /// Seconds each featured title stays before the crossfade.
    static let rotationInterval: TimeInterval = 9

    /// The billboard's titles, chosen only from what `visible` lets the
    /// profile see (the kid filter runs first, always).
    ///
    /// - Pool: the discovery rows (Recently Added first, then favorites,
    ///   library, genre and tag rows), never Continue Watching or Next Up,
    ///   which have their own shelves right below.
    /// - Only movies, shows, videos and box sets that are unwatched, not
    ///   started, and have backdrop art (their own or their series') — a
    ///   billboard with no backdrop is the "basic" look this replaces.
    /// - Order is a shuffle seeded by `seed` (profile + calendar day), so the
    ///   lead is stable all day and changes tomorrow. The lead comes from
    ///   Recently Added when it has a candidate, and a title that is the
    ///   first card of a visible row goes last, so the hero is not just a
    ///   copy of card one.
    /// - Empty pool: falls back to `FinletTVHomeFeature.pick`, so a profile
    ///   that has watched everything still gets a lead.
    static func titles(
        rows: [HomeRow],
        visible: ([MediaItem]) -> [MediaItem],
        isUnstarted: (MediaItem) -> Bool,
        seed: String,
        count: Int = maxCount
    ) -> [MediaItem] {
        var seen = Set<String>()
        var recent: [MediaItem] = []
        var others: [MediaItem] = []
        var firstCards = Set<String>()

        for row in rows {
            let items = visible(row.items)
            if let first = items.first { firstCards.insert(first.id) }
            guard isDiscovery(row.kind) else { continue }
            for item in items where isCandidate(item) && isUnstarted(item) {
                guard seen.insert(item.id).inserted else { continue }
                if row.kind == .recentlyAdded { recent.append(item) } else { others.append(item) }
            }
        }

        let shuffledRecent = shuffled(recent, seed: seed)
        let shuffledOthers = shuffled(others, seed: seed)
        var ordered: [MediaItem] = []
        // Lead: the first recent title that isn't already card one.
        if let lead = shuffledRecent.first(where: { !firstCards.contains($0.id) }) ?? shuffledRecent.first {
            ordered.append(lead)
        }
        let rest = (shuffledRecent + shuffledOthers).filter { $0.id != ordered.first?.id }
        let notFirst = rest.filter { !firstCards.contains($0.id) }
        let first = rest.filter { firstCards.contains($0.id) }
        // Interleave so a few recent titles and a few library titles share
        // the rotation instead of five from one row.
        ordered += interleave(notFirst.filter { recent.contains($0) }, notFirst.filter { !recent.contains($0) })
        ordered += first
        if ordered.isEmpty, let fallback = FinletTVHomeFeature.pick(rows: rows, visible: visible) {
            return [fallback.item]
        }
        return Array(ordered.prefix(count))
    }

    /// `"<profile>|2026-11-08"`, in the device's calendar.
    static func daySeed(profileID: String?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%@|%04d-%02d-%02d", profileID ?? "-", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func isDiscovery(_ kind: RowKind) -> Bool {
        switch kind {
        case .keepWatching, .nextUp: return false
        case .recentlyAdded, .favorites, .library, .genre, .tag: return true
        }
    }

    static func isCandidate(_ item: MediaItem) -> Bool {
        switch item.type {
        case .movie, .series, .video, .boxSet: break
        default: return false
        }
        return item.backdropImageSource != nil
    }

    /// Deterministic shuffle: sort by a stable hash of seed + id. Swift's
    /// `hashValue` is randomized per launch, so FNV-1a is spelled out.
    static func shuffled(_ items: [MediaItem], seed: String) -> [MediaItem] {
        items.sorted { lhs, rhs in
            let a = fnv1a("\(seed)|\(lhs.id)"), b = fnv1a("\(seed)|\(rhs.id)")
            return a == b ? lhs.id < rhs.id : a < b
        }
    }

    static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func interleave(_ a: [MediaItem], _ b: [MediaItem]) -> [MediaItem] {
        var out: [MediaItem] = []
        var i = 0
        while i < a.count || i < b.count {
            if i < a.count { out.append(a[i]) }
            if i < b.count { out.append(b[i]) }
            i += 1
        }
        return out
    }

    /// The next index in the rotation, wrapping.
    static func next(after index: Int, count: Int) -> Int {
        count > 0 ? (index + 1) % count : 0
    }
}

// MARK: - Hero copy

enum FinletTVHeroCopy {
    /// "2019 · PG · 1 hr 42 min · Ends at 9:41 PM" for a movie;
    /// "2004 · TV-Y · 3 Seasons" for a show; "S1 · E6 · TV-Y · 7 min" for an
    /// episode. `endsAt` only for something playable straight through.
    static func metaLine(for item: MediaItem, now: Date = Date(), locale: Locale = .current) -> String {
        var parts: [String] = []
        if item.type == .episode, let episode = episodeCode(for: item) {
            parts.append(episode)
        } else if let year = item.productionYear {
            parts.append(String(year))
        }
        if let rating = item.officialRating?.trimmingCharacters(in: .whitespaces), !rating.isEmpty {
            parts.append(rating)
        }
        if item.isSeries {
            if let seasons = item.childCount, seasons > 0 {
                parts.append(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
            }
        } else if let runtime = runtimeText(for: item) {
            parts.append(runtime)
        }
        if let ends = item.endsAt(startingAt: now) {
            parts.append("Ends at \(endsAtText(ends, locale: locale))")
        }
        return parts.joined(separator: " · ")
    }

    /// "1 hr 42 min" / "48 min"; nil without a runtime.
    static func runtimeText(for item: MediaItem) -> String? {
        guard let minutes = item.runtimeMinutes, minutes > 0 else { return nil }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    static func endsAtText(_ date: Date, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "S1 · E6" (or "E6", or nil) for an episode.
    static func episodeCode(for item: MediaItem) -> String? {
        guard item.type == .episode else { return nil }
        switch (item.parentIndexNumber, item.indexNumber) {
        case let (season?, episode?): return "S\(season) · E\(episode)"
        case let (nil, episode?): return "E\(episode)"
        default: return nil
        }
    }

    /// The tagline, else the overview's first sentence, else nil — one
    /// quiet line under the logo. Episodes lead with their own name instead
    /// (the logo is the series').
    static func blurb(for item: MediaItem) -> String? {
        if let tagline = item.tagline { return tagline }
        guard let overview = item.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
              !overview.isEmpty else { return nil }
        if let end = overview.firstIndex(where: { ".!?".contains($0) }),
           overview.distance(from: overview.startIndex, to: end) >= 20 {
            return String(overview[...end])
        }
        return overview
    }

    /// The title the billboard names: a show's name for its episode (the
    /// logo is the series'), else the item's.
    static func displayTitle(for item: MediaItem) -> String {
        if item.type == .episode, let series = item.seriesName, !series.isEmpty { return series }
        return item.name
    }
}

// MARK: - Shelf card captions

enum FinletTVShelfCaption {
    /// First line: the show for an episode, else the title.
    static func title(for item: MediaItem) -> String {
        if item.type == .episode, let series = item.seriesName, !series.isEmpty { return series }
        return item.name
    }

    /// Second line: "S1 · E6 · Muddy Puddles" for an episode, then what's
    /// left ("12 min left") or the runtime.
    static func subtitle(for item: MediaItem, resumeFraction: Double?) -> String? {
        var parts: [String] = []
        if item.type == .episode {
            let named = item.seriesName.map { !$0.isEmpty } ?? false
            if let code = FinletTVHeroCopy.episodeCode(for: item) {
                parts.append(named ? "\(code) · \(item.name)" : code)
            } else if named {
                parts.append(item.name)
            }
        }
        if let left = timeLeft(for: item, resumeFraction: resumeFraction) {
            parts.append(left)
        } else if let runtime = FinletTVHeroCopy.runtimeText(for: item) {
            parts.append(runtime)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "12 min left" while partway through; nil otherwise.
    static func timeLeft(for item: MediaItem, resumeFraction: Double?) -> String? {
        guard let fraction = resumeFraction, fraction > 0.01, fraction < 0.98,
              let minutes = item.runtimeMinutes, minutes > 0 else { return nil }
        let left = max(1, Int((Double(minutes) * (1 - fraction)).rounded()))
        if left < 60 { return "\(left) min left" }
        let hours = left / 60, rest = left % 60
        return rest == 0 ? "\(hours) hr left" : "\(hours) hr \(rest) min left"
    }

    /// What VoiceOver says for the card: "Peppa Pig, Season 1, Episode 6,
    /// Muddy Puddles". Spelled out where the caption abbreviates.
    static func spokenLabel(for item: MediaItem) -> String {
        guard item.type == .episode, let series = item.seriesName, !series.isEmpty else {
            if item.type == .episode, let episode = item.indexNumber { return "Episode \(episode), \(item.name)" }
            return item.name
        }
        var parts = [series]
        if let season = item.parentIndexNumber { parts.append("Season \(season)") }
        if let episode = item.indexNumber { parts.append("Episode \(episode)") }
        parts.append(item.name)
        return parts.joined(separator: ", ")
    }
}
