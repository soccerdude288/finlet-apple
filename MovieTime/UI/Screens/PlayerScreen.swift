import SwiftUI
import AVFoundation
import AVKit
import Combine
import UIKit

// The playback engine (PlayerModel) and the AVPlayerLayer host
// (PlayerVideoSurface) live in UI/Player/PlayerModel.swift, shared with the
// tvOS player. This file is the iOS control surface only.

// MARK: - PlayerScreen

struct PlayerScreen: View {
    let target: PlayerTarget

    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @StateObject private var model = PlayerModel()
    @StateObject private var pip = PiPCoordinator()
    @ObservedObject private var cast = AppComposition.cast

    /// Phone layout: 38 close
    /// circle, 76 play, 52 skips, 5px scrubber track. The iPad keeps its
    /// original (larger) metrics.
    private let phone = DeviceIdiom.current == .phone

    /// Controls visibility + auto-hide after 3.2s of inactivity.
    @State private var controlsVisible = true
    @State private var hideToken = 0
    @State private var kidExitArmed = false
    @State private var kidExitToken = 0
    private var kidPlayer: Bool { !store.profileIsGrownUp }
    /// A panel that replaces the playing controls — any armed exit
    /// question is stale once one appears.
    private var kidPanelTakeover: Bool {
        model.error != nil || model.stalledOut || model.showKidEndCard
            || model.upNext != nil || model.bedtimeReached
    }
    /// An unanswered "Leave this show?" goes away on its own.
    private static let kidExitConfirmSeconds = 6.0
    /// Non-nil while the user drags the scrubber (display value).
    @State private var dragTime: Double?
    /// Fine-scrub rate for the current drag (1 / 0.5 / 0.25) — dragging the
    /// finger below the track slows the scrub for frame-accurate seeking.
    @State private var scrubRate: Double = 1
    /// Last drag x, for relative (rate-scaled) movement while fine-scrubbing.
    @State private var lastDragX: CGFloat?
    /// Once a drag dips into fine territory it stays RELATIVE for its
    /// remainder — returning above the 40pt line restores full speed but
    /// never the absolute finger mapping (no thumb teleport).
    @State private var fineScrubLatched = false
    /// Trickplay preview for the scrub position (nil hides the bubble).
    @State private var scrubThumb: UIImage?
    @State private var thumbFetchInFlight = false
    @State private var pendingThumbTime: Double?

    init(target: PlayerTarget) {
        self.target = target
    }

    private var displayTime: Double { dragTime ?? model.currentTime }

    private var titleText: String {
        target.item.seriesName ?? target.item.name
    }

    private var subtitleText: String? {
        guard target.item.seriesId != nil else { return nil }
        if let index = target.item.indexNumber {
            return "Ep \(index): \(target.item.name)"
        }
        return target.item.name
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerVideoSurface(player: model.player, onPlayerLayer: { layer in
                pip.attach(layer)
            })
            .ignoresSafeArea()

            // Tap anywhere (under the controls) toggles control visibility.
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    if controlsVisible {
                        setControls(visible: false)
                    } else {
                        poke()
                    }
                }
                // VoiceOver can't find an invisible tap target — expose it as
                // a button, but only while the controls are actually hidden.
                .accessibilityElement()
                .accessibilityLabel("Show controls")
                .accessibilityAddTraits(.isButton)
                .accessibilityHidden(controlsVisible)

            if (model.isLoading || model.isStalled), model.error == nil, !model.stalledOut {
                VStack(spacing: 22) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.8)
                    if model.isStalled {
                        Text(PlayerModel.bufferingMessage)
                            .font(theme.display(22, weight: .semibold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                    }
                }
            }

            if let message = model.error {
                errorPanel(message)
            } else if model.stalledOut {
                stallPanel
            } else if model.showKidEndCard && kidPlayer {
                kidEndCard
            } else if let next = model.upNext {
                upNextPanel(next)
            } else if model.bedtimeReached {
                bedtimePanel
            } else {
                controlsOverlay
                    .opacity(controlsVisible ? 1 : 0)
                    .allowsHitTesting(controlsVisible)

                if kidPlayer {
                    kidPersistentControls
                }

                if kidExitArmed {
                    kidExitConfirmation
                }

                // "Skip intro"/"Skip credits" pill — visible even while the
                // controls are hidden, so a kid can always skip.
                if let skipLabel = model.skipPillLabel {
                    skipPill(skipLabel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, phone ? 18 : Metrics.contentPadding)
                        .padding(.bottom, phone ? 74 : 110)
                        .transition(.opacity)
                }
            }

