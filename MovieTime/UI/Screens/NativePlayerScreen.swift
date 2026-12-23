import SwiftUI
import AVKit
import UIKit

// MARK: - NativePlayerScreen
// The iPad player, for every profile: a full AVPlayerViewController with the
// system's controls — subtitle/audio track menus, AirPlay, and (for grown-ups)
// Picture in Picture and playback speed. URL resolution, resume, and progress
// reporting still run through the shared PlayerModel, so the server sees
// identical playback sessions.
//
// A kid profile gets the same system transport with kid-friendly guardrails,
// all decided by IDENTITY (`profileIsGrownUp`), never by appearance:
// - Speed menu and Picture in Picture are withheld (kids shouldn't accidentally
//   speed up a show or shrink it into a floating corner window).
// - Sleep timer (Moon) stays grown-up-only so kids aren't poking a corner icon
//   during playback.
// - Overlay chrome (Exit + any server-side track menus) auto-hides in sync with
//   playback so the video stays 100% unobstructed while watching, and reappears
//   on tap or pause.
// - Leaving mid-show pauses and asks with a two-tap confirmation scrim, and the
//   kid panels (end card, big retry cards, Up Next with thumbnail) replace the
//   plain ones.

struct NativePlayerScreen: View {
    let target: PlayerTarget

    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @StateObject private var model = PlayerModel()

    private var kidPlayer: Bool { !store.profileIsGrownUp }
    @State private var kidExitArmed = false
    @State private var kidExitToken = 0
    /// Remember if arming the Exit confirmation paused playback so "Keep watching"
    /// (or a timeout/scrim tap) resumes right where the kid left off.
    @State private var pausedForExitConfirm = false
    /// Overlay chrome visibility (Exit + server-side menus). Starts visible,
    /// auto-hides ~4 s after playback rolls, and toggles on video taps.
    @State private var chromeVisible = true
    @State private var hideToken = 0
    /// Debounced mid-stream stall HUD — holds off 750 ms so brief buffer blips
    /// never flash text over the video (matches FinletPlayer).
    @State private var showStallHUD = false

    /// An unanswered "Leave this show?" goes away on its own.
    private static let kidExitConfirmSeconds = 6.0
    /// Auto-hide delay matching AVKit's own transport fade window.
    private static let chromeAutoHideSeconds = 4.0
    /// How long a mid-stream stall lasts before showing the buffering HUD.
    private static let stallHUDDelayNanoseconds: UInt64 = 750_000_000
    /// AVKit draws its own row of buttons (full screen, PiP, AirPlay, mute)
    /// along the top edge whenever its controls are up. Ours start below it
    /// instead of on top of it — measured on the iPad simulator, a 20 pt inset
    /// put Exit and the corner buttons over those.
    private static let topClearance: CGFloat = 60

    /// A panel that takes over the screen: AVKit's own controls would sit
    /// behind it, still tappable around its edges.
    private var panelTakeover: Bool {
        model.error != nil || model.stalledOut || model.upNext != nil
            || model.bedtimeReached || (kidPlayer && model.showKidEndCard)
    }

    /// Any modal overlay (takeover panel or the kid exit confirmation) owns
    /// the screen: hide AVKit controls, our corner chrome, and the skip pill.
    private var modalOverlayActive: Bool {
        panelTakeover || kidExitArmed
    }

    /// Whether corner chrome (Exit/Close + any server track/sleep menus) shows.
    /// Always visible while paused, loading pre-roll, or under VoiceOver;
    /// auto-hides cleanly while video is playing.
    private var shouldShowChrome: Bool {
        !modalOverlayActive
            && (chromeVisible || !model.isPlaying || model.player == nil || UIAccessibility.isVoiceOverRunning)
    }

