import Foundation

// MARK: - FinletDownloadsLogic
//
// The phase rules, as pure functions over a `DownloadRecord`, so they can be
// asserted without a store or a view. They are not conveniences: "which
// phases may be paused" is exactly the kind of answer that is wrong silently
// — a resume button on a record with no resume blob does nothing visible, and
// a missing pause button on a live download looks like the app is stuck.
//
// Every rule below is read off the 16 app's DownloadsScreen, not invented.
// Extracted from FinletDownloadsScreen so FinletTV can compile the rules
// without the iOS Form screen (excluded from the tvOS target).

enum FinletDownloadsLogic {
    struct Slices {
        /// Queued / downloading / paused / failed, oldest first — the order
        /// they will finish in.
        var active: [DownloadRecord]
        /// Completed, newest save first.
        var done: [DownloadRecord]

        var isEmpty: Bool { active.isEmpty && done.isEmpty }
    }

    /// One offline grid cell: a single completed title, or a series whose
    /// episodes collapsed into one tile (TV Downloads / Saved tab).
    struct OfflineTile: Identifiable, Equatable {
        var id: String
        var item: MediaItem
        var isSeries: Bool
        var localPosterItem: MediaItem
        var newestDate: Date
    }

    /// The four in-flight phases the "Saving Now" section shows.
    static let activePhases: Set<DownloadPhase> = [.queued, .downloading, .paused, .failed]

    /// Splits the (already rating-filtered) records into the screen's two
    /// sections. Sorting is part of the contract: a dictionary's order is not
    /// stable across launches, so an unsorted list reshuffles itself between
    /// visits.
    static func slice(_ records: some Sequence<DownloadRecord>) -> Slices {
        let all = Array(records)
        return Slices(
            active: all
                .filter { activePhases.contains($0.phase) }
                .sorted { ($0.createdAt, $0.itemID) < ($1.createdAt, $1.itemID) },
            done: all
                .filter { $0.phase == .done }
                .sorted { ($0.createdAt, $0.itemID) > ($1.createdAt, $1.itemID) }
        )
    }

    /// Episodes sharing a seriesID collapse into ONE series tile; every other
    /// completed record is its own tile. Newest saves first — the TV Saved
    /// grid contract from `TVDownloadsScreen`.
    static func offlineTiles(from doneRecords: [DownloadRecord]) -> [OfflineTile] {
        var seriesGroups: [String: [DownloadRecord]] = [:]
        var singles: [DownloadRecord] = []
        for record in doneRecords {
            if record.item.type == .episode, let seriesID = record.seriesID ?? record.item.seriesId {
                seriesGroups[seriesID, default: []].append(record)
            } else {
                singles.append(record)
            }
        }

        var result: [OfflineTile] = singles.map { record in
            OfflineTile(
                id: record.itemID,
                item: record.item,
                isSeries: false,
                localPosterItem: record.item,
                newestDate: record.createdAt
            )
        }

        for (seriesID, records) in seriesGroups {
            guard let seriesItem = offlineSeriesItem(id: seriesID, records: records) else { continue }
            let sorted = records.sorted {
                ($0.item.indexNumber ?? Int.max) < ($1.item.indexNumber ?? Int.max)
            }
            result.append(OfflineTile(
                id: seriesID,
                item: seriesItem,
                isSeries: true,
                localPosterItem: sorted.first?.item ?? seriesItem,
                newestDate: records.map(\.createdAt).max() ?? Date()
            ))
        }

        return result.sorted { $0.newestDate > $1.newestDate }
    }

