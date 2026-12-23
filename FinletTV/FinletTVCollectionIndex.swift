import Foundation

/// Which box sets a title belongs to, for Detail's "Part of the X
/// Collection" row.
///
/// Jellyfin has no reverse lookup: a movie's dto doesn't name its box sets,
/// `/Items/{id}/Ancestors` stops at the library folder, and `AncestorIds=` is
/// ignored for box sets (checked on my server, 12.4). So the index lists the
/// profile's box sets once and fetches their members in parallel — 50 box
/// sets on my server took about 1.1 s at 8 at a time — and keeps the answer
/// for the session. The member fetches go through
/// `store.fetchCollectionItems`, which also warms the cache that box-set
/// Detail reads, so opening the collection afterwards paints at once.
///
/// Kid filter: the box sets come from the profile's own token (the server's
/// cap), then `isBlocked` drops a box set the client gate hides, and the row
/// itself is built with `store.visibleItems` (see `row(for:)`).
@MainActor
final class FinletTVCollectionIndex {
    static let shared = FinletTVCollectionIndex()

    private var key: String?
    private var membership: [String: [MediaItem]] = [:]
    private var members: [String: [MediaItem]] = [:]
    private var build: Task<Void, Never>?

    /// One row per box set `item` belongs to: the box set and its visible
    /// members other than `item`. Empty for series, episodes and groups.
    func rows(for item: MediaItem, store: AppStore) async -> [(boxSet: MediaItem, members: [MediaItem])] {
        guard item.type == .movie || item.type == .video, !store.offline else { return [] }
        await ensureBuilt(store: store)
        return Self.rows(
            for: item.id,
            membership: membership,
            members: members,
            isBlocked: { store.isBlocked($0) },
            visible: { store.visibleItems($0) }
        )
    }

    /// The rows for one title: each unblocked box set containing it, with
    /// its visible members other than the title itself; a box set with
    /// nothing else visible is dropped.
    static func rows(
        for itemID: String,
        membership: [String: [MediaItem]],
        members: [String: [MediaItem]],
        isBlocked: (MediaItem) -> Bool,
        visible: ([MediaItem]) -> [MediaItem]
    ) -> [(boxSet: MediaItem, members: [MediaItem])] {
        (membership[itemID] ?? [])
            .filter { !isBlocked($0) && isFranchise(members[$0.id] ?? []) }
            .sorted { (members[$0.id]?.count ?? 0) < (members[$1.id]?.count ?? 0) }
            .compactMap { boxSet in
                let others = visible((members[boxSet.id] ?? []).filter { $0.id != itemID })
                return others.isEmpty ? nil : (boxSet, others)
            }
    }

    /// Box sets past this size aren't a franchise ("Part of the Aladdin
    /// Collection") but a shelf someone keeps, such as a
    /// "Kids" box set of 90 titles with series included.
    static let franchiseMaxMembers = 24

    /// Movies (or videos) only, and a franchise-sized count.
    static func isFranchise(_ members: [MediaItem]) -> Bool {
        !members.isEmpty && members.count <= franchiseMaxMembers
            && members.allSatisfy { $0.type == .movie || $0.type == .video }
    }

    private func ensureBuilt(store: AppStore) async {
        let key = "\(store.activeServerID ?? "")|\(store.profile?.id ?? "")"
        if self.key != key {
            self.key = key
            membership = [:]
            members = [:]
            build?.cancel()
            build = Task { await self.load(store: store, key: key) }
        }
        await build?.value
    }

    private func load(store: AppStore, key: String) async {
        let query = ItemQuery(includeItemTypes: [.boxSet], recursive: true, sortBy: "SortName")
        guard let boxSets = try? await store.api.items(query), !Task.isCancelled else {
            // Try again on the next Detail rather than caching a failure.
            if self.key == key { self.key = nil }
            return
        }
        var fetched: [(MediaItem, [MediaItem])] = []
        var next = 0
        await withTaskGroup(of: (MediaItem, [MediaItem]).self) { group in
            func add() {
                let boxSet = boxSets[next]
                next += 1
                group.addTask { @MainActor in
                    let result = await store.fetchCollectionItems(for: boxSet)
                    return (boxSet, (try? result.get()) ?? [])
                }
            }
            while next < boxSets.count, next < 8 { add() }
            while let pair = await group.next() {
                fetched.append(pair)
                if next < boxSets.count, !Task.isCancelled { add() }
            }
        }
        guard self.key == key, !Task.isCancelled else { return }
        membership = Self.membership(fetched)
        members = Dictionary(fetched.map { ($0.0.id, $0.1) }, uniquingKeysWith: { first, _ in first })
    }

    /// member id → the box sets containing it, in box-set name order.
    static func membership(_ boxSets: [(MediaItem, [MediaItem])]) -> [String: [MediaItem]] {
        var map: [String: [MediaItem]] = [:]
        for (boxSet, members) in boxSets.sorted(by: { $0.0.name < $1.0.name }) {
            for member in members where !(map[member.id]?.contains { $0.id == boxSet.id } ?? false) {
                map[member.id, default: []].append(boxSet)
            }
        }
        return map
    }
}
