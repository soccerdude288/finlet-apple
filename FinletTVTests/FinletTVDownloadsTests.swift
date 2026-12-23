import XCTest
@testable import FinletTV

// MARK: - Download announce wiring

@MainActor
final class FinletTVDownloadHooksTests: XCTestCase {

    func testInstallWiresCompletionAndFailureCallbacks() {
        let api = FinletTVStubAPI()
        let downloads = DownloadManager(api: api)
        let harness = FinletTVStoreHarness()
        defer { harness.tearDown() }

        XCTAssertNil(downloads.onItemCompleted)
        XCTAssertNil(downloads.onItemFailed)

        FinletTVDownloadHooks.install(downloads: downloads, store: harness.store)

        XCTAssertNotNil(downloads.onItemCompleted)
        XCTAssertNotNil(downloads.onItemFailed)
    }

    func testFailureCallbackAnnouncesWithoutCrashing() async {
        let api = FinletTVStubAPI()
        let downloads = DownloadManager(api: api)
        let harness = FinletTVStoreHarness()
        defer { harness.tearDown() }
        FinletTVDownloadHooks.install(downloads: downloads, store: harness.store)

        let original = Announce.sink
        var heard: [String] = []
        Announce.sink = { heard.append($0) }
        defer { Announce.sink = original }

        let item = finletTVMovie("fail-1", name: "Coral Castle")
        let record = DownloadRecord(itemID: item.id, phase: .failed, item: item)
        downloads.onItemFailed?(record)

        // Let the Task hop onto MainActor.
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(heard.contains { $0.contains("Coral Castle") })
    }
}

// MARK: - Detail Save phase → caption

final class FinletTVDetailDownloadCaptionTests: XCTestCase {

    func testPhaseCaptionsMatchFinletDetailTable() {
        let cases: [(DownloadPhase?, Double, Bool, String)] = [
            (nil, 0, false, "Save"),
            (nil, 0, true, "Save all"),
            (.queued, 0, false, "Waiting"),
            (.downloading, 0.42, false, "42%"),
            (.paused, 0.5, false, "Paused"),
            (.failed, 0, false, "Try again"),
            (.done, 1, false, "Saved"),
        ]
        for (phase, progress, isGroup, expected) in cases {
            let caption = FinletDownloadsLogic.detailCaption(
                phase: phase,
                progress: progress,
                isGroup: isGroup,
                save: "Save",
                saveAll: "Save all",
                savedShort: "Saved",
                tryAgain: "Try again"
            )
            XCTAssertEqual(caption, expected, "phase \(String(describing: phase))")
        }
    }

    func testRemovalCopyDistinguishesStopVersusDelete() {
        let movie = finletTVMovie("m1", name: "Solo")
        let stop = FinletTVDetailRemoval.make(target: movie, savedChildren: 0, isSaved: false)
        XCTAssertEqual(stop.confirmLabel, "Stop saving")
        let remove = FinletTVDetailRemoval.make(target: movie, savedChildren: 0, isSaved: true)
        XCTAssertEqual(remove.confirmLabel, "Remove")
    }
}

// MARK: - Settings clear-all proof

@MainActor
final class FinletTVDownloadsSettingsTests: XCTestCase {

    private var harness: FinletTVStoreHarness!

    override func setUp() async throws {
        harness = FinletTVStoreHarness()
        harness.installActiveServer()
        harness.enterGrownUp()
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    func testClearAllDownloadsGoesThroughParentProof() {
        let h = harness!
        XCTAssertTrue(h.store.setParentPIN("1234"))
        // Settings: Clear All wraps confirm behind requestParentProof — with a
        // PIN set, the action must not run until proof completes.
        var confirmRaised = false
        h.store.requestParentProof(reason: "clear all downloads") {
            confirmRaised = true
        }
        XCTAssertFalse(confirmRaised)
        XCTAssertEqual(h.store.parentProofRequest?.reason, "clear all downloads")
        h.store.completeParentProof()
        XCTAssertTrue(confirmRaised)
    }

    func testQualityAndWifiPersistOnSettings() {
        let h = harness!
        h.store.settings.quality = .high
        h.store.settings.wifiOnly = true
        // didSet on AppStore.settings writes PersistenceKeys.settings — the
        // Settings screen bindings must survive a reload.
        let reloaded: AppSettings? = h.store.persistence.load(PersistenceKeys.settings)
        XCTAssertEqual(reloaded?.quality, .high)
        XCTAssertEqual(reloaded?.wifiOnly, true)
    }
}

// MARK: - Saved screen slice / series collapse

final class FinletTVDownloadsScreenLogicTests: XCTestCase {

