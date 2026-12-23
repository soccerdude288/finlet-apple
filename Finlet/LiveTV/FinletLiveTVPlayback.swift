import Foundation
import UIKit
import AVKit
import VLCKit

// MARK: - Live TV playback engine (VLCKit)
//
// Live TV's own engine, shared by Finlet (iOS/iPadOS) and FinletTV, apart
// from the VOD player: a live channel has no resume, no segments, no Up
// Next, and holds a TUNER that must be released.
//
// Why VLCKit and not AVPlayer: broadcast tuners send MPEG-2
// video with AC-3 audio in MPEG-TS. AVPlayer cannot decode MPEG-2, so every
// channel needed a full server transcode, and on my server that transcode
// fails (VideoToolbox's H.264 encoder chokes on the caption data). VLC plays
// the tuner's stream as it is (`DeviceProfile.liveTV`), deinterlaces it on
// the device, and exposes the broadcast's closed captions and second audio
// programme as tracks.
//
// VLCKit only draws video. The chrome (channel banner, channel picker,
// captions and audio menus) belongs to each app's player screen.
//
// VLCKit 4 (2026-11-27, was 3.7): for Picture in Picture on iOS, which
// VLCKit 3 does not have. The video view is a `VLCPictureInPictureDrawable`,
// so VLC renders through a sample-buffer layer that AVKit can lift into the
// PiP window; `pictureInPicture` is the handle VLC passes back for it. A
// live channel has nothing to seek, so the PiP window shows play/pause only.

@MainActor
final class FinletLiveTVPlayback: ObservableObject {
    enum Phase: Equatable {
        case idle
        case tuning(LiveTVChannel)
        case playing
        case failed(LiveTVTuneError)
    }

    struct Track: Identifiable, Equatable {
        let id: Int32
        let name: String
    }

