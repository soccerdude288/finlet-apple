import SwiftUI

// MARK: - Live TV player (tvOS)
//
// VLCKit draws the picture (`FinletLiveTVPlayback`, shared with the iOS app);
// this screen is the remote and the chrome. AVPlayerViewController's transport
// and info panel went with AVPlayer (it cannot decode the tuners' MPEG-2), so
// the controls follow a cable box rather than the VOD player:
//
//   Up / Down    channel up / down. The banner shows the channel at once;
//                the tune waits until the presses stop, so flicking past
//                five channels opens one tuner, not five.
//   Select       the controls: what's on, play/pause, captions and audio,
//                and a channel strip to pick from.
//   Play/Pause   pauses (a long pause rejoins live on resume).
//   Menu         closes the controls, else leaves the player.

struct FinletTVLiveTVPlayerScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var guide: FinletLiveTVGuideModel
    @StateObject private var playback: FinletLiveTVPlayback
    let initialChannel: LiveTVChannel
    let close: () -> Void

    private enum Overlay: Equatable {
        case hidden
        /// The info banner alone, not focusable; fades by itself.
        case banner
        /// The interactive controls.
        case controls
    }

    private enum Focus: Hashable {
        case catcher
        case playPause
        case channel(String)
        case retry
    }

    @State private var overlay: Overlay = .hidden
    /// The channel Up/Down has landed on but not yet tuned.
    @State private var pendingChannel: LiveTVChannel?
    @State private var hideTask: Task<Void, Never>?
    @State private var stepTask: Task<Void, Never>?
    @State private var now = Date()
    @FocusState private var focus: Focus?

    /// How long Up/Down waits for another press before tuning.
    private static let stepSettle: UInt64 = 900_000_000

    init(
        api: LiveTVAPI,
        guide: FinletLiveTVGuideModel,
        channel: LiveTVChannel,
        isAllowed: @escaping () -> Bool,
        close: @escaping () -> Void
    ) {
        self.guide = guide
        self.initialChannel = channel
        self.close = close
        _playback = StateObject(wrappedValue: FinletLiveTVPlayback(api: api, isAllowed: isAllowed))
    }

    private var failure: LiveTVTuneError? {
        if case .failed(let error) = playback.phase { return error }
        return nil
    }

    /// The channel the chrome describes: where Up/Down landed, else what plays.
    private var shownChannel: LiveTVChannel {
        pendingChannel ?? playback.channel ?? initialChannel
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            FinletLiveTVVideoSurface(view: playback.videoView)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            if failure == nil, overlay != .controls {
                remoteCatcher
            }

            if playback.isBuffering, failure == nil {
                ProgressView()
                    .controlSize(.large)
                    .allowsHitTesting(false)
            }

            if case .tuning(let channel) = playback.phase, pendingChannel == nil {
                FinletTVLiveTVTuningCard(channel: channel, program: guide.nowAndNext(for: channel.id, at: now).now)
                    .allowsHitTesting(false)
            }

            if overlay == .banner, failure == nil {
                VStack {
                    Spacer()
                    FinletTVLiveTVBanner(
                        channel: shownChannel,
                        schedule: guide.nowAndNext(for: shownChannel.id, at: now),
                        now: now,
                        isPaused: playback.isPaused && pendingChannel == nil
                    )
                    .padding(.horizontal, 80)
                    .padding(.bottom, 60)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if overlay == .controls, failure == nil {
                controls
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if let failure {
                FinletTVLiveTVTuneErrorPanel(
                    channelName: playback.channel?.name ?? initialChannel.name,
                    error: failure,
                    focus: $focus,
                    retryFocus: .retry,
                    retry: { playback.retry() },
                    close: close
                )
            }
        }
        .animation(.easeOut(duration: 0.2), value: overlay)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("finlet-tv-live-player")
        .accessibilityValue(playback.statusSummary)
        .onExitCommand {
            if overlay == .controls {
                hideOverlay()
            } else {
                close()
            }
        }
        .onPlayPauseCommand {
            playback.togglePause()
            showBanner()
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            if playback.channel == nil { playback.tune(initialChannel) }
            focus = .catcher
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            hideTask?.cancel()
            stepTask?.cancel()
            playback.stop()
        }
        .onChange(of: playback.phase) { _, phase in
            switch phase {
            case .playing: showBanner()
            // The catcher leaves with the failure; without a new focus,
            // Menu reaches nothing and the panel can't be left.
            case .failed: focus = .retry
            default: if focus == .retry { focus = .catcher }
            }
        }
        .onChange(of: focus) { _, _ in
            if overlay == .controls { scheduleHide(after: 10) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: playback.suspend()
            case .active: playback.resumeIfSuspended()
            default: break
            }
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

    // MARK: Remote

    /// The one focusable thing while the controls are down: it takes
    /// Select and the arrows.
    private var remoteCatcher: some View {
        Button {
            showControls()
        } label: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(FinletTVLiveTVInvisibleStyle())
        .focused($focus, equals: .catcher)
        .onMoveCommand { direction in
            switch direction {
            case .up: step(+1)
            case .down: step(-1)
            default: showBanner()
            }
        }
        .accessibilityLabel("Live TV")
        .accessibilityHint("Select for channels and options. Up and down change channel.")
        .accessibilityIdentifier("live-remote")
    }

    /// Channel up (+1) or down (-1), tuned once the presses settle.
    private func step(_ delta: Int) {
        let from = pendingChannel ?? playback.channel ?? initialChannel
        guard let target = FinletLiveTVChannelStep.channel(from: from.id, delta: delta, in: guide.channels) else { return }
        pendingChannel = target
        now = Date()
        showBanner(for: 4)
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
        hideOverlay()
        if channel.id != playback.channel?.id || failure != nil {
            playback.tune(channel)
        }
    }

    // MARK: Overlay

    private func showBanner(for seconds: Double = 5) {
        guard overlay != .controls else { return }
        now = Date()
        overlay = .banner
        scheduleHide(after: seconds)
    }

    private func showControls() {
        stepTask?.cancel()
        if let pending = pendingChannel {
            // Select while stepping tunes the shown channel at once.
            tune(pending)
            return
        }
        now = Date()
        overlay = .controls
        focus = .channel(shownChannel.id)
        scheduleHide(after: 10)
    }

    private func hideOverlay() {
        hideTask?.cancel()
        overlay = .hidden
        focus = .catcher
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if playback.isPaused, overlay == .controls { return }
            hideOverlay()
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 28) {
            Spacer()
            FinletTVLiveTVBanner(
                channel: shownChannel,
                schedule: guide.nowAndNext(for: shownChannel.id, at: now),
                now: now,
                isPaused: playback.isPaused
            )

            HStack(spacing: 24) {
                Button {
                    playback.togglePause()
                } label: {
                    Label(playback.isPaused ? "Play" : "Pause", systemImage: playback.isPaused ? "play.fill" : "pause.fill")
                }
                .focused($focus, equals: .playPause)
                .accessibilityIdentifier("live-play-pause")

                if !playback.subtitleTracks.isEmpty {
                    Menu {
                        Picker("Captions", selection: subtitleBinding) {
                            Text("Off").tag(Int32(-1))
                            ForEach(playback.subtitleTracks) { track in
                                Text(track.name).tag(track.id)
                            }
                        }
                    } label: {
                        Label("Captions", systemImage: playback.currentSubtitleTrack >= 0 ? "captions.bubble.fill" : "captions.bubble")
                    }
                    .accessibilityIdentifier("live-captions")
                }

                if playback.audioTracks.count > 1 {
                    Menu {
                        Picker("Audio", selection: audioBinding) {
                            ForEach(playback.audioTracks) { track in
                                Text(track.name).tag(track.id)
                            }
                        }
                    } label: {
                        Label("Audio", systemImage: "speaker.wave.2")
                    }
                    .accessibilityIdentifier("live-audio")
                }
            }
            .focusSection()

            FinletTVLiveTVChannelStrip(
                channels: guide.channels,
                guide: guide,
                currentID: playback.channel?.id ?? initialChannel.id,
                now: now,
                focus: $focus,
                focusValue: { .channel($0) },
                tune: tune
            )
            .focusSection()
        }
        .padding(.top, 60)
        .background(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, .black.opacity(0.65), .black.opacity(0.9)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 760)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .accessibilityIdentifier("live-controls")
    }

    private var subtitleBinding: Binding<Int32> {
        Binding(get: { playback.currentSubtitleTrack }, set: { playback.selectSubtitleTrack($0) })
    }

    private var audioBinding: Binding<Int32> {
        Binding(get: { playback.currentAudioTrack }, set: { playback.selectAudioTrack($0) })
    }
}

// MARK: - Banner

/// What's on: logo, channel, programme, its progress and what's next.
private struct FinletTVLiveTVBanner: View {
    let channel: LiveTVChannel
    let schedule: (now: LiveTVProgram?, next: LiveTVProgram?)
    let now: Date
    let isPaused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 36) {
            FinletLiveTVLogo(channel: channel, size: CGSize(width: 180, height: 110))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    Text(FinletLiveTVFormat.channelLine(channel))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                if let current = schedule.now {
                    HStack(spacing: 14) {
                        Text(current.name)
                            .font(.title2.weight(.bold))
                            .lineLimit(1)
                        if let badge = current.badge { FinletLiveTVBadge(text: badge) }
                    }
                    if let episode = current.episodeTitle, !episode.isEmpty {
                        Text(episode).font(.callout).lineLimit(1)
                    }
                    HStack(spacing: 18) {
                        Text(FinletLiveTVFormat.timeRange(current))
                        ProgressView(value: current.progress(at: now))
                            .tint(.red)
                            .frame(width: 360)
                        Text(FinletLiveTVFormat.remaining(current, now: now))
                    }
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    Text(channel.name)
                        .font(.title2.weight(.bold))
                }
            }
            Spacer(minLength: 20)
            if let next = schedule.next {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Next · \(next.start.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(next.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(2)
                }
                .frame(width: 380, alignment: .leading)
            }
        }
        .padding(32)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live-banner")
    }
}

