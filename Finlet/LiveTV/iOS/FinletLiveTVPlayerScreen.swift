import SwiftUI
import UIKit

// MARK: - Live TV player (iOS / iPadOS)
//
// VLCKit draws the picture (`FinletLiveTVPlayback`, shared with FinletTV);
// this is the touch chrome around it. AVKit's controls do not exist here:
// AVPlayer cannot decode the tuners' MPEG-2, which is why the engine is VLC.
//
//   Tap            show / hide the controls.
//   Swipe up/down  channel up / down (tuned once the swipes stop).
//   Double-tap     fit the picture, or fill the screen.
//
// The controls: close, what's on (programme, progress, next), play/pause,
// channel up/down, captions and audio, and the channel picker — a side panel
// beside the picture on an iPad, a strip along the bottom on an iPhone.
//
// Landscape on iPhone through FinletOrientationGate, like the VOD player.
// Leaving the app gives the tuner back; coming back tunes the channel again —
// unless the picture went into Picture in Picture (the top bar's PiP button,
// or swiping home while it plays). The engine is FinletLiveTVSession's, not
// this view's, so the cover can go down while the PiP window plays on.

struct FinletLiveTVPlayerScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject var guide: FinletLiveTVGuideModel
    @ObservedObject var playback: FinletLiveTVPlayback
    let initialChannel: LiveTVChannel
    let close: () -> Void

    @State private var controlsVisible = true
    @State private var pickerVisible = false
    /// The channel a swipe or the channel buttons landed on, not yet tuned.
    @State private var pendingChannel: LiveTVChannel?
    @State private var hideTask: Task<Void, Never>?
    @State private var stepTask: Task<Void, Never>?
    @State private var now = Date()
    @State private var surfaceSize: CGSize = .zero

    private static let stepSettle: UInt64 = 900_000_000

    init(
        playback: FinletLiveTVPlayback,
        guide: FinletLiveTVGuideModel,
        channel: LiveTVChannel,
        close: @escaping () -> Void
    ) {
        self.playback = playback
        self.guide = guide
        self.initialChannel = channel
        self.close = close
    }

    /// iPad (full screen or a large window): the picker sits beside the
    /// picture. iPhone, or a narrow iPad window: a strip along the bottom.
    private var sidePanel: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    private var failure: LiveTVTuneError? {
        if case .failed(let error) = playback.phase { return error }
        return nil
    }

    private var shownChannel: LiveTVChannel {
        pendingChannel ?? playback.channel ?? initialChannel
    }

    private var schedule: (now: LiveTVProgram?, next: LiveTVProgram?) {
        guide.nowAndNext(for: shownChannel.id, at: now)
    }

    var body: some View {
        HStack(spacing: 0) {
            stage
            if sidePanel, pickerVisible {
                FinletLiveTVChannelPanel(
                    guide: guide,
                    currentID: playback.channel?.id ?? initialChannel.id,
                    now: now,
                    tune: { tune($0) },
                    close: { withAnimation(.snappy) { pickerVisible = false }; scheduleHide() }
                )
                .frame(width: 360)
                .transition(.move(edge: .trailing))
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("finlet-live-player")
        .accessibilityValue(playback.statusSummary)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            FinletOrientationGate.setPlayerActive(true)
            if playback.channel == nil { playback.tune(initialChannel) }
            scheduleHide()
            Task { @MainActor in
                // Turn the phone once the cover's presentation transition is
                // over; a request made while it is in flight is refused, and
                // SwiftUI gives no completion. playerDidAppear is a no-op once
                // the scene is sideways, so asking again is free.
                for delay in [350, 400, 600, 900] as [UInt64] {
                    try? await Task.sleep(nanoseconds: delay * 1_000_000)
                    FinletOrientationGate.playerDidAppear()
                }
            }
        }
        // The tuner is NOT released here: the cover also goes down when the
        // picture moves into the PiP window. `close` (FinletLiveTVSession)
        // is what stops the engine.
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            hideTask?.cancel()
            stepTask?.cancel()
            FinletOrientationGate.setPlayerActive(false)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: playback.suspend()
            case .active: playback.resumeIfSuspended()
            default: break
            }
        }
        .onChange(of: playback.phase) { _, phase in
            if phase == .playing { scheduleHide() }
        }
        .onChange(of: store.profileIsGrownUp) { _, grownUp in
            if !grownUp { close() }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                now = Date()
            }
        }
    }

    // MARK: Stage (picture + chrome)

    private var stage: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            FinletLiveTVVideoSurface(view: playback.videoView)
                .ignoresSafeArea()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    surfaceSize = size
                    if playback.fillsScreen, size.height > 0 {
                        playback.setFillsScreen(true, aspect: size.width / size.height)
                    }
                }

            gestureLayer

            if playback.isBuffering, failure == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }

            if case .tuning(let channel) = playback.phase, pendingChannel == nil {
                FinletLiveTVTuningCard(channel: channel, program: guide.nowAndNext(for: channel.id, at: now).now)
                    .allowsHitTesting(false)
            }

            if !controlsVisible, pendingChannel != nil, failure == nil {
                VStack {
                    FinletLiveTVInfoCard(
                        channel: shownChannel,
                        schedule: schedule,
                        now: now,
                        isPaused: false,
                        compact: true
                    )
                    .frame(maxWidth: 420)
                    .padding(.top, 20)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if controlsVisible, failure == nil {
                controls
                    .transition(.opacity)
            }

            if let failure {
                FinletLiveTVErrorPanel(
                    channelName: playback.channel?.name ?? initialChannel.name,
                    error: failure,
                    retry: { playback.retry() },
                    close: close
                )
                .padding(24)
            }
        }
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .animation(.easeOut(duration: 0.2), value: pendingChannel?.id)
    }

    private var gestureLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { toggleFill() }
            .onTapGesture { toggleControls() }
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        let dx = value.translation.width, dy = value.translation.height
                        guard abs(dy) > abs(dx) * 1.5, abs(dy) > 50 else { return }
                        // Swipe up = channel up, like flicking a dial.
                        step(dy < 0 ? +1 : -1)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Live TV picture")
            .accessibilityHint("Double-tap to show or hide the controls.")
            .accessibilityAction { toggleControls() }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(+1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 12)
            transport
            Spacer(minLength: 12)
            bottomBar
        }
        .background {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 140)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 220)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .accessibilityIdentifier("live-controls")
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                close()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("live-close")

            if playback.canPictureInPicture, playback.phase == .playing {
                Button {
                    playback.startPictureInPicture()
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Picture in Picture")
                .accessibilityIdentifier("live-pip")
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(schedule.now?.name ?? shownChannel.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(FinletLiveTVFormat.channelLine(shownChannel))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 8)

            if !playback.subtitleTracks.isEmpty || playback.audioTracks.count > 1 {
                Menu {
                    if !playback.subtitleTracks.isEmpty {
                        Picker("Captions", selection: subtitleBinding) {
                            Text("Off").tag(Int32(-1))
                            ForEach(playback.subtitleTracks) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                    }
                    if playback.audioTracks.count > 1 {
                        Picker("Audio", selection: audioBinding) {
                            ForEach(playback.audioTracks) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    Image(systemName: playback.currentSubtitleTrack >= 0 ? "captions.bubble.fill" : "captions.bubble")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Captions and audio")
                .accessibilityIdentifier("live-tracks")
                .simultaneousGesture(TapGesture().onEnded { scheduleHide(after: 8) })
            }

            Button {
                toggleFill()
            } label: {
                Image(systemName: playback.fillsScreen ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(playback.fillsScreen ? "Fit picture" : "Fill screen")

            Button {
                withAnimation(.snappy) { pickerVisible.toggle() }
                scheduleHide()
            } label: {
                Image(systemName: "list.bullet.rectangle")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(pickerVisible ? "Hide channels" : "Channels")
            .accessibilityIdentifier("live-channels-button")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var transport: some View {
        HStack(spacing: 44) {
            Button { step(-1) } label: {
                Image(systemName: "chevron.down")
                    .font(.title2.weight(.semibold))
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Channel down")
            .accessibilityIdentifier("live-channel-down")

            Button {
                playback.togglePause()
                scheduleHide()
            } label: {
                Image(systemName: playback.isPaused ? "play.fill" : "pause.fill")
                    .font(.largeTitle)
                    .frame(width: 76, height: 76)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .disabled(playback.phase != .playing)
            .accessibilityLabel(playback.isPaused ? "Play" : "Pause")
            .accessibilityIdentifier("live-play-pause")

            Button { step(+1) } label: {
                Image(systemName: "chevron.up")
                    .font(.title2.weight(.semibold))
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Channel up")
            .accessibilityIdentifier("live-channel-up")
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            FinletLiveTVInfoCard(
                channel: shownChannel,
                schedule: schedule,
                now: now,
                isPaused: playback.isPaused && pendingChannel == nil,
                compact: verticalSizeClass == .compact
            )
            .frame(maxWidth: 640, alignment: .leading)

            if !sidePanel, pickerVisible {
                FinletLiveTVChannelStrip(
                    guide: guide,
                    currentID: playback.channel?.id ?? initialChannel.id,
                    now: now,
                    tune: { tune($0) }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private var subtitleBinding: Binding<Int32> {
        Binding(get: { playback.currentSubtitleTrack }, set: { playback.selectSubtitleTrack($0); scheduleHide() })
    }

    private var audioBinding: Binding<Int32> {
        Binding(get: { playback.currentAudioTrack }, set: { playback.selectAudioTrack($0); scheduleHide() })
    }

    // MARK: Actions

    private func toggleControls() {
        if controlsVisible {
            hideTask?.cancel()
            controlsVisible = false
            pickerVisible = false
        } else {
            now = Date()
            controlsVisible = true
            scheduleHide()
        }
    }

    private func toggleFill() {
        let aspect = surfaceSize.height > 0 ? surfaceSize.width / surfaceSize.height : 16 / 9
        playback.setFillsScreen(!playback.fillsScreen, aspect: aspect)
    }

    /// Channel up (+1) or down (-1), tuned once the presses settle — five
    /// quick swipes open one tuner, not five.
    private func step(_ delta: Int) {
        let from = pendingChannel ?? playback.channel ?? initialChannel
        guard let target = FinletLiveTVChannelStep.channel(from: from.id, delta: delta, in: guide.channels) else { return }
        pendingChannel = target
        now = Date()
        if controlsVisible { scheduleHide() }
        stepTask?.cancel()
        stepTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.stepSettle)
            guard !Task.isCancelled, let channel = pendingChannel else { return }
            pendingChannel = nil
            if channel.id != playback.channel?.id || failure != nil {
                playback.tune(channel)
            }
        }
    }

    private func tune(_ channel: LiveTVChannel) {
        stepTask?.cancel()
        pendingChannel = nil
        if !sidePanel { pickerVisible = false }
        if channel.id != playback.channel?.id || failure != nil {
            playback.tune(channel)
        }
        scheduleHide()
    }

    /// Hides the controls after a quiet spell, unless something needs them
    /// (paused, the side panel open, a failed tune).
    private func scheduleHide(after seconds: Double = 4) {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard playback.phase == .playing, !playback.isPaused, !(sidePanel && pickerVisible) else { return }
            controlsVisible = false
            pickerVisible = false
        }
    }
}

// MARK: - Info card

/// What's on: logo, channel, programme, progress and what's next.
private struct FinletLiveTVInfoCard: View {
    let channel: LiveTVChannel
    let schedule: (now: LiveTVProgram?, next: LiveTVProgram?)
    let now: Date
    let isPaused: Bool
    let compact: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            FinletLiveTVLogo(channel: channel, size: compact ? CGSize(width: 56, height: 36) : CGSize(width: 76, height: 48))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(FinletLiveTVFormat.channelLine(channel))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                if let current = schedule.now {
                    HStack(spacing: 8) {
                        Text(current.name)
                            .font(compact ? .subheadline.weight(.semibold) : .headline)
                            .lineLimit(1)
                        if let badge = current.badge { FinletLiveTVBadge(text: badge) }
                    }
                    HStack(spacing: 10) {
                        ProgressView(value: current.progress(at: now))
                            .tint(.red)
                            .accessibilityHidden(true) // the label already says what is left
                            .frame(maxWidth: 200)
                        Text(FinletLiveTVFormat.remaining(current, now: now))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !compact, let next = schedule.next {
                        Text("Next \(next.start.formatted(date: .omitted, time: .shortened)) · \(next.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(channel.name)
                        .font(.headline)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live-banner")
    }
}

// MARK: - Channel pickers

/// iPad: a list beside the picture, playing channel scrolled into view.
private struct FinletLiveTVChannelPanel: View {
    @ObservedObject var guide: FinletLiveTVGuideModel
    let currentID: String
    let now: Date
    let tune: (LiveTVChannel) -> Void
    let close: () -> Void
    @State private var query = ""

    private var channels: [LiveTVChannel] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return guide.channels }
        return guide.channels.filter {
            $0.name.localizedCaseInsensitiveContains(text) || ($0.number ?? "").hasPrefix(text)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Channels").font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "sidebar.trailing")
                }
                .accessibilityLabel("Hide channels")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            TextField("Find a channel", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

            ScrollViewReader { proxy in
                List(channels) { channel in
                    let current = guide.nowAndNext(for: channel.id, at: now).now
                    Button {
                        tune(channel)
                    } label: {
                        HStack(spacing: 12) {
                            FinletLiveTVLogo(channel: channel, size: CGSize(width: 56, height: 36))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(FinletLiveTVFormat.channelLine(channel))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(current?.name ?? "No listing")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                if let current {
                                    ProgressView(value: current.progress(at: now))
                                        .tint(.red)
                                        .accessibilityHidden(true) // the label already says what is left
                                }
                            }
                            Spacer(minLength: 0)
                            if channel.id == currentID {
                                Image(systemName: "speaker.wave.2.fill")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("Playing")
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(channel.id == currentID ? Color.white.opacity(0.1) : Color.clear)
                    .id(channel.id)
                    .accessibilityIdentifier("live-panel-\(channel.id)")
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onAppear { proxy.scrollTo(currentID, anchor: .center) }
            }
        }
        .background(.ultraThinMaterial)
        .accessibilityIdentifier("live-channel-panel")
    }
}

/// iPhone: a strip of channel cards along the bottom.
private struct FinletLiveTVChannelStrip: View {
    @ObservedObject var guide: FinletLiveTVGuideModel
    let currentID: String
    let now: Date
    let tune: (LiveTVChannel) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(guide.channels) { channel in
                        let current = guide.nowAndNext(for: channel.id, at: now).now
                        Button {
                            tune(channel)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    FinletLiveTVLogo(channel: channel, size: CGSize(width: 44, height: 28))
                                    Text(channel.number ?? "")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    if channel.id == currentID {
                                        Image(systemName: "speaker.wave.2.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.tint)
                                    }
                                }
                                Text(current?.name ?? channel.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                if let current {
                                    ProgressView(value: current.progress(at: now))
                                        .tint(.red)
                                        .accessibilityHidden(true) // the label already says what is left
                                }
                            }
                            .frame(width: 168, alignment: .leading)
                            .padding(10)
                            .glassEffect(
                                channel.id == currentID ? .regular.tint(.accentColor.opacity(0.35)) : .regular,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(channel.id)
                        .accessibilityLabel([channel.number, channel.name, current?.name].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityIdentifier("live-strip-\(channel.id)")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(currentID, anchor: .center) }
        }
        .frame(height: 92)
    }
}

// MARK: - Tuning and errors

private struct FinletLiveTVTuningCard: View {
    let channel: LiveTVChannel
    let program: LiveTVProgram?

    var body: some View {
        VStack(spacing: 14) {
            FinletLiveTVLogo(channel: channel, size: CGSize(width: 120, height: 76))
            Text(FinletLiveTVFormat.channelLine(channel))
                .font(.headline)
            if let program {
                Text(program.name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            ProgressView()
        }
        .padding(28)
        .frame(maxWidth: 320)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tuning \(channel.name)")
        .accessibilityIdentifier("live-tuning")
    }
}

private struct FinletLiveTVErrorPanel: View {
    let channelName: String
    let error: LiveTVTuneError
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: error == .tunerUnavailable ? "antenna.radiowaves.left.and.right.slash" : "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Can't play \(channelName)")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(error.message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Back to Guide", action: close)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("live-error-close")
                Button("Try Again", action: retry)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("live-retry")
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityIdentifier("live-error")
    }
}
