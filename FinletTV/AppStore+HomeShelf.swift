import Foundation

/// Home card actions and the Collections row. Kept in
/// the FinletTV target, in its own file, so the shared `AppStore` is untouched.
@MainActor
extension AppStore {

    // MARK: Remove from Continue Watching

    /// Who may use the Home card menu's watch-state writes. The same rule
    /// as `setPlayed`: a grown-up PROFILE, by identity.
    var canEditWatchState: Bool { profileIsGrownUp }

    /// Takes `item` out of Continue Watching: the card leaves the row at
    /// once, the local resume position is dropped, and the server's position
    /// is reset to zero (`POST /UserItems/{id}/UserData`). The played flag
    /// is left alone. A refresh after the write makes the server's answer
    /// authoritative. Returns false, changing nothing, when the profile may
    /// not edit watch state or the client can't write.
    @discardableResult
    func removeFromContinueWatching(_ item: MediaItem) async -> Bool {
        guard canEditWatchState, let writer = api as? HomeShelfUserDataWriting else { return false }
        let previousResume = continueStates[item.id]
        let previousRows = homeRows
        clearResume(itemID: item.id)
        homeRows = Self.homeRows(homeRows, removingFromKeepWatching: item.id)
        do {
            try await writer.clearResumePosition(itemID: item.id)
            await refreshContent()
            return true
        } catch {
            // Review L2: the server still has the title in Continue
            // Watching, so put the card and the local resume position back
            // rather than waiting for a refresh nothing triggers. Rows a
            // refresh replaced in the meantime are already the server's
            // truth and are left alone.
            if continueStates[item.id] == nil, let previousResume {
                continueStates[item.id] = previousResume
            }
            if homeRows == Self.homeRows(previousRows, removingFromKeepWatching: item.id) {
                homeRows = previousRows
            }
            // Say the server didn't take it, the way a failed watched sync does.
            let message = "Couldn't remove \(item.name) from Continue Watching. Try again."
            Announce.post(message)
            downloadError = message
            return false
        }
    }

    /// Whether the kid gate blocks a series known only by id (Home's Go to
    /// Show, review M1): judged by its known rating, live or saved with a
    /// download, and blocked while that isn't known (fail closed). Always
    /// false for grown-ups.
    func finletTVIsShowBlocked(_ seriesID: String) -> Bool {
        var series = MediaItem(id: seriesID, name: "", type: .series)
        series.officialRating = ParentalRating.normalized(seriesRating(forSeriesID: seriesID))
        return isBlocked(series)
    }

    /// `rows` with `itemID` dropped from Keep Watching (and the row dropped
    /// when that empties it). Pure, for tests.
    nonisolated static func homeRows(_ rows: [HomeRow], removingFromKeepWatching itemID: String) -> [HomeRow] {
        rows.compactMap { row in
            guard row.kind == .keepWatching else { return row }
            let remaining = row.items.filter { $0.id != itemID }
            guard !remaining.isEmpty else { return nil }
            return HomeRow(title: row.title, kind: row.kind, items: remaining)
        }
    }

    // MARK: Play from the beginning

    /// Plays `item` from 0:00. The local resume position is dropped and the
    /// item handed to `play` without its server position, so neither the
    /// player's resume rule nor `mergeServerResume` seeks. Nothing is written
    /// to the server here; playback reports overwrite the position as usual.
    func playFromBeginning(_ item: MediaItem) {
        guard !isBlocked(item) else { return }
        clearResume(itemID: item.id)
        play(Self.withoutResumePosition(item))
    }

    nonisolated static func withoutResumePosition(_ item: MediaItem) -> MediaItem {
        var copy = item
        if copy.userData != nil {
            copy.userData?.playbackPositionTicks = 0
            copy.userData?.playedPercentage = nil
        }
        return copy
    }

    // MARK: Collections row

    /// A box set worth a Home card, with the members this profile may see.
    struct HomeCollection: Equatable, Identifiable {
        var collection: MediaItem
        var visibleMembers: [MediaItem]
        var id: String { collection.id }
    }

    /// Box sets with at least two members the profile may see, newest first.
    /// A "1 title" set reads as broken on a card, and a set
    /// whose members are all blocked must never show. Members are fetched
    /// concurrently and run through `visibleItems`, so the kid filter
    /// covers the members, not just the box set. Online only; nil when
    /// the box-set query fails.
    func fetchHomeCollections(limit: Int = 12) async -> [HomeCollection]? {
        guard !offline else { return [] }
        let query = ItemQuery(
            includeItemTypes: [.boxSet],
            recursive: true,
            sortBy: "DateCreated,SortName",
            sortOrder: "Descending,Ascending",
            // Each set costs one members request (concurrent, then cached),
            // so the scan stays bounded.
            limit: 20
        )
        guard let sets = try? await api.items(query) else { return nil }
        let candidates = visibleItems(sets)
        let fetched = await withTaskGroup(of: (String, [MediaItem]).self) { group in
            for set in candidates {
                group.addTask { [weak self] in
                    guard let self else { return (set.id, []) }
                    let result = await self.fetchCollectionItems(for: set)
                    return (set.id, (try? result.get()) ?? [])
                }
            }
            var byID: [String: [MediaItem]] = [:]
            for await (id, members) in group { byID[id] = members }
            return byID
        }
        var collections: [HomeCollection] = []
        for set in candidates {
            let members = fetched[set.id] ?? []
            await resolveSeriesRatings(for: members)
            let visible = visibleItems(members)
            guard visible.count >= 2 else { continue }
            collections.append(HomeCollection(collection: set, visibleMembers: visible))
            if collections.count == limit { break }
        }
        return collections
    }
}
