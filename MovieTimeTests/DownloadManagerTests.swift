import XCTest
import Combine
@testable import MovieTime

// MARK: - Stub API

/// Full `JellyfinAPI` conformance with canned responses — no network, ever.
/// `downloadPlan` defaults to a failure so unit tests never start a real
/// download task against the injected (ephemeral) session.
final class StubJellyfinAPI: JellyfinAPI {
    struct Unsupported: Error {}

    var baseURL: URL?
    var accessToken: String?
    var userID: String?
    var maxStreamingBitrate = StreamQuality.auto.maxBitrate

    var planResult: Result<DownloadPlan, Error> = .failure(URLError(.notConnectedToInternet))
    var imageURLOverride: URL?
    private(set) var downloadPlanCallCount = 0

    func publicInfo(at url: URL, timeout: TimeInterval) async throws -> PublicSystemInfo {
        PublicSystemInfo(id: "stub-server", serverName: "Stub")
    }

    func publicUsers() async throws -> [JellyfinUser] { [] }
    func allUsers() async throws -> [JellyfinUser] { [] }

    func authenticate(username: String, password: String) async throws -> AuthenticationResult {
        throw Unsupported()
    }

    func views() async throws -> [MediaItem] { [] }
    func items(_ query: ItemQuery) async throws -> [MediaItem] { [] }
    func filters() async throws -> QueryFilters { QueryFilters() }
    func item(id: String) async throws -> MediaItem { MediaItem(id: id, name: "Stub", type: .movie) }
    func resumeItems() async throws -> [MediaItem] { [] }
    func nextUp(seriesID: String?) async throws -> [MediaItem] { [] }
    func episodes(seriesID: String) async throws -> [MediaItem] { [] }

    func imageURL(itemID: String, kind: ImageKind, tag: String?, maxWidth: Int) -> URL? {
        imageURLOverride
    }

    func playbackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?
    ) async throws -> PlaybackInfoResponse {
        PlaybackInfoResponse(mediaSources: [])
    }

    func streamURL(itemID: String, mediaSourceID: String?, container: String?) -> URL? { nil }
    func trickplayURL(itemID: String, width: Int, index: Int, mediaSourceID: String?) -> URL? { nil }
    func mediaSegments(itemID: String) async throws -> [MediaSegment] { [] }

    func downloadPlan(for item: MediaItem, quality: DownloadQuality) async throws -> DownloadPlan {
        downloadPlanCallCount += 1
        return try planResult.get()
    }

    func reportPlaybackStart(itemID: String, positionSeconds: Double) async {}
    func reportPlaybackProgress(itemID: String, positionSeconds: Double, isPaused: Bool) async {}
    func reportPlaybackStopped(itemID: String, positionSeconds: Double) async {}
    func setFavorite(itemID: String, isFavorite: Bool) async throws {}
    func markPlayed(itemID: String, played: Bool) async throws {}
    // Never hit the network from a unit-test fake.
    func imageData(at url: URL) async throws -> Data { Data() }
}

// MARK: - Tests

@MainActor
final class DownloadManagerTests: XCTestCase {
    // MARK: Helpers

    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-manager-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    /// Manager with an injected ephemeral session — no background session is
    /// ever registered from unit tests.
    private func makeManager(
        directory: URL,
        api: StubJellyfinAPI = StubJellyfinAPI(),
        availableCapacity: @escaping DownloadAvailableCapacity = { _ in nil }
    ) -> DownloadManager {
        let store = DownloadManifestStore(directory: directory)
        return DownloadManager(api: api, store: store, directory: directory,
                               availableCapacity: availableCapacity) { _, delegate in
            URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        }
    }

    private func makeItem(id: String, name: String = "Ocean Explorers") -> MediaItem {
        MediaItem(id: id, name: name, type: .movie)
    }

