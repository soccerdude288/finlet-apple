import SwiftUI
import AVKit
import AVFoundation
import os

private let finletTVPlayerLog = Logger(subsystem: "app.finlet.next.tv", category: "PlayerColdStart")

// MARK: - FinletTVPlayerScreen
// The TV fork's playback surface: the SYSTEM tvOS player, driven by the
// shared `PlayerModel`, plus the few overlays the system has no shape for.
//
// This is the tvOS twin of `Finlet/FinletPlayer.swift`, and it makes the
// same split for the same reason. AVPlayerViewController on tvOS already
// owns the transport bar, the touch-surface scrubber with its own preview
// thumbnails, ←/→ skip and hold-to-scan, the info panel with its audio and
// subtitle tabs for embedded tracks, Now Playing, and every remote and
// VoiceOver behaviour around them. The 16 app's `TVPlayerScreen` hand-drew
// all of that (1,134 lines) because it needed product hooks the system
// player did not expose in tvOS 16. tvOS 15+ exposes them:
//
//   • `contextualActions`          → the "Skip intro" / "Skip credits" pill
//   • `transportBarCustomMenuItems`→ server-side track switches, sleep timer
//   • `speeds`                     → playback speed (withheld for kids)
//   • `AVNavigationMarkersGroup`   → chapters in the info panel, with
//                                    trickplay stills as their artwork
//
// So the scrub ladder (`ScrubMath.tvScrubStep`), the window-level ←/→
// long-press chapter catcher, the auto-hide timer and the hand-drawn
// progress track are NOT ported: each would double-handle a press the
// system transport already answers. What remains custom is exactly the
// iOS fork's list — Up Next, stall/error recovery, the bedtime panel — as
// SwiftUI takeovers over a player whose controls are hidden while they are
// up, so the remote lands on the panel and not on a transport bar behind
// it.
//
// NOTHING here re-decides a playback rule. `PlayerModel` owns resume,
// progress reporting, next-episode chaining, media-segment skips, track
// selection, the stall watchdog and the sleep timer; `AppStore` owns rating
// filtering, the curfew and autoplay-next. This file resolves nothing and
// judges nothing.

struct FinletTVPlayerScreen: View {
    let target: PlayerTarget

    @EnvironmentObject private var store: AppStore
    @StateObject private var model = PlayerModel()
    /// Whether AVKit's transport bar is up, as AVKit itself reports it —
    /// what Menu consults before it leaves.
    @StateObject private var transport = FinletTVTransportState()
    /// The series around this episode for the Episodes tab, through
    /// `store.visibleItems` — empty for a movie.
    @State private var episodes: [MediaItem] = []
    /// Routes the remote into a takeover panel when one appears. The player
    /// hides its controls while a panel is up (see `FinletTVPlayerHost`),
    /// so nothing else is focusable — but a `@FocusState` write is what
    /// puts the cursor on the panel's PRIMARY button rather than wherever
    /// the engine's geometry heuristic lands.
    @FocusState private var panelFocus: FinletTVPlayerPanelFocus?

    /// A takeover replaces the transport: there is nothing useful to scrub
    /// or switch while the pipeline is broken, the episode is over, or the
    /// sleep timer has fired.
    private var panelUp: Bool {
        model.error != nil || model.stalledOut || model.upNext != nil || model.bedtimeReached
    }

    /// Up Next over still-playing credits is AVKit's content proposal, not
    /// a SwiftUI takeover: the controls stay on (AVKit presents it through
    /// them) and AVKit owns focus and play/pause while it is up.
    private var upNextIsNative: Bool {
        model.upNext != nil && model.upNextReturnsToCredits
            && model.error == nil && !model.stalledOut && !model.bedtimeReached
    }

    /// A SwiftUI takeover is on screen and has the controls hidden.
    private var takeoverUp: Bool { panelUp && !upNextIsNative }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            FinletTVPlayerHost(
                model: model,
                item: target.item,
                // Playback speed is a grown-up control (`setPlaybackRate`
                // refuses for a kid profile). The system's own speed menu
                // would hand a kid the same dial from the other side, so it
                // is withheld by IDENTITY — never by appearance.
                allowsSpeedControl: store.profileIsGrownUp,
                controlsEnabled: !takeoverUp,
                posterURL: store.imageURL(for: target.item, maxWidth: 600),
                transport: transport,
                episodes: episodes,
                store: store,
                playEpisode: { model.playEpisode($0) }
            )
            .ignoresSafeArea()