// MARK: - Channel strip

/// A horizontal strip of channels with what's on, the playing one first in
/// focus. Select tunes.
private struct FinletTVLiveTVChannelStrip<F: Hashable>: View {
    let channels: [LiveTVChannel]
    @ObservedObject var guide: FinletLiveTVGuideModel
    let currentID: String
    let now: Date
    var focus: FocusState<F?>.Binding
    let focusValue: (String) -> F
    let tune: (LiveTVChannel) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 28) {
                    ForEach(channels) { channel in
                        Button {
                            tune(channel)
                        } label: {
                            card(channel)
                        }
                        .buttonStyle(.card)
                        .focused(focus, equals: focusValue(channel.id))
                        .id(channel.id)
                        .accessibilityIdentifier("live-strip-\(channel.id)")
                        .accessibilityLabel(
                            [channel.number, channel.name, guide.nowAndNext(for: channel.id, at: now).now?.name]
                                .compactMap { $0 }.joined(separator: ", ")
                        )
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
            .onAppear { proxy.scrollTo(currentID, anchor: .center) }
        }
        .frame(height: 230)
    }

    private func card(_ channel: LiveTVChannel) -> some View {
        let current = guide.nowAndNext(for: channel.id, at: now).now
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                FinletLiveTVLogo(channel: channel, size: CGSize(width: 72, height: 48))
                Text(channel.number ?? "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if channel.id == currentID {
                    Image(systemName: "play.fill").font(.caption)
                }
            }
            Text(current?.name ?? channel.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            if let current {
                ProgressView(value: current.progress(at: now))
                    .tint(.red)
            }
        }
        .frame(width: 300, alignment: .leading)
        .padding(18)
    }
}