    /// Synthesizes the series `MediaItem` that `offlineTiles` shows for a
    /// collapsed group — so Detail can resolve a Saved-tab series id from
    /// episode records alone when the series is not in Home cache / downloadsByID.
    /// The tile carries the series' rating so the kid gate can judge it
    ///: `rating` when the caller knows it (the store's
    /// `seriesRating(forSeriesID:)`), else the one saved on the records.
    static func offlineSeriesItem(
        id: String,
        records: some Sequence<DownloadRecord>,
        rating: String? = nil
    ) -> MediaItem? {
        let episodes = records.filter { record in
            record.item.type == .episode
                && (record.seriesID ?? record.item.seriesId) == id
        }
        guard !episodes.isEmpty else { return nil }
        let sorted = episodes.sorted {
            ($0.item.indexNumber ?? Int.max) < ($1.item.indexNumber ?? Int.max)
        }
        let name = sorted.compactMap(\.item.seriesName).first ?? "Series"
        var tile = MediaItem(id: id, name: name, type: .series, childCount: sorted.count)
        tile.officialRating = ParentalRating.normalized(rating ?? sorted.compactMap(\.seriesRating).first)
        return tile
    }

    /// Thumbnail, text and control stack into one column at accessibility
    /// type sizes; side by side, the text column was the leftover.
    static func rowStacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }

    /// Two lines keeps the list's rhythm; at accessibility sizes the title
    /// is what the row is for and reads in full.
    static func titleLineLimit(isAccessibilitySize: Bool) -> Int? {
        isAccessibilitySize ? nil : 2
    }

    /// An episode is meaningless without its series — "Bluey · Keepy Uppy",
    /// not "Keepy Uppy".
    static func title(for item: MediaItem) -> String {
        if item.type == .episode, let series = item.seriesName, !series.isEmpty {
            return FinletCopy().episodeDownloadTitle(series: series, episode: item.name)
        }
        return item.name
    }

    /// True when the server is transcoding and reporting no byte progress —
    /// a determinate bar would sit at 0 and read as a stall.
    static func isIndeterminate(_ record: DownloadRecord) -> Bool {
        record.phase == .downloading && record.progress <= 0
    }

    /// Queued has not started, failed has nothing to show, and an
    /// indeterminate download has no fraction to draw.
    static func showsProgressBar(_ record: DownloadRecord) -> Bool {
        switch record.phase {
        case .downloading: return !isIndeterminate(record)
        case .paused: return true
        case .queued, .failed, .done: return false
        }
    }

    static func statusCaption(for record: DownloadRecord) -> String {
        switch record.phase {
        case .queued:
            return FinletCopy().downloadWaiting
        case .downloading:
            guard record.progress > 0 else { return FinletCopy().downloadSaving }
            return FinletCopy().downloadPercent(percent(record.progress))
        case .paused:
            guard record.progress > 0 else { return FinletCopy().downloadPaused }
            return FinletCopy().downloadPausedPercent(percent(record.progress))
        case .failed:
            return FinletCopy().downloadCouldntSave
        case .done:
            return ""
        }
    }

    static func percent(_ progress: Double) -> Int {
        Int((min(1, max(0, progress)) * 100).rounded(.down))
    }

    /// Byte size for a finished download; nil when the manifest never learned
    /// one (the server may not send Content-Length for a transcode).
    static func sizeCaption(for record: DownloadRecord) -> String? {
        guard let bytes = record.totalBytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Pause cancels the task `byProducingResumeData`, so it only means
    /// anything for something actually in flight.
    static func canPause(_ record: DownloadRecord) -> Bool {
        record.phase == .downloading || record.phase == .queued
    }

    static func canResume(_ record: DownloadRecord) -> Bool {
        record.phase == .paused
    }

    static func canRetry(_ record: DownloadRecord) -> Bool {
        record.phase == .failed
    }

    /// A failed record holds nothing the user would mourn, so removing it
    /// asks nothing. Everything else discards saved bytes and confirms.
    static func deletesWithoutConfirmation(_ record: DownloadRecord) -> Bool {
        record.phase == .failed
    }

    /// Detail Save button caption for each phase — Finlet iOS detail mapping,
    /// shared with FinletTV so the phase→caption table stays one source.
    static func detailCaption(
        phase: DownloadPhase?,
        progress: Double,
        isGroup: Bool,
        save: String,
        saveAll: String,
        savedShort: String,
        tryAgain: String
    ) -> String {
        switch phase {
        case .done: return savedShort
        case .downloading:
            return "\(percent(progress))%"
        case .queued: return "Waiting"
        case .paused: return "Paused"
        case .failed: return tryAgain
        case nil: return isGroup ? saveAll : save
        }
    }
}
