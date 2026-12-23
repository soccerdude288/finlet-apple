import Foundation
import UIKit
import simd

// Shared store-content loading for the iOS and tvOS walk screens: fetch →
// visibleItems (gate on identity, Invariant K) → sections → solved blueprint,
// plus the two-tier poster application (blurhash immediately, real covers
// streamed nearest-first). Pulled out of StoreWalkScreen so the tvOS screen
// is input + chrome only, never a second copy of data logic.

@MainActor
struct StoreContent {
    let blueprint: StoreBlueprint
    let itemsByID: [String: MediaItem]

    /// nil = fetch failed (offline mid-entry, auth loss). Deterministic per
    /// (library, profile, seed) — the store is a place, not a shuffle.
    static func load(store: AppStore) async -> StoreContent? {
        #if canImport(RealityKit)
        if #available(iOS 26.0, tvOS 26.0, *) {
            StoreSceneBuilder.prewarm()
        }
        #endif
        let result = await store.fetchItems(for: GridSpec(title: "Video Store", kind: .everything))
        guard case .success(let fetched) = result else { return nil }
        // The whole rentable library shelves: movies, series (the TV Shows
        // wall), and loose videos. Episodes/seasons never appear as boxes —
        // selecting a series box lands on its detail screen like every
        // other route.
        let stocked: Set<JellyfinItemType> = [.movie, .series, .video]
        let items = store.visibleItems(fetched).filter { stocked.contains($0.type) }
        let entries = items.map {
            CatalogEntry.make(from: $0, isFavorite: store.favorites.contains($0.id))
        }
        // kidsMaxRank 3 = the G/PG band in ParentalRating.ranks (PG == 3).
        let sectioned = SectionMapping.assign(entries, kidsMaxRank: 3)
        let seed = store.storeLayoutSeedOverride
            ?? StableHash.hash("\(store.activeServerID ?? "")|\(store.profile?.id ?? "")")
        return StoreContent(
            blueprint: StoreLayoutSolver.solve(sectioned: sectioned, seed: seed),
            itemsByID: Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        )
    }

    /// Where a fresh visit starts: the solver's spawn. DEBUG builds accept
    /// `--mt-store-pose=dx,dz,yawDeg,pitchDeg` — an offset from the spawn
    /// plus a turn and a tilt — so screenshot runs frame the same view
    /// before and after a renderer change.
    static func spawnWalker(for layout: StoreLayout) -> WalkerState {
        var walker = WalkerState(position: layout.spawnPosition, yaw: layout.spawnYaw)
        #if DEBUG
        if let raw = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-store-pose=") })?
            .dropFirst("--mt-store-pose=".count) {
            let values = raw.split(separator: ",").compactMap { Float($0) }
            if values.count == 4 {
                walker.position.x += values[0]
                walker.position.z += values[1]
                walker.yaw += values[2] * .pi / 180
                walker.pitch = values[3] * .pi / 180
            }
        }
        #endif
        return walker
    }

    /// Blurhash placeholders synchronously, then up to 400 real covers
    /// nearest-the-spawn-first with 4-way concurrency.
    ///
    /// Returns the cover pipeline so the screen can cancel it on leave. It
    /// decodes off the main thread and holds the renderer weakly, so a
    /// closed store neither keeps its RealityKit scene alive nor competes
    /// with Home for the main thread while 400 fetches drain.
    @discardableResult
    func applyPosters(to renderer: any StoreRenderer, api: JellyfinAPI) -> Task<Void, Never> {
        let layout = blueprint.layout
        for slot in layout.slots {
            guard let item = itemsByID[slot.itemID] else { continue }
            if let hash = item.primaryBlurHash,
               let cgImage = BlurHash.cachedImage(for: hash)?.cgImage {
                renderer.setPoster(itemID: slot.itemID, cgImage: cgImage)
            }
        }
        let spawn = layout.spawnPosition
        let fetchTargets: [(String, URL)] = layout.slots
            .sorted {
                simd_length_squared($0.frame.center - spawn)
                    < simd_length_squared($1.frame.center - spawn)
            }
            .prefix(400)
            .compactMap { slot in
                guard let item = itemsByID[slot.itemID],
                      let url = api.imageURL(
                          itemID: item.id, kind: .primary,
                          tag: item.imageTags?["Primary"], maxWidth: 256
                      )
                else { return nil }
                return (slot.itemID, url)
            }
        return Task { [weak renderer] in
            await withTaskGroup(of: Void.self) { group in
                var iterator = fetchTargets.makeIterator()
                var inFlight = 0
                func addNext(_ group: inout TaskGroup<Void>) {
                    guard !Task.isCancelled, renderer != nil,
                          let (itemID, url) = iterator.next()
                    else { return }
                    inFlight += 1
                    group.addTask { [weak renderer] in
                        guard let cgImage = await Self.fetchCover(api: api, url: url),
                              !Task.isCancelled
                        else { return }
                        await MainActor.run {
                            renderer?.setPoster(itemID: itemID, cgImage: cgImage)
                        }
                    }
                }
                for _ in 0..<4 { addNext(&group) }
                while inFlight > 0 {
                    await group.next()
                    inFlight -= 1
                    addNext(&group)
                }
            }
        }
    }

    /// Fetch and decode one cover. Nonisolated, so the decode runs on the
    /// cooperative pool rather than the main actor.
    nonisolated private static func fetchCover(api: JellyfinAPI, url: URL) async -> CGImage? {
        guard let data = try? await api.imageData(at: url) else { return nil }
        return UIImage(data: data)?.cgImage
    }
}