    private func record(
        id: String,
        phase: DownloadPhase,
        item: MediaItem,
        seriesID: String? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 0)
    ) -> DownloadRecord {
        DownloadRecord(
            itemID: id,
            phase: phase,
            item: item,
            seriesID: seriesID,
            createdAt: createdAt
        )
    }

    func testSlicePutsInFlightInActiveAndDoneInDone() {
        let movie = MediaItem(id: "m", name: "M", type: .movie)
        let slices = FinletDownloadsLogic.slice([
            record(id: "a", phase: .downloading, item: movie, createdAt: Date(timeIntervalSince1970: 1)),
            record(id: "b", phase: .done, item: movie, createdAt: Date(timeIntervalSince1970: 2)),
            record(id: "c", phase: .failed, item: movie, createdAt: Date(timeIntervalSince1970: 3)),
        ])
        XCTAssertEqual(slices.active.map(\.itemID), ["a", "c"])
        XCTAssertEqual(slices.done.map(\.itemID), ["b"])
    }

    func testSeriesEpisodesCollapseIntoOneOfflineTile() {
        let ep1 = MediaItem(
            id: "e1", name: "Keepy Uppy", type: .episode,
            seriesId: "bluey", seriesName: "Bluey", indexNumber: 1
        )
        let ep2 = MediaItem(
            id: "e2", name: "Magic Xylophone", type: .episode,
            seriesId: "bluey", seriesName: "Bluey", indexNumber: 2
        )
        let movie = MediaItem(id: "m", name: "Solo", type: .movie)
        let tiles = FinletDownloadsLogic.offlineTiles(from: [
            record(id: "e1", phase: .done, item: ep1, seriesID: "bluey",
                   createdAt: Date(timeIntervalSince1970: 10)),
            record(id: "e2", phase: .done, item: ep2, seriesID: "bluey",
                   createdAt: Date(timeIntervalSince1970: 20)),
            record(id: "m", phase: .done, item: movie,
                   createdAt: Date(timeIntervalSince1970: 5)),
        ])
        XCTAssertEqual(tiles.count, 2)
        let series = tiles.first { $0.isSeries }
        XCTAssertEqual(series?.id, "bluey")
        XCTAssertEqual(series?.item.name, "Bluey")
        XCTAssertEqual(series?.item.childCount, 2)
        XCTAssertEqual(tiles.first?.id, "bluey", "newest series save should sort first")
        XCTAssertEqual(tiles.last?.id, "m")
    }

    func testOfflineSeriesItemResolvesFromEpisodeRecordsAlone() {
        let ep1 = MediaItem(
            id: "e1", name: "Keepy Uppy", type: .episode,
            seriesId: "bluey", seriesName: "Bluey", indexNumber: 1
        )
        let ep2 = MediaItem(
            id: "e2", name: "Magic Xylophone", type: .episode,
            seriesId: "bluey", seriesName: "Bluey", indexNumber: 2
        )
        let records = [
            record(id: "e1", phase: .done, item: ep1, seriesID: "bluey"),
            record(id: "e2", phase: .done, item: ep2, seriesID: "bluey"),
        ]
        // No downloadsByID["bluey"] — Detail's localMatch falls back here.
        let series = FinletDownloadsLogic.offlineSeriesItem(id: "bluey", records: records)
        XCTAssertEqual(series?.id, "bluey")
        XCTAssertEqual(series?.name, "Bluey")
        XCTAssertEqual(series?.type, .series)
        XCTAssertEqual(series?.childCount, 2)
        XCTAssertNil(FinletDownloadsLogic.offlineSeriesItem(id: "missing", records: records))
    }
}

// MARK: - Saved ↔ Detail ↔ Settings loop (documented contracts)

@MainActor
final class FinletTVDownloadsLoopTests: XCTestCase {

    /// Saved tab exists; Settings still relocks when leaving for Saved;
    /// Detail Save captions stay in sync with FinletDownloadsLogic.
    func testSavedTabAndSettingsRelockAndDetailCaptionFormALoop() {
        XCTAssertEqual(FinletTVTab.saved.title, "Saved")
        XCTAssertEqual(FinletTVTab.saved.symbol, "arrow.down.circle")

        XCTAssertTrue(
            FinletTVSettingsGate.shouldRelock(arrivingAt: .saved, unlocked: true),
            "leaving Settings for Saved must relock"
        )
        XCTAssertFalse(
            FinletTVSettingsGate.shouldRelock(arrivingAt: .settings, unlocked: true)
        )

        let caption = FinletDownloadsLogic.detailCaption(
            phase: .downloading,
            progress: 0.5,
            isGroup: false,
            save: "Save",
            saveAll: "Save all",
            savedShort: "Saved",
            tryAgain: "Try again"
        )
        XCTAssertEqual(caption, "50%")
    }
}