    private var showsTopTrailingCluster: Bool {
        !kidPlayer
            || !subtitleServerChoices.isEmpty
            || model.audioChoices.contains(where: { $0.streamIndex != nil })
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            NativePlayerHost(
                player: model.player,
                allowsSpeedControl: !kidPlayer,
                allowsPictureInPicture: !kidPlayer,
                showsControls: !modalOverlayActive,
                dismissFullScreen: modalOverlayActive,
                onVideoSurfaceTap: { toggleChrome() },
                onControlInteraction: { pokeChrome() }
            )
            .ignoresSafeArea()

            // Pre-roll spinner before AVPlayer exists; once AVPlayer exists,
            // AVKit handles initial loading and we only surface a debounced
            // dark pill HUD for genuine mid-playback stalls.
            if model.error == nil, !model.stalledOut {
                if model.player == nil {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.8)
                        .allowsHitTesting(false)
                } else if showStallHUD {
                    stallHUD
                        .transition(.opacity)
                }
            }

            if let message = model.error {
                errorPanel(message)
            } else if model.stalledOut {
                stallPanel
            } else if model.showKidEndCard && kidPlayer {
                kidEndCard
            } else if model.bedtimeReached {
                bedtimePanel
            }

            if let next = model.upNext {
                upNextPanel(next)
            }