// MARK: - Tuning and errors

private struct FinletTVLiveTVTuningCard: View {
    let channel: LiveTVChannel
    let program: LiveTVProgram?

    var body: some View {
        VStack(spacing: 24) {
            FinletLiveTVLogo(channel: channel, size: CGSize(width: 220, height: 140))
            Text(FinletLiveTVFormat.channelLine(channel))
                .font(.title3.weight(.semibold))
            if let program {
                Text(program.name)
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            ProgressView()
        }
        .padding(60)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .accessibilityIdentifier("live-tuning")
    }
}

private struct FinletTVLiveTVTuneErrorPanel<F: Hashable>: View {
    let channelName: String
    let error: LiveTVTuneError
    var focus: FocusState<F?>.Binding
    let retryFocus: F
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: error == .tunerUnavailable ? "antenna.radiowaves.left.and.right.slash" : "exclamationmark.triangle")
                .font(.system(size: 64))
                .foregroundStyle(.secondary)
            Text("Can't play \(channelName)")
                .font(.title2.weight(.semibold))
            Text(error.message)
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 900)
            HStack(spacing: 40) {
                Button("Try Again", action: retry)
                    .focused(focus, equals: retryFocus)
                    .accessibilityIdentifier("live-retry")
                Button("Back to Guide", action: close)
                    .accessibilityIdentifier("live-error-close")
            }
        }
        .padding(70)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 36, style: .continuous))
        .accessibilityIdentifier("live-error")
    }
}

/// A button that draws nothing and lifts nothing: the remote catcher.
private struct FinletTVLiveTVInvisibleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
