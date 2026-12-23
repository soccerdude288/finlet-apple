import Foundation
import Combine
#if canImport(GoogleCast)
import GoogleCast
#endif

// MARK: - CastManager
// Owns the Google Cast session: discovery state, the device picker, loading
// media on the DEFAULT media receiver, remote transport, subtitle tracks,
// and Jellyfin progress reporting for the remote session. iOS-only (the
// Cast/ directory is excluded from the tvOS target); every SDK touch is
// additionally guarded with canImport so the file degrades to inert stubs
// if the package isn't linked.
//
// The pure "what do we tell the receiver to play" logic lives in
// Core/CastLoadPlan.swift (SDK-free, unit-tested) — this class only adapts
// the plan to GCK types and babysits the session.

@MainActor
final class CastManager: NSObject, ObservableObject {

    enum RemoteState: Equatable {
        case idle
        case buffering
        case playing
        case paused
    }

    struct ActiveSession: Equatable {
        let deviceName: String
    }

    /// At least one cast device is discoverable — gates the cast buttons.
    @Published private(set) var devicesAvailable = false
    /// Non-nil while connected to a device.
    @Published private(set) var session: ActiveSession?
    @Published private(set) var remoteState: RemoteState = .idle
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    /// Side-loadable text tracks of the loaded item (server VTT delivery).
    @Published private(set) var subtitleTracks: [CastLoadPlan.SubtitleTrack] = []
    @Published private(set) var activeSubtitleTrackID: Int?
    /// Audio tracks of the loaded item's media source (only populated when
    /// there is a real choice — the picker hides for single-track sources).
    /// Switching re-resolves with `audioStreamIndex` and reloads.
    @Published private(set) var audioTracks: [PlaybackAudioTrack] = []
    @Published private(set) var activeAudioStreamIndex: Int?
    /// The next episode to offer as the cast item nears its end (nil when
    /// autoplay rules say no, or it's not an episode).
    @Published private(set) var upNext: MediaItem?
    /// A cast session that died with a meaningful live position — drives the
    /// "Continue on this device?" offer. The remote screen clears it.
    @Published var interrupted: InterruptedSession?
    /// The item currently loaded on the receiver (nil once it finishes).
    @Published private(set) var castingItemID: String?
    @Published private(set) var loadError: String?

    struct InterruptedSession: Equatable {
        let item: MediaItem
        let positionSeconds: Double
        let durationSeconds: Double
    }

    static let friendlyLoadError = "We couldn't send this to your TV — try again"

    private weak var store: AppStore?
    private var castingItem: MediaItem?
    private var lastProgressReport = Date()
    private var didStartContext = false
    private var pollTimer: Timer?
    /// One next-episode lookup per loaded item (fires near the end).
    private var upNextChecked = false

    nonisolated override init() {
        super.init()
    }

    // MARK: Context lifecycle

