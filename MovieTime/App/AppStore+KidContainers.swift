import Foundation

// MARK: - Kid gate for box sets and offline series
//
// The rule: kids never see unrated titles, and a container is
// judged by what is inside it. Box sets carry no rating on Jellyfin, so an
// unrated box set reaches a kid only once at least one of its members is
// known to pass the kid's gate. Until then it is hidden (fail closed).
// Playlists already follow the same rule in `fetchPlaylists`.

extension AppStore {
    /// How many box sets' members are fetched at once. The Collections grid
    /// on my server has ~50 sets; at 8 at a time the whole grid resolves in
    /// about a second (the same bound `FinletTVCollectionIndex` measured).
    static let boxSetResolveConcurrency = 8

    /// Cache key for one box set's answer: per server, profile and cap, so an
    /// answer never leaks across any of them.
    func boxSetVisibilityKey(_ boxSetID: String, limit: KidRating) -> String {
        "\(activeServerID ?? "")|\(profile?.id ?? "")|\(limit.rawValue)|\(boxSetID)"
    }

    /// The active kid's cap when the gate is on, nil for grown-ups and when
    /// the rating limit is off (no box set is hidden then).
    var activeKidCap: KidRating? {
        guard settings.ratingLimitOn, let profile, !profile.isGrownUp else { return nil }
        return kidRatings[profile.id] ?? .pg
    }

    /// Records whether a box set has a member the active kid may see.
    /// Members are box-set listings (movies, shows, videos), each judged on
    /// its own rating. A no-op for grown-ups and rated box sets.
    func noteBoxSetMembers(_ boxSet: MediaItem, members: [MediaItem]) {
        guard let cap = activeKidCap, boxSet.type == .boxSet,
              ParentalRating.normalized(boxSet.officialRating) == nil else { return }
        let key = boxSetVisibilityKey(boxSet.id, limit: cap)
        let visible = members.contains { !isBlocked($0) }
        guard boxSetVisibility[key] != visible else { return }
        boxSetVisibility[key] = visible
    }

    /// Makes sure the gate can judge every unrated box set in `items` for
    /// the active kid: fetches the members of the ones not known yet,
    /// concurrently and bounded, through `fetchCollectionItems` (which caches
    /// them, so the box set's Detail paints at once afterwards). Offline it
    /// judges by the box set's downloaded members. A failed fetch leaves the
    /// box set unknown, so it stays hidden and is asked again next time.
    public func resolveBoxSetVisibility(for items: [MediaItem]) async {
        guard let cap = activeKidCap else { return }
        var seen = Set<String>()
        let pending = items.filter { item in
            item.type == .boxSet
                && ParentalRating.normalized(item.officialRating) == nil
                && boxSetVisibility[boxSetVisibilityKey(item.id, limit: cap)] == nil
                && seen.insert(item.id).inserted
        }
        guard !pending.isEmpty else { return }
        if offline {
            for boxSet in pending {
                noteBoxSetMembers(boxSet, members: downloadedCollectionMembers(of: boxSet.id))
            }
            return
        }
        await withTaskGroup(of: (MediaItem, [MediaItem])?.self) { group in
            var next = 0
            func add() {
                let boxSet = pending[next]
                next += 1
                group.addTask { @MainActor in
                    guard case .success(let members) = await self.fetchCollectionItems(for: boxSet) else {
                        return nil
                    }
                    // Members are movies, shows and videos; a show judged by
                    // its own rating needs nothing resolved.
                    await self.resolveSeriesRatingsOnly(for: members)
                    return (boxSet, members)
                }
            }
            while next < pending.count, next < Self.boxSetResolveConcurrency { add() }
            for await answer in group {
                if let (boxSet, members) = answer {
                    noteBoxSetMembers(boxSet, members: members)
                }
                if next < pending.count { add() }
            }
        }
    }

    /// Series id → the series rating saved on its download records.
    /// The first non-nil answer per series wins; "" (known unrated) counts.
    nonisolated static func downloadedSeriesRatings(
        from records: some Sequence<DownloadRecord>
    ) -> [String: String] {
        var ratings: [String: String] = [:]
        for record in records {
            guard let rating = record.seriesRating,
                  let seriesID = record.seriesID ?? record.item.seriesId,
                  !seriesID.isEmpty, ratings[seriesID] == nil else { continue }
            ratings[seriesID] = rating
        }
        return ratings
    }
}