            overlays

            #if DEBUG
            if FinletTVPlayerLaunchHook.exposesPlayerState {
                FinletTVPlayerDebugState(
                    barVisible: transport.barVisible,
                    playing: model.isPlaying,
                    upNext: model.upNext != nil,
                    time: model.currentTime,
                    itemID: target.item.id
                )
            }
            #endif
        }
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("finlet-tv-player")
        // Menu. Whatever is on screen closes first, the way the
        // Apple TV app behaves: a takeover panel, then the transport bar,
        // and only a press with nothing up leaves. AVKit consumes Menu
        // itself for the info panel, its own menus and the bar while
        // PLAYING — but with playback paused its bar lets the press through,
        // and SwiftUI's handler sees it first. `FinletTVMenuPress.resolve`
        // makes the call; every exit routes through `finishAndClose()` so
        // the final progress report is filed and an expired session lands
        // on the profile picker.
        .onExitCommand { handleMenuPress() }
        // Hardware play/pause while a panel hides the transport. With the
        // controls up the system transport owns the press, and this must
        // not answer it a second time — hence the guard, not just the
        // comment.
        .onPlayPauseCommand {
            guard takeoverUp, model.error == nil else { return }
            if model.bedtimeReached {
                // An explicit play press is the sanctioned way past bedtime.
                model.resumeFromBedtime()
            } else if model.upNext != nil {
                // Up Next raised from "Skip credits": the credits are still
                // rolling behind the panel and play/pause must still control
                // them. After a natural finish nothing is playing.
                if model.upNextReturnsToCredits { model.togglePlayPause() }
            } else {
                model.togglePlayPause()
            }
        }
        // Started from an UNSTRUCTURED task, not `.task`, for the reason
        // FinletPlayer documents: `start()` is one-shot and a cancelled
        // PlaybackInfo request would latch the engine dead.
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            let t0 = CFAbsoluteTimeGetCurrent()
            Self.coldLog("play() called item=\(target.item.id)")
            // Up Next over the credits, not after them on black.
            model.raisesUpNextBeforeEnd = true
            Task {
                await model.start(store: store, target: target)
                let elapsed = CFAbsoluteTimeGetCurrent() - t0
                if model.player != nil {
                    Self.coldLog(String(format: "PlayerModel.start returned t=%.3fs", elapsed))
                } else {
                    Self.coldLog(String(format: "PlayerModel.start returned NO player t=%.3fs err=%@", elapsed, model.error ?? "nil"))
                }
                FinletTVPlayerLaunchHook.applyPlaybackHooks(model: model, exit: handleExit)
            }
        }
        // The Episodes tab's list. The store's cached episode list (Detail
        // usually fetched it moments ago), filtered for this profile before
        // anything draws it.
        .task(id: target.item.id) { await loadEpisodes() }
        .onChange(of: model.player) { _, player in
            guard let player else { return }
            Self.coldLog("AVPlayer assigned")
            // Timing only — buffer policy stays at AVPlayer defaults (Wi-Fi safe).
            _ = player
        }
        .onChange(of: model.isLoading) { _, loading in
            if !loading, model.player != nil {
                Self.coldLog(String(format: "isLoading=false rate=%.2f", model.player?.rate ?? -1))
            }
            // Up Next artwork, ahead of Up Next — the same moment the host
            // lets poster art and chapter stills through, and for the same
            // reason: once the first frame is up, one small image no longer
            // competes with the video pipeline for the LAN. Fetched now, it
            // is in the cache when the panel appears, instead of the
            // blurhash, which used to sharpen a beat late.
            if !loading { prefetchUpNextArtwork() }
        }
        .onChange(of: model.isPlaying) { _, playing in
            if playing {
                Self.coldLog(String(format: "isPlaying=true rate=%.2f", model.player?.rate ?? -1))
                FinletTVPerf.mark("player.firstFrame")
            }
        }
        // Conditional for the reason FinletPlayer gives: the honest test is
        // whether the STORE still wants this item played. It does not when
        // the player closed (target nil) or Up Next chained (target swapped
        // — which is also when the outgoing engine must go).
        .onDisappear {
            guard store.playerTarget?.item.id != target.item.id else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            model.teardown()
        }
        .onChange(of: store.networkAvailable) { _, online in
            // Wifi came back while parked on the stall or error panel —
            // recover without demanding a press.
            if online { model.networkBecameReachable() }
        }
        .onChange(of: takeoverUp) { _, up in
            routePanelFocus(up)
        }
        .animation(.easeInOut(duration: 0.25), value: model.upNext)
        .animation(.easeInOut(duration: 0.25), value: model.skipToast)
        .animation(.easeInOut(duration: 0.25), value: model.bedtimeReached)
        .animation(.easeInOut(duration: 0.25), value: model.stalledOut)
        .animation(.easeInOut(duration: 0.25), value: model.error)
    }

    private func loadEpisodes() async {
        guard target.item.type == .episode, let seriesID = target.item.seriesId else { return }
        guard case .success(let list) = await store.fetchEpisodes(seriesID: seriesID) else { return }
        episodes = FinletTVPlayerEpisodes.ordered(store.visibleItems(list))
    }

    /// Kicks the next episode's thumb into `ImageLoader`'s cache. The
    /// lookup is the store's own `nextEpisode(after:)` — the same call the
    /// model makes when the episode ends, so this can never warm art for
    /// an episode the chain would not play (autoplay off, blocked rating,
    /// nothing after this one). Fire-and-forget, like every other
    /// `prefetchArtwork` in the fork; the url is the panel's own.
    private func prefetchUpNextArtwork() {
        Task { [weak store] in
            guard let store, let next = await store.nextEpisode(after: target.item),
                  let url = store.thumbImageURL(for: next, maxWidth: FinletTVPlayerChrome.upNextThumbWidth)
            else { return }
            ImageLoader.shared.prefetch([url])
        }
    }

    /// Compact cold-start breadcrumbs — `Logger` predicates are awkward under
    /// `simctl`/zsh; NSLog shows up in `log show` for the process.
    private static func coldLog(_ message: String) {
        NSLog("[PlayerColdStart] %@", message)
        finletTVPlayerLog.info("\(message, privacy: .public)")
    }

    // MARK: Overlays

    @ViewBuilder private var overlays: some View {
        if let message = model.error {
            FinletTVPlayerRecoveryPanel(
                message: message,
                canRetry: model.canRetryFromError,
                retry: { model.retryFromError() },
                goBack: { model.finishAndClose() },
                focus: $panelFocus
            )
            .accessibilityIdentifier("player-error")
        } else if model.stalledOut {
            FinletTVPlayerRecoveryPanel(
                message: PlayerModel.stallMessage,
                canRetry: true,
                retry: { model.retry() },
                goBack: { model.finishAndClose() },
                focus: $panelFocus
            )
            .accessibilityIdentifier("player-stall")
        } else if let next = model.upNext, !upNextIsNative {
            FinletTVPlayerUpNextPanel(next: next, model: model, focus: $panelFocus)
        } else if model.bedtimeReached {
            FinletTVPlayerBedtimePanel(model: model, focus: $panelFocus)
        } else {
            // Before `start()` resolves a URL there is no AVPlayer for AVKit
            // to draw a spinner in — the screen would be plain black. Once
            // the player exists the system owns loading, and only a genuine
            // mid-playback stall speaks up.
            if model.player == nil || model.isStalled {
                FinletTVPlayerBufferingIndicator(stalled: model.isStalled)
            }

            if let toast = model.skipToast {
                FinletTVPlayerToast(text: toast)
            }
        }
    }

    /// A Menu press, resolved against what is on screen. The transport bar
    /// is checked live (`transport.barVisible`) — AVKit's delegate reports
    /// every show and hide, including its own auto-hide.
    private func handleMenuPress() {
        if upNextIsNative {
            // AVKit usually takes this press itself (didReject); if it
            // reaches here, it means the same: back to the credits.
            model.cancelUpNext()
            return
        }
        let action = FinletTVMenuPress.resolve(
            panelUp: panelUp,
            transportBarVisible: transport.barVisible,
            isPlaying: model.isPlaying,
            barIsLaunchFlash: transport.barIsLaunchFlash
        )
        switch action {
        case .closePanel, .leave:
            handleExit()
        case .hideTransportBar:
            transport.hideBar()
        }
    }

    /// Menu with a panel up or nothing showing, in the 16 app's priority
    /// order. Also what the DEBUG `--mt-player-exit-after` hook calls, so
    /// the close path can be exercised from a launch argument.
    private func handleExit() {
        if model.stalledOut || model.error != nil {
            model.finishAndClose()
        } else if model.upNext != nil {
            model.cancelUpNext()
        } else if model.bedtimeReached {
            model.dismissBedtime()
        } else {
            model.finishAndClose()
        }
    }

    /// Move focus onto the panel's primary button when it appears. A timer,
    /// not `prefersDefaultFocus`, for the reason the 16 app gives: the panel
    /// appears while the player's view still holds focus, so default-focus
    /// resolution never runs — and a `@FocusState` write before the panel is
    /// attached to the hierarchy is silently dropped. One frame is the
    /// reliable minimum. Nothing is handed BACK: once the panel clears the
    /// system player is the only focusable thing left and takes over.
    ///
    /// Slower hardware can attach the panel later than one frame, and a
    /// dropped write leaves the panel up with nothing focused. So the write is
    /// retried on a short backoff until focus reads back on a panel button.
    private func routePanelFocus(_ up: Bool) {
        guard up else { return }
        for delay in [0.08, 0.25, 0.6, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard panelFocus == nil else { return }
                if model.error != nil || model.stalledOut {
                    panelFocus = .recovery
                } else if model.upNext != nil {
                    panelFocus = .upNext
                } else if model.bedtimeReached {
                    panelFocus = .bedtime
                }
            }
        }
    }
}