    /// AVKit asks "is it playing?" only when told the answer may have
    /// changed, and caches it in between. Swipe-home PiP starts only if the
    /// cached answer is yes; it stayed "no" from the tuning moment because
    /// `.playing` arrives later, on the first frame (AVKit's log on the iPad
    /// simulator, 2026-11-27: `playerController.isPlaying - NO`). So every
    /// change of either input tells it.
    @Published private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { pictureInPicture?.invalidatePlaybackState() } }
    }
    @Published private(set) var channel: LiveTVChannel?
    @Published private(set) var plan: LiveTVPlaybackPlan?
    /// Seconds from Select to the first frame, for the last tune.
    @Published private(set) var lastTuneSeconds: Double?
    @Published private(set) var isPaused = false {
        didSet { if isPaused != oldValue { pictureInPicture?.invalidatePlaybackState() } }
    }
    /// Playing, but waiting on the network (a stall or a reconnect).
    @Published private(set) var isBuffering = false
    @Published private(set) var audioTracks: [Track] = []
    @Published private(set) var subtitleTracks: [Track] = []
    @Published private(set) var currentAudioTrack: Int32 = -1
    @Published private(set) var currentSubtitleTrack: Int32 = -1
    /// Fill the screen (crop) instead of fitting the picture.
    @Published private(set) var fillsScreen = false
    /// The picture is in the Picture in Picture window.
    @Published private(set) var isPictureInPictureActive = false
    /// VLC has handed over its PiP controller and the device supports PiP
    /// (iPhone SIMULATORS do not; iPads and real iPhones do).
    @Published private(set) var canPictureInPicture = false

    /// What VLCKit draws into; owned here so a channel change keeps it.
    let videoView: UIView
    private let pipBridge = PictureInPictureBridge()
    private var pictureInPicture: VLCPictureInPictureWindowControlling?
    /// Set by whoever presents the player: told when PiP starts and stops.
    var onPictureInPictureChange: ((Bool) -> Void)?

    private let api: LiveTVAPI
    private let isAllowed: () -> Bool
    private let player: VLCMediaPlayer
    private let delegateProxy = DelegateProxy()
    private var tuneTask: Task<Void, Never>?
    private var suspendTask: Task<Void, Never>?
    private var pictureInPictureRestoreRequestedAt: CFAbsoluteTime?
    private var restoreProxy: RestoreObservingDelegate?
    private var restartWhenOnScreen = false
    private var progressTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var tuneStartedAt: CFAbsoluteTime = 0
    private var streamStartedAt: CFAbsoluteTime = 0
    private var tuneGeneration = 0
    private var lastFrameAt: CFAbsoluteTime = 0
    private var pausedAt: CFAbsoluteTime?
    private var reconnects = 0
    private var lastReconnectAt: CFAbsoluteTime = 0
    /// Stopped because the app left the foreground; tuned again on return.
    private var suspendedChannel: LiveTVChannel?

    /// No first frame this long after the server answered is a failed tune
    /// (the tuner is already open by then, so this is the stream).
    static let firstFrameTimeout: TimeInterval = 20
    /// No new frame for this long while playing is a stall: reconnect.
    static let stallTimeout: TimeInterval = 12
    /// Reconnect attempts before giving up on a dropped stream.
    static let maxReconnects = 2
    /// A pause longer than this resumes at the live edge, not where it was.
    static let rejoinLiveAfter: TimeInterval = 30

    init(api: LiveTVAPI, isAllowed: @escaping () -> Bool) {
        self.api = api
        self.isAllowed = isAllowed
        let view = LiveTVVideoView(bridge: pipBridge)
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        videoView = view
        player = VLCMediaPlayer()
        player.drawable = videoView
        // Broadcast HD is 1080i. yadif2x doubles the field rate (60p), which
        // is what makes sports and news look like television; the Apple TV
        // has the headroom, a phone's battery is better served by plain yadif.
        #if os(tvOS)
        player.setDeinterlace(.auto, withFilter: "yadif2x")
        #else
        player.setDeinterlace(.auto, withFilter: "yadif")
        #endif
        delegateProxy.owner = self
        player.delegate = delegateProxy
        pipBridge.owner = self
    }

    deinit {
        // `stop()` must have run (the screens call it on disappear); this is
        // only the last line of defence for the decoder threads.
        let player = player
        DispatchQueue.main.async { player.stop() }
    }

    /// "playing 2.1 KUTV2 · tuned 4.8s · DirectStream · mpeg2video/ac3" —
    /// read by the UI tests, and what verification reports quote.
    var statusSummary: String {
        switch phase {
        case .idle: return "idle"
        case .tuning(let channel): return "tuning \(channel.name)"
        case .failed(let error): return "failed \(error)"
        case .playing:
            let seconds = lastTuneSeconds.map { String(format: "%.1fs", $0) } ?? "?"
            let method = plan?.playMethod ?? "?"
            let codecs = plan?.sourceCodecs ?? ""
            return "playing \(channel?.name ?? "") · tuned \(seconds) · \(method) · \(codecs)"
        }
    }

    // MARK: Tuning

    /// Tunes `channel`, releasing the previous channel's tuner FIRST — with
    /// two tuners, holding the old stream while opening the new one is how a
    /// channel change fails as "busy".
    func tune(_ channel: LiveTVChannel) {
        suspendedChannel = nil
        guard isAllowed() else {
            phase = .failed(.notAllowed)
            return
        }
        tuneTask?.cancel()
        tuneGeneration += 1
        let generation = tuneGeneration
        let previous = plan
        self.channel = channel
        plan = nil
        phase = .tuning(channel)
        isPaused = false
        isBuffering = false
        pausedAt = nil
        reconnects = 0
        resetTracks()
        tuneStartedAt = CFAbsoluteTimeGetCurrent()
        stopTimers()
        player.stop()

        tuneTask = Task { [weak self, api] in
            if let previous {
                await api.reportLiveTVPlayback(.stopped, plan: previous)
            }
            do {
                let plan = try await api.tuneLiveTVChannel(channelID: channel.id)
                guard let self, generation == self.tuneGeneration, !Task.isCancelled else {
                    // Superseded while the tuner opened: give it back.
                    await api.reportLiveTVPlayback(.stopped, plan: plan)
                    return
                }
                self.begin(plan, generation: generation)
            } catch {
                guard let self, generation == self.tuneGeneration else { return }
                self.phase = .failed(LiveTVTuneError.from(error))
            }
        }
    }

    func retry() {
        guard let channel else { return }
        tune(channel)
    }

    /// Releases the tuner and stops the stream. Called when the player
    /// closes; safe to call twice.
    func stop() {
        tuneTask?.cancel()
        restartWhenOnScreen = false
        suspendTask?.cancel()
        suspendTask = nil
        if isPictureInPictureActive { pictureInPicture?.stopPictureInPicture() }
        tuneGeneration += 1
        stopTimers()
        player.stop()
        releasePlan()
        suspendedChannel = nil
        isPaused = false
        isBuffering = false
        phase = .idle
        #if os(iOS)
        // Give the session back so other apps' audio can resume, as the VOD
        // player's teardown does.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    /// The app left the foreground: give the tuner back now (a phone in a
    /// pocket must not hold one for hours) and remember the channel —
    /// UNLESS the picture went into the PiP window, which is the viewer
    /// still watching. Swiping home starts PiP a beat after the scene
    /// reports `.background`, so the decision waits that beat out.
    func suspend() {
        guard channel != nil, phase != .idle else { return }
        suspendTask?.cancel()
        suspendTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.pictureInPictureGrace)
            guard let self, !Task.isCancelled, !self.isPictureInPictureActive else { return }
            self.suspendNow()
        }
    }

    private func suspendNow() {
        guard let channel, phase != .idle else { return }
        stop()
        suspendedChannel = channel
    }

    /// Back in the foreground: tune what was on, if anything was.
    func resumeIfSuspended() {
        suspendTask?.cancel()
        suspendTask = nil
        guard let channel = suspendedChannel else { return }
        tune(channel)
    }

    /// How long `suspend` waits for PiP to start before releasing the tuner.
    static let pictureInPictureGrace: UInt64 = 1_500_000_000

    // MARK: Picture in Picture

    func startPictureInPicture() {
        guard canPictureInPicture, phase == .playing else { return }
        pictureInPicture?.startPictureInPicture()
    }

    func stopPictureInPicture() {
        pictureInPicture?.stopPictureInPicture()
    }

    fileprivate func pictureInPictureReady(_ controller: VLCPictureInPictureWindowControlling) {
        // A reconnect (`restartStream`) rebuilds VLC's video output, which
        // takes the PiP window down and hands over a NEW controller — and
        // the old one never reports the stop (measured 2026-11-27). Left
        // alone, the stream played on with no window and no controls.
        let lostWindow = isPictureInPictureActive
            && (controller as AnyObject) !== (pictureInPicture as AnyObject?)
        pictureInPicture = controller
        canPictureInPicture = AVPictureInPictureController.isPictureInPictureSupported()
        controller.stateChangeEventHandler = { [weak self] started in
            Task { @MainActor [weak self] in self?.pictureInPictureChanged(started) }
        }
        installRestoreObserver()
        if lostWindow { pictureInPictureWindowLost() }
    }

    /// The PiP window went with the old video output. It cannot simply be
    /// reopened on the new controller: AVKit starts PiP only from a view
    /// that is on screen, and the video view is inside the dismissed cover
    /// (tried 2026-11-27; the start is refused). So in the app the full
    /// player comes back, read as a restore, and from the background, where
    /// nothing can be shown, the session closes and the tuner goes back.
    ///
    /// The new video output was built while the view was off screen, and it
    /// stays wrong once the view is back (measured: offset, zoomed, frozen).
    /// So once the view is in a window again the stream restarts, and VLC
    /// builds its output in a laid-out view.
    private func pictureInPictureWindowLost() {
        isPictureInPictureActive = false
        if UIApplication.shared.applicationState == .active {
            pictureInPictureRestoreRequestedAt = CFAbsoluteTimeGetCurrent()
            if phase == .playing { restartWhenOnScreen = true }
        }
        onPictureInPictureChange?(false)
    }

    fileprivate func videoViewMovedToWindow(_ onScreen: Bool) {
        guard onScreen, restartWhenOnScreen else { return }
        restartWhenOnScreen = false
        Task { [weak self] in
            // Let the cover's layout settle so the output gets real bounds.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, self.phase == .playing else { return }
            self.restartStream()
        }
    }

    /// Also turns on swipe-home PiP (below).
    ///
    /// VLCKit reports only "PiP stopped", and AVKit pauses the media both
    /// when the window's restore button is tapped and when its X is (measured
    /// 2026-11-27: pause, then the stop ~0.9 s later, for both). The one
    /// signal that differs is AVKit's `restoreUserInterface…` delegate call,
    /// which goes to VLCKit's own controller. This puts a forwarding proxy in
    /// front of it, so the call is seen here and then passed on unchanged.
    /// If VLCKit's internals ever move, the lookup finds nothing and PiP
    /// still works; only a restore then reads as a close.
    private func installRestoreObserver() {
        guard let vlc = pictureInPicture as? NSObject,
              let avController = vlc.value(forKey: "avPipController") as? AVPictureInPictureController
        else { return }
        // VLCKit leaves this off; with it, swiping home while a channel
        // plays carries the picture into the PiP window (as AVKit does for
        // the VOD player) instead of releasing the tuner.
        #if os(iOS)
        avController.canStartPictureInPictureAutomaticallyFromInline = true
        #endif
        if let current = avController.delegate as? RestoreObservingDelegate, current === restoreProxy { return }
        let proxy = RestoreObservingDelegate(forwardingTo: vlc) { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.pictureInPictureRestoreRequestedAt = CFAbsoluteTimeGetCurrent() }
            }
        }
        restoreProxy = proxy
        avController.delegate = proxy
    }

    /// The PiP window's restore button was tapped just now (see above).
    var pictureInPictureRestoreRequested: Bool {
        guard let at = pictureInPictureRestoreRequestedAt else { return false }
        return CFAbsoluteTimeGetCurrent() - at < 5
    }

    private func pictureInPictureChanged(_ started: Bool) {
        guard isPictureInPictureActive != started else { return }
        isPictureInPictureActive = started
        if started {
            pictureInPictureRestoreRequestedAt = nil
            // Swipe-home PiP starts without passing through us; make sure
            // the restore observer is in place before the window can close.
            installRestoreObserver()
        } else if pictureInPictureRestoreRequested, isPaused {
            // AVKit paused on the way back; the viewer asked to keep watching.
            togglePause()
        }
        onPictureInPictureChange?(started)
        // Closed from the PiP window while the app is in the background:
        // nobody is watching any more, so the tuner goes back now.
        if !started, UIApplication.shared.applicationState == .background {
            suspendNow()
        }
    }

    /// The PiP window's play/pause, and what it shows.
    fileprivate func pictureInPictureSetPlaying(_ playing: Bool) {
        // The pause AVKit sends on the way back from a restore is not the
        // viewer's: ignore it rather than land the full player paused.
        if !playing, pictureInPictureRestoreRequested { return }
        guard phase == .playing, playing == isPaused else { return }
        togglePause()
    }

    fileprivate var pictureInPictureIsPlaying: Bool {
        phase == .playing && !isPaused
    }

    // MARK: Transport

    func togglePause() {
        guard phase == .playing else { return }
        if isPaused {
            let away = pausedAt.map { CFAbsoluteTimeGetCurrent() - $0 } ?? 0
            isPaused = false
            pausedAt = nil
            lastFrameAt = CFAbsoluteTimeGetCurrent()
            if away > Self.rejoinLiveAfter {
                // Far behind live: start the stream again at the live edge.
                restartStream()
            } else {
                player.play()
            }
            pictureInPicture?.invalidatePlaybackState()
            if let plan { Task { [api] in await api.reportLiveTVPlayback(.progress(isPaused: false), plan: plan) } }
        } else {
            player.pause()
            isPaused = true
            pausedAt = CFAbsoluteTimeGetCurrent()
            pictureInPicture?.invalidatePlaybackState()
            if let plan { Task { [api] in await api.reportLiveTVPlayback(.progress(isPaused: true), plan: plan) } }
        }
    }

    /// Track ids are positions in VLC's track lists (VLCKit 4 identifies
    /// tracks by string; the menus only need a stable tag per tune).
    func selectAudioTrack(_ id: Int32) {
        let tracks = player.audioTracks
        guard tracks.indices.contains(Int(id)) else { return }
        tracks[Int(id)].isSelectedExclusively = true
        currentAudioTrack = id
    }

    /// -1 turns captions off.
    func selectSubtitleTrack(_ id: Int32) {
        let tracks = player.textTracks
        if tracks.indices.contains(Int(id)) {
            tracks[Int(id)].isSelectedExclusively = true
            currentSubtitleTrack = id
        } else {
            player.deselectAllTextTracks()
            currentSubtitleTrack = -1
        }
    }

    /// Fit the whole picture, or crop it to fill a screen of `aspect`
    /// (width / height).
    func setFillsScreen(_ fill: Bool, aspect: CGFloat) {
        fillsScreen = fill
        guard fill, aspect > 0 else {
            player.setCropRatioWithNumerator(0, denominator: 0)
            return
        }
        player.setCropRatioWithNumerator(UInt32((aspect * 1000).rounded()), denominator: 1000)
    }

    // MARK: Internals

    private func begin(_ plan: LiveTVPlaybackPlan, generation: Int) {
        Self.activateAudioSession()
        guard let media = Self.media(for: plan.url) else {
            self.plan = plan
            fail(.playbackFailed)
            return
        }
        self.plan = plan
        player.media = media
        lastFrameAt = 0
        streamStartedAt = CFAbsoluteTimeGetCurrent()
        player.play()
        Task { [api] in await api.reportLiveTVPlayback(.start, plan: plan) }
        startTimers(generation: generation)
    }

    /// `.playback` is what a device requires before AVKit will report PiP
    /// as possible (VLCKit only offers its PiP controller once it is), and
    /// what keeps the sound going in the background. Nothing set it for Live
    /// TV: only the VOD player did, so going straight to a channel left the
    /// default session, and an iPhone showed no PiP button (2026-11-27,
    /// build 43). The simulator does not enforce this. Same category and
    /// mode as `PlayerModel`.
    private static func activateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        #endif
    }

    private static func media(for url: URL) -> VLCMedia? {
        guard let media = VLCMedia(url: url) else { return nil }
        // A live feed: a short buffer keeps the picture near live while
        // riding out Wi-Fi hiccups; reconnect instead of ending on a drop.
        media.addOption(":network-caching=1500")
        media.addOption(":http-reconnect")
        media.addOption(":clock-jitter=0")
        return media
    }

    private func restartStream() {
        guard let plan else { return }
        isBuffering = true
        lastFrameAt = CFAbsoluteTimeGetCurrent()
        player.stop()
        player.media = Self.media(for: plan.url)
        player.play()
    }

    private func startTimers(generation: Int) {
        stopTimers()
        progressTask = Task { [weak self, api] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, let self, generation == self.tuneGeneration, let plan = self.plan else { return }
                await api.reportLiveTVPlayback(.progress(isPaused: self.isPaused), plan: plan)
            }
        }
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self, generation == self.tuneGeneration else { return }
                self.checkWatchdog()
            }
        }
    }

    private func stopTimers() {
        progressTask?.cancel()
        progressTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    private func checkWatchdog() {
        let now = CFAbsoluteTimeGetCurrent()
        switch phase {
        case .tuning:
            if plan != nil, now - streamStartedAt > Self.firstFrameTimeout {
                fail(.playbackFailed)
            }
        case .playing:
            guard !isPaused else { return }
            if now - lastFrameAt > Self.stallTimeout {
                streamDropped()
            }
        default:
            break
        }
    }

    /// The stream ended, errored or stalled while playing: reconnect a
    /// couple of times (the tuner is still open on the server) before
    /// saying so.
    private func streamDropped() {
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastReconnectAt > 60 { reconnects = 0 }
        guard reconnects < Self.maxReconnects else {
            fail(.playbackFailed)
            return
        }
        reconnects += 1
        lastReconnectAt = now
        restartStream()
    }

    /// A stream that failed after the tune still holds a tuner: give it back
    /// now, not when the viewer leaves the error panel.
    private func fail(_ error: LiveTVTuneError) {
        stopTimers()
        player.stop()
        releasePlan()
        isBuffering = false
        phase = .failed(error)
        // The PiP window dies with the stream and VLC does not say so. The
        // error panel (with Try Again) is in the player, so bring it back.
        if isPictureInPictureActive { pictureInPictureWindowLost() }
    }

    private func releasePlan() {
        if let plan {
            Task { [api] in await api.reportLiveTVPlayback(.stopped, plan: plan) }
        }
        plan = nil
    }

    private func resetTracks() {
        audioTracks = []
        subtitleTracks = []
        currentAudioTrack = -1
        currentSubtitleTrack = -1
    }

    private func refreshTracks() {
        let audio = player.audioTracks
        let text = player.textTracks
        audioTracks = Self.tracks(audio)
        subtitleTracks = Self.tracks(text)
        currentAudioTrack = audio.firstIndex(where: \.isSelected).map(Int32.init) ?? -1
        currentSubtitleTrack = text.firstIndex(where: \.isSelected).map(Int32.init) ?? -1
    }

    private static func tracks(_ tracks: [VLCMediaPlayer.Track]) -> [Track] {
        tracks.enumerated().map { index, track in
            Track(id: Int32(index), name: track.trackName.isEmpty ? "Track \(index + 1)" : track.trackName)
        }
    }

    // MARK: VLC events (main thread)

    fileprivate func stateChanged() {
        guard plan != nil else { return }
        switch player.state {
        case .opening:
            if phase == .playing, !isPaused { isBuffering = true }
        case .playing:
            if phase == .playing { isBuffering = false }
        case .error:
            if phase == .playing { streamDropped() } else { fail(.playbackFailed) }
        case .stopped, .stopping, .paused, .nothingSpecial:
            // VLCKit 4 has no "ended": a live stream reaching its end is
            // `.stopped`, which is also what our own stop()/restart produce,
            // so the two cannot be told apart here. The watchdog catches a
            // real drop (no frame for `stallTimeout`) and reconnects.
            break
        @unknown default:
            break
        }
        pictureInPicture?.invalidatePlaybackState()
    }

    fileprivate func bufferingChanged(_ progress: Float) {
        guard plan != nil, phase == .playing, !isPaused else { return }
        if progress < 100 { isBuffering = true }
    }

    fileprivate func tracksChanged() {
        guard plan != nil else { return }
        refreshTracks()
    }

    fileprivate func timeChanged() {
        guard plan != nil else { return }
        lastFrameAt = CFAbsoluteTimeGetCurrent()
        if case .tuning = phase {
            lastTuneSeconds = lastFrameAt - tuneStartedAt
            phase = .playing
            refreshTracks()
        }
        if isBuffering { isBuffering = false }
    }
}

