import SwiftUI
import AVFoundation
import AVKit
import Combine
import MediaPlayer
import UIKit

// MARK: - PlayerModel (shared iOS + tvOS playback core)
// Drives the AVPlayer: URL resolution (local file first), resume seeking,
// progress reporting (start / ~10s / stopped), and end-of-play handling.
// Extracted from PlayerScreen.swift so the tvOS player reuses the
// exact same engine — only the control surfaces differ per platform.

@MainActor
final class PlayerModel: ObservableObject {

    @Published private(set) var player: AVPlayer?
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    /// Whether playback is (or intends to be) running. Authoritative source:
    /// the player's `timeControlStatus` (see `handleTimeControl`) — transport
    /// buttons still flip it optimistically so the UI never lags a tap, but
    /// interruptions, route changes, and system pauses all land here too.
    @Published var isPlaying = false
    @Published var isLoading = true
    @Published var error: String?
    /// What went wrong, when `error` is set from a resolve failure — drives
    /// retry availability (auth errors can't be retried into a dead token)
    /// and the re-auth path. Nil for AVPlayer-level failures.
    @Published private(set) var errorKind: AppStore.PlaybackFailure?
    /// Mid-stream buffering (network hiccup) — show the friendly spinner.
    @Published private(set) var isStalled = false
    /// Stalled for too long — show the kid-friendly recovery panel.
    @Published private(set) var stalledOut = false

    /// True while the user drags the scrubber — time-observer updates pause.
    var isScrubbing = false
    /// True while a server-driven track switch is replacing the player item;
    /// position ticks from the outgoing item are ignored during the swap.
    private var isSwitchingStream = false

    // MARK: Subtitles

    /// One pickable subtitle. Tracks AVPlayer already knows (embedded
    /// mov_text, HLS-delivered) carry an AVMediaSelectionOption — switching
    /// is instant. Server-side tracks (external srt/vtt, PGS burn-in,
    /// embedded tracks hidden by a remux) carry the Jellyfin stream index —
    /// switching re-requests the stream with SubtitleStreamIndex.
    struct SubtitleChoice: Identifiable, Equatable {
        let id: String
        let display: String
        let option: AVMediaSelectionOption?
        let streamIndex: Int?

        init(id: String, display: String, option: AVMediaSelectionOption? = nil, streamIndex: Int? = nil) {
            self.id = id
            self.display = display
            self.option = option
            self.streamIndex = streamIndex
        }

        static let off = SubtitleChoice(id: "off", display: "Off")
    }

    /// Off + every available track (native + server-side); empty when there
    /// are none at all (the subtitles button hides then).
    @Published private(set) var subtitleChoices: [SubtitleChoice] = []
    @Published private(set) var selectedSubtitleID = SubtitleChoice.off.id
    private var legibleGroup: AVMediaSelectionGroup?

    // MARK: Audio tracks

    /// One pickable audio track. Direct play / local files carry an
    /// AVMediaSelectionOption (switching is instant, client-side); server-
    /// driven streams carry the Jellyfin stream index (switching re-requests
    /// the stream with AudioStreamIndex).
    struct AudioChoice: Identifiable, Equatable {
        let id: String
        let display: String
        let option: AVMediaSelectionOption?
        let streamIndex: Int?
    }

    /// Empty unless the video really has more than one audio track (the
    /// audio button hides then).
    @Published private(set) var audioChoices: [AudioChoice] = []
    @Published private(set) var selectedAudioID: String?
    private var audibleGroup: AVMediaSelectionGroup?

    // MARK: Up next (next-episode autoplay)

    /// Non-nil while the "Up next" countdown overlay is showing.
    @Published private(set) var upNext: MediaItem?
    /// The kid "The end!" card after a finish with no Up Next. Only shown
    /// when the screen opted in via `offersKidEndCard`; otherwise the
    /// player closes on its own as before.
    @Published private(set) var showKidEndCard = false
    /// Set by the screens that render the end card (the 16 app's phone and
    /// iPad players, for a kid profile) before `start`. tvOS leaves it off
    /// and keeps the auto-close.
    var offersKidEndCard = false
    private var endCardTask: Task<Void, Never>?
    /// An unattended end card closes back to the shows, so the screen can
    /// sleep again.
    static let kidEndCardAutoCloseSeconds: UInt64 = 60
    @Published private(set) var upNextSecondsLeft = 0
    private var upNextTask: Task<Void, Never>?
    /// True when the overlay came from "Skip credits" — cancelling then
    /// returns to the credits instead of closing the player.
    private var upNextViaSkip = false
    /// Exposed so the dismiss button can be labeled honestly: "Watch
    /// credits" when cancelling returns to the still-playing credits,
    /// "Done" when it closes the player after a natural finish.
    var upNextReturnsToCredits: Bool { upNextViaSkip }
    static let upNextCountdownSeconds = 15
    /// Opt-in: raise Up Next over the credits, before the file ends
    /// (`UpNextTrigger`), the way the Apple TV app and Netflix do. Set by
    /// the tvOS player before `start`. The iOS players leave it off and
    /// keep raising Up Next at the end (or from "Skip credits").
    var raisesUpNextBeforeEnd = false
    /// The early trigger already fired for this pass through the credits.
    /// Re-armed when the viewer seeks back before it.
    private var earlyUpNextFired = false
    /// The playhead at the previous early-trigger check; nil before the
    /// first tick.
    private var lastEarlyCheckTime: Double?
    /// When the early Up Next rises, if it can — nil until the duration is
    /// known. Read by tests and the tvOS screen.
    var upNextTrigger: UpNextTrigger.Trigger? {
        UpNextTrigger.trigger(duration: duration, segments: segments, chapters: chapters)
    }

    // MARK: Sleep timer (bedtime tool)

    /// True while the "Time for bed" panel is up. The timer itself lives in
    /// the AppStore (it must survive Up Next chaining — this model is
    /// rebuilt per episode); this flag is the per-player firing state.
    @Published private(set) var bedtimeReached = false
    /// The timer fired AT the episode boundary ("after this episode" or a
    /// timed deadline that lapsed during the credits) — dismissing the panel
    /// then closes the player, because the episode is over. The panels read
    /// it to pick honest copy ("press play to keep watching" only when play
    /// actually resumes something).
    private(set) var bedtimeAtEpisodeEnd = false

    /// The store's active timer (for the player menus' checkmarks).
    var sleepTimerMode: SleepTimer.Mode { store?.sleepTimerMode ?? .off }
    /// The option that armed it (menu checkmark identity).
    var sleepTimerOption: SleepTimer.Option { store?.sleepTimerOption ?? .off }

    /// Hardware/lock-screen play while the bedtime panel is up: an explicit
    /// play press IS the sanctioned way back in — dismiss and resume (or
    /// close, when the episode already ended).
    func resumeFromBedtime() {
        guard bedtimeReached else { return }
        bedtimeReached = false
        if bedtimeAtEpisodeEnd {
            finishAndClose()
        } else {
            togglePlayPause()
        }
    }

    /// Menu pick — forwards to the store (which announces it).
    func setSleepTimer(_ option: SleepTimer.Option) {
        store?.setSleepTimer(option)
    }

    /// A timed deadline passed while playing: pause and raise the panel.
    /// One-shot — the store's timer is consumed so dismiss + play resumes
    /// normally.
    private func fireSleepTimer() {
        store?.consumeSleepTimer()
        player?.pause()
        isPlaying = false
        reportProgressNow(isPaused: true)
        bedtimeAtEpisodeEnd = false
        bedtimeReached = true
        Announce.post(copy.bedtimeAnnouncement)
    }

    /// "OK" on the bedtime panel: dismiss WITHOUT resuming — an explicit
    /// play press is the only way back. When the episode already ended
    /// (after-this-episode mode) there is nothing to resume; close instead.
    func dismissBedtime() {
        bedtimeReached = false
        if bedtimeAtEpisodeEnd {
            finishAndClose()
        }
    }

    // MARK: Chapters / media segments / trickplay (playback extras)

    /// Chapter markers for the scrubber + jump list; [] when none.
    @Published private(set) var chapters: [ChapterMarker] = []
    /// The intro/credits segment the position is currently inside — drives
    /// the "Skip intro"/"Skip credits" pill. Nil hides the pill.
    @Published private(set) var activeSkipSegment: MediaSegment?
    /// Short-lived toast ("Skipped the intro") after an automatic skip.
    @Published private(set) var skipToast: String?
    /// Trickplay manifest when the server has scrubbing thumbnails.
    @Published private(set) var trickplay: TrickplayInfo?

    private var segments: [MediaSegment] = []
    /// True once a playback-extras fetch has completed for this item —
    /// error retries must not refetch (see `beginPlayback`).
    private var didLoadExtras = false
    private var autoSkippedSegmentIDs: Set<String> = []
    private var autoSkipTask: Task<Void, Never>?
    private var skipToastTask: Task<Void, Never>?
    private var extrasTask: Task<Void, Never>?

    /// Decoded trickplay tile sheets, most recently used last (simple LRU).
    private var trickplaySheets: [(index: Int, image: CGImage)] = []
    private var trickplaySheetTasks: [Int: Task<CGImage?, Never>] = [:]
    private var trickplayFailedSheets: [Int: Date] = [:]
    private static let trickplayRetryInterval: TimeInterval = 30
    private static let maxCachedTrickplaySheets = 4

    static let friendlyError = "We couldn't play this one — try again with wifi"
    static let stallMessage = "Your show got stuck — is the wifi okay?"
    static let stallSpokenMessage = "Your show got stuck. You can tap Try again, or go back."
    static let bufferingMessage = "Hold on… your show is loading"

    // MARK: Stall durability (watchdog-driven)