// MARK: - AVPlayerViewController host

/// The system player. Now Playing is AVKit's here — `PlayerModel.
/// enableNowPlaying()` is deliberately NOT called, the split
/// `FinletPlayer` and `NativePlayerScreen` both make. Everything the
/// product needs on top of the transport goes through AVKit's own hooks
/// (see the header) rather than a view drawn over it.
private struct FinletTVPlayerHost: UIViewControllerRepresentable {
    @ObservedObject var model: PlayerModel
    var item: MediaItem
    var allowsSpeedControl: Bool
    /// False while a takeover panel is up: hides the transport so the
    /// remote's focus lands on the panel, and so Menu reaches the screen
    /// rather than dismissing a transport bar nobody can see.
    var controlsEnabled: Bool
    var posterURL: URL?
    var transport: FinletTVTransportState
    var episodes: [MediaItem]
    var store: AppStore
    var playEpisode: (MediaItem) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(transport: transport) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.transportBarIncludesTitleView = true
        controller.delegate = context.coordinator
        let upNext = FinletTVUpNextProposalController()
        context.coordinator.upNextController = upNext
        controller.contentProposalViewController = upNext
        transport.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        let coordinator = context.coordinator
        if controller.player !== model.player {
            controller.player = model.player
            // Buffer policy stays at AVPlayer defaults (stall-minimize on,
            // system forward buffer). Cold-start win is deferred
            // artwork/trickplay stills only — see applyItemMetadata.
            if let player = model.player {
                coordinator.observeReadyToPlay(player)
            }
        }
        if controller.showsPlaybackControls != controlsEnabled {
            controller.showsPlaybackControls = controlsEnabled
            // Hiding the controls takes the bar with it, and AVKit does not
            // always report that through the delegate.
            if !controlsEnabled { transport.barVisible = false }
        }
        // An empty `speeds` list removes the speed control from the
        // transport entirely. Withholding it is the whole point: see the
        // identity note at the call site.
        let speeds = allowsSpeedControl ? AVPlaybackSpeed.systemDefaultSpeeds : []
        if controller.speeds.count != speeds.count { controller.speeds = speeds }

