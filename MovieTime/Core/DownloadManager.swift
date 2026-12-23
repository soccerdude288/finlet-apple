import Foundation
import Combine
import os

enum DownloadLog {
    static let logger = Logger(subsystem: "app.finlet.finlet", category: "downloads")
}

// MARK: - Task registry
// Thread-safe map of URLSession taskIdentifier → (itemID, fileExtension).
// It is shared between the MainActor manager and the nonisolated
// URLSessionDownloadDelegate callbacks, and its contents are persisted (via
// the manager, to {dir}/session.json) so in-flight background tasks can be
// re-associated with their items after an app relaunch.
final class DownloadTaskRegistry: @unchecked Sendable {
    struct Pending: Codable, Equatable {
        var itemID: String
        var fileExtension: String
    }

    private let lock = NSLock()
    private var tasks: [Int: Pending] = [:]
    private var lastReported: [Int: (progress: Double, at: Date)] = [:]

    func register(taskID: Int, itemID: String, fileExtension: String) {
        lock.lock(); defer { lock.unlock() }
        tasks[taskID] = Pending(itemID: itemID, fileExtension: fileExtension)
    }

    func pending(for taskID: Int) -> Pending? {
        lock.lock(); defer { lock.unlock() }
        return tasks[taskID]
    }

    func taskID(forItem itemID: String) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return tasks.first(where: { $0.value.itemID == itemID })?.key
    }

    func unregister(taskID: Int) {
        lock.lock(); defer { lock.unlock() }
        tasks.removeValue(forKey: taskID)
        lastReported.removeValue(forKey: taskID)
    }

    func all() -> [Int: Pending] {
        lock.lock(); defer { lock.unlock() }
        return tasks
    }

    var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return tasks.isEmpty
    }

    func replaceAll(_ map: [Int: Pending]) {
        lock.lock(); defer { lock.unlock() }
        tasks = map
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        tasks = [:]
        lastReported = [:]
    }

    /// UI-update throttle: passes when progress advanced ≥ 0.5%, ≥ 0.25 s
    /// elapsed since the last report, or the download just hit 100%.
    func shouldReport(taskID: Int, progress: Double, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let last = lastReported[taskID],
           progress < 1,
           progress - last.progress < 0.005,
           now.timeIntervalSince(last.at) < 0.25 {
            return false
        }
        lastReported[taskID] = (progress, now)
        return true
    }
}

// MARK: - Download manager

/// Creates the URLSession the manager downloads with. Production uses the
/// default factory (a background session); tests inject one that returns an
/// ephemeral session so no background daemon registration happens.
public typealias DownloadSessionFactory =
    (URLSessionConfiguration, URLSessionDownloadDelegate) -> URLSession
public typealias DownloadAvailableCapacity = @Sendable (URL) -> Int64?

/// The offline download engine. Owns the manifest (source of truth for the
/// Downloads screen and offline browsing), drives background URLSession
/// download tasks, caches artwork locally, and reconciles state with disk on
/// every launch so downloads survive suspension, relaunch, and reboot.
@MainActor
public final class DownloadManager: NSObject, ObservableObject, DownloadManaging {

    public static let backgroundSessionIdentifier = "app.finlet.finlet.downloads"

    // MARK: State

    @Published public private(set) var records: [String: DownloadRecord]

    public var recordsPublisher: AnyPublisher<[String: DownloadRecord], Never> {
        $records.eraseToAnyPublisher()
    }

    /// Fired (on the main actor) when a download reaches `.done` — wire this
    /// up to enqueue the next episode when "auto-save next" is on.
    public var onItemCompleted: ((DownloadRecord) -> Void)?

    /// Fired (on the main actor) whenever a record transitions INTO
    /// `.failed` — the roots announce it for VoiceOver.
    public var onItemFailed: ((DownloadRecord) -> Void)?

    /// Set this from `application(_:handleEventsForBackgroundURLSession:completionHandler:)`;
    /// it is invoked once the background session has delivered all its events.
    public var backgroundCompletionHandler: (() -> Void)?