            // Corner exit / close button — auto-hides with playback.
            Group {
                if kidPlayer {
                    kidExitButton
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    closeButton
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .opacity(shouldShowChrome ? 1 : 0)
            .allowsHitTesting(shouldShowChrome)
            .accessibilityHidden(!shouldShowChrome)
            .animation(.easeInOut(duration: 0.25), value: shouldShowChrome)

            // Server-driven streams (remux/transcode) expose one audio track
            // and at most one subtitle to AVPlayer, so the system menus
            // can't offer the rest — surface the server-side switches here.
            // Direct play uses the system menus for embedded tracks; the
            // captions menu still appears when external/PGS streams exist.
            // Grown-ups also get the sleep timer here; kids don't.
            if showsTopTrailingCluster {
                HStack(spacing: 12) {
                    if !kidPlayer {
                        sleepMenu
                    }
                    if !subtitleServerChoices.isEmpty {
                        subtitlesMenu
                    }
                    if model.audioChoices.contains(where: { $0.streamIndex != nil }) {
                        audioMenu
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, Self.topClearance)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .opacity(shouldShowChrome ? 1 : 0)
                .allowsHitTesting(shouldShowChrome)
                .accessibilityHidden(!shouldShowChrome)
                .animation(.easeInOut(duration: 0.25), value: shouldShowChrome)
            }

            if kidPlayer && kidExitArmed && !panelTakeover {
                kidExitConfirmation
                    .transition(.opacity)
            }

            // "Skip intro"/"Skip credits" from the Media Segments API — hidden
            // whenever a modal panel or the exit confirmation owns the screen.
            if let skipLabel = model.skipPillLabel, !modalOverlayActive {
                Button {
                    model.skipActiveSegment()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "forward.fill")
                        Text(skipLabel)
                    }
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(theme.bg)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Capsule().fill(theme.accent))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                }
                .buttonStyle(CardPressStyle())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, 24)
                .padding(.bottom, 110)
                .accessibilityIdentifier("player-skip-segment")
            }

            if let toast = model.skipToast {
                Text(toast)
                    .font(theme.body(14, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 24)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.skipPillLabel)
        .animation(.easeInOut(duration: 0.2), value: showStallHUD)
        .animation(.easeInOut(duration: 0.2), value: kidExitArmed)
        .statusBarHidden(true)
        .task {
            model.offersKidEndCard = kidPlayer
            await model.start(store: store, target: target)
            if model.isPlaying {
                scheduleAutoHide()
            }
        }
        .task(id: model.isStalled) {
            guard model.isStalled else {
                showStallHUD = false
                return
            }
            try? await Task.sleep(nanoseconds: Self.stallHUDDelayNanoseconds)
            guard !Task.isCancelled, model.isStalled else { return }
            showStallHUD = true
        }
        .onChange(of: model.isPlaying) { playing in
            if playing {
                scheduleAutoHide()
            } else {
                // Keep Exit/Close immediately reachable whenever paused.
                hideToken += 1
                chromeVisible = true
            }
        }
        .onChange(of: panelTakeover) { takeover in
            if takeover {
                kidExitToken += 1
                kidExitArmed = false
                pausedForExitConfirm = false
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.teardown()
        }
        .onChange(of: store.networkAvailable) { online in
            // Network came back while parked on the stall/error panel —
            // recover without demanding a tap.
            if online { model.networkBecameReachable() }
        }
    }

    // MARK: Chrome auto-hide

    private func toggleChrome() {
        guard !modalOverlayActive else { return }
        if !model.isPlaying {
            chromeVisible = true
            return
        }
        if chromeVisible {
            hideToken += 1
            chromeVisible = false
        } else {
            pokeChrome()
        }
    }

    private func pokeChrome() {
        chromeVisible = true
        scheduleAutoHide()
    }

    private func suspendAutoHide() {
        chromeVisible = true
        hideToken += 1
    }

    private func scheduleAutoHide() {
        hideToken += 1
        let token = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.chromeAutoHideSeconds) {
            guard token == hideToken,
                  model.isPlaying,
                  !modalOverlayActive,
                  !UIAccessibility.isVoiceOverRunning
            else { return }
            chromeVisible = false
        }
    }

    // MARK: Buffering & stall panels

    private var stallHUD: some View {
        VStack(spacing: 14) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.5)
            Text(PlayerModel.bufferingMessage)
                .font(theme.display(20, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.black.opacity(0.75))
        )
        .allowsHitTesting(false)
    }

    /// After three manual retries a kid is sent to a grown-up instead.
    private var kidNeedsGrownUp: Bool { kidPlayer && model.failedManualRetries >= 3 }

    /// Long stall: big "Try again" plus the way back; a kid gets bigger
    /// buttons, and "Get a grown-up" once retrying has stopped helping.
    private var stallPanel: some View {
        VStack(spacing: 20) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: kidPlayer ? 80 : 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(kidNeedsGrownUp ? theme.copy.kidGrownUpHelp : PlayerModel.stallMessage)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            HStack(spacing: 18) {
                if kidNeedsGrownUp {
                    Text(theme.copy.kidGetGrownUp)
                        .font(theme.display(24, weight: .bold))
                        .foregroundColor(theme.accent)
                } else {
                    PillButton(label: theme.copy.tryAgain, icon: "arrow.clockwise", style: .primary) {
                        model.retry()
                    }
                    .frame(minHeight: kidPlayer ? 60 : 0)
                    .accessibilityIdentifier("player-retry")
                }
                PillButton(
                    label: kidPlayer ? theme.copy.kidBackToShows : theme.copy.goBack,
                    icon: "chevron.left", style: .secondary
                ) {
                    model.finishAndClose()
                }
                .frame(minHeight: kidPlayer ? 60 : 0)
                .accessibilityIdentifier("player-stall-back")
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
    }

    // MARK: Kid pieces

    private var titleText: String {
        target.item.seriesName ?? target.item.name
    }

    private func speak(_ text: String) {
        guard store.readAloudActive, !UIAccessibility.isVoiceOverRunning else { return }
        ReadAloud.shared.speak(text)
    }

    /// The kid's way out. Same top-leading corner as a grown-up's X, but a
    /// 64 pt "Exit" a non-reader has learned; while the show is playing the
    /// first tap pauses and asks.
    private var kidExitButton: some View {
        Button {
            if model.isPlaying { armKidExit() } else { model.finishAndClose() }
        } label: {
            Label(theme.copy.kidExit, systemImage: "xmark")
                .font(theme.body(20, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 20)
                .frame(minWidth: 100, minHeight: 64)
                .background(Capsule().fill(Color.black.opacity(0.8)))
        }
        .buttonStyle(CardPressStyle())
        .padding(.horizontal, 20)
        .padding(.top, Self.topClearance)
        .accessibilityIdentifier("player-close")
    }

    /// First Exit tap while playing: pause so the show waits, ask (aloud too,
    /// for a non-reader), and resume if nobody answers.
    private func armKidExit() {
        if model.isPlaying {
            pausedForExitConfirm = true
            model.togglePlayPause()
        } else {
            pausedForExitConfirm = false
        }
        kidExitArmed = true
        kidExitToken += 1
        let token = kidExitToken
        speak(theme.copy.kidExitQuestion)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.kidExitConfirmSeconds) {
            guard token == kidExitToken else { return }
            dismissKidExit(resume: true)
        }
    }

    private func dismissKidExit(resume: Bool) {
        kidExitToken += 1
        kidExitArmed = false
        let shouldResume = resume && pausedForExitConfirm
        pausedForExitConfirm = false
        if shouldResume && !model.isPlaying {
            model.togglePlayPause()
            scheduleAutoHide()
        }
    }

    private var kidExitConfirmation: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture { dismissKidExit(resume: true) }

            VStack(spacing: 22) {
                Text(theme.copy.kidExitQuestion)
                    .font(theme.display(28, weight: .bold))
                    .foregroundColor(.white)
                HStack(spacing: 20) {
                    // Staying is the bright, easy choice; leaving is the quiet one.
                    kidChoiceButton(theme.copy.kidKeepWatching, icon: "play.fill", primary: true) {
                        dismissKidExit(resume: true)
                    }
                    .accessibilityIdentifier("player-keep-watching")
                    kidChoiceButton(theme.copy.kidExit, icon: "house.fill", primary: false) {
                        kidExitToken += 1
                        kidExitArmed = false
                        pausedForExitConfirm = false
                        model.finishAndClose()
                    }
                    .accessibilityIdentifier("player-confirm-exit")
                }
            }
            .padding(36)
            .background(RoundedRectangle(cornerRadius: 28).fill(Color.black.opacity(0.92)))
            .frame(maxWidth: 550)
        }
    }

    /// Exit-question choice: always >= 64 pt tall, whatever the theme's look.
    private func kidChoiceButton(
        _ label: String, icon: String, primary: Bool, action: @escaping () -> Void
    ) -> some View {
        Button {
            ReadAloud.shared.speak(label)
            action()
        } label: {
            Label(label, systemImage: icon)
                .font(theme.display(22, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(primary ? theme.bg : .white)
                .padding(.horizontal, 28)
                .frame(minHeight: 64)
                .background(Capsule().fill(primary ? theme.accent : Color.white.opacity(0.18)))
                .overlay(Capsule().strokeBorder(primary ? Color.clear : Color.white.opacity(0.5), lineWidth: 2))
        }
        .buttonStyle(CardPressStyle())
    }

    /// "The end!" after a natural finish with no Up Next.
    private var kidEndCard: some View {
        VStack(spacing: 18) {
            ItemImageView(
                remoteURL: store.imageURL(for: target.item, maxWidth: 320),
                localURL: store.localImageURL(for: target.item),
                seedText: target.item.seriesName ?? target.item.name,
                aspect: 2.0 / 3.0,
                blurHash: target.item.primaryBlurHash
            )
            .frame(width: 150, height: 225)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityHidden(true)
            Text(theme.copy.kidFinished)
                .font(theme.display(30, weight: .bold))
                .foregroundColor(.white)
            Text(titleText)
                .font(theme.body(20, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(2)
            HStack(spacing: 20) {
                PillButton(label: theme.copy.kidReplay, icon: "arrow.counterclockwise", style: .primary) {
                    model.replayFinishedItem()
                }
                .frame(minHeight: 60)
                .accessibilityIdentifier("player-end-replay")
                PillButton(label: theme.copy.kidBackToShows, icon: "chevron.left", style: .secondary) {
                    model.finishAndClose()
                }
                .frame(minHeight: 60)
                .accessibilityIdentifier("player-end-back")
            }
        }
        .padding(28)
        .background(RoundedRectangle(cornerRadius: 28).fill(Color.black.opacity(0.8)))
        .frame(maxWidth: 560)
        .padding(20)
        .onAppear {
            speak("\(theme.copy.kidFinished) \(titleText)")
        }
    }

    /// Sleep timer fired: gentle wind-down. "OK" dismisses WITHOUT resuming
    /// — an explicit play press is the only way back into the show.
    private var bedtimePanel: some View {
        VStack(spacing: 20) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(theme.copy.bedtimeTitle)
                .font(theme.display(28, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            Text(model.bedtimeAtEpisodeEnd
                ? theme.copy.bedtimeEpisodeOverMessage
                : theme.copy.bedtimeMessage)
                .font(theme.body(17, weight: .bold))
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)
            PillButton(label: theme.copy.ok, icon: "checkmark", style: .primary) {
                model.dismissBedtime()
            }
            .frame(minHeight: kidPlayer ? 60 : 0)
            .accessibilityIdentifier("player-bedtime-ok")
        }
        .padding(40)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.black.opacity(0.6))
        )
        .frame(maxWidth: 560)
        .padding(20)
    }

    /// Sleep timer ("after this episode" / 30 / 60 minutes) — grown-up profiles only.
    private var sleepMenu: some View {
        Menu {
            ForEach(Array(SleepTimer.menuOptions.enumerated()), id: \.offset) { _, option in
                Button {
                    pokeChrome()
                    model.setSleepTimer(option)
                } label: {
                    if model.sleepTimerOption == option {
                        Label(theme.copy.sleepTimerOptionLabel(option), systemImage: "checkmark")
                    } else {
                        Text(theme.copy.sleepTimerOptionLabel(option))
                    }
                }
            }
        } label: {
            Image(systemName: SleepTimer.isActive(model.sleepTimerMode) ? "moon.fill" : "moon")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(SleepTimer.isActive(model.sleepTimerMode) ? theme.accent : .white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.black.opacity(0.45)))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel(theme.copy.sleepTimerTitle)
        .accessibilityIdentifier("player-sleep")
    }

    private var closeButton: some View {
        Button {
            model.finishAndClose()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.black.opacity(0.45)))
        }
        .buttonStyle(CardPressStyle())
        .padding(.horizontal, 20)
        .padding(.top, Self.topClearance)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("player-close")
    }

    private var audioMenu: some View {
        Menu {
            ForEach(model.audioChoices) { choice in
                Button {
                    pokeChrome()
                    model.selectAudio(choice)
                } label: {
                    if model.selectedAudioID == choice.id {
                        Label(choice.display, systemImage: "checkmark")
                    } else {
                        Text(choice.display)
                    }
                }
            }
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.black.opacity(0.45)))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel("Audio language")
        .accessibilityIdentifier("player-audio")
    }

    /// Server-side subtitle choices only — the system player's own captions
    /// menu covers tracks AVPlayer can switch natively.
    private var subtitleServerChoices: [PlayerModel.SubtitleChoice] {
        model.subtitleChoices.filter { $0.streamIndex != nil }
    }

    private var subtitlesMenu: some View {
        Menu {
            ForEach([PlayerModel.SubtitleChoice.off] + subtitleServerChoices) { choice in
                Button {
                    pokeChrome()
                    model.selectSubtitle(choice)
                } label: {
                    if model.selectedSubtitleID == choice.id {
                        Label(choice.display, systemImage: "checkmark")
                    } else {
                        Text(choice.display)
                    }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color.black.opacity(0.45)))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel("Subtitles")
        .accessibilityIdentifier("player-subtitles")
    }

    private func upNextPanel(_ next: MediaItem) -> some View {
        VStack(spacing: 16) {
            if kidPlayer {
                ItemImageView(
                    remoteURL: store.imageURL(for: next, maxWidth: 320),
                    localURL: store.localImageURL(for: next),
                    seedText: next.seriesName ?? next.name,
                    aspect: 16.0 / 9.0,
                    blurHash: next.primaryBlurHash
                )
                .frame(width: 260, height: 146)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
                if let seriesName = next.seriesName {
                    Text(seriesName)
                        .font(theme.body(19, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            Text(kidPlayer ? theme.copy.kidNextEpisode : "Up next")
                .font(theme.body(14, weight: .bold))
                .foregroundColor(.white.opacity(0.7))
                .textCase(.uppercase)
            Text(next.indexNumber.map { "Ep \($0): \(next.name)" } ?? next.name)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text("Starting in \(max(1, model.upNextSecondsLeft))…")
                .font(theme.body(15, weight: .bold))
                .monospacedDigit()
                .foregroundColor(theme.accent)
            HStack(spacing: 14) {
                PillButton(label: theme.copy.upNextPlayNow, icon: "play.fill", style: .primary) {
                    model.playUpNextNow()
                }
                .frame(minHeight: kidPlayer ? 60 : 0)
                .accessibilityIdentifier("player-upnext-play")
                PillButton(
                    label: model.upNextReturnsToCredits
                        ? theme.copy.upNextWatchCredits
                        : theme.copy.upNextDone,
                    icon: "xmark",
                    style: .secondary
                ) {
                    model.cancelUpNext()
                }
                .frame(minHeight: kidPlayer ? 60 : 0)
                .accessibilityIdentifier("player-upnext-cancel")
            }
        }
        .padding(32)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.black.opacity(0.6))
        )
        .frame(maxWidth: 560)
        .padding(20)
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: kidPlayer ? 80 : 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(kidNeedsGrownUp ? theme.copy.kidGrownUpHelp : message)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            HStack(spacing: 18) {
                if model.canRetryFromError && !kidNeedsGrownUp {
                    PillButton(label: theme.copy.tryAgain, icon: "arrow.clockwise", style: .primary) {
                        model.retryFromError()
                    }
                    .frame(minHeight: kidPlayer ? 60 : 0)
                    .accessibilityIdentifier("player-error-retry")
                } else if kidNeedsGrownUp {
                    Text(theme.copy.kidGetGrownUp)
                        .font(theme.display(24, weight: .bold))
                        .foregroundColor(theme.accent)
                }
                PillButton(
                    label: kidPlayer ? theme.copy.kidBackToShows : theme.copy.goBack,
                    icon: "chevron.left",
                    style: model.canRetryFromError && !kidNeedsGrownUp ? .secondary : .primary
                ) {
                    model.finishAndClose()
                }
                .frame(minHeight: kidPlayer ? 60 : 0)
                .accessibilityIdentifier("player-error-back")
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
    }
}

// MARK: - AVPlayerViewController host

private struct NativePlayerHost: UIViewControllerRepresentable {
    var player: AVPlayer?
    /// An empty `speeds` list removes the speed row from the system menu
    /// (iOS 16+). Withheld by identity, see the file header.
    var allowsSpeedControl: Bool
    /// Disabled for kid profiles so small hands can't shrink the show into a
    /// floating PiP window.
    var allowsPictureInPicture: Bool
    /// False while one of our panels covers the video.
    var showsControls: Bool
    /// True while a takeover panel or exit confirmation needs to be visible;
    /// dismisses AVKit's secondary fullscreen modal if the user tapped expand.
    var dismissFullScreen: Bool
    /// Video surface tap — toggles our corner chrome in sync with AVKit.
    var onVideoSurfaceTap: () -> Void
    /// Tap on an AVKit control — resets our chrome auto-hide timer.
    var onControlInteraction: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onVideoSurfaceTap: onVideoSurfaceTap,
            onControlInteraction: onControlInteraction
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.updatesNowPlayingInfoCenter = true
        controller.delegate = context.coordinator

        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        controller.view.addGestureRecognizer(tap)

        apply(to: controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.onVideoSurfaceTap = onVideoSurfaceTap
        context.coordinator.onControlInteraction = onControlInteraction
        if controller.player !== player {
            controller.player = player
        }
        apply(to: controller)
        if dismissFullScreen, context.coordinator.isInAVKitFullScreen {
            controller.dismiss(animated: true)
        }
    }

    private func apply(to controller: AVPlayerViewController) {
        controller.allowsPictureInPicturePlayback = allowsPictureInPicture
        controller.canStartPictureInPictureAutomaticallyFromInline = allowsPictureInPicture
        controller.speeds = allowsSpeedControl ? AVPlaybackSpeed.systemDefaultSpeeds : []
        controller.showsPlaybackControls = showsControls
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, AVPlayerViewControllerDelegate {
        var onVideoSurfaceTap: () -> Void
        var onControlInteraction: () -> Void
        var isInAVKitFullScreen = false

        init(onVideoSurfaceTap: @escaping () -> Void, onControlInteraction: @escaping () -> Void) {
            self.onVideoSurfaceTap = onVideoSurfaceTap
            self.onControlInteraction = onControlInteraction
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let root = gesture.view else { return }
            let hit = root.hitTest(gesture.location(in: root), with: nil)
            if Self.isInsideControl(hit) {
                onControlInteraction()
            } else {
                onVideoSurfaceTap()
            }
        }

        private static func isInsideControl(_ view: UIView?) -> Bool {
            var cursor = view
            while let current = cursor {
                if current is UIControl { return true }
                cursor = current.superview
            }
            return false
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            isInAVKitFullScreen = true
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                if !context.isCancelled {
                    self?.isInAVKitFullScreen = false
                }
            }
        }
    }
}