/// VLCKit's delegate is an Objective-C protocol; this keeps the
/// `@MainActor` engine out of `NSObject` and hops every event to main.
private final class DelegateProxy: NSObject, VLCMediaPlayerDelegate {
    weak var owner: FinletLiveTVPlayback?

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        Task { @MainActor [weak self] in self?.owner?.stateChanged() }
    }

    func mediaPlayerBufferingChanged(_ progress: Float) {
        Task { @MainActor [weak self] in self?.owner?.bufferingChanged(progress) }
    }

    func mediaPlayerTrackAdded(_ trackId: String, with trackType: VLCMedia.TrackType) {
        Task { @MainActor [weak self] in self?.owner?.tracksChanged() }
    }

    func mediaPlayerTrackSelected(_ trackType: VLCMedia.TrackType, selectedId: String, unselectedId: String) {
        Task { @MainActor [weak self] in self?.owner?.tracksChanged() }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in self?.owner?.timeChanged() }
    }
}

// MARK: - Picture in Picture plumbing

/// The view VLC draws into. Being a `VLCPictureInPictureDrawable` is what
/// makes VLCKit 4 render through a layer AVKit can take into the PiP window.
/// (`VLCDrawable` is not declared: a UIView drawable is VLC's default case,
/// and its `bounds` method collides with UIView's property in Swift.)
private final class LiveTVVideoView: UIView, VLCPictureInPictureDrawable {
    private let bridge: PictureInPictureBridge