    /// Writes a `.done` row straight into the manifest (pre-manager-init) and
    /// optionally creates the matching fake video file on disk.
    @discardableResult
    private func seedDoneRecord(
        id: String,
        directory: URL,
        totalBytes: Int64? = nil,
        fileContents: Data? = Data("fake video".utf8)
    ) -> DownloadRecord {
        let record = DownloadRecord(
            itemID: id,
            phase: .done,
            progress: 1,
            fileName: "\(id).mp4",
            totalBytes: totalBytes,
            item: makeItem(id: id)
        )
        DownloadManifestStore(directory: directory).upsert(record)
        if let fileContents {
            try? fileContents.write(to: directory.appendingPathComponent("\(id).mp4"))
        }
        return record
    }

    // MARK: Enqueue

    func testStorageErrorClassificationWalksUnderlyingErrors() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: 28)
        let nested = NSError(domain: NSCocoaErrorDomain, code: 1,
                             userInfo: [NSUnderlyingErrorKey: posix])
        let outer = NSError(domain: NSURLErrorDomain, code: -1,
                            userInfo: [NSUnderlyingErrorKey: nested])
        XCTAssertTrue(DownloadManager.isStorageError(outer))
        XCTAssertTrue(DownloadManager.isStorageError(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile)))
        XCTAssertTrue(DownloadManager.isStorageError(
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)))
        XCTAssertFalse(DownloadManager.isStorageError(URLError(.notConnectedToInternet)))
    }

    func testPreflightRefusesDownloadAndRetryClearsReason() async throws {
        let directory = makeTempDirectory()
        let api = StubJellyfinAPI()
        api.planResult = .success(DownloadPlan(
            videoURL: URL(string: "http://127.0.0.1:9/video")!,
            fileExtension: "mp4", expectedBytes: 200_000_000))
        let manager = makeManager(directory: directory, api: api,
                                  availableCapacity: { _ in 150_000_000 })
        var failures: [DownloadRecord] = []
        manager.onItemFailed = { failures.append($0) }

        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)
        for _ in 0..<200 where manager.records["m1"]?.phase != .failed {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(manager.records["m1"]?.failureReason, .insufficientStorage)
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(DownloadManifestStore(directory: directory).load()["m1"]?.failureReason,
                       .insufficientStorage)

        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)
        XCTAssertEqual(manager.records["m1"]?.phase, .queued)
        XCTAssertNil(manager.records["m1"]?.failureReason)
    }

    func testRestoredFailureDoesNotAnnounce() {
        let directory = makeTempDirectory()
        DownloadManifestStore(directory: directory).upsert(DownloadRecord(
            itemID: "m1", phase: .failed, item: makeItem(id: "m1"),
            failureReason: .insufficientStorage))
        let manager = makeManager(directory: directory)
        var announced = false
        manager.onItemFailed = { _ in announced = true }
        XCTAssertEqual(manager.records["m1"]?.failureReason, .insufficientStorage)
        XCTAssertFalse(announced)
    }

    func testEnqueueWritesQueuedRecordSynchronously() {
        let directory = makeTempDirectory()
        let manager = makeManager(directory: directory)

        manager.enqueue(item: makeItem(id: "m1"), seriesID: "s1", quality: .standard, wifiOnly: true)

        // Visible immediately, before any async planning has run.
        let record = manager.records["m1"]
        XCTAssertEqual(record?.phase, .queued)
        XCTAssertEqual(record?.progress, 0)
        XCTAssertEqual(record?.seriesID, "s1")
        XCTAssertEqual(record?.item.name, "Ocean Explorers")

        // And already persisted to the manifest on disk.
        let onDisk = DownloadManifestStore(directory: directory).load()
        XCTAssertEqual(onDisk["m1"]?.phase, .queued)
        XCTAssertEqual(onDisk["m1"]?.seriesID, "s1")
    }

    func testEnqueueIsIgnoredWhenAlreadyDoneWithFileOnDisk() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 10)
        let api = StubJellyfinAPI()
        let manager = makeManager(directory: directory, api: api)

        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .high, wifiOnly: true)

        XCTAssertEqual(manager.records["m1"]?.phase, .done)
    }

    func testEnqueueMarksRecordFailedWhenPlanFails() async throws {
        let directory = makeTempDirectory()
        let api = StubJellyfinAPI() // planResult defaults to failure
        let manager = makeManager(directory: directory, api: api)

        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)

        // Let the async planning task run and fail.
        for _ in 0..<200 where manager.records["m1"]?.phase != .failed {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(manager.records["m1"]?.phase, .failed)
        XCTAssertEqual(api.downloadPlanCallCount, 1)
        // Failure is persisted so it survives relaunch.
        XCTAssertEqual(DownloadManifestStore(directory: directory).load()["m1"]?.phase, .failed)
    }

    func testRecordsPublisherEmitsOnEnqueue() {
        let directory = makeTempDirectory()
        let manager = makeManager(directory: directory)

        var received: [[String: DownloadRecord]] = []
        let cancellable = manager.recordsPublisher.sink { received.append($0) }
        defer { cancellable.cancel() }

        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)

        XCTAssertGreaterThanOrEqual(received.count, 2) // initial value + enqueue
        XCTAssertEqual(received.last?["m1"]?.phase, .queued)
    }

    // MARK: Delete

    func testDeleteRemovesRecordVideoFileAndImages() throws {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 10)
        let primary = directory.appendingPathComponent("img-m1-Primary.jpg")
        let backdrop = directory.appendingPathComponent("img-m1-Backdrop.jpg")
        try Data("p".utf8).write(to: primary)
        try Data("b".utf8).write(to: backdrop)

        let manager = makeManager(directory: directory)
        XCTAssertNotNil(manager.records["m1"]) // survived reconcile (file exists)

        manager.delete(itemID: "m1")

        XCTAssertNil(manager.records["m1"])
        let fileManager = FileManager.default
        XCTAssertFalse(fileManager.fileExists(atPath: directory.appendingPathComponent("m1.mp4").path))
        XCTAssertFalse(fileManager.fileExists(atPath: primary.path))
        XCTAssertFalse(fileManager.fileExists(atPath: backdrop.path))
        // Manifest row is gone on disk too.
        XCTAssertNil(DownloadManifestStore(directory: directory).load()["m1"])
    }

    func testDeleteAllClearsRecordsFilesAndManifest() throws {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 5)
        seedDoneRecord(id: "m2", directory: directory, totalBytes: 7)
        let image = directory.appendingPathComponent("img-m2-Primary.jpg")
        try Data("p".utf8).write(to: image)

        let manager = makeManager(directory: directory)
        XCTAssertEqual(manager.records.count, 2)

        manager.deleteAll()

        XCTAssertTrue(manager.records.isEmpty)
        XCTAssertEqual(manager.totalBytesUsed, 0)
        let fileManager = FileManager.default
        XCTAssertFalse(fileManager.fileExists(atPath: directory.appendingPathComponent("m1.mp4").path))
        XCTAssertFalse(fileManager.fileExists(atPath: directory.appendingPathComponent("m2.mp4").path))
        XCTAssertFalse(fileManager.fileExists(atPath: image.path))
        XCTAssertTrue(DownloadManifestStore(directory: directory).load().isEmpty)
    }

    // MARK: totalBytesUsed

    func testTotalBytesUsedPrefersStoredTotalBytes() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 1_000)
        seedDoneRecord(id: "m2", directory: directory, totalBytes: 234)

        let manager = makeManager(directory: directory)

        XCTAssertEqual(manager.totalBytesUsed, 1_234)
    }

    func testTotalBytesUsedFallsBackToFileSizeWhenTotalBytesMissing() {
        let directory = makeTempDirectory()
        let contents = Data("12345678".utf8) // 8 bytes on disk
        seedDoneRecord(id: "m1", directory: directory, totalBytes: nil, fileContents: contents)
        seedDoneRecord(id: "m2", directory: directory, totalBytes: 100)

        let manager = makeManager(directory: directory)

        XCTAssertEqual(manager.totalBytesUsed, 108)
    }

    func testTotalBytesUsedIgnoresNonDoneRecords() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 50)
        // A queued record with totalBytes set must not count.
        var queued = DownloadRecord(itemID: "m2", phase: .queued, item: makeItem(id: "m2"))
        queued.totalBytes = 999
        DownloadManifestStore(directory: directory).upsert(queued)

        let manager = makeManager(directory: directory)

        XCTAssertEqual(manager.totalBytesUsed, 50)
    }

    // MARK: localVideoURL

    func testLocalVideoURLReturnsFileForCompletedDownload() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 10)

        let manager = makeManager(directory: directory)

        let url = manager.localVideoURL(for: "m1")
        XCTAssertEqual(url, directory.appendingPathComponent("m1.mp4"))
    }

    func testLocalVideoURLIsNilForNonDonePhases() {
        let directory = makeTempDirectory()
        let manager = makeManager(directory: directory)

        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)

        XCTAssertEqual(manager.records["m1"]?.phase, .queued)
        XCTAssertNil(manager.localVideoURL(for: "m1"))
        XCTAssertNil(manager.localVideoURL(for: "never-enqueued"))
    }

    // MARK: localImageURL

    func testLocalImageURLReturnsExistingArtworkAnyPhase() throws {
        let directory = makeTempDirectory()
        // Artwork exists even though there is no record at all — offline
        // rendering may still want it.
        let primary = directory.appendingPathComponent("img-m1-Primary.jpg")
        try Data("jpeg".utf8).write(to: primary)

        let manager = makeManager(directory: directory)

        XCTAssertEqual(manager.localImageURL(for: "m1", kind: .primary), primary)
        XCTAssertNil(manager.localImageURL(for: "m1", kind: .backdrop))
        XCTAssertNil(manager.localImageURL(for: "m2", kind: .primary))
    }

    // MARK: Relaunch reconciliation

    func testReconcileDropsDoneRecordWhoseFileIsMissing() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "ghost", directory: directory, totalBytes: 10, fileContents: nil) // no file
        seedDoneRecord(id: "real", directory: directory, totalBytes: 10) // file exists

        let manager = makeManager(directory: directory)

        XCTAssertNil(manager.records["ghost"])
        XCTAssertEqual(manager.records["real"]?.phase, .done)
        // The pruning is persisted so the next launch agrees.
        let onDisk = DownloadManifestStore(directory: directory).load()
        XCTAssertNil(onDisk["ghost"])
        XCTAssertNotNil(onDisk["real"])
    }

    func testReconcileMarksOrphanedInProgressRecordsFailed() {
        let directory = makeTempDirectory()
        // A .downloading row with no persisted task to reattach — e.g. the app
        // was killed before the task map could be written.
        let orphan = DownloadRecord(
            itemID: "m1",
            phase: .downloading,
            progress: 0.4,
            item: makeItem(id: "m1")
        )
        DownloadManifestStore(directory: directory).upsert(orphan)

        let manager = makeManager(directory: directory)

        XCTAssertEqual(manager.records["m1"]?.phase, .failed)
        XCTAssertEqual(DownloadManifestStore(directory: directory).load()["m1"]?.phase, .failed)
        XCTAssertNil(manager.localVideoURL(for: "m1"))
    }

    func testReconcileKeepsFailedRecordsForRetry() {
        let directory = makeTempDirectory()
        let failed = DownloadRecord(itemID: "m1", phase: .failed, item: makeItem(id: "m1"))
        DownloadManifestStore(directory: directory).upsert(failed)

        let manager = makeManager(directory: directory)

        XCTAssertEqual(manager.records["m1"]?.phase, .failed)
    }

    // MARK: Pause / resume (user-facing .paused phase)

    func testPauseQueuedRecordBecomesPausedAndPersists() {
        let directory = makeTempDirectory()
        let manager = makeManager(directory: directory)
        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)
        XCTAssertEqual(manager.records["m1"]?.phase, .queued)

        manager.pause(itemID: "m1")

        XCTAssertEqual(manager.records["m1"]?.phase, .paused)
        XCTAssertEqual(DownloadManifestStore(directory: directory).load()["m1"]?.phase, .paused)
    }

    func testPauseIgnoresDoneAndFailedRecords() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "done", directory: directory, totalBytes: 10)
        let failed = DownloadRecord(itemID: "bad", phase: .failed, item: makeItem(id: "bad"))
        DownloadManifestStore(directory: directory).upsert(failed)
        let manager = makeManager(directory: directory)

        manager.pause(itemID: "done")
        manager.pause(itemID: "bad")

        XCTAssertEqual(manager.records["done"]?.phase, .done)
        XCTAssertEqual(manager.records["bad"]?.phase, .failed)
    }

    func testResumeWithoutBlobReturnsFalseAndStaysPaused() {
        let directory = makeTempDirectory()
        let manager = makeManager(directory: directory)
        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)
        manager.pause(itemID: "m1") // paused while queued — no task, no blob

        XCTAssertFalse(manager.resume(itemID: "m1"))
        // The caller's fallback (fresh enqueue) is what un-sticks it.
        XCTAssertEqual(manager.records["m1"]?.phase, .paused)
    }

    func testResumeOnNonPausedRecordReturnsFalse() {
        let directory = makeTempDirectory()
        seedDoneRecord(id: "m1", directory: directory, totalBytes: 10)
        let manager = makeManager(directory: directory)

        XCTAssertFalse(manager.resume(itemID: "m1"))
        XCTAssertFalse(manager.resume(itemID: "never-enqueued"))
    }

    func testReconcileKeepsPausedRecordsAndTheirResumeFiles() throws {
        let directory = makeTempDirectory()
        let paused = DownloadRecord(
            itemID: "m1",
            phase: .paused,
            progress: 0.4,
            item: makeItem(id: "m1"),
            pausedFileExtension: "mp4"
        )
        DownloadManifestStore(directory: directory).upsert(paused)
        let blob = directory.appendingPathComponent("m1.resume")
        try Data("resume-blob".utf8).write(to: blob)

        let manager = makeManager(directory: directory)

        // Survives relaunch as paused (never flipped to failed), blob intact.
        XCTAssertEqual(manager.records["m1"]?.phase, .paused)
        XCTAssertEqual(manager.records["m1"]?.pausedFileExtension, "mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: blob.path))
    }

    func testEnqueueRetriesPausedRecordThroughTheQueuedPath() {
        let directory = makeTempDirectory()
        let paused = DownloadRecord(itemID: "m1", phase: .paused, item: makeItem(id: "m1"))
        DownloadManifestStore(directory: directory).upsert(paused)
        let manager = makeManager(directory: directory)
        XCTAssertEqual(manager.records["m1"]?.phase, .paused)

        // The resume(itemID:) fallback path: a fresh enqueue re-plans (and
        // still picks up any resume file on disk).
        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)

        XCTAssertEqual(manager.records["m1"]?.phase, .queued)
    }

    /// resume() success path through the injectable session factory: a
    /// paused record with a stored blob creates a real download task,
    /// flips to `.downloading`, and consumes the blob. Runs against the
    /// CONCRETE DownloadManager — deleting the real implementation (the
    /// protocol default returns false) fails this test.
    func testResumeWithBlobStartsTaskAndMarksDownloading() throws {
        let directory = makeTempDirectory()
        let paused = DownloadRecord(
            itemID: "m1",
            phase: .paused,
            progress: 0.4,
            item: makeItem(id: "m1"),
            pausedFileExtension: "mp4"
        )
        DownloadManifestStore(directory: directory).upsert(paused)
        let blob = directory.appendingPathComponent("m1.resume")
        // Minimal VALID resume blob (URLSession parses it as a plist; a
        // version-1 dict with the download URL is the smallest accepted
        // shape). Production blobs are written by URLSession itself.
        let resumeInfo: [String: Any] = [
            "NSURLSessionResumeInfoVersion": 1,
            "NSURLSessionDownloadURL": "http://127.0.0.1:9/never",
            "NSURLSessionResumeBytesReceived": 0,
        ]
        try PropertyListSerialization
            .data(fromPropertyList: resumeInfo, format: .xml, options: 0)
            .write(to: blob)
        let manager: DownloadManager = makeManager(directory: directory)

        XCTAssertTrue(manager.resume(itemID: "m1"))

        XCTAssertEqual(manager.records["m1"]?.phase, .downloading)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blob.path),
                       "the blob is consumed by the resumed task")
    }

    /// F5: pausing a download whose background task from a previous launch
    /// was never reattached must find the LIVE task in the session and
    /// cancel it (for its resume data) — the old code returned early and
    /// left the task running with its bytes orphaned. The suspended
    /// delegate queue holds reattachment back so the un-reattached window
    /// is deterministic.
    func testPauseCancelsUnreattachedBackgroundTask() async throws {
        let directory = makeTempDirectory()
        // A .downloading record + a persisted task-map row (task id 1).
        let record = DownloadRecord(
            itemID: "m1", phase: .downloading, progress: 0.4, item: makeItem(id: "m1")
        )
        DownloadManifestStore(directory: directory).upsert(record)
        struct SeededSessionState: Codable {
            var wifiOnly: Bool
            var tasks: [Int: DownloadTaskRegistry.Pending]
        }
        let state = SeededSessionState(
            wifiOnly: true,
            tasks: [1: DownloadTaskRegistry.Pending(itemID: "m1", fileExtension: "mkv")]
        )
        try JSONEncoder().encode(state).write(to: directory.appendingPathComponent("session.json"))

        // Factory plants a LIVE task (running against a non-routable host,
        // so it hangs) the manager never reattaches — the suspended
        // delegate queue defers every getAllTasks callback, holding
        // reattachment back deterministically.
        let delegateQueue = OperationQueue()
        delegateQueue.isSuspended = true
        var plantedTask: URLSessionDownloadTask?
        let store = DownloadManifestStore(directory: directory)
        let manager = DownloadManager(
            api: StubJellyfinAPI(), store: store, directory: directory
        ) { _, delegate in
            let session = URLSession(
                configuration: .ephemeral, delegate: delegate, delegateQueue: delegateQueue
            )
            let task = session.downloadTask(with: URL(string: "http://10.255.255.1/never")!)
            task.resume() // never-resumed tasks are invisible to getAllTasks
            plantedTask = task
            return session
        }
        XCTAssertEqual(plantedTask?.taskIdentifier, 1, "first task in a fresh session")
        XCTAssertEqual(manager.records["m1"]?.phase, .downloading)

        manager.pause(itemID: "m1")

        XCTAssertEqual(manager.records["m1"]?.phase, .paused)
        XCTAssertEqual(manager.records["m1"]?.pausedFileExtension, "mkv",
                       "the extension survives from the persisted task map")

        // Release the queued getAllTasks callbacks: reattach (registry
        // already empty — must not stomp the pause) then the pause's
        // live-task lookup, which must cancel the planted task.
        delegateQueue.isSuspended = false
        for _ in 0..<300 where plantedTask?.state == .running {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotEqual(plantedTask?.state, .running,
                          "the un-reattached task must be cancelled, not left running")
        XCTAssertNotEqual(plantedTask?.state, .suspended)
        XCTAssertEqual(manager.records["m1"]?.phase, .paused,
                       "late reattachment must not overwrite the pause")
    }

    func testCancelPausedRecordRemovesRecordAndResumeFile() throws {
        let directory = makeTempDirectory()
        let paused = DownloadRecord(itemID: "m1", phase: .paused, item: makeItem(id: "m1"))
        DownloadManifestStore(directory: directory).upsert(paused)
        let blob = directory.appendingPathComponent("m1.resume")
        try Data("resume-blob".utf8).write(to: blob)
        let manager = makeManager(directory: directory)

        manager.cancel(itemID: "m1")

        XCTAssertNil(manager.records["m1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: blob.path))
    }

    // MARK: Cancel

    func testCancelRemovesQueuedRecordAndManifestRow() {
        let directory = makeTempDirectory()
        let manager = makeManager(directory: directory)
        manager.enqueue(item: makeItem(id: "m1"), seriesID: nil, quality: .standard, wifiOnly: true)
        XCTAssertEqual(manager.records["m1"]?.phase, .queued)

        manager.cancel(itemID: "m1")

        XCTAssertNil(manager.records["m1"])
        XCTAssertNil(DownloadManifestStore(directory: directory).load()["m1"])
    }
}