    /// The escalation ladder for stuck pipelines lives in PlaybackWatchdog
    /// (pure, deterministic — time arrives via injected samples). This model
    /// only builds samples on each tick and executes the returned action;
    /// `stalledOut` + the recovery panel remain the terminal state, now
    /// driven by `.surfacePanel` instead of a flat 20s timer.
    private var watchdog = PlaybackWatchdog(config: .init())
    /// A recovery seek or watchdog flush is in flight — the watchdog must
    /// hold fire while AVPlayer digests it (media time legitimately frozen).
    private var seekInFlight = false
    /// Invalidates stale seek completions: only the LATEST seek's completion
    /// may clear `seekInFlight` (superseded seeks complete `finished=false`
    /// after the newer one already re-armed the flag).
    private var seekGeneration = 0
    /// True from the first watchdog intervention until real recovery — the
    /// unit the auto-upload triggers close over ("a stall episode").
    private var stallEpisodeActive = false
    /// A hung resume seek must not park `beginPlayback` forever (the seek's
    /// completion never fires on some dead-network stalls) — after this we
    /// proceed to `startPlaying` and let the watchdog handle the pipeline.
    private static let initialSeekTimeoutSeconds: Double = 10

    /// Diagnostics auto-uploads are rate-limited process-wide (the shared
    /// diagnostics buffer survives per-episode model rebuilds, so the limit
    /// must too): at most one upload per 5 minutes.
    private static var lastLogUpload: Date?
    private static let logUploadMinInterval: TimeInterval = 300

    private weak var store: AppStore?
    private var item: MediaItem?
    private var localURL: URL?
    private var resolvedURL: URL?
    /// How the current URL plays (local / direct play / remux / transcode) —
    /// drives which audio-track mechanism applies.
    private var resolved: ResolvedPlayback?
    /// Set once AVPlayer has rejected a direct-played file: every later
    /// resolve for this item asks the server to package the stream instead.
    private var serverStreamOnly = false
    /// Stream cap below the quality setting after repeated stalls
    /// (`BitrateLadder`). nil = the setting. Lives for this title only.
    private var bitrateCap: Int?
    private var timeObserver: Any?
    private var statusCancellable: AnyCancellable?
    private var timeControlCancellable: AnyCancellable?
    private var captionSizeCancellable: AnyCancellable?
    private var rateCancellable: AnyCancellable?
    private var endObserver: NSObjectProtocol?
    private var failedObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var displayModeObservers: [NSObjectProtocol] = []
    /// A TV display-mode switch (Match Content) is blanking the screen. The
    /// watchdog treats it like a seek: it holds fire until the switch ends.
    private var isDisplayModeSwitching = false
    private var resignActiveObserver: NSObjectProtocol?
    private var lastProgressReport = Date()
    private var hasStarted = false
    private var didReportStop = false
    @Published private(set) var failedManualRetries = 0
    /// A manual retry is waiting for ~1s of real playback before the
    /// counter resets; the anchor is re-set on any seek/resume jump.
    private var retryAwaitingPlayback = false
    private var retryPlaybackAnchor: (media: Double, uptime: TimeInterval)?
    private var didTeardown = false

    /// Mode-correct wording for player strings.
    private var copy: AppCopy { AppCopy(mode: store?.uiMode ?? .kid) }

    /// The session identity every report carries (nil until resolved).
    private var reportContext: PlaybackReportContext? { resolved?.reportContext }

    nonisolated init() {}

    // MARK: Lifecycle