    init(bridge: PictureInPictureBridge) {
        self.bridge = bridge
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// VLC puts its own display view inside this one and is trusted to keep
    /// it sized. On an iPhone the picture ended up out of frame after the
    /// player turned between portrait and landscape (2026-11-27, build 43),
    /// so every subview is pinned to these bounds on each layout.
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews where subview.frame != bounds {
            subview.frame = bounds
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let onScreen = window != nil
        MainActor.assumeIsolated { bridge.owner?.videoViewMovedToWindow(onScreen) }
    }

    func mediaController() -> (any VLCPictureInPictureMediaControlling)! {
        bridge
    }

    func pictureInPictureReady() -> (((any VLCPictureInPictureWindowControlling)?) -> Void)! {
        { [weak bridge] controller in
            guard let controller else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { bridge?.owner?.pictureInPictureReady(controller) }
            }
        }
    }
}

/// What the PiP window asks of the media. AVKit may ask from any thread,
/// so the answers come from a snapshot the engine keeps current, and the
/// commands hop to main. A live channel: no length, nothing to seek.
private final class PictureInPictureBridge: NSObject, VLCPictureInPictureMediaControlling {
    weak var owner: FinletLiveTVPlayback?

    func play() { setPlaying(true) }
    func pause() { setPlaying(false) }