        applySkipAction(to: controller, coordinator: coordinator)
        applyTransportMenus(to: controller, coordinator: coordinator)
        applyItemMetadata(to: controller, coordinator: coordinator)
        applyEpisodesTab(to: controller, coordinator: coordinator)
        applyUpNextProposal(to: controller, coordinator: coordinator)
    }

    // MARK: Up Next over the credits (`AVContentProposal`)

    /// When Up Next rises while the credits still play (the early trigger
    /// or "Skip credits"), it goes through AVKit's content proposal: AVKit
    /// shrinks the live video into `preferredPlayerViewFrame` and presents
    /// our controller around it — the Apple TV app's own end-of-episode
    /// shape. The panel's content, countdown and chaining stay
    /// `PlayerModel`'s; AVKit only presents. After a natural finish there is
    /// no video left to shrink, and the SwiftUI panel takes over as before.
    private func applyUpNextProposal(to controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.acceptUpNext = { [weak model] in model?.playUpNextNow() }
        coordinator.dismissUpNext = { [weak model] in
            guard let model, model.upNext != nil else { return }
            model.cancelUpNext()
        }
        guard let upNextController = coordinator.upNextController else { return }

        guard let next = model.upNext, model.upNextReturnsToCredits else {
            // The model cleared Up Next (Watch credits, the countdown, a
            // sleep timer): take AVKit's presentation down with it.
            if coordinator.proposedUpNextID != nil {
                coordinator.proposedUpNextID = nil
                coordinator.proposedItem?.nextContentProposal = nil
                upNextController.dismissIfPresented(keepPaused: !model.isPlaying, player: controller.player)
            }
            return
        }
        guard coordinator.proposedUpNextID != next.id,
              let playerItem = controller.player?.currentItem
        else { return }
        coordinator.proposedUpNextID = next.id
        coordinator.proposedItem = playerItem
        upNextController.configure(next: next, model: model, store: store)
        // Present at the next playhead tick: AVKit fires the transition when
        // playback crosses `contentTimeForTransition`.
        let at = CMTime(seconds: model.currentTime + 0.25, preferredTimescale: 600)
        let proposal = AVContentProposal(
            contentTimeForTransition: at,
            title: next.name,
            previewImage: nil
        )
        playerItem.nextContentProposal = proposal
    }

    // MARK: Episodes tab (`customInfoViewControllers`)

    /// A tab beside AVKit's own Info in the swipe-down panel, the way the
    /// Apple TV app and Disney+ offer the rest of the season. Rebuilt only
    /// when the list changes. A single episode (or a movie) gets no tab.
    private func applyEpisodesTab(to controller: AVPlayerViewController, coordinator: Coordinator) {
        let signature = episodes.map(\.id).joined(separator: ",")
        guard coordinator.episodesSignature != signature else { return }
        coordinator.episodesSignature = signature
        guard episodes.count > 1 else {
            controller.customInfoViewControllers = []
            return
        }
        let tab = FinletTVPlayerEpisodesTab(
            episodes: episodes,
            currentID: item.id,
            store: store,
            play: playEpisode
        )
        let host = UIHostingController(rootView: tab.environment(\.colorScheme, .dark))
        host.title = "Episodes"
        host.preferredContentSize = CGSize(width: 1920, height: 380)
        host.view.backgroundColor = .clear
        controller.customInfoViewControllers = [host]
    }

    // MARK: Skip intro / credits (`contextualActions`)

    /// The system's own "Skip Intro" control, driven entirely by
    /// `PlayerModel.skipPillLabel` (Media Segments API): the action appears
    /// and disappears on playhead position, so there is no visibility
    /// state of our own to get out of sync. Rebuilt only when the label
    /// changes — AVKit re-lays out its control on every assignment.
    private func applySkipAction(to controller: AVPlayerViewController, coordinator: Coordinator) {
        let label = model.skipPillLabel
        guard coordinator.skipLabel != label else { return }
        coordinator.skipLabel = label
        if let label {
            // Title only, the way the platform's own players label it: AVKit
            // sets an image flush against the text with no gap.
            let action = UIAction(title: label) { [weak model] _ in
                model?.skipActiveSegment()
            }
            action.accessibilityIdentifier = "player-skip-segment"
            controller.contextualActions = [action]
        } else {
            controller.contextualActions = []
        }
    }

    // MARK: Transport-bar menus (server-side tracks · sleep timer)

    /// Only the tracks AVKit cannot reach. A remuxed or transcoded stream
    /// exposes ONE audio track and at most one subtitle to AVPlayer, so the
    /// system's own info-panel tabs physically cannot offer the rest —
    /// those switches go back to the server. Embedded tracks on a
    /// direct-played file stay with the system tabs, which is why this
    /// filters on `streamIndex != nil` rather than listing everything
    /// twice (the same rule as FinletPlayer's corner menus).
    ///
    /// The sleep timer rides in the same row for every profile: a
    /// self-limiting bedtime tool, deliberately un-gated (as in the 16 app).
    private func applyTransportMenus(to controller: AVPlayerViewController, coordinator: Coordinator) {
        let subtitles = model.subtitleChoices.filter { $0.streamIndex != nil }
        let audio = model.audioChoices.filter { $0.streamIndex != nil }
        let signature = [
            subtitles.map(\.id).joined(separator: ","),
            model.selectedSubtitleID,
            audio.map(\.id).joined(separator: ","),
            model.selectedAudioID ?? "",
            "\(model.sleepTimerOption)",
        ].joined(separator: "|")
        guard coordinator.menuSignature != signature else { return }
        coordinator.menuSignature = signature

        var menus: [UIMenuElement] = []
        if !subtitles.isEmpty {
            let choices = [PlayerModel.SubtitleChoice.off] + subtitles
            menus.append(UIMenu(
                title: "Subtitles",
                image: UIImage(systemName: "captions.bubble"),
                children: choices.map { choice in
                    UIAction(
                        title: choice.display,
                        state: model.selectedSubtitleID == choice.id ? .on : .off
                    ) { [weak model] _ in model?.selectSubtitle(choice) }
                }
            ))
        }
        if !audio.isEmpty {
            menus.append(UIMenu(
                title: "Audio",
                image: UIImage(systemName: "speaker.wave.2"),
                children: model.audioChoices.map { choice in
                    UIAction(
                        title: choice.display,
                        state: model.selectedAudioID == choice.id ? .on : .off
                    ) { [weak model] _ in model?.selectAudio(choice) }
                }
            ))
        }
        let copy = AppCopy(mode: .grownup)
        menus.append(UIMenu(
            title: copy.sleepTimerTitle,
            image: UIImage(systemName: "moon"),
            children: SleepTimer.menuOptions.map { option in
                UIAction(
                    title: copy.sleepTimerOptionLabel(option),
                    state: model.sleepTimerOption == option ? .on : .off
                ) { [weak model] _ in model?.setSleepTimer(option) }
            }
        ))
        controller.transportBarCustomMenuItems = menus
    }

    // MARK: Title view · info panel · chapters

    /// What the system draws in the title view and the info panel, and the
    /// chapter list behind the info panel's Chapters tab. Applied once per
    /// AVPlayerItem: a server-side track switch replaces the item, and the
    /// new one needs the same metadata.
    ///
    /// Chapter stills come from the server's trickplay sheets through
    /// `PlayerModel.scrubThumbnail(at:)` — the one place the fork's tvOS
    /// player consumes trickplay. Scrub previews on the transport bar are
    /// AVKit's own, generated from the stream.
    private func applyItemMetadata(to controller: AVPlayerViewController, coordinator: Coordinator) {
        guard let playerItem = controller.player?.currentItem else { return }
        let chapters = model.chapters
        let duration = model.duration
        let firstFrameReady = !model.isLoading && (controller.player?.rate ?? 0) > 0
        let markerKey = "\(chapters.count)|\(Int(duration))|\(model.trickplay != nil)|\(firstFrameReady)"
        guard coordinator.appliedItem !== playerItem || coordinator.metadataKey != markerKey else { return }
        coordinator.appliedItem = playerItem
        coordinator.metadataKey = markerKey

        // Title / subtitle text is cheap — apply immediately. Poster artwork
        // and trickplay chapter stills wait until the first frame is up so
        // they do not compete with the video pipeline for LAN bandwidth
        // (the measured cold-start failure mode on the tvOS sim).
        playerItem.externalMetadata = Self.externalMetadata(for: item)

        guard !chapters.isEmpty, duration > 0 else {
            playerItem.navigationMarkerGroups = []
            if firstFrameReady {
                coordinator.loadArtwork(from: posterURL, into: playerItem, item: item)
            }
            return
        }
        playerItem.navigationMarkerGroups = [
            Self.chapterMarkers(chapters, duration: duration, stills: [:]),
        ]
        guard firstFrameReady else { return }
        coordinator.loadArtwork(from: posterURL, into: playerItem, item: item)
        guard model.trickplay != nil else { return }
        coordinator.loadChapterStills(chapters, duration: duration, model: model, into: playerItem)
    }

    private static func externalMetadata(for item: MediaItem) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = [
            metadataItem(.commonIdentifierTitle, item.name),
        ]
        // The Up Next panel's words, so the subtitle over the video and the
        // card at its end never disagree (and neither says `S0E1`).
        let subtitle = FinletTVPlayerChrome.episodeLine(for: item)
        if !subtitle.isEmpty {
            items.append(metadataItem(.iTunesMetadataTrackSubTitle, subtitle))
        }
        if let overview = item.overview, !overview.isEmpty {
            items.append(metadataItem(.commonIdentifierDescription, overview))
        }
        return items
    }

    private static func metadataItem(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }

    private static func artworkItem(_ data: Data) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .commonIdentifierArtwork
        item.value = data as NSData
        item.dataType = kCMMetadataBaseDataType_JPEG as String
        item.extendedLanguageTag = "und"
        return item
    }

    /// One `AVTimedMetadataGroup` per chapter, spanning to the next
    /// chapter's start (the last one to the end of the item).
    private static func chapterMarkers(
        _ chapters: [ChapterMarker],
        duration: Double,
        stills: [Int: Data]
    ) -> AVNavigationMarkersGroup {
        let sorted = chapters.sorted { $0.startSeconds < $1.startSeconds }
        let groups = sorted.enumerated().map { index, chapter -> AVTimedMetadataGroup in
            let end = index + 1 < sorted.count ? sorted[index + 1].startSeconds : duration
            var items = [metadataItem(.commonIdentifierTitle, chapter.name)]
            if let data = stills[chapter.id] {
                items.append(artworkItem(data))
            }
            let range = CMTimeRange(
                start: CMTime(seconds: chapter.startSeconds, preferredTimescale: 600),
                end: CMTime(seconds: max(chapter.startSeconds + 0.5, end), preferredTimescale: 600)
            )
            return AVTimedMetadataGroup(items: items, timeRange: range)
        }
        return AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: groups)
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let transport: FinletTVTransportState
        init(transport: FinletTVTransportState) { self.transport = transport }

        var skipLabel: String?
        var menuSignature = ""
        var episodesSignature = ""
        /// The Up Next shown through AVKit's content proposal, and the item
        /// it was attached to — one proposal per rise of the panel.
        var proposedUpNextID: String?
        weak var proposedItem: AVPlayerItem?
        var upNextController: FinletTVUpNextProposalController?
        var acceptUpNext: (() -> Void)?
        var dismissUpNext: (() -> Void)?

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            shouldPresent proposal: AVContentProposal
        ) -> Bool {
            true
        }

        /// AVKit's own accept (its automatic acceptance is off, so this is
        /// only a dismissal with `.accept`). Routed to the model so the
        /// chain goes through `store.play` like every other Up Next.
        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            didAccept proposal: AVContentProposal
        ) {
            MainActor.assumeIsolated { acceptUpNext?() }
        }

        /// AVKit dismissed the proposal itself (Menu while it is up). In
        /// this player that means "back to the credits", the same as the
        /// panel's Watch credits — never leaving the player.
        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            didReject proposal: AVContentProposal
        ) {
            MainActor.assumeIsolated { dismissUpNext?() }
        }
        var metadataKey = ""
        /// Identity, not a hash: a replacement AVPlayerItem can land on a
        /// freed one's address.
        weak var appliedItem: AVPlayerItem?
        private var stillsTask: Task<Void, Never>?
        private var artworkTask: Task<Void, Never>?
        private var statusObserver: NSKeyValueObservation?
        private var configuredItem: ObjectIdentifier?
        private var coldStartT0: CFAbsoluteTime = 0

        deinit {
            stillsTask?.cancel()
            artworkTask?.cancel()
            statusObserver?.invalidate()
        }

        /// AVKit's own report of the transport bar showing or hiding —
        /// a press, its auto-hide timer, or our `hideBar()`.
        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willTransitionToVisibilityOfTransportBar visible: Bool,
            with coordinator: any AVPlayerViewControllerAnimationCoordinator
        ) {
            MainActor.assumeIsolated { transport.barVisible = visible }
        }

        /// Cold-start timing only — does not change buffer / stall policy.
        func observeReadyToPlay(_ player: AVPlayer) {
            coldStartT0 = CFAbsoluteTimeGetCurrent()
            guard let item = player.currentItem else { return }
            let id = ObjectIdentifier(item)
            guard configuredItem != id else { return }
            configuredItem = id
            NSLog("[PlayerColdStart] AVPlayerItem observe readyToPlay")
            statusObserver?.invalidate()
            statusObserver = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
                guard let self, item.status == .readyToPlay else { return }
                let elapsed = CFAbsoluteTimeGetCurrent() - self.coldStartT0
                NSLog("[PlayerColdStart] first .readyToPlay t=%.3fs since observe", elapsed)
            }
        }

        /// Poster artwork for the title view / info panel, fetched through
        /// the shared loader so it is the cached bytes the detail screen
        /// already pulled.
        func loadArtwork(from url: URL?, into playerItem: AVPlayerItem, item: MediaItem) {
            artworkTask?.cancel()
            guard let url else { return }
            artworkTask = Task { @MainActor [weak playerItem] in
                guard let image = await ImageLoader.shared.image(from: url),
                      let data = image.jpegData(compressionQuality: 0.85),
                      !Task.isCancelled, let playerItem
                else { return }
                playerItem.externalMetadata = FinletTVPlayerHost.externalMetadata(for: item)
                    + [FinletTVPlayerHost.artworkItem(data)]
            }
        }

        /// Trickplay stills for the Chapters tab. Fetched after the titled
        /// markers are already in place, so a slow sheet never delays the
        /// list; re-applied as one group once every still is in.
        func loadChapterStills(
            _ chapters: [ChapterMarker],
            duration: Double,
            model: PlayerModel,
            into playerItem: AVPlayerItem
        ) {
            stillsTask?.cancel()
            stillsTask = Task { @MainActor [weak model, weak playerItem] in
                var stills: [Int: Data] = [:]
                for chapter in chapters {
                    guard !Task.isCancelled, let model else { return }
                    if let image = await model.scrubThumbnail(at: chapter.startSeconds),
                       let data = image.jpegData(compressionQuality: 0.8) {
                        stills[chapter.id] = data
                    }
                }
                guard !Task.isCancelled, !stills.isEmpty, let playerItem else { return }
                playerItem.navigationMarkerGroups = [
                    FinletTVPlayerHost.chapterMarkers(chapters, duration: duration, stills: stills),
                ]
            }
        }
    }
}