    func start(store: AppStore, target: PlayerTarget) async {
        guard !hasStarted else { return }
        hasStarted = true
        self.store = store
        self.item = target.item
        self.localURL = target.localURL
        isLoading = true

        // Playback category: keeps audio alive for AirPlay/PiP/background and
        // respects the mute switch the way a video app should.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        observeAudioSession()

        // Rough duration up front so the scrubber renders before the asset loads.
        if let ticks = target.item.runTimeTicks, ticks > 0 {
            duration = Double(ticks) / 10_000_000
        }

        // Caption size applies LIVE: textStyleRules is settable on a playing
        // item, so a change from Settings (e.g. while this video floats in
        // PiP) restyles captions immediately instead of on next launch.
        captionSizeCancellable = store.$settings
            .map(\.captionSize)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] size in
                guard let self, !self.didTeardown,
                      let item = self.player?.currentItem else { return }
                CaptionStyling.apply(size, to: item)
            }

        await beginPlayback(startAt: nil)
    }

    /// Resolve the URL and spin up an AVPlayer for it. `startAt` overrides
    /// the saved resume position (used by error retry to pick up where the
    /// failure hit). Runs from `start` and again from `retryFromError`.
    private func beginPlayback(startAt: Double?) async {
        guard let store, let item else { return }

        // Local file first, then direct play / direct stream / transcode via
        // the store (which logs the chosen path).
        let resolution: ResolvedPlayback?
        var failure: AppStore.PlaybackFailure?
        if let localURL {
            resolution = ResolvedPlayback(url: localURL, method: .localFile)
        } else {
            do {
                resolution = try await store.resolvePlaybackDetailed(
                    for: item,
                    serverStreamOnly: serverStreamOnly,
                    maxBitrate: bitrateCap
                )
            } catch let kind as AppStore.PlaybackFailure {
                resolution = nil
                failure = kind
            } catch {
                resolution = nil
                failure = .network
            }
        }
        guard !didTeardown else { return }
        guard let resolution else {
            isLoading = false
            errorKind = failure ?? .network
            error = errorMessage(for: failure ?? .network)
            PlaybackDiagnostics.shared.record(
                .error, "resolve failed: \(failure.map(String.init(describing:)) ?? "network")"
            )
            return
        }
        self.resolved = resolution
        let url = resolution.url
        self.resolvedURL = url

        // Session header for the shared diagnostics buffer (which survives
        // per-episode model rebuilds — beginSession keeps the prior tail).
        PlaybackDiagnostics.shared.beginSession(
            context: "\(item.name) [\(item.id)] method=\(resolution.method.rawValue) "
                + "host=\(url.host ?? "local") app=\(Self.appVersion)"
        )
        PlaybackDiagnostics.shared.record(
            .resolve,
            "resolved method=\(resolution.method.rawValue) host=\(url.host ?? "local") startAt=\(startAt.map { String(Int($0)) } ?? "resume")"
        )

        // Chapters, intro/credits segments, and trickplay load best-effort
        // in the background — playback never waits on them. The explicit
        // flag (not an "everything is empty" heuristic, which can't tell
        // "already fetched, item has none" from "never fetched") keeps
        // retries from refetching.
        if !didLoadExtras {
            extrasTask?.cancel()
            extrasTask = Task { @MainActor [weak self] in
                let extras = await store.playbackExtras(
                    for: item,
                    mediaSourceID: resolution.mediaSourceID
                )
                guard let self, !self.didTeardown, !Task.isCancelled else { return }
                self.didLoadExtras = true
                self.chapters = extras.chapters
                self.segments = extras.segments
                self.trickplay = extras.trickplay
            }
        }

        discardPlayer()
        // Fresh item = fresh ladder: intervention history from a previous
        // stall must not carry into the rebuilt pipeline.
        watchdog.reset()
        let playerItem = AVPlayerItem(url: url)
        // Arms the watchdog's initial-load deadline — a stuck-.unknown item
        // escalates to .freshResolve without any AVPlayer callback firing.
        watchdog.noteItemCreated(at: ProcessInfo.processInfo.systemUptime)
        // In-app caption size for natively-rendered text subs.
        CaptionStyling.apply(store.settings.captionSize, to: playerItem)
        let player = AVPlayer(playerItem: playerItem)
        self.player = player

        observe(playerItem)
        // Mid-stream network drops usually stall the player (buffer empty)
        // without the item ever reaching .failed — watch timeControlStatus.
        // Read the live status on MainActor (not the captured KVO value) and
        // confirm this player is still current so an initial .paused event
        // queued before startPlaying() can never overwrite .playing out of order.
        timeControlCancellable = player.publisher(for: \.timeControlStatus).sink { [weak self, weak player] _ in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.player === player else { return }
                self.handleTimeControl(player.timeControlStatus)
            }
        }
        // External speed UI (AVPlayerViewController's native menu in
        // NativePlayerScreen) changes the rate without going through
        // setPlaybackRate — reconcile such changes back onto the profile.
        rateCancellable = player.publisher(for: \.rate).sink { [weak self, weak player] _ in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.player === player else { return }
                self.reconcileExternalRate(player.rate)
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in self?.tick(time) }
        }

        // Resume from the saved position when it's meaningful (>5s in, <95% done).
        var startPosition: Double = startAt ?? 0
        if startAt == nil,
           let resume = store.continueStates[item.id],
           resume.positionSeconds > 5,
           resume.durationSeconds > 0,
           resume.positionSeconds < resume.durationSeconds * 0.95 {
            startPosition = resume.positionSeconds
            if duration <= 0 { duration = resume.durationSeconds }
        }
        if startPosition > 0 {
            // Raced against a timeout: on a dead network AVPlayer can sit on
            // this seek indefinitely without ever calling back, which would
            // park beginPlayback (and the whole player UI) forever. On
            // timeout we proceed to startPlaying and let the watchdog's
            // ladder deal with the stuck pipeline.
            let target = CMTime(seconds: startPosition, preferredTimescale: 600)
            let timedOut = await Self.raceAgainstTimeout(seconds: Self.initialSeekTimeoutSeconds) {
                _ = await player.seek(to: target)
            }
            guard !didTeardown else { return }
            if timedOut {
                PlaybackDiagnostics.shared.record(
                    .error,
                    "initial resume seek hung past \(Int(Self.initialSeekTimeoutSeconds))s — proceeding to play"
                )
            }
        }
        currentTime = startPosition
        startPlaying()
        lastProgressReport = Date()
        // A new start is a new session: after a kid Replay the finished
        // one was already reported stopped, and this one must report again.
        didReportStop = false
        store.reportPlaybackStart(item, positionSeconds: startPosition, context: reportContext)
        updateNowPlayingInfo()
    }

    /// Drops the current AVPlayer and its observers (fresh-resolve retry).
    private func discardPlayer() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        timeControlCancellable = nil
        statusCancellable = nil
        rateCancellable = nil
        player?.pause()
        player = nil
    }

    /// Final report + observer removal. Idempotent — runs from the back
    /// button and again from onDisappear without double-reporting.
    func teardown() {
        guard !didTeardown else { return }
        PlaybackDiagnostics.shared.record(
            .lifecycle, "teardown at \(Int(currentTime))s of \(Int(duration))s"
        )
        // Leaving mid-stall-episode (kid gave up and backed out): that IS
        // the end of the episode — capture it before the model dies.
        if stallEpisodeActive {
            stallEpisodeActive = false
            uploadDiagnosticsReport(trigger: "teardown during stall episode")
        }
        didTeardown = true
        player?.pause()
        isPlaying = false
        reportStoppedOnce()
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        statusCancellable = nil
        timeControlCancellable = nil
        captionSizeCancellable = nil
        rateCancellable = nil
        upNextTask?.cancel()
        upNextTask = nil
        endCardTask?.cancel()
        endCardTask = nil
        extrasTask?.cancel()
        extrasTask = nil
        autoSkipTask?.cancel()
        autoSkipTask = nil
        skipToastTask?.cancel()
        skipToastTask = nil
        trickplaySheetTasks.values.forEach { $0.cancel() }
        trickplaySheetTasks = [:]
        trickplaySheets = []
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
        }
        failedObserver = nil
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        interruptionObserver = nil
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        routeChangeObserver = nil
        displayModeObservers.forEach(NotificationCenter.default.removeObserver)
        displayModeObservers = []
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        resignActiveObserver = nil
        disableNowPlaying()
        player = nil
        // Give the audio session back so backgrounded music can resume
        // (ducked/interrupted apps get the notification to un-pause).
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation
        )
    }

    // MARK: Audio session (interruptions, route changes, backgrounding)

    /// Interruption-proof playback: a phone call / Siri / another app taking
    /// the session pauses us (the system does that regardless) — and we
    /// resume when the interruption ends with `.shouldResume`. Unplugging
    /// headphones (`.oldDeviceUnavailable`) pauses instead of blasting the
    /// speaker. Leaving the foreground fires an immediate progress report so
    /// the server's resume position is fresh even if we never come back.
    private func observeAudioSession() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let info = note.userInfo
            Task { @MainActor [weak self] in self?.handleInterruption(info) }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let info = note.userInfo
            Task { @MainActor [weak self] in self?.handleRouteChange(info) }
        }
        #if os(tvOS)
        observeDisplayModeSwitches()
        #endif
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reportProgressNow() }
        }
    }

    /// Whether playback was actually running when the interruption began —
    /// an interruption ending with `.shouldResume` must not un-pause a
    /// player the USER had paused before the call/Siri came in.
    private var wasPlayingAtInterruption = false

    private func handleInterruption(_ userInfo: [AnyHashable: Any]?) {
        guard !didTeardown,
              let raw = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return }
        switch type {
        case .began:
            // The system already paused the player; keep our state honest
            // and snapshot the position for the server.
            wasPlayingAtInterruption = isPlaying
            isPlaying = false
            reportProgressNow()
        case .ended:
            let optionsRaw = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if options.contains(.shouldResume), wasPlayingAtInterruption,
               error == nil, upNext == nil {
                try? AVAudioSession.sharedInstance().setActive(true)
                startPlaying()
            }
            wasPlayingAtInterruption = false
        @unknown default:
            break
        }
    }

    #if os(tvOS)
    /// With Match Content on, AVPlayerViewController switches the TV's HDR
    /// mode or frame rate as playback starts. The screen goes black for a
    /// few seconds and media time stops, which the watchdog would otherwise
    /// read as a stall and answer with a fresh resolve — and the new item
    /// triggers another switch.
    private func observeDisplayModeSwitches() {
        let center = NotificationCenter.default
        displayModeObservers = [
            center.addObserver(forName: .AVDisplayManagerModeSwitchStart, object: nil, queue: .main) { [weak self] note in
                // Prefer the manager's own state over the notification name,
                // so a lost End can't leave the watchdog switched off.
                let inProgress = (note.object as? AVDisplayManager)?.isDisplayModeSwitchInProgress ?? true
                Task { @MainActor [weak self] in self?.displayModeSwitchChanged(inProgress: inProgress) }
            },
            center.addObserver(forName: .AVDisplayManagerModeSwitchEnd, object: nil, queue: .main) { [weak self] note in
                let inProgress = (note.object as? AVDisplayManager)?.isDisplayModeSwitchInProgress ?? false
                Task { @MainActor [weak self] in self?.displayModeSwitchChanged(inProgress: inProgress) }
            },
        ]
    }

    private func displayModeSwitchChanged(inProgress: Bool) {
        guard !didTeardown, isDisplayModeSwitching != inProgress else { return }
        isDisplayModeSwitching = inProgress
        PlaybackDiagnostics.shared.record(
            .display,
            "display mode switch \(inProgress ? "started" : "ended") at \(Int(currentTime))s"
        )
        if !inProgress {
            watchdog.noteDisplayModeSwitchEnded(at: ProcessInfo.processInfo.systemUptime)
        }
    }
    #endif

    #if os(tvOS)
    /// Outputs whose disappearance means the user lost private audio, so
    /// playback should pause instead of moving to the speaker. HDMI is not
    /// one: on Apple TV the HDMI route drops and returns during a display
    /// mode switch or a receiver/CEC handshake, and pausing there stops the
    /// film for no reason the user can see. tvOS only — on iOS any lost
    /// output (USB-C earbuds included) still pauses, as before.
    private static let privateAudioPorts: Set<AVAudioSession.Port> = [
        .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay,
    ]
    #endif

    private func handleRouteChange(_ userInfo: [AnyHashable: Any]?) {
        guard !didTeardown,
              let raw = userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
        else { return }
        #if os(tvOS)
        let previous = userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        let lostPrivateAudio = previous?.outputs.contains { Self.privateAudioPorts.contains($0.portType) } ?? false
        #else
        let lostPrivateAudio = true
        #endif
        // Headphones unplugged / AirPods case closed: pause rather than
        // switching mid-scene to the loudspeaker.
        if reason == .oldDeviceUnavailable, lostPrivateAudio, isPlaying {
            player?.pause()
            isPlaying = false
            reportProgressNow(isPaused: true)
        }
    }

    /// An immediate progress report (also refreshes the local resume state).
    private func reportProgressNow(isPaused: Bool? = nil) {
        guard hasStarted, !didReportStop, let store, let item else { return }
        lastProgressReport = Date()
        store.reportPlaybackProgress(
            item,
            positionSeconds: currentTime,
            durationSeconds: duration,
            isPaused: isPaused ?? !isPlaying,
            context: reportContext
        )
    }

    /// The player-facing message for a resolve failure kind.
    private func errorMessage(for kind: AppStore.PlaybackFailure) -> String {
        switch kind {
        case .auth: return copy.playerAuthError
        case .network: return copy.playerNetworkError
        case .media: return copy.playerMediaError
        }
    }

    /// "Try again" from the stall-recovery panel — a FRESH resolve (new
    /// PlaybackInfo, new transcode session, current host), picking up at the
    /// stall position. The old re-seek-the-cached-URL retry was the stale-
    /// host bug: mid-stall the reachable address can change (LAN ↔ remote),
    /// and re-seeking the dead URL just stalls again. The watchdog's quiet
    /// nudge/flush ladder already covered the "same URL is fine" cases
    /// before the panel ever appeared.
    func retry(countAsManual: Bool = true) {
        guard !didTeardown else { return }
        if countAsManual { noteManualRetry() }
        PlaybackDiagnostics.shared.record(
            .intervention, "manual retry — fresh resolve at \(Int(currentTime))s"
        )
        error = nil
        errorKind = nil
        stalledOut = false
        isStalled = false
        isLoading = true
        let position = currentTime > 1 ? currentTime : nil
        Task { @MainActor [weak self] in
            guard let self, !self.didTeardown, let store = self.store else { return }
            // The cached URL may point at an address the device can no
            // longer reach — re-probe the connection before resolving so
            // the fresh PlaybackInfo comes from the CURRENT best host.
            if let host = self.resolvedURL?.host,
               host != (store.api.baseURL?.host ?? store.effectiveAddress?.url.host) {
                await store.resolveConnection()
                guard !self.didTeardown else { return }
            }
            await self.beginPlayback(startAt: position)
        }
    }

    /// Whether the error panel should offer "Try again": everything except
    /// an expired session (retrying into a dead token is a lie).
    var canRetryFromError: Bool { errorKind != .auth }

    /// "Try again" from the ERROR panel — a fresh resolve from scratch
    /// (transcode session, stream URL, everything), picking up at the
    /// position where playback failed.
    func retryFromError(countAsManual: Bool = true) {
        guard !didTeardown, error != nil else { return }
        if countAsManual { noteManualRetry() }
        error = nil
        errorKind = nil
        isLoading = true
        let position = currentTime > 1 ? currentTime : nil
        Task { @MainActor [weak self] in
            await self?.beginPlayback(startAt: position)
        }
    }

    /// The network path just came back while we sat on the recovery panel or
    /// a network-shaped error — resume automatically instead of waiting for
    /// a tap that's now a formality.
    func networkBecameReachable() {
        guard !didTeardown else { return }
        PlaybackDiagnostics.shared.record(
            .network,
            "network became reachable (stalledOut=\(stalledOut) error=\(error != nil))"
        )
        if stalledOut, error == nil {
            // retry() is a fresh resolve now — the address that just came
            // back may not be the one the stalled URL points at.
            retry(countAsManual: false)
            return
        }
        if error != nil, errorKind != .auth {
            retryFromError(countAsManual: false)
        }
    }

    /// Back/X button: final report, then dismiss via the store. An expired
    /// session additionally lands on the profile picker so the user can
    /// actually get a working token back (the re-auth path).
    func finishAndClose() {
        let authFailed = errorKind == .auth
        teardown()
        if authFailed {
            store?.handleAuthFailure()
        } else {
            store?.closePlayer()
        }
    }

    /// Kid end card "Replay": restart this item in place from 0 with a
    /// fresh resolve (new play session + start report; the finished one
    /// was already reported stopped). Remounting via close+play of the same
    /// item can keep the torn-down view alive and resumes from the item's
    /// stale server position.
    func replayFinishedItem() {
        guard showKidEndCard, !didTeardown, let item, let store else { return }
        endCardTask?.cancel()
        endCardTask = nil
        if store.isBlocked(item) {
            finishAndClose()
            return
        }
        // Curfew is enforced only in `play` — let it close the player and
        // raise the wind-down panel.
        guard store.curfewAllowsPlayback() else {
            showKidEndCard = false
            teardown()
            store.play(item)
            return
        }
        store.clearResume(itemID: item.id)
        showKidEndCard = false
        error = nil
        errorKind = nil
        stalledOut = false
        isStalled = false
        failedManualRetries = 0
        retryAwaitingPlayback = false
        retryPlaybackAnchor = nil
        autoSkippedSegmentIDs = []
        currentTime = 0
        isLoading = true
        Task { @MainActor [weak self] in
            await self?.beginPlayback(startAt: 0)
        }
    }

    private func showKidEndCardThenAutoClose() {
        showKidEndCard = true
        endCardTask?.cancel()
        endCardTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.kidEndCardAutoCloseSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.didTeardown, self.showKidEndCard else { return }
            self.finishAndClose()
        }
    }

    private func noteManualRetry() {
        failedManualRetries += 1
        retryAwaitingPlayback = true
        retryPlaybackAnchor = nil
    }

    /// Resets the manual-retry counter after ~1s of real playback. Media
    /// time that moves faster than the wall clock (initial resume seek,
    /// skips) is a jump, not playback — re-anchor instead of counting it.
    private func noteRetryPlayback(at seconds: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let anchor = retryPlaybackAnchor else {
            retryPlaybackAnchor = (seconds, now)
            return
        }
        let played = seconds - anchor.media
        guard played >= 0, played <= (now - anchor.uptime) * 2 + 0.5 else {
            retryPlaybackAnchor = (seconds, now)
            return
        }
        if played >= 1 {
            failedManualRetries = 0
            retryAwaitingPlayback = false
            retryPlaybackAnchor = nil
        }
    }

    // MARK: Playback speed (per-profile, grown-up control)

    /// The profile's stored speed (1 when no store — e.g. previews).
    var playbackRate: Double { store?.playbackRate ?? 1 }

    /// Persists the new speed on the profile and applies it live. Every
    /// internal resume path routes through `startPlaying()`, so pause →
    /// resume, retries, stream switches, and interruption recoveries all
    /// keep the chosen rate. No store (previews) → no-op: nothing to
    /// persist and a toast would claim a change that can't stick. Identity-
    /// gated like the menus that call it.
    func setPlaybackRate(_ rate: Double) {
        guard let store, store.profileIsGrownUp else { return }
        guard store.playbackRate != rate else { return }
        store.playbackRate = rate
        player?.defaultRate = Float(rate)
        if isPlaying {
            player?.rate = Float(rate)
        }
        showSkipToast(copy.speedChanged(PlaybackSpeed.closest(to: rate)))
        updateNowPlayingInfo()
    }

    /// Best-effort reconcile of rate changes made OUTSIDE this model (the
    /// system player's own speed menu): persist them so the choice sticks
    /// next session. Limitations, deliberately accepted: rate 0 (pause) and
    /// transient stall dips are ignored; scrubbing/stream-switch windows are
    /// skipped; a system speed outside our table (e.g. 0.5×) persists raw,
    /// so our own menus simply show no checkmark until a listed speed is
    /// picked again. Identity-gated like every speed surface.
    private func reconcileExternalRate(_ rate: Float) {
        // Playback started OUTSIDE our transport (the PiP window's play
        // button, a bare AVPlayer.play from the system) while the bedtime
        // panel was up: video is genuinely rolling again, so the panel must
        // come down and the bedtime state clear — for EVERY profile, not
        // just grown-ups (the identity gate below is only about persisting
        // speed). `resumeFromBedtime` clears the flag before touching the
        // player, so this can't re-enter.
        if rate > 0, bedtimeReached, !isScrubbing, !isSwitchingStream {
            resumeFromBedtime()
        }
        guard let store, store.profileIsGrownUp else { return }
        guard rate > 0, !isScrubbing, !isSwitchingStream else { return }
        let value = Double(rate)
        guard abs(value - store.playbackRate) > 0.001 else { return }
        store.playbackRate = value
    }

    /// The one way this model starts/resumes playback: `play()` at the
    /// profile's rate. `defaultRate` (iOS/tvOS 16+) covers system-initiated
    /// plays too, and the explicit rate set makes the speed stick even when
    /// something else already changed the player's rate.
    private func startPlaying() {
        guard let player else { return }
        let rate = Float(playbackRate)
        player.defaultRate = rate
        player.play()
        if player.rate != rate {
            player.rate = rate
        }
        isPlaying = true
    }

    // MARK: Transport

    func togglePlayPause() {
        guard let player, error == nil else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            reportProgressNow(isPaused: true)
        } else {
            startPlaying()
            // Unpause is a session event the server should hear about too —
            // otherwise a long pause reads as a dead session.
            reportProgressNow(isPaused: false)
        }
        updateNowPlayingInfo()
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    // MARK: Scrubbing (tvOS continuous seek — accumulate then commit once)
    // The native tvOS player scrubs the timeline live and only commits a
    // single seek on release. Firing a real seek per ±10s press (as the old
    // tvOS player did) re-buffers on every tap and feels broken; instead we
    // accumulate a pending position, preview it with trickplay, and seek once.

    /// Pending scrub position while the user is moving the playhead, or nil
    /// when not scrubbing. The UI shows this instead of `currentTime`.
    @Published private(set) var scrubTarget: Double?
    private var wasPlayingBeforeScrub = false

    /// Nudge the pending scrub position by `delta` seconds (clamped). Begins a
    /// scrub session (pausing playback) on the first move.
    func scrub(by delta: Double) {
        guard duration > 0 else { return }
        if scrubTarget == nil {
            wasPlayingBeforeScrub = isPlaying
            isScrubbing = true
            if isPlaying { player?.pause(); isPlaying = false }
        }
        let base = scrubTarget ?? currentTime
        scrubTarget = min(duration - 1, max(0, base + delta))
    }

    /// Commit the pending scrub to a single real seek and resume if we were
    /// playing when the scrub began.
    func commitScrub() {
        guard let target = scrubTarget else { return }
        scrubTarget = nil
        seek(to: target)
        isScrubbing = false
        if wasPlayingBeforeScrub, error == nil {
            startPlaying()
        }
    }

    /// Abandon a scrub without seeking (Menu/Back while scrubbing).
    func cancelScrub() {
        guard scrubTarget != nil else { return }
        scrubTarget = nil
        isScrubbing = false
        if wasPlayingBeforeScrub, error == nil {
            startPlaying()
        }
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let upperBound = duration > 0 ? max(0, duration - 0.5) : Double.greatestFiniteMagnitude
        let target = min(upperBound, max(0, seconds))
        currentTime = target
        PlaybackDiagnostics.shared.record(.seek, "seek to \(Int(target))s")
        // The watchdog must hold fire while the seek is in flight (media
        // time legitimately freezes). Generation-tagged: a superseded seek's
        // completion (finished=false, delivered LATE) must not clear the
        // flag the newer seek just re-armed.
        seekGeneration += 1
        let generation = seekGeneration
        seekInFlight = true
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            // Report the landed position so the server's session (and its
            // resume point) tracks seeks, not just the 10 s heartbeat.
            // Coalesced: rapid seeks (repeated skip taps, scrub ticks)
            // shouldn't turn into a burst of progress reports.
            Task { @MainActor [weak self] in
                guard let self, !self.didTeardown else { return }
                if generation == self.seekGeneration {
                    self.seekInFlight = false
                }
                guard finished else { return }
                if Date().timeIntervalSince(self.lastProgressReport) >= 1 {
                    self.reportProgressNow()
                }
                self.updateNowPlayingInfo()
            }
        }
    }

    // MARK: Chapters

    /// Jump to a chapter from the chapter list.
    func jumpToChapter(_ marker: ChapterMarker) {
        seek(to: marker.startSeconds)
    }

    // MARK: Intro/credits skip

    /// The pill label for the active segment — per segment TYPE ("Skip
    /// recap" for a recap, not a generic "Skip intro").
    var skipPillLabel: String? {
        guard let segment = activeSkipSegment,
              MediaSegments.skipKind(for: segment.type) != nil
        else { return nil }
        return copy.skipLabel(for: segment.type)
    }

    /// How the active segment skips (intro-style seek vs credits fast-path)
    /// — the tvOS pill uses this to decide its focus behavior.
    var activeSkipKind: MediaSegments.SkipKind? {
        activeSkipSegment.flatMap { MediaSegments.skipKind(for: $0.type) }
    }

    /// User tapped the pill (or auto-skip fired). Intros seek past the
    /// segment; credits fast-path to Up Next when a next episode exists,
    /// otherwise just seek to the segment's end (≈ the end of the video).
    func skipActiveSegment() {
        guard let segment = activeSkipSegment else { return }
        activeSkipSegment = nil
        switch MediaSegments.skipKind(for: segment.type) {
        case .intro:
            seek(to: segment.endSeconds)
        case .credits:
            Task { @MainActor [weak self] in
                guard let self, !self.didTeardown else { return }
                if let store = self.store, let item = self.item,
                   // A sleep timer that stops the chain also keeps "Skip
                   // credits" from raising Up Next — just seek instead.
                   !SleepTimer.suppressesUpNext(store.sleepTimerMode),
                   let next = await store.nextEpisode(after: item) {
                    guard !self.didTeardown else { return }
                    self.upNextViaSkip = true
                    self.beginUpNextCountdown(next)
                } else {
                    self.seek(to: segment.endSeconds)
                }
            }
        case nil:
            break
        }
    }

    /// Called every tick: show/hide the pill, and fire auto-skip (intros
    /// only, ~1s after the segment starts, once per segment) when enabled.
    private func updateActiveSegment() {
        guard upNext == nil else { return }
        let active = MediaSegments.activeSegment(at: currentTime, in: segments)
        guard active?.id != activeSkipSegment?.id else { return }
        activeSkipSegment = active
        autoSkipTask?.cancel()
        autoSkipTask = nil
        guard let active,
              MediaSegments.shouldAutoSkip(
                  active,
                  autoSkipEnabled: store?.settings.autoSkipIntros == true,
                  alreadySkipped: autoSkippedSegmentIDs
              )
        else { return }
        autoSkippedSegmentIDs.insert(active.id)
        autoSkipTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let self, !self.didTeardown else { return }
            guard self.activeSkipSegment?.id == active.id else { return }
            self.skipActiveSegment()
            self.showSkipToast(self.copy.skippedToast(for: active.type))
        }
    }

    private func showSkipToast(_ text: String) {
        skipToast = text
        // Toasts are transient visuals VoiceOver users would miss
        // — this also covers the track-switch failure toast.
        Announce.post(text)
        skipToastTask?.cancel()
        skipToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.skipToast = nil
        }
    }

    // MARK: Trickplay

    /// The thumbnail for a scrub position — crops the right tile out of the
    /// (cached) tile sheet. Nil when the server has no trickplay data or the
    /// sheet can't be fetched; callers degrade silently.
    func scrubThumbnail(at seconds: Double) async -> UIImage? {
        guard let info = trickplay,
              let tile = Trickplay.tile(forSeconds: seconds, info: info)
        else { return nil }
        guard let sheet = await trickplaySheet(tile.sheetIndex) else { return nil }
        guard let cropped = sheet.cropping(to: tile.rect) else { return nil }
        return UIImage(cgImage: cropped)
    }

    /// Fetch-and-cache one tile sheet; concurrent requests for the same
    /// sheet share a task, and the cache keeps the last few sheets only
    /// (they decode large).
    private func trickplaySheet(_ index: Int) async -> CGImage? {
        if let position = trickplaySheets.firstIndex(where: { $0.index == index }) {
            let entry = trickplaySheets.remove(at: position)
            trickplaySheets.append(entry) // refresh LRU position
            return entry.image
        }
        if let running = trickplaySheetTasks[index] {
            return await running.value
        }
        if let failedAt = trickplayFailedSheets[index],
           Date().timeIntervalSince(failedAt) < Self.trickplayRetryInterval {
            return nil
        }
        guard let info = trickplay, let store, let item,
              let url = store.trickplaySheetURL(
                  itemID: item.id,
                  info: info,
                  sheetIndex: index,
                  mediaSourceID: resolved?.mediaSourceID
              )
        else { return nil }
        // Authenticated client path (Authorization header) — header-auth
        // servers reject bare URLSession.shared fetches.
        let task = Task<CGImage?, Never> {
            guard let data = await store.trickplaySheetData(at: url) else { return nil }
            return UIImage(data: data)?.cgImage
        }
        trickplaySheetTasks[index] = task
        let image = await task.value
        trickplaySheetTasks[index] = nil
        if let image, !didTeardown {
            trickplayFailedSheets[index] = nil
            trickplaySheets.append((index, image))
            if trickplaySheets.count > Self.maxCachedTrickplaySheets {
                trickplaySheets.removeFirst()
            }
        } else if image == nil, !didTeardown {
            // Don't re-request a failing sheet on every scrub tick — flaky
            // networks turn that into a storm of full-sheet JPEG fetches.
            trickplayFailedSheets[index] = Date()
        }
        return image
    }

    // MARK: Internals

    /// Item-bound observers — re-attached when retry() swaps in a fresh item.
    private func observe(_ playerItem: AVPlayerItem) {
        statusCancellable = playerItem.publisher(for: \.status).sink { [weak self] status in
            Task { @MainActor [weak self] in self?.handleStatus(status, playerItem: playerItem) }
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleFinished() }
        }
        if let failedObserver {
            NotificationCenter.default.removeObserver(failedObserver)
        }
        // Mid-stream hard failures arrive here rather than via \.status.
        failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleHardFailure() }
        }
    }

    private func handleStatus(_ status: AVPlayerItem.Status, playerItem: AVPlayerItem) {
        switch status {
        case .readyToPlay:
            isLoading = false
            let assetDuration = playerItem.duration.seconds
            if assetDuration.isFinite, assetDuration > 0 {
                duration = assetDuration
            }
            loadSubtitleChoices(playerItem)
            loadAudioChoices(playerItem)
        case .failed:
            handleHardFailure()
        default:
            break
        }
    }

    /// Build the subtitle picker: the asset's own legible tracks (instant,
    /// client-side) merged with server-side streams that AVPlayer can't see —
    /// external srt/vtt and image subs (PGS) on direct play, and every
    /// MediaStream subtitle on server-driven playback (a remux/transcode
    /// exposes at most the one delivered track to AVPlayer).
    private func loadSubtitleChoices(_ playerItem: AVPlayerItem) {
        Task { @MainActor [weak self] in
            let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .legible)
            guard let self, !self.didTeardown else { return }
            self.legibleGroup = group
            let nativeOptions = group.map {
                AVMediaSelectionGroup.playableMediaSelectionOptions(from: $0.options)
            } ?? []

            let serverDriven = self.resolved.map {
                $0.method == .directStream || $0.method == .transcode
            } ?? false
            let serverTracks = self.resolved?.subtitleTracks ?? []
            let selectedServerIndex = self.resolved?.selectedSubtitleStreamIndex

            var choices: [SubtitleChoice] = []
            if serverDriven {
                // The server list is authoritative; the HLS stream itself
                // carries at most the delivered track, so showing native
                // options too would duplicate it.
                choices = serverTracks.map {
                    SubtitleChoice(id: "stream-\($0.index)", display: $0.displayName, streamIndex: $0.index)
                }
                if choices.isEmpty {
                    choices = nativeOptions.map {
                        SubtitleChoice(id: $0.displayName, display: $0.displayName, option: $0)
                    }
                }
            } else {
                choices = nativeOptions.map {
                    SubtitleChoice(id: $0.displayName, display: $0.displayName, option: $0)
                }
                // Direct play / local: embedded text already shows natively;
                // add the server streams AVPlayer can't reach.
                if self.resolved?.method == .directPlay {
                    choices += serverTracks
                        .filter { $0.isExternal || $0.isImageBased }
                        .map {
                            SubtitleChoice(id: "stream-\($0.index)", display: $0.displayName, streamIndex: $0.index)
                        }
                }
            }

            guard !choices.isEmpty else {
                self.subtitleChoices = []
                self.selectedSubtitleID = SubtitleChoice.off.id
                return
            }
            self.subtitleChoices = [.off] + choices

            // The stored preference, read once — the explicit-off check
            // below must compare the actual value, never lean on a nil
            // store making `!= subtitlesOff` accidentally true.
            let subtitlePref = self.store?.trackPreferences.subtitleLanguage

            if let selectedServerIndex, serverDriven,
               selectedServerIndex != PlaybackSelector.subtitleStreamOff {
                self.selectedSubtitleID = "stream-\(selectedServerIndex)"
                // A text sub delivered inside the HLS stream surfaces as the
                // (only) legible option — turn it on so it actually renders.
                // A burned-in (PGS) sub has no legible option; nothing to do.
                if let group, let option = nativeOptions.first {
                    playerItem.select(option, in: group)
                }
            } else if subtitlePref == TrackPreferences.subtitlesOff {
                // Explicit "subtitles off" — enforce it against the asset's
                // own default selection (AVPlayer may have auto-enabled a
                // default/forced track) before any language matching runs.
                if let group {
                    playerItem.select(nil, in: group)
                }
                self.selectedSubtitleID = SubtitleChoice.off.id
            } else if let group,
                      let wanted = LanguageCodes.alpha3(subtitlePref),
                      let match = nativeOptions.first(where: {
                          LanguageCodes.alpha3(Self.languageCode(of: $0)) == wanted
                      }) {
                // Direct play / local: honor the profile's remembered
                // subtitle language via the asset's own tracks.
                playerItem.select(match, in: group)
                self.selectedSubtitleID = match.displayName
            } else if let group,
                      let current = playerItem.currentMediaSelection.selectedMediaOption(in: group) {
                self.selectedSubtitleID = current.displayName
            } else {
                self.selectedSubtitleID = SubtitleChoice.off.id
            }
        }
    }

    func selectSubtitle(_ choice: SubtitleChoice) {
        guard selectedSubtitleID != choice.id else { return }
        // Server-side track → re-request the stream with SubtitleStreamIndex.
        if let streamIndex = choice.streamIndex {
            let language = resolved?.subtitleTracks
                .first { $0.index == streamIndex }?.languageCode
            switchServerStream(
                audioIndex: currentServerAudioIndex,
                subtitleIndex: streamIndex,
                audioChoiceID: selectedAudioID,
                subtitleChoiceID: choice.id
            ) { [weak self] in
                self?.store?.rememberSubtitleLanguage(language)
            }
            return
        }
        // Off while a server-delivered subtitle is active → re-request the
        // plain stream (back to direct play / clean remux). An index of -1
        // means the stream is already subtitle-free — nothing to re-request.
        if choice.id == SubtitleChoice.off.id,
           let activeIndex = resolved?.selectedSubtitleStreamIndex,
           activeIndex != PlaybackSelector.subtitleStreamOff {
            switchServerStream(
                audioIndex: currentServerAudioIndex,
                subtitleIndex: nil,
                audioChoiceID: selectedAudioID,
                subtitleChoiceID: SubtitleChoice.off.id
            ) { [weak self] in
                self?.store?.rememberSubtitleLanguage(nil, explicitOff: true)
            }
            return
        }
        // Native track (or Off) — instant client-side switch.
        guard let legibleGroup, let playerItem = player?.currentItem else { return }
        playerItem.select(choice.option, in: legibleGroup)
        selectedSubtitleID = choice.id
        if choice.id == SubtitleChoice.off.id {
            store?.rememberSubtitleLanguage(nil, explicitOff: true)
        } else {
            store?.rememberSubtitleLanguage(Self.languageCode(of: choice.option))
        }
    }

    /// The BCP-47 tag of a native media selection option, for the per-profile
    /// language memory (normalized against ISO 639-2 at compare time).
    private static func languageCode(of option: AVMediaSelectionOption?) -> String? {
        guard let option else { return nil }
        return option.extendedLanguageTag ?? option.locale?.identifier
    }

    /// The AudioStreamIndex currently in force for server-driven playback
    /// (nil for direct play / local, where audio switches client-side).
    private var currentServerAudioIndex: Int? {
        resolved?.selectedAudioStreamIndex
            ?? audioChoices.first { $0.id == selectedAudioID }?.streamIndex
    }

    /// Discover the audio tracks. Server-driven streams (remux/transcode)
    /// expose only the selected track to AVPlayer, so the choices come from
    /// the PlaybackInfo MediaStreams; direct play / local files use the
    /// asset's own audible selection group.
    private func loadAudioChoices(_ playerItem: AVPlayerItem) {
        if let resolved, resolved.method == .directStream || resolved.method == .transcode {
            let tracks = resolved.audioTracks
            guard tracks.count > 1 else {
                audioChoices = []
                return
            }
            audioChoices = tracks.map {
                AudioChoice(id: "stream-\($0.index)", display: $0.displayName, option: nil, streamIndex: $0.index)
            }
            let selectedIndex = resolved.selectedAudioStreamIndex
                ?? tracks.first(where: \.isDefault)?.index
                ?? tracks.first?.index
            selectedAudioID = selectedIndex.map { "stream-\($0)" }
            return
        }
        Task { @MainActor [weak self] in
            guard let group = try? await playerItem.asset.loadMediaSelectionGroup(for: .audible),
                  let self, !self.didTeardown
            else { return }
            self.audibleGroup = group
            let options = AVMediaSelectionGroup.playableMediaSelectionOptions(from: group.options)
            guard options.count > 1 else {
                self.audioChoices = []
                return
            }
            self.audioChoices = options.map {
                AudioChoice(id: $0.displayName, display: $0.displayName, option: $0, streamIndex: nil)
            }
            // Honor the profile's remembered audio language for direct play /
            // local files (server-driven streams applied it at resolve time).
            if let wanted = LanguageCodes.alpha3(self.store?.trackPreferences.audioLanguage),
               let match = options.first(where: {
                   LanguageCodes.alpha3(Self.languageCode(of: $0)) == wanted
               }),
               playerItem.currentMediaSelection.selectedMediaOption(in: group) != match {
                playerItem.select(match, in: group)
            }
            self.selectedAudioID = playerItem.currentMediaSelection
                .selectedMediaOption(in: group)?.displayName
        }
    }

    func selectAudio(_ choice: AudioChoice) {
        guard selectedAudioID != choice.id else { return }
        if let option = choice.option {
            guard let audibleGroup, let playerItem = player?.currentItem else { return }
            playerItem.select(option, in: audibleGroup)
            selectedAudioID = choice.id
            store?.rememberAudioLanguage(Self.languageCode(of: option))
            return
        }
        guard let streamIndex = choice.streamIndex else { return }
        let language = resolved?.audioTracks
            .first { $0.index == streamIndex }?.languageCode
        switchServerStream(
            audioIndex: streamIndex,
            subtitleIndex: resolved?.selectedSubtitleStreamIndex,
            audioChoiceID: choice.id,
            subtitleChoiceID: selectedSubtitleID
        ) { [weak self] in
            self?.store?.rememberAudioLanguage(language)
        }
    }

    /// Server-driven track switch: re-request the stream with the wanted
    /// Audio/SubtitleStreamIndex pair, swap the player item, and pick up
    /// where we were. Audio and subtitle switches both funnel through here
    /// so changing one never silently drops the other. `onSuccess` runs only
    /// when the new stream resolved (per-profile language memory); a failed
    /// switch keeps playing the old stream and says so with a toast.
    private func switchServerStream(
        audioIndex: Int?,
        subtitleIndex: Int?,
        audioChoiceID: String?,
        subtitleChoiceID: String,
        onSuccess: (() -> Void)? = nil
    ) {
        guard let store, let item, let player else { return }
        isSwitchingStream = true
        isLoading = true
        Task { @MainActor [weak self] in
            // Explicit user intent: nil indexes mean "the plain default
            // stream" here — never "re-apply the stored preferences"
            // (which would resurrect the very track the user just changed).
            let resolution = await store.resolvePlayback(
                for: item,
                audioStreamIndex: audioIndex,
                subtitleStreamIndex: subtitleIndex,
                applyStoredPreferences: false,
                serverStreamOnly: self?.serverStreamOnly ?? false,
                maxBitrate: self?.bitrateCap
            )
            guard let self, !self.didTeardown else { return }
            guard let resolution else {
                // The old stream is still playing — be honest that the
                // switch didn't take instead of leaving a wrong checkmark.
                self.isLoading = false
                self.isSwitchingStream = false
                self.showSkipToast(self.copy.trackSwitchFailed)
                return
            }
            onSuccess?()
            self.resolved = resolution
            self.resolvedURL = resolution.url
            if let audioChoiceID { self.selectedAudioID = audioChoiceID }
            self.selectedSubtitleID = subtitleChoiceID
            let fresh = AVPlayerItem(url: resolution.url)
            if let store = self.store {
                CaptionStyling.apply(store.settings.captionSize, to: fresh)
            }
            self.observe(fresh)
            player.replaceCurrentItem(with: fresh)
            // New AVPlayerItem, same episode: arm the load deadline (no full
            // reset — this isn't a new item/episode) so a swap that never
            // reaches .readyToPlay escalates instead of hanging silently.
            self.watchdog.noteItemCreated(at: ProcessInfo.processInfo.systemUptime)
            // Snapshot at seek time, not call time — the user may have
            // scrubbed while the new stream was resolving.
            _ = await player.seek(
                to: CMTime(seconds: self.currentTime, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
            guard !self.didTeardown else { return }
            self.isSwitchingStream = false
            self.startPlaying()
        }
    }

    private func handleHardFailure() {
        guard !didTeardown, error == nil else { return }
        let failedItem = player?.currentItem
        PlaybackDiagnostics.shared.record(
            .error,
            "hard failure: \(failedItem?.error?.localizedDescription ?? "unknown")"
                + " | \(Self.errorLogTail(failedItem?.errorLog()))"
                + " | \(Self.accessLogSummary(failedItem?.accessLog()))"
        )
        // The profile said this device could direct-play the file, but the
        // decoder disagreed (a codec tag, profile or level the device can't
        // handle). Retrying the same URL fails the same way, so ask the
        // server for a stream it packages, once, before showing an error.
        if resolved?.method == .directPlay, !serverStreamOnly {
            serverStreamOnly = true
            PlaybackDiagnostics.shared.record(.resolve, "direct play rejected; retrying as a server stream")
            player?.pause()
            isStalled = false
            isLoading = true
            let position = currentTime > 1 ? currentTime : nil
            Task { @MainActor [weak self] in
                await self?.beginPlayback(startAt: position)
            }
            return
        }
        isLoading = false
        isStalled = false
        stalledOut = false
        player?.pause()
        isPlaying = false
        error = Self.friendlyError
    }

    /// The last few AVPlayerItem error-log events, compressed to one line —
    /// this is usually the only place HLS-level failures (segment 404s,
    /// TLS resets mid-stream) leave any trace.
    static func errorLogTail(_ log: AVPlayerItemErrorLog?, limit: Int = 3) -> String {
        guard let events = log?.events, !events.isEmpty else { return "no error log" }
        return events.suffix(limit).map { event in
            "[\(event.errorStatusCode)] \(event.errorDomain) \(event.errorComment ?? "-")"
        }.joined(separator: " ; ")
    }

    /// Stall count + observed bitrate from the item's access log — the
    /// pipeline's own account of how the network behaved.
    static func accessLogSummary(_ log: AVPlayerItemAccessLog?) -> String {
        guard let event = log?.events.last else { return "no access log" }
        return "stalls=\(event.numberOfStalls) observedBitrate=\(Int(event.observedBitrate))"
    }

    /// The single source of truth for `isPlaying`: whatever paused or
    /// resumed the player — a tap, an interruption, a route change, the
    /// system — lands here and the published state follows.
    private func handleTimeControl(_ status: AVPlayer.TimeControlStatus) {
        guard !didTeardown, error == nil else { return }
        switch status {
        case .waitingToPlayAtSpecifiedRate:
            PlaybackDiagnostics.shared.record(
                .timeControl,
                "waiting reason=\(player?.reasonForWaitingToPlay?.rawValue ?? "-") at \(Int(currentTime))s"
            )
            // Intent is to play (buffering); not a user-visible pause.
            isPlaying = true
            // The initial load is covered by isLoading — only treat waiting
            // as a stall once the item was ready and playing from the buffer.
            // The spinner shows immediately; the ESCALATION (nudge → flush →
            // fresh resolve → panel) is the watchdog's, fed by tick().
            guard player?.currentItem?.status == .readyToPlay, !isLoading, !isStalled else { return }
            isStalled = true
            PlaybackDiagnostics.shared.record(
                .stallDetected, "mid-stream stall at \(Int(currentTime))s"
            )
        case .playing:
            PlaybackDiagnostics.shared.record(.timeControl, "playing at \(Int(currentTime))s")
            isPlaying = true
            if isStalled || stallEpisodeActive {
                PlaybackDiagnostics.shared.record(
                    .recovered, "playing again at \(Int(currentTime))s"
                )
            }
            isStalled = false
            stalledOut = false
            // Real recovery closes the stall episode — ship the story of
            // what it took (which ladder rungs fired) while it's fresh.
            if stallEpisodeActive {
                stallEpisodeActive = false
                uploadDiagnosticsReport(trigger: "recovered")
            }
            updateNowPlayingInfo()
        case .paused:
            PlaybackDiagnostics.shared.record(.timeControl, "paused at \(Int(currentTime))s")
            // User pause, interruption, or our own pause when escalating to
            // the recovery panel — stop the spinner, leave stalledOut as-is.
            isPlaying = false
            isStalled = false
            updateNowPlayingInfo()
        @unknown default:
            break
        }
    }

    // MARK: Watchdog (stall detection + escalation ladder)

    /// One sample per 0.5s tick: everything the watchdog needs to judge the
    /// pipeline, with wall time INJECTED (systemUptime — monotonic, never
    /// jumps with clock changes) so the detector itself stays deterministic
    /// and unit-testable.
    private func feedWatchdog(mediaTime: Double) {
        guard let player, !didTeardown else { return }
        let item = player.currentItem
        let sample = PlaybackSample(
            wallClock: ProcessInfo.processInfo.systemUptime,
            mediaTime: mediaTime.isFinite && mediaTime >= 0 ? mediaTime : currentTime,
            timeControl: Self.watchdogTimeControl(player.timeControlStatus),
            itemReady: item?.status == .readyToPlay,
            bufferAheadSeconds: Self.bufferAhead(
                loadedTimeRanges: item?.loadedTimeRanges ?? [],
                currentSeconds: mediaTime.isFinite ? mediaTime : currentTime
            ),
            // `isPlaying` is this model's intent tracker: true while
            // buffering (waiting counts as "wants to play"), false only for
            // user/system pauses and our own terminal-panel pause.
            wantsPlay: isPlaying,
            inSeek: isScrubbing || isSwitchingStream || seekInFlight || isDisplayModeSwitching
        )
        execute(watchdog.ingest(sample), wallClock: sample.wallClock)
    }

    private static func watchdogTimeControl(_ status: AVPlayer.TimeControlStatus) -> WatchdogTimeControl {
        switch status {
        case .playing: return .playing
        case .paused: return .paused
        default: return .waiting
        }
    }

    /// Seconds of media buffered ahead of the playhead, from the item's
    /// loaded ranges. Nil when nothing is known yet (no ranges reported);
    /// 0 when ranges exist but none covers the playhead (buffer truly dry).
    /// Pure and static so it's directly unit-testable.
    static func bufferAhead(loadedTimeRanges: [NSValue], currentSeconds: Double) -> Double? {
        guard currentSeconds.isFinite, !loadedTimeRanges.isEmpty else { return nil }
        var ahead: Double = 0
        for value in loadedTimeRanges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.start.seconds + range.duration.seconds
            guard start.isFinite, end.isFinite else { continue }
            // Half-second slack on the leading edge: the playhead often sits
            // a hair before the range AVPlayer reports after a seek.
            if currentSeconds >= start - 0.5, currentSeconds <= end {
                ahead = max(ahead, end - currentSeconds)
            }
        }
        return ahead
    }

    /// Executes one watchdog action. Every rung is quieter-than-the-last's
    /// failure: nudge (free), flush-seek (cheap), fresh resolve (new session,
    /// current host), then the kid-facing panel as the terminal state.
    private func execute(_ action: WatchdogAction, wallClock: Double) {
        guard action != .none, !didTeardown else { return }
        stallEpisodeActive = true
        switch action {
        case .none:
            return
        case .nudge:
            PlaybackDiagnostics.shared.record(
                .intervention, "nudge (pause + playImmediately) at \(Int(currentTime))s"
            )
            // pause → playImmediately restarts a rate-0-but-thinks-it's-
            // waiting pipeline without touching the buffer.
            player?.pause()
            player?.playImmediately(atRate: Float(playbackRate))
        case .flushSeek:
            PlaybackDiagnostics.shared.record(
                .intervention, "flushSeek +0.5s (loose tolerance) at \(Int(currentTime))s"
            )
            guard let player else { break }
            // Loose tolerance on purpose: a precise seek is the SLOWEST
            // possible HLS operation — any nearby keyframe unsticks us.
            seekGeneration += 1
            let generation = seekGeneration
            seekInFlight = true
            player.seek(
                to: CMTime(seconds: currentTime + 0.5, preferredTimescale: 600),
                toleranceBefore: .positiveInfinity,
                toleranceAfter: .positiveInfinity
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.didTeardown else { return }
                    if generation == self.seekGeneration {
                        self.seekInFlight = false
                    }
                    self.player?.playImmediately(atRate: Float(self.playbackRate))
                }
            }
        case .freshResolve:
            PlaybackDiagnostics.shared.record(
                .intervention,
                "freshResolve at \(Int(currentTime))s host=\(resolvedURL?.host ?? "-")"
            )
            isStalled = false
            isLoading = true
            stepDownBitrateIfStreaming()
            let position = currentTime > 1 ? currentTime : nil
            Task { @MainActor [weak self] in
                guard let self, !self.didTeardown, let store = self.store else { return }
                // Stale-host healing: re-probe UNCONDITIONALLY before the
                // fresh resolve. A host-equality check misses the both-stale
                // case (wifi died: cached URL and effectiveAddress agree on
                // the same dead host). freshResolve is already the heavy
                // rung — a connection probe on top is cheap insurance.
                await store.resolveConnection()
                guard !self.didTeardown else { return }
                await self.beginPlayback(startAt: position)
            }
        case .surfacePanel:
            PlaybackDiagnostics.shared.record(
                .intervention, "surfacePanel — ladder exhausted at \(Int(currentTime))s"
            )
            // Pause so AVPlayer stops hammering the dead network; the panel
            // (stalledOut) is the terminal state until real recovery.
            player?.pause()
            isPlaying = false
            isStalled = false
            // Abandon any in-flight scrub so the recovery panel isn't
            // fighting a pending seek/preview.
            scrubTarget = nil
            isScrubbing = false
            stalledOut = true
            uploadDiagnosticsReport(trigger: "stall panel shown")
        }
        watchdog.noteInterventionExecuted(action, at: wallClock)
    }

    /// A stall bad enough to need a fresh resolve is most often a link that
    /// can't carry the stream, so the new session asks for one rung less.
    /// Local files never stream, and a cap at the bottom rung stays put.
    private func stepDownBitrateIfStreaming() {
        guard let store, resolved?.method != .localFile, localURL == nil else { return }
        let current = bitrateCap ?? store.settings.streamQuality.maxBitrate
        guard let next = BitrateLadder.stepDown(from: current) else { return }
        bitrateCap = next
        PlaybackDiagnostics.shared.record(
            .intervention, "bitrate cap \(current / 1_000_000) → \(next / 1_000_000) Mbps"
        )
    }

    // MARK: Diagnostics upload

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// The server-side filename for a playback log (shared with the manual
    /// "Send playback report" rows in Settings).
    static func playbackLogFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "finlet-playback-\(formatter.string(from: date)).log"
    }

    /// Manual "Send playback report" (the Settings rows on all three
    /// platforms): uploads the full diagnostics report NOW, no rate limit —
    /// an explicit parent action always goes out. Returns success.
    static func sendPlaybackReport(api: JellyfinAPI, context: String) async -> Bool {
        let contents = PlaybackDiagnostics.shared.report(context: context)
        do {
            _ = try await api.uploadClientLog(
                filename: playbackLogFilename(), contents: contents
            )
            return true
        } catch {
            PlaybackDiagnostics.shared.record(
                .error, "manual report upload failed: \(error.localizedDescription)"
            )
            return false
        }
    }

    /// Fire-and-forget upload of the diagnostics report to the server when a
    /// stall episode ends. Rate-limited (once per 5 min, process-wide) and
    /// silent on failure — the server may have client-log uploads disabled,
    /// and a kid mid-stall must never see upload plumbing.
    private func uploadDiagnosticsReport(trigger: String) {
        guard let api = store?.api else { return }
        if let last = Self.lastLogUpload,
           Date().timeIntervalSince(last) < Self.logUploadMinInterval {
            return
        }
        Self.lastLogUpload = Date()
        let filename = Self.playbackLogFilename()
        let contents = PlaybackDiagnostics.shared.report(context: "auto-upload: \(trigger)")
        Task {
            do {
                _ = try await api.uploadClientLog(filename: filename, contents: contents)
            } catch {
                await MainActor.run {
                    PlaybackDiagnostics.shared.record(
                        .error, "log upload failed: \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    /// Awaits an operation that is NOT reliably cancellable (AVPlayer.seek's
    /// callback can simply never come on a dead network) but returns after
    /// at most `seconds` either way. The loser keeps running harmlessly in
    /// its own task; both racers hop through the main actor to decide a
    /// winner, so the continuation resumes exactly once. Returns true when
    /// the timeout won.
    private static func raceAgainstTimeout(
        seconds: Double,
        _ operation: @escaping @MainActor () async -> Void
    ) async -> Bool {
        final class Winner { var decided = false }
        let winner = Winner()
        return await withCheckedContinuation { continuation in
            @MainActor func finish(timedOut: Bool) {
                guard !winner.decided else { return }
                winner.decided = true
                continuation.resume(returning: timedOut)
            }
            Task { @MainActor in
                await operation()
                finish(timedOut: false)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                finish(timedOut: true)
            }
        }
    }

    private func tick(_ time: CMTime) {
        guard error == nil else { return }
        // The watchdog samples EVERY tick — even during scrubs and stream
        // switches (the sample's inSeek flag tells it to hold fire, but its
        // clock must keep running so deadlines span those windows honestly).
        feedWatchdog(mediaTime: time.seconds)
        // While a server stream switch is resolving, ticks still come from the
        // OLD item — letting them through would clobber the position we're
        // about to seek the fresh item back to.
        guard !isSwitchingStream else { return }
        if !isScrubbing {
            let seconds = time.seconds
            if seconds.isFinite, seconds >= 0 {
                currentTime = seconds
                if retryAwaitingPlayback, isPlaying, !isStalled {
                    noteRetryPlayback(at: seconds)
                }
            }
        }
        if duration <= 0, let assetDuration = player?.currentItem?.duration.seconds,
           assetDuration.isFinite, assetDuration > 0 {
            duration = assetDuration
        }
        updateActiveSegment()
        checkEarlyUpNext()
        // Timed sleep timer: fire on the first playing tick past the
        // deadline. Guarded off while an overlay owns the screen; a timer
        // that lapses while PAUSED fires on the next resume's first tick.
        if !bedtimeReached, upNext == nil, isPlaying, let store,
           SleepTimer.timedFired(store.sleepTimerMode) {
            fireSleepTimer()
        }
        // Progress report every ~10s of playback (also saves resume locally).
        if isPlaying, !didReportStop, item != nil,
           Date().timeIntervalSince(lastProgressReport) >= 10 {
            reportProgressNow(isPaused: false)
        }
    }

    /// Played to the end: stop reporting (the ≥95% stop report clears resume
    /// and marks played), then either start the "Up next" countdown (when a
    /// playable next episode exists and auto-next is on) or dismiss.
    /// Auto-save-next downloads are handled by the download manager's
    /// completion hook — the player never enqueues.
    private func handleFinished() {
        isPlaying = false
        if duration > 0 { currentTime = duration }
        reportStoppedOnce()
        // Credits played out while the skip-credits Up Next overlay is up:
        // let its countdown finish; from here on Cancel means close.
        if upNext != nil {
            upNextViaSkip = false
            return
        }
        activeSkipSegment = nil
        // Sleep timer at the episode boundary: "after this episode" (or a
        // timed deadline that lapsed during the credits) suppresses the Up
        // Next chain and holds at the boundary with the bedtime panel —
        // dismissing it closes the player (the episode is over).
        if let store, SleepTimer.suppressesUpNext(store.sleepTimerMode) {
            store.consumeSleepTimer()
            bedtimeAtEpisodeEnd = true
            bedtimeReached = true
            Announce.post(copy.bedtimeAnnouncement)
            return
        }
        Task { @MainActor [weak self] in
            guard let self, !self.didTeardown else { return }
            guard let store = self.store, let item = self.item else { return }
            let next = await store.nextEpisode(after: item)
            guard !self.didTeardown else { return }
            guard let next else {
                if self.offersKidEndCard, !store.profileIsGrownUp {
                    self.showKidEndCardThenAutoClose()
                } else {
                    store.closePlayer()
                }
                return
            }
            self.beginUpNextCountdown(next)
        }
    }

    /// The early Up Next: once the playhead crosses the trigger,
    /// raise the panel over the still-playing credits — the same state
    /// "Skip credits" produces, so Cancel ("Watch credits") returns to them
    /// and the countdown chains to the next episode. The next episode comes
    /// from `store.nextEpisode`, which applies the profile's rating filter
    /// and the autoplay setting; a sleep timer that stops the chain stops
    /// this too.
    private func checkEarlyUpNext() {
        let previous = lastEarlyCheckTime
        lastEarlyCheckTime = currentTime
        guard raisesUpNextBeforeEnd, let trigger = upNextTrigger else { return }
        if earlyUpNextFired {
            if currentTime < trigger.seconds - 1 { earlyUpNextFired = false }
            return
        }
        // Fire on CROSSING the trigger — playing into the credits, or
        // scrubbing into them — not on the first tick of a resume that
        // starts inside them (that viewer is mid-credits on purpose; the
        // end-of-file Up Next still follows).
        guard let previous, previous < trigger.seconds else { return }
        guard isPlaying, upNext == nil, !bedtimeReached, error == nil, !stalledOut,
              currentTime >= trigger.seconds, currentTime < duration - 2
        else { return }
        earlyUpNextFired = true
        Task { @MainActor [weak self] in
            guard let self, !self.didTeardown,
                  let store = self.store, let item = self.item,
                  !SleepTimer.suppressesUpNext(store.sleepTimerMode),
                  let next = await store.nextEpisode(after: item)
            else { return }
            guard !self.didTeardown, self.upNext == nil, !self.bedtimeReached,
                  self.error == nil, !self.didReportStop
            else { return }
            self.upNextViaSkip = true
            self.beginUpNextCountdown(next)
        }
    }

    private func beginUpNextCountdown(_ next: MediaItem) {
        upNext = next
        upNextSecondsLeft = Self.upNextCountdownSeconds
        // "Up next: X — starting in 15 seconds" for VoiceOver.
        let title = next.indexNumber.map { "Episode \($0), \(next.name)" } ?? next.name
        Announce.post(copy.upNextAnnouncement(title: title, seconds: Self.upNextCountdownSeconds))
        if store?.profileIsGrownUp == false, store?.readAloudActive == true,
           !UIAccessibility.isVoiceOverRunning {
            ReadAloud.shared.speak(copy.kidNextEpisodeSpoken(next.name))
        }
        upNextTask?.cancel()
        upNextTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                guard let self, !self.didTeardown else { return }
                if self.upNextSecondsLeft > 1 {
                    self.upNextSecondsLeft -= 1
                } else {
                    self.upNextSecondsLeft = 0
                    self.playUpNextNow()
                    return
                }
            }
        }
    }

    /// Countdown finished (or "Play now"): tear down and hand the store the
    /// next episode — the root view swaps in a fresh player for it.
    func playUpNextNow() {
        guard let next = upNext, let store else { return }
        upNextTask?.cancel()
        if store.profileIsGrownUp == false { ReadAloud.shared.stop() }
        upNextTask = nil
        upNext = nil
        // A timed deadline can lapse DURING the 15s countdown — chaining
        // anyway would fire the bedtime panel seconds into the next episode
        // (or not at all). Re-check here and hold at the boundary instead.
        if SleepTimer.suppressesUpNext(store.sleepTimerMode) {
            store.consumeSleepTimer()
            // Skip-credits countdown: the credits are still rolling — stop
            // them; the episode is over either way.
            if isPlaying {
                player?.pause()
                isPlaying = false
                reportProgressNow(isPaused: true)
            }
            upNextViaSkip = false
            bedtimeAtEpisodeEnd = true
            bedtimeReached = true
            Announce.post(copy.bedtimeAnnouncement)
            return
        }
        teardown()
        store.play(next)
    }

    /// Another episode picked from inside the player (the tvOS Episodes
    /// tab): the same hand-off Up Next makes — file this episode's final
    /// report, then route the pick through `store.play`, the one choke point
    /// for the rating filter and the curfew. A blocked pick is refused
    /// BEFORE teardown, so it can never leave a dead player behind.
    func playEpisode(_ episode: MediaItem) {
        guard let store, episode.id != item?.id, !store.isBlocked(episode) else { return }
        upNextTask?.cancel()
        upNextTask = nil
        upNext = nil
        upNextViaSkip = false
        teardown()
        store.play(episode)
    }

    /// Cancel from the overlay (tap, Menu/back). After a natural finish this
    /// is normal end-of-playback behavior — close the player. When the
    /// overlay came from "Skip credits" the show is still playing, so cancel
    /// just dismisses the overlay and lets the credits roll.
    func cancelUpNext() {
        upNextTask?.cancel()
        if store?.profileIsGrownUp == false { ReadAloud.shared.stop() }
        upNextTask = nil
        upNext = nil
        if upNextViaSkip {
            upNextViaSkip = false
            return
        }
        finishAndClose()
    }

    private func reportStoppedOnce() {
        guard !didReportStop, let store, let item else { return }
        didReportStop = true
        store.reportPlaybackStopped(
            item,
            positionSeconds: currentTime,
            durationSeconds: duration,
            context: reportContext
        )
    }

    // MARK: Now Playing / remote commands (iOS custom player)

    /// True after the custom player enabled lock-screen/Control Center
    /// integration. The iPad grown-up player (AVPlayerViewController) and
    /// tvOS manage their own Now Playing — they never call this.
    private var nowPlayingEnabled = false
    private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []

    /// Wires MPNowPlayingInfoCenter + MPRemoteCommandCenter so lock-screen
    /// and Control Center transport (and AirPods taps) drive this player.
    func enableNowPlaying() {
        guard !nowPlayingEnabled, !didTeardown else { return }
        nowPlayingEnabled = true
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ handler: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            let target = command.addTarget { event in handler(event) }
            remoteCommandTargets.append((command, target))
        }
        on(center.playCommand) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Lock-screen/Control Center play while the bedtime panel is
                // up IS the sanctioned way back in (matching the tvOS
                // hardware button) — never resume UNDER the panel.
                if self.bedtimeReached {
                    self.resumeFromBedtime()
                    return
                }
                guard !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        on(center.pauseCommand) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        on(center.togglePlayPauseCommand) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.bedtimeReached {
                    self.resumeFromBedtime()
                    return
                }
                self.togglePlayPause()
            }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [10]
        on(center.skipForwardCommand) { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(by: 10) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [10]
        on(center.skipBackwardCommand) { [weak self] _ in
            Task { @MainActor [weak self] in self?.skip(by: -10) }
            return .success
        }
        on(center.changePlaybackPositionCommand) { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: seconds) }
            return .success
        }
        updateNowPlayingInfo()
    }

    private func disableNowPlaying() {
        guard nowPlayingEnabled else { return }
        nowPlayingEnabled = false
        for (command, target) in remoteCommandTargets {
            command.removeTarget(target)
        }
        remoteCommandTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Pushes title/position/rate to the lock screen. Elapsed time is only
    /// stamped on state changes — the system extrapolates from the rate.
    private func updateNowPlayingInfo() {
        guard nowPlayingEnabled, let item else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.name,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let series = item.seriesName {
            info[MPMediaItemPropertyArtist] = series
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

// MARK: - Settings "Send playback report" row state (all three platforms)

/// Tiny shared state machine for the Settings rows that manually upload the
/// playback diagnostics report — lives here so iOS/phone/tvOS render the
/// same lifecycle without three private copies drifting apart.
enum PlaybackReportSendState {
    case idle, sending, sent, failed

    /// The row label for each phase (kid-free area — plain grown-up copy).
    var label: String {
        switch self {
        case .idle: return "Send playback report"
        case .sending: return "Sending playback report…"
        case .sent: return "Playback report sent"
        case .failed: return "Couldn't send — try again"
        }
    }
}

// MARK: - Video surface (bare AVPlayerLayer so custom controls sit on top)
// UIViewRepresentable + AVPlayerLayer work identically on iOS and tvOS.

private final class PlayerLayerHostView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct PlayerVideoSurface: UIViewRepresentable {
    var player: AVPlayer?
    /// Hands the backing AVPlayerLayer to the caller once a player is
    /// attached — the iOS custom player uses it to wire Picture in Picture.
    var onPlayerLayer: ((AVPlayerLayer) -> Void)? = nil

    func makeUIView(context: Context) -> UIView {
        let view = PlayerLayerHostView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        guard let view = view as? PlayerLayerHostView else { return }
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
            // One-shot per player attach — not on every SwiftUI update pass.
            if player != nil {
                onPlayerLayer?(view.playerLayer)
            }
        }
    }
}
