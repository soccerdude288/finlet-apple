#if DEBUG
import Foundation

// MARK: - FinletDownloadsDemo (`--mt-demo-downloads`)
//
// A screenshot seam, and it exists because the honest way to look at this
// screen was blocked in both directions.
//
// `--mt-start=downloads` against the mock server lands on an EMPTY list —
// nothing seeds the manifest — so every screenshot of the work would have
// been of the empty state. Seeding the real manifest on disk does not help
// either: `DownloadManager.reconcileOnLaunch` deliberately rewrites what it
// finds, dropping `.done` records whose file has vanished and flipping
// `.queued` / `.downloading` to `.failed` when no live task can be
// reattached. Both behaviours are correct — a manifest that outlived its
// files is a lie — and both mean the two most interesting phases cannot be
// pinned on disk long enough to photograph.
//
// So this writes the mirrored dictionary the screen actually reads
// (`AppStore.downloadsByID`) instead. It is a VIEW seed, not a manifest
// seed: nothing is on disk, so pausing or deleting one of these rows asks the
// real manager about an item it has never heard of and correctly does
// nothing. That limit is the point — it keeps the seam from being mistaken
// for a working download.
//
// DEBUG-only, the same line FinletLaunchHooks draws: a release
// binary must never be able to fake state from a launch argument. The whole
// file compiles out.

@MainActor
enum FinletDownloadsDemo {
    static let argument = "--mt-demo-downloads"

    /// Seeds one record per phase when the argument is present. Idempotent —
    /// the screen's `.task` can run again on a tab revisit, and re-seeding
    /// identical records would otherwise stomp a phase the tester changed.
    static func applyIfRequested(store: AppStore) {
        guard CommandLine.arguments.contains(argument) else { return }
        guard store.downloadsByID[sentinelID] == nil else { return }
        store.downloadsByID = records()
    }

    /// Any one of the seeded ids will do as the "already seeded?" marker.
    private static let sentinelID = "demo-dl-done"

    static func records() -> [String: DownloadRecord] {
        let all: [DownloadRecord] = [
            template(
                id: sentinelID,
                name: "The Long Way Home",
                phase: .done,
                progress: 1,
                totalBytes: 3_284_000_000,
                minutesAgo: 5
            ),
            template(
                id: "demo-dl-done-2",
                name: "Paper Boats",
                phase: .done,
                progress: 1,
                totalBytes: 1_140_000_000,
                minutesAgo: 90
            ),
            template(
                id: "demo-dl-downloading",
                name: "Nightjar",
                phase: .downloading,
                progress: 0.42,
                totalBytes: 2_100_000_000,
                minutesAgo: 2
            ),
            // Progress 0 while downloading is the server-transcode case: no
            // byte count, so the row must show a spinner rather than a bar
            // frozen at zero.
            template(
                id: "demo-dl-transcoding",
                name: "Harbour Lights",
                phase: .downloading,
                progress: 0,
                totalBytes: nil,
                minutesAgo: 3
            ),
            template(
                id: "demo-dl-queued",
                name: "Salt and Stone",
                phase: .queued,
                progress: 0,
                totalBytes: nil,
                minutesAgo: 1
            ),
            template(
                id: "demo-dl-paused",
                name: "The Quiet Field",
                phase: .paused,
                progress: 0.63,
                totalBytes: 4_400_000_000,
                minutesAgo: 20
            ),
            template(
                id: "demo-dl-failed",
                name: "Marchlands",
                phase: .failed,
                progress: 0.1,
                totalBytes: nil,
                minutesAgo: 45
            ),
            // An episode, to exercise the "Series · Episode" title rule.
            episodeTemplate(
                id: "demo-dl-episode",
                seriesName: "Field Notes",
                name: "The Heron",
                phase: .downloading,
                progress: 0.78,
                minutesAgo: 4
            )
        ]
        return Dictionary(uniqueKeysWithValues: all.map { ($0.itemID, $0) })
    }

    private static func template(
        id: String,
        name: String,
        phase: DownloadPhase,
        progress: Double,
        totalBytes: Int64?,
        minutesAgo: Double
    ) -> DownloadRecord {
        DownloadRecord(
            itemID: id,
            phase: phase,
            progress: progress,
            fileName: phase == .done ? "\(id).mp4" : nil,
            totalBytes: totalBytes,
            item: MediaItem(id: id, name: name, type: .movie, productionYear: 2024),
            createdAt: Date().addingTimeInterval(-minutesAgo * 60)
        )
    }

    private static func episodeTemplate(
        id: String,
        seriesName: String,
        name: String,
        phase: DownloadPhase,
        progress: Double,
        minutesAgo: Double
    ) -> DownloadRecord {
        DownloadRecord(
            itemID: id,
            phase: phase,
            progress: progress,
            item: MediaItem(
                id: id,
                name: name,
                type: .episode,
                seriesName: seriesName,
                indexNumber: 3
            ),
            seriesID: "demo-series",
            createdAt: Date().addingTimeInterval(-minutesAgo * 60)
        )
    }
}
#endif