// MARK: - Menu routing

/// What one Menu press does in the player. The Apple TV app's rule: the
/// press closes whatever is on screen, and only a press with nothing up
/// leaves playback. AVKit answers the press itself for its info panel, its
/// transport menus and the bar while playing; this covers the presses that
/// reach the screen — a takeover panel, the bar while paused (AVKit lets
/// that one through), and nothing at all.
enum FinletTVMenuPress: Equatable {
    case closePanel
    case hideTransportBar
    case leave

    /// A visible bar hides — except the bar AVKit flashes by itself as
    /// playback starts, while still playing. AVKit reports that one as
    /// visible but passes Menu through, and the viewer did not raise it:
    /// treating it as "hide the bar" swallowed the first Menu after Play
    /// and stranded focus on the way back. Paused, any visible bar hides.
    static func resolve(
        panelUp: Bool,
        transportBarVisible: Bool,
        isPlaying: Bool,
        barIsLaunchFlash: Bool
    ) -> FinletTVMenuPress {
        if panelUp { return .closePanel }
        if transportBarVisible && (!isPlaying || !barIsLaunchFlash) { return .hideTransportBar }
        return .leave
    }
}

/// The system transport bar's visibility, fed by AVKit's
/// `willTransitionToVisibilityOfTransportBar` delegate call, and the one
/// way to hide it from code.
@MainActor
final class FinletTVTransportState: ObservableObject {
    @Published fileprivate(set) var barVisible = false {
        didSet {
            guard barVisible != oldValue else { return }
            if barVisible {
                barIsLaunchFlash = !barHasHidden
            } else {
                barHasHidden = true
                barIsLaunchFlash = false
            }
        }
    }
    /// True while the bar on screen is the one AVKit shows by itself as
    /// playback starts — up before the bar has ever hidden. Nobody put it
    /// there, so Menu treats it as nothing on screen and leaves.
    private(set) var barIsLaunchFlash = false
    private var barHasHidden = false
    private weak var controller: AVPlayerViewController?

    fileprivate func attach(_ controller: AVPlayerViewController) {
        self.controller = controller
    }

    /// AVKit has no public "hide the bar" call. Turning the controls off
    /// and straight back on is the supported route: the bar goes, playback
    /// state is untouched, and the next press brings the bar back as usual.
    func hideBar() {
        barVisible = false
        guard let controller, controller.showsPlaybackControls else { return }
        controller.showsPlaybackControls = false
        DispatchQueue.main.async { [weak controller] in
            controller?.showsPlaybackControls = true
        }
    }
}