            if let toast = model.skipToast {
                Text(toast)
                    .font(theme.body(phone ? 13 : 16, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.65)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, phone ? 16 : 30)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.skipPillLabel)
        .animation(.easeInOut(duration: 0.2), value: model.skipToast)
        .statusBarHidden(true)
        .task {
            model.enableNowPlaying()
            model.offersKidEndCard = kidPlayer
            await model.start(store: store, target: target)
            poke()
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.teardown()
        }
        .onChange(of: model.error) { message in
            guard let message else { return }
            setControls(visible: true)
            speak(message)
        }
        .onChange(of: model.isStalled) { _ in
            // Stall starts: surface the controls (the hide timer refuses to
            // fire while stalled). Stall ends: restart the auto-hide timer.
            poke()
        }
        .onChange(of: model.isPlaying) { playing in
            // External resume (Control Center, headphones, PiP) bypasses the
            // on-screen button — re-arm auto-hide so controls don't stay up.
            if playing { poke() }
        }
        .onChange(of: model.stalledOut) { out in
            guard out else { return }
            setControls(visible: true)
            speak(PlayerModel.stallSpokenMessage)
        }
        .onChange(of: kidPanelTakeover) { takeover in
            if takeover { kidExitArmed = false }
        }
        .onChange(of: model.bedtimeReached) { reached in
            guard reached else { return }
            setControls(visible: true)
            speak(theme.copy.bedtimeTitle)
        }
        .onChange(of: store.networkAvailable) { online in
            if online { model.networkBecameReachable() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)
        ) { _ in
            if UIAccessibility.isVoiceOverRunning {
                setControls(visible: true)
            }
        }
    }

    // MARK: Controls overlay

    private var controlsOverlay: some View {
        ZStack {
            // Top + bottom scrims so controls read over bright video.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.55), location: 0),
                    .init(color: .clear, location: 0.25),
                    .init(color: .clear, location: 0.55),
                    .init(color: .black.opacity(0.65), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }

            transport
        }
        .animation(.easeInOut(duration: 0.25), value: controlsVisible)
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: phone ? 11 : 18) {
            if !kidPlayer { Button {
                model.finishAndClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: phone ? 16 : 22, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                    .background(Circle().fill(theme.glass))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel("Close")
            .accessibilityIdentifier("player-close")
            } else {
                // Room for the always-on kid Exit capsule drawn above.
                kidExitLabel.hidden()
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(theme.display(phone ? 15 : 26, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if let subtitleText {
                    Text(subtitleText)
                        .font(theme.body(phone ? 12 : 17, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }

            Spacer()

            // Identity-gated: speed is a grown-up-PROFILE control;
            // the cosmetic "Grown-up look" grants nothing.
            if store.profileIsGrownUp {
                speedMenu
            }
            // Sleep timer: NOT gated — a self-limiting bedtime tool for
            // every profile.
            sleepMenu
            if model.audioChoices.count > 1 {
                audioMenu
            }
            if !model.subtitleChoices.isEmpty {
                subtitlesMenu
            }
            if !model.chapters.isEmpty {
                chaptersMenu
            }
            if cast.devicesAvailable {
                CastBarButton(
                    cast: cast,
                    diameter: phone ? 38 : 56,
                    iconSize: phone ? 16 : 22
                ) { poke() }
            }
            if pip.isPossible {
                pipButton
            }
            airPlayButton
        }
        .padding(.horizontal, phone ? 14 : 34)
        .padding(.top, phone ? 10 : 26)
    }

    /// Picture in Picture — shown only when the controller reports it
    /// possible (device support + attached layer + ready item).
    private var pipButton: some View {
        Button {
            poke()
            pip.toggle()
        } label: {
            Image(systemName: pip.isActive
                ? "pip.exit"
                : "pip.enter")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(.white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(theme.glass))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(pip.isActive ? theme.copy.pipStop : theme.copy.pipStart)
        .accessibilityIdentifier("player-pip")
    }

    /// System AirPlay route picker, dressed as one of our circle buttons.
    /// (The iPad grown-up NativePlayerScreen doesn't need this —
    /// AVPlayerViewController has AirPlay built in.)
    private var airPlayButton: some View {
        RoutePickerButton(activeTint: theme.accent)
            .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
            .background(Circle().fill(theme.glass))
            .accessibilityLabel("AirPlay")
            .accessibilityIdentifier("player-airplay")
            .simultaneousGesture(TapGesture().onEnded { poke() })
    }

    /// "Skip intro"/"Skip credits" — kid-styled accent pill.
    private func skipPill(_ label: String) -> some View {
        Button {
            poke()
            model.skipActiveSegment()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "forward.fill")
                Text(label)
            }
            .font(theme.body(phone ? 14 : 17, weight: .bold))
            .foregroundColor(theme.bg)
            .padding(.horizontal, phone ? 16 : 22)
            .padding(.vertical, phone ? 10 : 13)
            .background(Capsule().fill(theme.accent))
            .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("player-skip-segment")
    }

    /// Chapter jump list — only shown when the item actually has chapters.
    /// The chapter the playhead is inside gets a checkmark.
    private var chaptersMenu: some View {
        Menu {
            let current = Chapters.current(at: model.currentTime, in: model.chapters)
            ForEach(model.chapters) { chapter in
                Button {
                    poke()
                    model.jumpToChapter(chapter)
                } label: {
                    if current?.id == chapter.id {
                        Label(
                            "\(chapter.name)  ·  \(TimeText.compact(chapter.startSeconds))",
                            systemImage: "checkmark"
                        )
                    } else {
                        Text("\(chapter.name)  ·  \(TimeText.compact(chapter.startSeconds))")
                    }
                }
            }
        } label: {
            Image(systemName: "list.bullet")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(.white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(theme.glass))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel("Chapters")
        .accessibilityIdentifier("player-chapters")
    }

    /// Playback-speed picker (0.75–2×) — grown-up mode only; the chosen
    /// speed persists on the profile and applies across pause/resume,
    /// retries, and the next session.
    private var speedMenu: some View {
        Menu {
            ForEach(PlaybackSpeed.allCases, id: \.rawValue) { speed in
                Button {
                    poke()
                    model.setPlaybackRate(speed.rawValue)
                } label: {
                    if store.playbackRate == speed.rawValue {
                        Label(speed.displayName, systemImage: "checkmark")
                    } else {
                        Text(speed.displayName)
                    }
                }
            }
        } label: {
            Image(systemName: "speedometer")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(store.playbackRate == 1 ? .white : theme.accent)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(theme.glass))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel(theme.copy.playbackSpeed)
        .accessibilityIdentifier("player-speed")
    }

    /// Sleep timer ("after this episode" / 30 / 60 minutes). Setting it is
    /// deliberately un-gated; the moon tints accent while a timer is armed.
    private var sleepMenu: some View {
        Menu {
            ForEach(Array(SleepTimer.menuOptions.enumerated()), id: \.offset) { _, option in
                Button {
                    poke()
                    model.setSleepTimer(option)
                } label: {
                    if sleepOptionIsActive(option) {
                        Label(theme.copy.sleepTimerOptionLabel(option), systemImage: "checkmark")
                    } else {
                        Text(theme.copy.sleepTimerOptionLabel(option))
                    }
                }
            }
        } label: {
            Image(systemName: SleepTimer.isActive(model.sleepTimerMode) ? "moon.fill" : "moon")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(SleepTimer.isActive(model.sleepTimerMode) ? theme.accent : .white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(theme.glass))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel(theme.copy.sleepTimerTitle)
        .accessibilityIdentifier("player-sleep")
    }

    /// Which menu row carries the checkmark for the current timer.
    private func sleepOptionIsActive(_ option: SleepTimer.Option) -> Bool {
        model.sleepTimerOption == option
    }

    /// Language/audio-track picker — only shown when the video actually has
    /// more than one audio track.
    private var audioMenu: some View {
        Menu {
            ForEach(model.audioChoices) { choice in
                Button {
                    poke()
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
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(.white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(theme.glass))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel("Audio language")
        .accessibilityIdentifier("player-audio")
    }

    /// Simple captions picker — only shown when the video actually has
    /// subtitle tracks.
    private var subtitlesMenu: some View {
        Menu {
            ForEach(model.subtitleChoices) { choice in
                Button {
                    poke()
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
            Image(systemName: model.selectedSubtitleID == PlayerModel.SubtitleChoice.off.id
                ? "captions.bubble"
                : "captions.bubble.fill")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(.white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(theme.glass))
        }
        .simultaneousGesture(TapGesture().onEnded { suspendAutoHide() })
        .accessibilityLabel("Subtitles")
        .accessibilityIdentifier("player-subtitles")
    }

    /// Transport glyphs + their circles follow Dynamic Type,
    /// capped at 1.4× so the transport row still fits a phone in landscape.
    @ScaledMetric(relativeTo: .body) private var transportScale: CGFloat = 1

    private var transport: some View {
        let scale = min(transportScale, 1.4)
        return HStack(spacing: phone ? 34 : 50) {
            skipButton(label: "Back 10 seconds", icon: "gobackward.10", delta: -10)

            if !kidPlayer { Button {
                poke()
                model.togglePlayPause()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: (phone ? 30 : 36) * scale, weight: .bold))
                    .foregroundColor(theme.bg)
                    .frame(width: (phone ? 76 : 84) * scale, height: (phone ? 76 : 84) * scale)
                    .background(Circle().fill(theme.accent))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("player-playpause")
            } else {
                Spacer().frame(width: phone ? 76 : 84)
            }

            skipButton(label: "Forward 10 seconds", icon: "goforward.10", delta: 10)
        }
    }

    private func skipButton(label: String, icon: String, delta: Double) -> some View {
        let scale = min(transportScale, 1.4)
        return Button {
            poke()
            model.skip(by: delta)
        } label: {
            Image(systemName: icon)
                .font(.system(size: (phone ? 22 : 30) * scale, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: (phone ? 52 : 72) * scale, height: (phone ? 52 : 72) * scale)
                .background(Circle().fill(theme.glass))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(label)
    }

    private var bottomBar: some View {
        HStack(spacing: phone ? 10 : 18) {
            Text(Self.formatTime(displayTime))
                .font(theme.display(phone ? 11.5 : 17, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(.white)
                .frame(width: phone ? 40 : 64, alignment: .leading)

            scrubber

            Text("−" + Self.formatTime(max(0, model.duration - displayTime)))
                .font(theme.display(phone ? 11.5 : 17, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.7))
                .frame(width: phone ? 44 : 64, alignment: .trailing)
        }
        .padding(.horizontal, phone ? 18 : Metrics.contentPadding)
        .padding(.bottom, phone ? 30 : 38)
    }

    private var scrubber: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let trackHeight: CGFloat = phone ? 5 : 14
            let knob: CGFloat = phone ? 18 : 26
            let fraction = model.duration > 0
                ? min(1, max(0, displayTime / model.duration))
                : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.2))
                    .frame(height: trackHeight)
                Capsule()
                    .fill(theme.accent)
                    .frame(width: max(trackHeight, width * fraction), height: trackHeight)
                // Chapter ticks: dark notches (visible over the accent fill
                // and the dim track alike), centered on each boundary.
                let tickWidth: CGFloat = phone ? 2 : 3.5
                ForEach(Chapters.tickMarkers(model.chapters, duration: model.duration)) { chapter in
                    let center = width * (chapter.startSeconds / model.duration)
                    RoundedRectangle(cornerRadius: tickWidth / 2, style: .continuous)
                        .fill(Color.black.opacity(0.4))
                        .frame(width: tickWidth, height: trackHeight)
                        .offset(x: max(0, min(width - tickWidth, center - tickWidth / 2)))
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                    .offset(x: width * fraction - knob / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard model.duration > 0 else { return }
                        poke()
                        model.isScrubbing = true
                        // Vertical-offset fine scrub: >40pt below the track
                        // halves the rate, >80pt quarters it. Entering fine
                        // mode LATCHES the drag into relative movement for
                        // its remainder — back above the line means full
                        // SPEED (delta × 1.0), never a jump to the absolute
                        // finger position. Chapter-tick snapping applies
                        // only to drags that never went fine (a snap would
                        // undo a carefully fine-tuned position).
                        let sample = ScrubMath.fineScrubSample(
                            verticalOffset: Double(value.translation.height),
                            alreadyLatched: fineScrubLatched
                        )
                        fineScrubLatched = sample.latched
                        let rate = sample.rate
                        let proposed: Double
                        if sample.latched, let lastX = lastDragX, let current = dragTime {
                            proposed = current
                                + Double(value.location.x - lastX) / Double(max(1, width))
                                * model.duration * rate
                        } else {
                            let fraction = min(1, max(0, value.location.x / max(1, width)))
                            proposed = Double(fraction) * model.duration
                        }
                        lastDragX = value.location.x
                        scrubRate = rate
                        let clamped = min(model.duration, max(0, proposed))
                        let time = sample.latched
                            ? clamped
                            : ScrubMath.snappedSeconds(
                                proposed: clamped,
                                duration: model.duration,
                                trackWidth: Double(width),
                                chapters: model.chapters
                            )
                        dragTime = time
                        requestScrubThumb(at: time)
                    }
                    .onEnded { _ in
                        if let time = dragTime {
                            model.seek(to: time)
                        }
                        model.isScrubbing = false
                        dragTime = nil
                        lastDragX = nil
                        scrubRate = 1
                        fineScrubLatched = false
                        scrubThumb = nil
                        pendingThumbTime = nil
                        poke()
                    }
            )
            // Trickplay preview bubble above the scrub position.
            .overlay(alignment: .topLeading) {
                if let thumb = scrubThumb, dragTime != nil {
                    let thumbWidth: CGFloat = phone ? 124 : 200
                    let x = min(max(0, width * fraction - thumbWidth / 2), max(0, width - thumbWidth))
                    Image(uiImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: thumbWidth)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.8), lineWidth: 2)
                        )
                        .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                        .offset(x: x, y: phone ? -86 : -136)
                        .allowsHitTesting(false)
                }
            }
            // Live fine-scrub hint ("Half speed" / "Quarter speed").
            .overlay(alignment: .top) {
                if dragTime != nil, scrubRate < 1 {
                    Text(scrubRate == 0.25
                        ? theme.copy.scrubQuarterSpeed
                        : theme.copy.scrubHalfSpeed)
                        .font(theme.body(phone ? 12 : 14, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.65)))
                        .offset(y: phone ? -36 : -52)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 44)
        // The drag-gesture scrubber is invisible to VoiceOver — expose it as
        // an adjustable element that seeks in 10-second steps.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(accessibleProgressValue)
        .accessibilityAdjustableAction { direction in
            poke()
            switch direction {
            case .increment: model.skip(by: 10)
            case .decrement: model.skip(by: -10)
            @unknown default: break
            }
        }
    }

    /// Latest-wins trickplay fetch: at most one request in flight; when one
    /// finishes, the newest pending position is fetched next. Sheets cache in
    /// the model, so steady-state scrubbing is pure crop work.
    private func requestScrubThumb(at time: Double) {
        guard model.trickplay != nil else { return }
        pendingThumbTime = time
        guard !thumbFetchInFlight else { return }
        thumbFetchInFlight = true
        Task { @MainActor in
            while let next = pendingThumbTime, dragTime != nil {
                pendingThumbTime = nil
                let image = await model.scrubThumbnail(at: next)
                if dragTime != nil, let image {
                    scrubThumb = image
                }
            }
            thumbFetchInFlight = false
        }
    }

    private var accessibleProgressValue: String {
        let elapsed = Self.spokenTime(displayTime)
        guard model.duration > 0 else { return elapsed }
        return "\(elapsed) of \(Self.spokenTime(model.duration))"
    }

    /// Only the two buttons take touches: the full-screen layer that places
    /// them is inert, so a tap anywhere else still reaches the video's
    /// show-controls catcher underneath.
    private var kidPersistentControls: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                Button {
                    if model.isPlaying { armKidExit() }
                    else { model.finishAndClose() }
                } label: {
                    kidExitLabel
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("player-close")
                .padding(.leading, phone ? 14 : 34)
                .padding(.top, phone ? 10 : 26)
            }
            .overlay {
                Button {
                    poke()
                    model.togglePlayPause()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(theme.bg)
                        .frame(width: 84, height: 84)
                        .background(Circle().fill(theme.accent))
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("player-playpause")
                // Always there to press while paused, loading or stalled;
                // while the video is simply playing it fades with the other
                // controls (8 s) instead of sitting over the picture. A tap
                // on the picture brings it back.
                .opacity(kidPlayPauseVisible ? 1 : 0)
                .allowsHitTesting(kidPlayPauseVisible)
                .accessibilityHidden(!kidPlayPauseVisible && !UIAccessibility.isVoiceOverRunning)
                .animation(.easeInOut(duration: 0.25), value: kidPlayPauseVisible)
            }
    }

    private var kidPlayPauseVisible: Bool {
        controlsVisible || !model.isPlaying || model.isLoading || model.isStalled
    }

    private var kidExitLabel: some View {
        Label(theme.copy.kidExit, systemImage: "xmark")
            .font(theme.body(20, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 20)
            .frame(minWidth: 100, minHeight: 64)
            .background(Capsule().fill(Color.black.opacity(0.8)))
    }

    /// First Exit tap while playing: ask (aloud too, for a non-reader),
    /// and drop the question if nobody answers.
    private func armKidExit() {
        kidExitArmed = true
        kidExitToken += 1
        let token = kidExitToken
        speak(theme.copy.kidExitQuestion)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.kidExitConfirmSeconds) {
            guard token == kidExitToken else { return }
            kidExitArmed = false
        }
    }

    private var kidExitConfirmation: some View {
        VStack(spacing: 22) {
            Text(theme.copy.kidExitQuestion)
                .font(theme.display(28, weight: .bold))
                .foregroundColor(.white)
            HStack(spacing: 20) {
                // Staying is the bright, easy choice; leaving is the quiet one.
                kidChoiceButton(theme.copy.kidKeepWatching, icon: "play.fill", primary: true) {
                    kidExitToken += 1
                    kidExitArmed = false
                    poke()
                }
                .accessibilityIdentifier("player-keep-watching")
                kidChoiceButton(theme.copy.kidExit, icon: "house.fill", primary: false) {
                    kidExitToken += 1
                    model.finishAndClose()
                }
                .accessibilityIdentifier("player-confirm-exit")
            }
        }
        .padding(36)
        .background(RoundedRectangle(cornerRadius: 28).fill(Color.black.opacity(0.9)))
        .frame(maxWidth: 550)
    }

    /// Exit-question choice: always ≥ 64 pt tall, whatever the theme's look
    /// (PillButton only grows to 60 pt under the kid look).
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

    private var kidEndCard: some View {
        VStack(spacing: 18) {
            ItemImageView(
                remoteURL: store.imageURL(for: target.item, maxWidth: 320),
                localURL: store.localImageURL(for: target.item),
                seedText: target.item.seriesName ?? target.item.name,
                aspect: 2.0 / 3.0,
                blurHash: target.item.primaryBlurHash
            )
            .frame(width: phone ? 110 : 150, height: phone ? 165 : 225)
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
                    poke()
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
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: kidPlayer ? 80 : 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(kidPlayer && model.failedManualRetries >= 3 ? theme.copy.kidGrownUpHelp : message)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            HStack(spacing: 18) {
                if model.canRetryFromError && (!kidPlayer || model.failedManualRetries < 3) {
                    PillButton(label: theme.copy.tryAgain, icon: "arrow.clockwise", style: .primary) {
                        model.retryFromError()
                    }
                    .frame(minHeight: kidPlayer ? 60 : 0)
                    .accessibilityIdentifier("player-error-retry")
                } else if kidPlayer && model.failedManualRetries >= 3 {
                    Text(theme.copy.kidGetGrownUp)
                        .font(theme.display(24, weight: .bold))
                        .foregroundColor(theme.accent)
                }
                PillButton(
                    label: kidPlayer ? theme.copy.kidBackToShows : theme.copy.goBack,
                    icon: "chevron.left",
                    style: model.canRetryFromError && (!kidPlayer || model.failedManualRetries < 3)
                        ? .secondary : .primary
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

    /// Episode finished and a playable next one exists: friendly countdown
    /// card — "Play now" jumps in, "Cancel" (or waiting it out doing nothing
    /// is not an option: the countdown plays) closes like a normal finish.
    private func upNextPanel(_ next: MediaItem) -> some View {
        VStack(spacing: phone ? 14 : 20) {
            if kidPlayer {
                ItemImageView(
                    remoteURL: store.imageURL(for: next, maxWidth: 320),
                    localURL: store.localImageURL(for: next),
                    seedText: next.seriesName ?? next.name,
                    aspect: 16.0 / 9.0,
                    blurHash: next.primaryBlurHash
                )
                .frame(width: phone ? 180 : 260, height: phone ? 101 : 146)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
                if let seriesName = next.seriesName {
                    Text(seriesName)
                        .font(theme.body(phone ? 15 : 19, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            Text(kidPlayer ? theme.copy.kidNextEpisode : "Up next")
                .font(theme.body(phone ? 13 : 16, weight: .bold))
                .foregroundColor(.white.opacity(0.7))
                .textCase(.uppercase)
            Text(upNextTitle(next))
                .font(theme.display(phone ? 20 : 28, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text("Starting in \(max(1, model.upNextSecondsLeft))…")
                .font(theme.body(phone ? 14 : 17, weight: .bold))
                .monospacedDigit()
                .foregroundColor(theme.accent)
            HStack(spacing: phone ? 12 : 18) {
                PillButton(label: theme.copy.upNextPlayNow, icon: "play.fill", style: .primary) {
                    model.playUpNextNow()
                }
                .frame(minHeight: kidPlayer ? 60 : 0)
                .accessibilityIdentifier("player-upnext-play")
                // Honest label: after a natural finish, dismissing CLOSES the
                // player ("Done"); from "Skip credits" it returns to them.
                PillButton(
                    label: model.upNextReturnsToCredits
                        ? theme.copy.upNextWatchCredits
                        : theme.copy.upNextDone,
                    icon: "xmark",
                    style: .secondary
                ) {
                    model.cancelUpNext()
                }
                .accessibilityIdentifier("player-upnext-cancel")
                .frame(minHeight: kidPlayer ? 60 : 0)
            }
        }
        .padding(phone ? 24 : 40)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.black.opacity(0.6))
        )
        .frame(maxWidth: 560)
        .padding(20)
    }

    private func upNextTitle(_ next: MediaItem) -> String {
        if next.seriesId != nil, let index = next.indexNumber {
            return "Ep \(index): \(next.name)"
        }
        return next.name
    }

    /// Sleep timer fired: gentle wind-down. "OK" dismisses WITHOUT resuming
    /// — an explicit play press is the only way back into the show.
    private var bedtimePanel: some View {
        VStack(spacing: phone ? 14 : 20) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(theme.copy.bedtimeTitle)
                .font(theme.display(phone ? 22 : 28, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            Text(model.bedtimeAtEpisodeEnd
                ? theme.copy.bedtimeEpisodeOverMessage
                : theme.copy.bedtimeMessage)
                .font(theme.body(phone ? 14 : 17, weight: .bold))
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)
            PillButton(label: theme.copy.ok, icon: "checkmark", style: .primary) {
                model.dismissBedtime()
            }
            .accessibilityIdentifier("player-bedtime-ok")
        }
        .padding(phone ? 24 : 40)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.black.opacity(0.6))
        )
        .frame(maxWidth: 560)
        .padding(20)
    }

    /// Long stall: friendly recovery — big "Try again" plus the way back.
    private var stallPanel: some View {
        VStack(spacing: 20) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: kidPlayer ? 80 : 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(kidPlayer && model.failedManualRetries >= 3
                ? theme.copy.kidGrownUpHelp : PlayerModel.stallMessage)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            HStack(spacing: 18) {
                if kidPlayer && model.failedManualRetries >= 3 {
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
                PillButton(label: kidPlayer ? theme.copy.kidBackToShows : theme.copy.goBack,
                           icon: "chevron.left", style: .secondary) {
                    model.finishAndClose()
                }
                .frame(minHeight: kidPlayer ? 60 : 0)
                .accessibilityIdentifier("player-stall-back")
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
    }

    private func speak(_ text: String) {
        guard store.readAloudActive, !UIAccessibility.isVoiceOverRunning else { return }
        ReadAloud.shared.speak(text)
    }

    // MARK: Auto-hide

    private func setControls(visible: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) {
            controlsVisible = visible
        }
    }

    /// Opening a Menu (audio/subtitles/chapters): keep the controls up with
    /// NO pending hide — SwiftUI gives no "menu closed" signal on iOS 16, so
    /// the timer must not fire under an open menu (hiding would yank its
    /// anchor away). Picking an item calls `poke()`, which restarts the
    /// timer; dismissing without picking leaves controls up until the next
    /// interaction — the lesser evil.
    private func suspendAutoHide() {
        setControls(visible: true)
        hideToken += 1
    }

    /// Any interaction shows the controls and restarts the 3.2s hide timer.
    private func poke() {
        setControls(visible: true)
        hideToken += 1
        let token = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + (kidPlayer ? 8 : 3.2)) {
            // Never hide while stalled (the close button must stay reachable)
            // or while VoiceOver is on (elements would vanish mid-swipe).
            guard token == hideToken,
                  model.isPlaying,
                  dragTime == nil,
                  !model.isStalled,
                  !model.stalledOut,
                  !UIAccessibility.isVoiceOverRunning
            else { return }
            setControls(visible: false)
        }
    }

    /// Shared hour-aware formatter — a 2h05m movie reads "2:05:00", not "125:00".
    private static func formatTime(_ seconds: Double) -> String {
        TimeText.compact(seconds)
    }

    /// VoiceOver-friendly time ("12 minutes, 30 seconds") — the visual
    /// "12:30" strings read terribly when spoken.
    private static func spokenTime(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .full
        return formatter.string(from: max(0, seconds)) ?? "0 seconds"
    }
}

// MARK: - Picture in Picture (iOS-only, like this whole file)

/// Owns the AVPictureInPictureController for the custom player's layer.
/// The player UI stays mounted while PiP runs (playerTarget is unchanged),
/// so restoring from the PiP window just returns to the app — the restore
/// callback completes immediately. With the `audio` background mode, PiP
/// also auto-starts when the app is backgrounded mid-playback.
///
/// Known limitation (accepted): PiP does not survive the Up Next boundary —
/// chaining into the next episode tears the player down and mounts a fresh
/// one, which ends the PiP session.
final class PiPCoordinator: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?

    /// Idempotent: re-invoked on every SwiftUI update; only a NEW layer
    /// rebuilds the controller.
    func attach(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        guard controller?.playerLayer !== layer else { return }
        guard let fresh = AVPictureInPictureController(playerLayer: layer) else { return }
        fresh.delegate = self
        fresh.canStartPictureInPictureAutomaticallyFromInline = true
        possibleObservation = fresh.observe(
            \.isPictureInPicturePossible, options: [.initial, .new]
        ) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            DispatchQueue.main.async { self?.isPossible = possible }
        }
        controller = fresh
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    // MARK: AVPictureInPictureControllerDelegate

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = false
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // The player screen never left the hierarchy — nothing to rebuild.
        completionHandler(true)
    }
}

// MARK: - AirPlay route picker (iOS-only, like this whole file)

/// AVRoutePickerView wrapped for SwiftUI — the icon is the system's; the
/// circle chrome around it is applied by the caller so it matches the other
/// top-bar buttons.
struct RoutePickerButton: UIViewRepresentable {
    var activeTint: Color

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(activeTint)
        view.prioritizesVideoDevices = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.activeTintColor = UIColor(activeTint)
    }
}
