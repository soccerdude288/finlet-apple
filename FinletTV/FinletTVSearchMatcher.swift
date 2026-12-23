import Foundation

// MARK: - Forgiving title matching (kid search)
//
// A 4–8-year-old types with a Siri Remote, or dictates. "spongbob",
// "frozn", "bob sponge" and "sponge bob" should all find SpongeBob. The
// server's `searchTerm` is a substring match, so it misses every one of
// those; this matcher runs over the kid's ALREADY-VISIBLE library (the
// `visibleItems` output, never anything wider) and ranks what it finds.
//
// Pure and synchronous, so it is unit-tested directly.

enum FinletTVSearchMatcher {
    /// Lowercased, accents folded, apostrophes dropped ("Olaf's" → "olafs"),
    /// everything else that is not a letter or digit becomes a space.
    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        var out = ""
        out.reserveCapacity(folded.count)
        for ch in folded {
            if ch == "'" || ch == "’" || ch == "‘" { continue }
            if ch.isLetter || ch.isNumber {
                out.append(ch)
            } else {
                out.append(" ")
            }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    static func tokens(_ text: String) -> [String] {
        normalize(text).split(separator: " ").map(String.init)
    }

    /// Words a kid (or dictation) adds that carry no meaning for a match.
    static let fillerWords: Set<String> = ["the", "a", "an", "and", "of", "movie", "show", "episode"]

    /// Typos allowed for a query word of this length. Short words must be
    /// exact or a prefix: two-letter typos match everything.
    static func allowedTypos(forLength length: Int) -> Int {
        switch length {
        case ..<4: return 0
        case 4...6: return 1
        default: return 2
        }
    }

    /// How well one query word matches one title word, 0 (no) to 1 (exact).
    static func wordScore(_ query: String, _ word: String) -> Double {
        if query == word { return 1 }
        if word.hasPrefix(query) { return query.count >= 2 ? 0.9 : 0.6 }
        if query.count >= 3, word.contains(query) { return 0.7 }
        let budget = allowedTypos(forLength: query.count)
        guard budget > 0 else { return 0 }
        let distance = prefixDistance(query, word, limit: budget)
        guard distance <= budget else { return 0 }
        return 0.75 - Double(distance) * 0.1
    }

    /// Smallest edit distance between `query` and any prefix of `word`
    /// whose length is within one of the query's — so a partly typed,
    /// partly misspelled word ("spongbo") still reaches "spongebob".
    static func prefixDistance(_ query: String, _ word: String, limit: Int) -> Int {
        let q = Array(query)
        let w = Array(word)
        var best = limit + 1
        let lower = max(1, q.count - limit)
        let upper = min(w.count, q.count + limit)
        guard lower <= upper else { return best }
        for length in lower...upper {
            best = min(best, osaDistance(q, Array(w[0..<length]), limit: limit))
            if best == 0 { break }
        }
        return best
    }

    /// Optimal string alignment distance (Levenshtein plus adjacent
    /// transposition: "forzen" is one slip from "frozen"). Returns
    /// `limit + 1` early once every path is over budget.
    static func osaDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if abs(a.count - b.count) > limit { return limit + 1 }
        var prevPrev = [Int](repeating: 0, count: b.count + 1)
        var prev = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(prev[j] + 1, current[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, prevPrev[j - 2] + 1)
                }
                current[j] = value
                rowMin = min(rowMin, value)
            }
            if rowMin > limit { return limit + 1 }
            (prevPrev, prev, current) = (prev, current, prevPrev)
        }
        return prev[b.count]
    }

    /// A precomputed view of one item's searchable text.
    struct Entry {
        let item: MediaItem
        let titleWords: [String]
        /// The title with no spaces: "sponge bob" finds "SpongeBob" and
        /// "spongebob" finds "Sponge Bob".
        let compactTitle: String
        /// Genres and keyword tags: matched exactly or by prefix only, and
        /// weighted low, so "dinosaur" finds dinosaur films without a typo
        /// in "frozen" pulling in random keywords. Never shown to a kid.
        let extraWords: Set<String>

        init(_ item: MediaItem) {
            self.item = item
            let words = FinletTVSearchMatcher.tokens(item.name)
            titleWords = words
            compactTitle = words.joined()
            var extra = Set<String>()
            for text in (item.genres ?? []) + (item.tags ?? []) {
                extra.formUnion(FinletTVSearchMatcher.tokens(text))
            }
            extraWords = extra
        }
    }

    static func index(_ items: [MediaItem]) -> [Entry] {
        items.map(Entry.init)
    }

    /// Score for one entry, or nil when it does not match. Every meaningful
    /// query word must match some title word (in any order); a query that
    /// matches only as one run-together word ("spongbob" vs "sponge bob")
    /// is tried against the compact title.
    static func score(_ query: String, entry: Entry) -> Double? {
        let all = tokens(query)
        guard !all.isEmpty else { return nil }
        let meaningful = all.filter { !fillerWords.contains($0) }
        let words = meaningful.isEmpty ? all : meaningful

        var total = 0.0
        var titleMatched = true
        for word in words {
            let best = entry.titleWords.map { wordScore(word, $0) }.max() ?? 0
            if best > 0 {
                total += best
            } else if entry.extraWords.contains(where: { $0 == word || (word.count >= 3 && $0.hasPrefix(word)) }) {
                total += 0.35
                titleMatched = false
            } else {
                total = -1
                break
            }
        }

        var result: Double?
        if total > 0 {
            var score = total / Double(words.count)
            if titleMatched, let first = words.first, entry.titleWords.first.map({ wordScore(first, $0) >= 0.9 }) == true {
                score += 0.15
            }
            if titleMatched, normalize(query) == entry.titleWords.joined(separator: " ") {
                score += 0.3
            }
            result = score
        }

        // Run-together form: "spongbob" against "spongebobsquarepants".
        let compactQuery = words.joined()
        if compactQuery.count >= 4 {
            let compactScore: Double?
            if entry.compactTitle.hasPrefix(compactQuery) {
                compactScore = 0.95
            } else {
                let budget = allowedTypos(forLength: compactQuery.count)
                let distance = prefixDistance(compactQuery, entry.compactTitle, limit: budget)
                compactScore = distance <= budget ? 0.8 - Double(distance) * 0.1 : nil
            }
            if let compactScore {
                result = max(result ?? 0, compactScore)
            }
        }
        return result
    }

    /// Matching items, best first; ties keep the input order (the library's
    /// own name order).
    static func search(_ query: String, in entries: [Entry], limit: Int = 60) -> [MediaItem] {
        guard !normalize(query).isEmpty else { return [] }
        struct Hit {
            let offset: Int
            let score: Double
            let item: MediaItem
        }
        var hits: [Hit] = []
        for (offset, entry) in entries.enumerated() {
            if let value = score(query, entry: entry) {
                hits.append(Hit(offset: offset, score: value, item: entry.item))
            }
        }
        hits.sort { lhs, rhs in
            lhs.score == rhs.score ? lhs.offset < rhs.offset : lhs.score > rhs.score
        }
        return hits.prefix(limit).map(\.item)
    }

    /// Local matches first (they are ranked), then anything else the server
    /// found, de-duplicated by id. The caller still passes the result
    /// through `visibleItems`: server results arrive unfiltered.
    static func merge(local: [MediaItem], server: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        var out: [MediaItem] = []
        for item in local + server where seen.insert(item.id).inserted {
            out.append(item)
        }
        return out
    }
}