    /// Idempotent. Called from RootView's launch task — NOT at composition
    /// time, so the unit-test host never boots Cast discovery (the SDK pokes
    /// the local network, which can raise the permission dialog mid-test).
    func start() {
        #if canImport(GoogleCast)
        guard !didStartContext else { return }
        guard NSClassFromString("XCTestCase") == nil else { return }
        didStartContext = true
        let criteria = GCKDiscoveryCriteria(applicationID: kGCKDefaultMediaReceiverApplicationID)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        GCKCastContext.setSharedInstanceWith(options)
        // We build our own remote UI — never the SDK's expanded controls.
        // (useDefaultExpandedMediaControls defaults to false; left that way.)
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name.gckCastStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.castStateChanged() }
        }
        castStateChanged()
        #endif
    }

    /// The SDK's standard device picker — connect when idle, disconnect
    /// controls when a session is active. Our themed UI takes over for
    /// everything else.
    func presentDeviceDialog() {
        #if canImport(GoogleCast)
        guard didStartContext else { return }
        GCKCastContext.sharedInstance().presentCastDialog()
        #endif
    }

    #if canImport(GoogleCast)
    private var attachedClient: GCKRemoteMediaClient?

    private var remoteClient: GCKRemoteMediaClient? {
        guard didStartContext else { return nil }
        return GCKCastContext.sharedInstance().sessionManager.currentCastSession?.remoteMediaClient
    }

    /// Single source of truth for discovery + connection state — the
    /// castState notification fires for every transition, so we never depend
    /// on getting individual listener callbacks right.
    private func castStateChanged() {
        guard didStartContext else { return }
        let context = GCKCastContext.sharedInstance()
        devicesAvailable = context.castState != .noDevicesAvailable

        switch context.castState {
        case .connected:
            guard let castSession = context.sessionManager.currentCastSession else { return }
            session = ActiveSession(deviceName: castSession.device.friendlyName ?? "TV")
            if let client = castSession.remoteMediaClient, client !== attachedClient {
                attachedClient?.remove(self)
                client.add(self)
                attachedClient = client
            }
            startPolling()
        case .connecting:
            break // keep whatever we had; resolution comes next tick
        default:
            // Disconnected (TV off, someone ended the session, app revoked):
            // close out the Jellyfin session cleanly. A meaningful live
            // position first raises the "Continue on this device?" offer —
            // but only while the remote screen is actually up (a deliberate
            // "Stop casting" cleared `castingItem` before this fires).
            if session != nil {
                // Compute the offer BEFORE the clear (which resets the item
                // and, defensively, `interrupted` itself) and raise it after.
                var offer: InterruptedSession?
                if let item = castingItem, store?.playerTarget != nil,
                   CastHandoff.shouldOfferContinueLocally(position: position, duration: duration) {
                    offer = InterruptedSession(
                        item: item,
                        positionSeconds: position,
                        durationSeconds: duration
                    )
                }
                reportStoppedIfNeeded(at: position)
                clearRemotePlayback()
                interrupted = offer
            }
            attachedClient?.remove(self)
            attachedClient = nil
            session = nil
            stopPolling()
        }
    }
    #endif

    // MARK: Loading

    /// Resolves the item AGAINST THE CHROMECAST PROFILE (its own
    /// PlaybackInfo round-trip and PlaySessionId — the receiver can't play
    /// everything this device can) and loads it on the receiver, resuming
    /// from the saved position.
    func load(item: MediaItem, store: AppStore) async {
        guard castingItemID != item.id else { return }
        await performLoad(item: item, store: store, audioStreamIndex: nil, startAt: nil)
    }

    /// Re-resolve the CURRENT item with a different audio track and reload
    /// the receiver at the live position (mirrors the local player's
    /// server-driven track switch).
    func selectAudioTrack(index: Int) async {
        guard let store, let item = castingItem, index != activeAudioStreamIndex else { return }
        await performLoad(item: item, store: store, audioStreamIndex: index, startAt: position)
    }

    /// "Up next — Play" on the remote screen: hand the next episode to the
    /// store's normal play path (rating checks, resume merge); RootView keys
    /// a fresh remote screen for it, whose load lands on the cast session.
    func playUpNext(store: AppStore) {
        guard let next = upNext else { return }
        upNext = nil
        store.play(next)
    }

    /// The user explicitly declined a held post-credits Up Next offer
    /// (closed the remote screen) — drop it.
    func dismissUpNext() {
        upNext = nil
    }

    private func performLoad(
        item: MediaItem,
        store: AppStore,
        audioStreamIndex: Int?,
        startAt: Double?
    ) async {
        #if canImport(GoogleCast)
        self.store = store
        loadError = nil
        // Loading fresh content supersedes any pending "continue on this
        // device?" offer from an earlier interruption.
        interrupted = nil

        // Switching items (or streams) mid-session: close the previous
        // Jellyfin session first.
        if castingItem != nil {
            reportStoppedIfNeeded(at: position)
        }

        let bitrate = min(store.settings.streamQuality.maxBitrate, DeviceProfile.chromecastMaxBitrate)
        guard let resolution = await store.resolvePlayback(
            for: item,
            audioStreamIndex: audioStreamIndex,
            profile: .chromecast(maxStreamingBitrate: bitrate)
        ) else {
            loadError = Self.friendlyLoadError
            return
        }
        guard let client = remoteClient else {
            // Session dropped while we were resolving.
            loadError = Self.friendlyLoadError
            return
        }

        var start: Double = startAt ?? 0
        if startAt == nil,
           let resume = store.continueStates[item.id],
           resume.positionSeconds > 5,
           resume.durationSeconds > 0,
           resume.positionSeconds < resume.durationSeconds * 0.95 {
            start = resume.positionSeconds
        }

        let imageKind: ImageKind =
            (item.backdropImageTags?.isEmpty == false || item.imageTags?["Backdrop"] != nil)
            ? .backdrop : .primary
        let plan = CastLoadPlan.make(
            item: item,
            resolution: resolution,
            serverBaseURL: store.api.baseURL,
            apiKey: store.api.accessToken,
            imageURL: store.imageURL(for: item, kind: imageKind, maxWidth: 960),
            startPositionSeconds: start
        )
        PlaybackLog.logger.info(
            "cast load \(item.id, privacy: .public): \(resolution.method.rawValue, privacy: .public) type=\(plan.contentType, privacy: .public) subs=\(plan.subtitles.count)"
        )

        castingItem = item
        castingItemID = item.id
        subtitleTracks = plan.subtitles
        activeSubtitleTrackID = nil
        // Audio picker only when the source really has a choice.
        audioTracks = resolution.audioTracks.count > 1 ? resolution.audioTracks : []
        activeAudioStreamIndex = resolution.selectedAudioStreamIndex
            ?? resolution.audioTracks.first(where: \.isDefault)?.index
            ?? resolution.audioTracks.first?.index
        upNext = nil
        upNextChecked = false
        position = start
        duration = plan.durationSeconds
        remoteState = .buffering
        lastProgressReport = Date()

        client.loadMedia(with: Self.loadRequest(for: plan))
        store.reportPlaybackStart(item, positionSeconds: start)
        #else
        loadError = Self.friendlyLoadError
        #endif
    }

    #if canImport(GoogleCast)
    /// CastLoadPlan → GCK types. Pure adaptation, no decisions.
    private static func loadRequest(for plan: CastLoadPlan) -> GCKMediaLoadRequestData {
        let metadata = GCKMediaMetadata(metadataType: plan.kind == .tvEpisode ? .tvShow : .movie)
        metadata.setString(plan.title, forKey: kGCKMetadataKeyTitle)
        if let series = plan.seriesName {
            metadata.setString(series, forKey: kGCKMetadataKeySeriesTitle)
        }
        if let season = plan.seasonNumber {
            metadata.setInteger(season, forKey: kGCKMetadataKeySeasonNumber)
        }
        if let episode = plan.episodeNumber {
            metadata.setInteger(episode, forKey: kGCKMetadataKeyEpisodeNumber)
        }
        if let image = plan.imageURL {
            metadata.addImage(GCKImage(url: image, width: 960, height: 540))
        }

        let tracks: [GCKMediaTrack] = plan.subtitles.compactMap { sub in
            GCKMediaTrack(
                identifier: sub.trackID,
                contentIdentifier: sub.url.absoluteString,
                contentType: "text/vtt",
                type: .text,
                textSubtype: .subtitles,
                name: sub.name,
                // RFC 5646 code is mandatory for subtitle tracks; "und"
                // (undetermined) when Jellyfin didn't report one.
                languageCode: sub.languageCode ?? "und",
                customData: nil
            )
        }

        let info = GCKMediaInformationBuilder(contentURL: plan.contentURL)
        info.streamType = .buffered
        info.contentType = plan.contentType
        info.metadata = metadata
        if plan.durationSeconds > 0 {
            info.streamDuration = plan.durationSeconds
        }
        info.mediaTracks = tracks.isEmpty ? nil : tracks

        let request = GCKMediaLoadRequestDataBuilder()
        request.mediaInformation = info.build()
        request.startTime = plan.startPositionSeconds
        request.autoplay = true
        return request.build()
    }
    #endif

    // MARK: Remote transport

    func togglePlayPause() {
        #if canImport(GoogleCast)
        guard let client = remoteClient else { return }
        if remoteState == .paused {
            client.play()
        } else {
            client.pause()
            // Pause reports immediately, like the local player does.
            if let item = castingItem {
                store?.reportPlaybackProgress(
                    item,
                    positionSeconds: position,
                    durationSeconds: duration,
                    isPaused: true
                )
                lastProgressReport = Date()
            }
        }
        #endif
    }

    func skip(by delta: Double) {
        let upperBound = duration > 0 ? max(0, duration - 1) : Double.greatestFiniteMagnitude
        seek(to: min(upperBound, max(0, position + delta)))
    }

    func seek(to seconds: Double) {
        #if canImport(GoogleCast)
        guard let client = remoteClient else { return }
        position = seconds
        let options = GCKMediaSeekOptions()
        options.interval = seconds
        client.seek(with: options)
        #endif
    }

    /// nil = subtitles off.
    func selectSubtitle(trackID: Int?) {
        #if canImport(GoogleCast)
        guard let client = remoteClient else { return }
        activeSubtitleTrackID = trackID
        client.setActiveTrackIDs(trackID.map { [NSNumber(value: $0)] } ?? [])
        #endif
    }

    /// "Stop casting": report the final position, stop remote playback, and
    /// end the session (the TV returns to its idle screen).
    func stopCasting() {
        reportStoppedIfNeeded(at: position)
        clearRemotePlayback()
        #if canImport(GoogleCast)
        guard didStartContext else { return }
        GCKCastContext.sharedInstance().sessionManager.endSessionAndStopCasting(true)
        #endif
    }

    // MARK: Internals

    private func clearRemotePlayback() {
        castingItem = nil
        castingItemID = nil
        subtitleTracks = []
        activeSubtitleTrackID = nil
        audioTracks = []
        activeAudioStreamIndex = nil
        upNext = nil
        upNextChecked = false
        remoteState = .idle
        // A pending handoff offer never survives an explicit stop/reset —
        // stale `interrupted` state would hijack the NEXT local playback
        // into the cast remote screen (RootView mounts it whenever
        // session or interrupted is non-nil).
        interrupted = nil
    }

    /// RootView reports every `playerTarget` change here: an interruption
    /// offer is only meaningful while the remote screen for THAT item is
    /// still up. The target going nil (player closed elsewhere) or moving to
    /// a different item makes the offer stale — left in place it would mount
    /// the cast remote screen over the next LOCAL playback.
    func notePlayerTargetChanged(_ target: PlayerTarget?) {
        guard let current = interrupted else { return }
        if target?.item.id != current.item.id {
            interrupted = nil
        }
    }

    /// Final Jellyfin report for the current cast item — clears `castingItem`
    /// so it can never double-fire.
    private func reportStoppedIfNeeded(at seconds: Double) {
        guard let item = castingItem else { return }
        castingItem = nil
        store?.reportPlaybackStopped(item, positionSeconds: seconds, durationSeconds: duration)
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollTick() }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// 1 Hz: track the receiver's position; push a Jellyfin progress report
    /// every ~10 s — the same store path (and resume bookkeeping) the local
    /// player uses.
    private func pollTick() {
        #if canImport(GoogleCast)
        guard let client = remoteClient else { return }
        let streamPosition = client.approximateStreamPosition()
        if streamPosition.isFinite, streamPosition > 0 {
            position = streamPosition
        }
        // Nearing the end: look the next episode up ONCE (autoplay rules
        // apply inside store.nextEpisode) and surface the offer.
        if !upNextChecked, upNext == nil,
           let store, let current = castingItem,
           remoteState == .playing || remoteState == .buffering,
           CastHandoff.shouldOfferUpNext(position: position, duration: duration) {
            upNextChecked = true
            Task { @MainActor [weak self] in
                let next = await store.nextEpisode(after: current)
                guard let self, self.castingItem?.id == current.id else { return }
                self.upNext = next
            }
        }
        guard let item = castingItem,
              remoteState == .playing || remoteState == .paused,
              Date().timeIntervalSince(lastProgressReport) >= 10
        else { return }
        lastProgressReport = Date()
        store?.reportPlaybackProgress(
            item,
            positionSeconds: position,
            durationSeconds: duration,
            isPaused: remoteState == .paused
        )
        #endif
    }
}