    private func setPlaying(_ playing: Bool) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.owner?.pictureInPictureSetPlaying(playing) }
        }
    }

    func seek(by offset: Int64, completion: @escaping () -> Void) {
        completion()
    }

    func mediaLength() -> Int64 { 0 }
    func mediaTime() -> Int64 { 0 }
    func isMediaSeekable() -> Bool { false }

    func isMediaPlaying() -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { owner?.pictureInPictureIsPlaying ?? false }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { owner?.pictureInPictureIsPlaying ?? false }
        }
    }
}

/// Stands in front of VLCKit's AVPictureInPictureController delegate: sees
/// the restore request, forwards everything (that call included) to VLC.
private final class RestoreObservingDelegate: NSObject, AVPictureInPictureControllerDelegate {
    private weak var target: NSObject?
    private let onRestore: () -> Void

    init(forwardingTo target: NSObject, onRestore: @escaping () -> Void) {
        self.target = target
        self.onRestore = onRestore
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        onRestore()
        if let target = target as? AVPictureInPictureControllerDelegate,
           (target as AnyObject).responds(to: #selector(AVPictureInPictureControllerDelegate.pictureInPictureController(_:restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:))) {
            target.pictureInPictureController?(controller, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler: completionHandler)
        } else {
            completionHandler(true)
        }
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (target?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if let target, target.responds(to: selector) { return target }
        return super.forwardingTarget(for: selector)
    }
}