    private let api: JellyfinAPI
    private let store: DownloadManifestStore
    private let directory: URL
    private let sessionFactory: DownloadSessionFactory
    private let availableCapacity: DownloadAvailableCapacity
    private static let storageMargin: Int64 = 100 * 1_024 * 1_024
    private let registry = DownloadTaskRegistry()

    private var urlSession: URLSession?
    private var lastWifiOnly = true
    /// Tasks started (or reattached) in this process, by itemID.
    private var activeTasks: [String: URLSessionDownloadTask] = [:]

    // MARK: Init

    /// - Parameters:
    ///   - api: used for `downloadPlan(for:quality:)` and `imageURL(...)`.
    ///   - store: the manifest store; also supplies the default media directory.
    ///   - directory: where video/image files land (defaults to the store's
    ///     directory, i.e. Application Support/Downloads).
    ///   - sessionFactory: lets tests inject an ephemeral session. Production
    ///     leaves the default, which builds a session from the background
    ///     configuration the manager passes in.
    public init(
        api: JellyfinAPI,
        store: DownloadManifestStore = DownloadManifestStore(),
        directory: URL? = nil,
        availableCapacity: @escaping DownloadAvailableCapacity = { directory in
            #if os(tvOS)
            return (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
                .volumeAvailableCapacity.map(Int64.init)
            #else
            (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
            #endif
        },
        sessionFactory: @escaping DownloadSessionFactory = { configuration, delegate in
            URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }
    ) {
        self.api = api
        self.store = store
        self.directory = directory ?? store.directory
        self.sessionFactory = sessionFactory
        self.availableCapacity = availableCapacity
        self.records = store.load()
        super.init()

        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        reconcileOnLaunch()
    }

    // MARK: DownloadManaging — enqueue

    public func hasCapacity(forExpectedBytes bytes: Int64) -> Bool {
        guard let free = availableCapacity(directory) else { return true }
        return bytes <= max(0, free - Self.storageMargin)
    }

    public static func isStorageError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let underlying = current, depth < 16 {
            if underlying.domain == NSURLErrorDomain && underlying.code == NSURLErrorCannotWriteToFile
                || underlying.domain == NSPOSIXErrorDomain && underlying.code == 28
                || underlying.domain == NSCocoaErrorDomain && underlying.code == NSFileWriteOutOfSpaceError {
                return true
            }
            current = underlying.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private func failureReason(for error: Error, itemID: String) -> DownloadFailureReason? {
        if Self.isStorageError(error) { return .insufficientStorage }
        guard let free = availableCapacity(directory) else { return nil }
        let remaining = records[itemID].flatMap { record -> Int64? in
            guard let total = record.totalBytes else { return nil }
            return max(0, total - Int64(Double(total) * record.progress))
        }
        return free < Self.storageMargin || (remaining.map { free < $0 } ?? false)
            ? .insufficientStorage : nil
    }

    public func enqueue(item: MediaItem, seriesID: String?, quality: DownloadQuality, wifiOnly: Bool) {
        enqueue(item: item, seriesID: seriesID, quality: quality, wifiOnly: wifiOnly, mediaSourceID: nil)
    }

    public func enqueue(
        item: MediaItem,
        seriesID: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    ) {
        enqueue(
            item: item, seriesID: seriesID, seriesRating: nil,
            quality: quality, wifiOnly: wifiOnly, mediaSourceID: mediaSourceID
        )
    }

    public func enqueue(
        item: MediaItem,
        seriesID: String?,
        seriesRating: String?,
        quality: DownloadQuality,
        wifiOnly: Bool,
        mediaSourceID: String?
    ) {
        let itemID = item.id
        if let existing = records[itemID] {
            let sameVersion = MediaVersions.savedCopyMatches(
                savedSourceID: existing.mediaSourceID,
                requestedSourceID: mediaSourceID,
                itemID: itemID
            )
            switch existing.phase {
            case .queued, .downloading:
                // Already in flight — unless it is the OTHER version, which
                // the viewer has since asked for instead.
                if sameVersion { return }
                delete(itemID: itemID)
            case .done:
                if localVideoURL(for: itemID) != nil {
                    if sameVersion { return } // already saved
                    // One saved copy per title: choosing the other version
                    // replaces it rather than leaving two files under one id.
                    delete(itemID: itemID)
                }
            case .failed, .paused:
                // Retry/continue — resume data (if any) is picked up below —
                // but resume data belongs to the version that made it.
                if !sameVersion { delete(itemID: itemID) }
            }
        }

        // Synchronously visible + persisted before any network work happens,
        // so the Downloads screen reflects the tap immediately.
        let record = DownloadRecord(
            itemID: itemID, phase: .queued, item: item, seriesID: seriesID,
            mediaSourceID: mediaSourceID, seriesRating: seriesRating
        )
        records[itemID] = record
        store.save(records)

        fetchArtwork(for: item)

        Task {
            await self.startDownload(itemID: itemID, quality: quality, wifiOnly: wifiOnly)
        }
    }

    private func startDownload(itemID: String, quality: DownloadQuality, wifiOnly: Bool) async {
        guard let record = records[itemID], record.phase == .queued else { return }
        do {
            let plan = try await api.downloadPlan(
                for: record.item,
                quality: quality,
                mediaSourceID: record.mediaSourceID
            )
            // The record may have been cancelled while we were planning.
            guard records[itemID]?.phase == .queued else { return }

            if let expected = plan.expectedBytes, !hasCapacity(forExpectedBytes: expected) {
                updateRecord(itemID) { record in
                    record.totalBytes = expected
                    record.phase = .failed
                    record.failureReason = .insufficientStorage
                }
                return
            }

            let session = ensureSession(wifiOnly: wifiOnly)
            let task: URLSessionDownloadTask
            let resumeURL = resumeDataURL(for: itemID)
            if let resumeData = try? Data(contentsOf: resumeURL) {
                // A previous failure left resume data — pick up where it
                // stopped. (A resumed task keeps the cellular policy of the
                // request it was originally created with.)
                task = session.downloadTask(withResumeData: resumeData)
                try? FileManager.default.removeItem(at: resumeURL)
            } else {
                // The wifiOnly policy is applied per request, not per session,
                // so the one background session is never torn down/recreated.
                var request = URLRequest(url: plan.videoURL)
                request.allowsCellularAccess = !wifiOnly
                task = session.downloadTask(with: request)
            }

            registry.register(taskID: task.taskIdentifier, itemID: itemID, fileExtension: plan.fileExtension)
            activeTasks[itemID] = task
            persistSessionState()
            task.resume()

            updateRecord(itemID) { record in
                record.phase = .downloading
                if let expected = plan.expectedBytes { record.totalBytes = expected }
            }
        } catch {
            updateRecord(itemID) { $0.phase = .failed }
        }
    }

    // MARK: DownloadManaging — pause / resume

    /// User-facing pause: cancel the task `byProducingResumeData`, keep the
    /// blob on disk, and mark the record `.paused`. Non-destructive (no
    /// confirmation needed) — Resume picks up where it stopped. The record
    /// flips to `.paused` BEFORE the task is cancelled and its registry row
    /// is dropped first, so the delegate's `didCompleteWithError` (which
    /// fires for cancellations too) finds no pending row and can't stomp
    /// the pause with a `.failed`.
    public func pause(itemID: String) {
        guard let record = records[itemID],
              record.phase == .queued || record.phase == .downloading
        else { return }
        let task = activeTasks.removeValue(forKey: itemID)
        let taskID = task?.taskIdentifier ?? registry.taskID(forItem: itemID)
        let fileExtension = taskID.flatMap { registry.pending(for: $0)?.fileExtension }
        if let taskID {
            registry.unregister(taskID: taskID)
        }
        persistSessionState()
        updateRecord(itemID) { record in
            record.phase = .paused
            if let fileExtension { record.pausedFileExtension = fileExtension }
        }
        let resumeURL = resumeDataURL(for: itemID)
        /// Serialized resume-blob write: delegate-queue callback hops to the
        /// main actor so the write can't race removeDownload (a pause racing
        /// a cancel must not strand a stale blob for a future enqueue).
        func storeResumeData(_ resumeData: Data?) {
            Task { @MainActor in
                guard let resumeData, self.records[itemID]?.phase == .paused else { return }
                try? resumeData.write(to: resumeURL, options: .atomic)
            }
        }
        if let task {
            task.cancel { storeResumeData($0) }
        } else if let taskID {
            // A background task from a previous launch that was never
            // reattached (mirrors removeDownload's lookup): find it live in
            // the session and cancel it FOR ITS RESUME DATA, so the bytes
            // it already downloaded land in the blob instead of being
            // orphaned when the task is later cancelled or lost.
            urlSession?.getAllTasks { tasks in
                guard let live = tasks.first(where: { $0.taskIdentifier == taskID })
                        as? URLSessionDownloadTask
                else { return }
                live.cancel { storeResumeData($0) }
            }
        }
    }

    /// Continue a paused download from its stored resume data. Returns
    /// false when there is no blob (paused while still queued, or the
    /// server's response wasn't resumable) — the caller falls back to a
    /// fresh enqueue, which replans and STILL checks the resume file.
    @discardableResult
    public func resume(itemID: String) -> Bool {
        guard let record = records[itemID], record.phase == .paused else { return false }
        let resumeURL = resumeDataURL(for: itemID)
        guard let fileExtension = record.pausedFileExtension,
              let resumeData = try? Data(contentsOf: resumeURL)
        else { return false }
        try? FileManager.default.removeItem(at: resumeURL)
        let session = ensureSession(wifiOnly: lastWifiOnly)
        let task = session.downloadTask(withResumeData: resumeData)
        registry.register(taskID: task.taskIdentifier, itemID: itemID, fileExtension: fileExtension)
        activeTasks[itemID] = task
        persistSessionState()
        task.resume()
        updateRecord(itemID) { record in
            record.phase = .downloading
            record.failureReason = nil
        }
        return true
    }

    // MARK: DownloadManaging — cancel / delete

    public func cancel(itemID: String) {
        removeDownload(itemID: itemID)
    }

    public func delete(itemID: String) {
        removeDownload(itemID: itemID)
    }

    private func removeDownload(itemID: String) {
        if let task = activeTasks.removeValue(forKey: itemID) {
            task.cancel() // plain cancel: no resume data kept — partials are discarded
        } else if let taskID = registry.taskID(forItem: itemID) {
            // A background task from a previous launch we never reattached.
            urlSession?.getAllTasks { tasks in
                tasks.first { $0.taskIdentifier == taskID }?.cancel()
            }
        }
        if let taskID = registry.taskID(forItem: itemID) {
            registry.unregister(taskID: taskID)
        }
        removeFiles(for: itemID)
        records.removeValue(forKey: itemID)
        store.save(records)
        persistSessionState()
    }

    public func deleteAll() {
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        urlSession?.getAllTasks { tasks in
            for task in tasks { task.cancel() }
        }
        for itemID in Array(records.keys) {
            removeFiles(for: itemID)
        }
        registry.removeAll()
        records = [:]
        store.removeAll()
        persistSessionState()
    }

    /// Deletes the video, artwork, and resume-data files for one item.
    private func removeFiles(for itemID: String) {
        let fileManager = FileManager.default
        var urls = [
            resumeDataURL(for: itemID),
            imageFileURL(itemID: itemID, kind: .primary),
            imageFileURL(itemID: itemID, kind: .backdrop),
        ]
        if let fileName = records[itemID]?.fileName {
            urls.append(directory.appendingPathComponent(fileName))
        }
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
        for kind in [ImageKind.primary, .backdrop] {
            NotificationCenter.default.post(
                name: .downloadedArtworkDidChange, object: imageFileURL(itemID: itemID, kind: kind)
            )
        }
    }

    // MARK: DownloadManaging — queries

    public var totalBytesUsed: Int64 {
        var total: Int64 = 0
        for record in records.values where record.phase == .done {
            if let bytes = record.totalBytes {
                total += bytes
            } else if let fileName = record.fileName {
                let path = directory.appendingPathComponent(fileName).path
                let attributes = try? FileManager.default.attributesOfItem(atPath: path)
                total += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return total
    }

    public func localVideoURL(for itemID: String) -> URL? {
        guard let record = records[itemID],
              record.phase == .done,
              let fileName = record.fileName
        else { return nil }
        let url = directory.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func localImageURL(for itemID: String, kind: ImageKind) -> URL? {
        let url = imageFileURL(itemID: itemID, kind: kind)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Session

    // wifiOnly design choice: the policy is enforced per *task* via
    // `URLRequest.allowsCellularAccess` (see startDownload) rather than per
    // session, so exactly one session — and one background identifier — is
    // ever created and never recreated. (Recreating a background session with
    // the same identifier while the old one is still invalidating is
    // documented-undefined and can drop delegate callbacks.) The session's
    // configuration allows cellular; each new download task carries the
    // wifiOnly flag from its enqueue, so toggling the setting takes effect on
    // the very next enqueue. Caveat: a task resumed from resume data keeps
    // the cellular policy of the original request it was created with.
    private func ensureSession(wifiOnly: Bool) -> URLSession {
        lastWifiOnly = wifiOnly
        if let session = urlSession { return session }
        #if targetEnvironment(simulator)
        // Background download tasks are unreliable in the simulator (they fail
        // with NSURLErrorDomain -1); use an ordinary session there. Devices
        // get the real background session so downloads survive suspension.
        let configuration = URLSessionConfiguration.default
        #else
        let configuration = URLSessionConfiguration.background(
            withIdentifier: Self.backgroundSessionIdentifier
        )
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        #endif
        configuration.allowsCellularAccess = true
        let session = sessionFactory(configuration, self)
        urlSession = session
        persistSessionState()
        return session
    }

    // MARK: Relaunch reconciliation

    /// Brings the manifest, the persisted task map, and the files on disk back
    /// into agreement after a (re)launch.
    private func reconcileOnLaunch() {
        if let state = loadSessionState() {
            lastWifiOnly = state.wifiOnly
            registry.replaceAll(state.tasks)
        }

        var changed = false
        let pendingItemIDs = Set(registry.all().values.map(\.itemID))
        for (itemID, var record) in records {
            switch record.phase {
            case .done:
                // A completed record whose file vanished is useless offline — drop it.
                if localVideoURL(for: itemID) == nil {
                    records.removeValue(forKey: itemID)
                    changed = true
                }
            case .queued, .downloading:
                if pendingItemIDs.contains(itemID) {
                    // A background task may still be running for it.
                    if record.phase != .downloading {
                        record.phase = .downloading
                        records[itemID] = record
                        changed = true
                    }
                } else {
                    // Nothing in flight and no task to reattach: mark failed so
                    // the UI offers a retry (which reuses any resume data).
                    record.phase = .failed
                    records[itemID] = record
                    changed = true
                }
            case .failed, .paused:
                // Paused survives relaunch as paused — the blob is on disk
                // and Resume reattaches from it whenever the user asks.
                break
            }
        }
        if changed { store.save(records) }

        // Belt-and-suspenders: a .resume file whose item has no record is an
        // orphan (e.g. a failure raced a cancel in a past run) — delete it so
        // it can never poison a future enqueue of the same item.
        let fileManager = FileManager.default
        if let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "resume" {
                let itemID = url.deletingPathExtension().lastPathComponent
                if records[itemID] == nil {
                    try? fileManager.removeItem(at: url)
                }
            }
        }

        // Recreating the background session by identifier is what re-attaches
        // tasks that kept running while we were dead; our delegate then gets
        // their remaining events.
        if !registry.isEmpty {
            let session = ensureSession(wifiOnly: lastWifiOnly)
            session.getAllTasks { [weak self] tasks in
                Task { @MainActor in
                    self?.reattach(tasks)
                }
            }
        }
    }

    private func reattach(_ tasks: [URLSessionTask]) {
        var liveTaskIDs = Set<Int>()
        for task in tasks {
            guard let downloadTask = task as? URLSessionDownloadTask,
                  let pending = registry.pending(for: task.taskIdentifier)
            else { continue }
            liveTaskIDs.insert(task.taskIdentifier)
            activeTasks[pending.itemID] = downloadTask
        }
        // Registry rows with no live task: the task died without our delegate
        // hearing about it. Mark those records failed so the user can retry.
        for (taskID, pending) in registry.all() where !liveTaskIDs.contains(taskID) {
            registry.unregister(taskID: taskID)
            // Stale failure discovered during restore — don't announce it.
            updateRecord(pending.itemID, announce: false) { $0.phase = .failed }
        }
        persistSessionState()
    }

    // MARK: Artwork

    /// Best-effort: snapshot Primary + Backdrop art next to the video so the
    /// Downloads screen renders fully offline. Idempotent — kinds whose file
    /// already exists are skipped — so it is called both at enqueue and again
    /// when the download completes (when the network is provably working) to
    /// recover from a flaky fetch at enqueue time. Failures are silently
    /// ignored.
    private func fetchArtwork(for item: MediaItem) {
        let targets: [(kind: ImageKind, maxWidth: Int, tag: String?)] = [
            (.primary, 600, item.imageTags?[ImageKind.primary.rawValue]),
            (.backdrop, 1200, item.backdropImageTags?.first),
        ]
        for target in targets {
            let destination = imageFileURL(itemID: item.id, kind: target.kind)
            guard !FileManager.default.fileExists(atPath: destination.path),
                  let url = api.imageURL(
                      itemID: item.id,
                      kind: target.kind,
                      tag: target.tag,
                      maxWidth: target.maxWidth
                  )
            else { continue }
            Task.detached(priority: .utility) {
                let request = URLRequest(url: url, timeoutInterval: 15)
                for attempt in 0..<2 {
                    if attempt > 0 {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                    }
                    // Only persist a verified 200 with a non-empty body —
                    // writing an error page as the .jpg would permanently
                    // block future retries via the fileExists guard above.
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200,
                          !data.isEmpty
                    else { continue }
                    try? data.write(to: destination, options: .atomic)
                    NotificationCenter.default.post(name: .downloadedArtworkDidChange, object: destination)
                    return
                }
            }
        }
    }

    // MARK: File locations

    private nonisolated func imageFileURL(itemID: String, kind: ImageKind) -> URL {
        directory.appendingPathComponent("img-\(itemID)-\(kind.rawValue).jpg")
    }

    private nonisolated func resumeDataURL(for itemID: String) -> URL {
        directory.appendingPathComponent("\(itemID).resume")
    }

    private nonisolated var sessionStateURL: URL {
        directory.appendingPathComponent("session.json")
    }

    // MARK: Persisted session state (task map + wifiOnly)

    private struct SessionState: Codable {
        var wifiOnly: Bool
        var tasks: [Int: DownloadTaskRegistry.Pending]
    }

    private func persistSessionState() {
        let state = SessionState(wifiOnly: lastWifiOnly, tasks: registry.all())
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: sessionStateURL, options: .atomic)
    }

    private func loadSessionState() -> SessionState? {
        guard let data = try? Data(contentsOf: sessionStateURL) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: data)
    }

    // MARK: Record updates

    private func updateRecord(
        _ itemID: String,
        persist: Bool = true,
        announce: Bool = true,
        _ mutate: (inout DownloadRecord) -> Void
    ) {
        guard var record = records[itemID] else { return }
        let previousPhase = record.phase
        mutate(&record)
        records[itemID] = record
        if persist { store.save(records) }
        // Every failure path funnels through here — one central hook.
        // Restore-time reconciliation passes `announce: false` so stale
        // failures from a past run don't fire a burst of VoiceOver
        // announcements at launch; live failure paths keep announcing.
        if announce, record.phase == .failed, previousPhase != .failed {
            onItemFailed?(record)
        }
    }

    private func finishDownload(itemID: String, fileName: String, totalBytes: Int64?, taskID: Int) {
        registry.unregister(taskID: taskID)
        activeTasks.removeValue(forKey: itemID)
        try? FileManager.default.removeItem(at: resumeDataURL(for: itemID))
        persistSessionState()

        guard let record = records[itemID] else {
            // Cancelled while the file was landing — don't strand the file.
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
            return
        }
        // Retry artwork now that the network is provably working; idempotent —
        // kinds already on disk are skipped.
        fetchArtwork(for: record.item)
        updateRecord(itemID) { record in
            record.phase = .done
            record.progress = 1
            record.fileName = fileName
            if let totalBytes { record.totalBytes = totalBytes }
        }
        if let record = records[itemID] {
            onItemCompleted?(record)
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension DownloadManager: URLSessionDownloadDelegate {

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0,
              let pending = registry.pending(for: downloadTask.taskIdentifier)
        else { return }
        let progress = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        guard registry.shouldReport(taskID: downloadTask.taskIdentifier, progress: progress) else { return }

        let itemID = pending.itemID
        let expected = totalBytesExpectedToWrite
        Task { @MainActor in
            // Progress is UI-only state; don't hammer the manifest with writes.
            self.updateRecord(itemID, persist: false) { record in
                guard record.phase == .downloading || record.phase == .queued else { return }
                record.phase = .downloading
                record.progress = progress
                record.totalBytes = expected
            }
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let fileManager = FileManager.default
        guard let pending = registry.pending(for: downloadTask.taskIdentifier) else {
            try? fileManager.removeItem(at: location)
            return
        }
        // A non-2xx response body (e.g. a 401 page) must never be saved as a
        // "video" — fail the record instead.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            DownloadLog.logger.error("download \(pending.itemID) got HTTP \(http.statusCode)")
            try? fileManager.removeItem(at: location)
            let itemID = pending.itemID
            let taskID = downloadTask.taskIdentifier
            Task { @MainActor in
                self.registry.unregister(taskID: taskID)
                self.activeTasks.removeValue(forKey: itemID)
                self.persistSessionState()
                self.updateRecord(itemID) { $0.phase = .failed }
            }
            return
        }
        // The temp file dies when this method returns, so the move must happen
        // here, synchronously, on the session's queue.
        let fileName = "\(pending.itemID).\(pending.fileExtension)"
        let destination = directory.appendingPathComponent(fileName)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: location, to: destination)
        } catch {
            let itemID = pending.itemID
            let taskID = downloadTask.taskIdentifier
            Task { @MainActor in
                self.registry.unregister(taskID: taskID)
                self.activeTasks.removeValue(forKey: itemID)
                self.persistSessionState()
                let reason = self.failureReason(for: error, itemID: itemID)
                self.updateRecord(itemID) { record in
                    record.phase = .failed
                    record.failureReason = reason
                }
            }
            return
        }

        let attributes = try? fileManager.attributesOfItem(atPath: destination.path)
        let bytes = (attributes?[.size] as? NSNumber)?.int64Value
        let itemID = pending.itemID
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            self.finishDownload(itemID: itemID, fileName: fileName, totalBytes: bytes, taskID: taskID)
        }
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return } // success was handled in didFinishDownloadingTo
        guard let pending = registry.pending(for: task.taskIdentifier) else { return }
        DownloadLog.logger.error("download \(pending.itemID) failed: \(error as NSError)")

        // Capture resume data here, but write it on the main actor below so
        // the write is serialized against removeDownload — otherwise a
        // failure racing a cancel can strand a stale .resume file that
        // poisons the next enqueue of the same item.
        let nsError = error as NSError
        let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data

        let itemID = pending.itemID
        let taskID = task.taskIdentifier
        Task { @MainActor in
            self.registry.unregister(taskID: taskID)
            self.activeTasks.removeValue(forKey: itemID)
            self.persistSessionState()
            // If the record is gone the user cancelled — nothing to mark, and
            // resume data must not be kept for a future enqueue to pick up.
            guard self.records[itemID] != nil else { return }
            if let resumeData {
                // Keep resume data so a retry continues instead of starting over.
                try? resumeData.write(to: self.resumeDataURL(for: itemID), options: .atomic)
            }
            let reason = self.failureReason(for: error, itemID: itemID)
            self.updateRecord(itemID) { record in
                record.phase = .failed
                record.failureReason = reason
            }
        }
    }

    public nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            self.backgroundCompletionHandler?()
            self.backgroundCompletionHandler = nil
        }
    }
}

public extension Notification.Name {
    /// Posted (object: the file URL) when a downloaded artwork file is
    /// written or removed. `ImageLoader` keys decoded local art by path plus a per-file generation
    /// (no stat per render) and bumps the generation on this.
    static let downloadedArtworkDidChange = Notification.Name("FinletDownloadedArtworkDidChange")
}