// MARK: - GCKRemoteMediaClientListener

#if canImport(GoogleCast)
// @preconcurrency: the Cast SDK documents that listener callbacks arrive on
// the main thread; this turns the isolation check into a runtime assertion
// instead of a Swift 6 error.
extension CastManager: @preconcurrency GCKRemoteMediaClientListener {
    func remoteMediaClient(_ client: GCKRemoteMediaClient, didUpdate mediaStatus: GCKMediaStatus?) {
        guard let mediaStatus else { return }

        if let streamDuration = mediaStatus.mediaInformation?.streamDuration,
           streamDuration.isFinite, streamDuration > 0 {
            duration = streamDuration
        }

        switch mediaStatus.playerState {
        case .playing:
            remoteState = .playing
        case .paused:
            remoteState = .paused
        case .buffering, .loading:
            remoteState = .buffering
        case .idle:
            remoteState = .idle
            // Finished (or stopped from the TV side): close out the Jellyfin
            // session. .finished at the duration marks the item played.
            if castingItem != nil, mediaStatus.idleReason != .none {
                if mediaStatus.idleReason == .finished {
                    position = duration
                    reportStoppedIfNeeded(at: duration)
                    // A natural finish keeps the Up Next offer alive as a
                    // post-credits choice — the remote screen stays up until
                    // the user plays it or dismisses. (Session LOSS still
                    // clears everything via castStateChanged.)
                    let pendingUpNext = upNext
                    clearRemotePlayback()
                    upNext = pendingUpNext
                } else {
                    reportStoppedIfNeeded(at: position)
                    clearRemotePlayback()
                }
            }
        default:
            break
        }

        // Mirror the receiver's active text track into the picker state.
        let active = (mediaStatus.activeTrackIDs ?? []).map(\.intValue)
        activeSubtitleTrackID = subtitleTracks.first { active.contains($0.trackID) }?.trackID
    }
}
#endif
