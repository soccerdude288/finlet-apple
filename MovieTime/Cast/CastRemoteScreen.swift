import SwiftUI

// MARK: - CastRemoteScreen
// The full-screen overlay shown instead of the local player while a cast
// session is active: dimmed artwork backdrop, "Playing on <device>", remote
// transport (play/pause, ±10s, scrubber), subtitle picker, and "Stop
// casting". Closing leaves the TV playing; stopping ends remote playback.
// Kid + grown styling rides the same theme tokens as the player.

struct CastRemoteScreen: View {
    let target: PlayerTarget

    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @ObservedObject private var cast = AppComposition.cast

    private let phone = DeviceIdiom.current == .phone

    /// Non-nil while the user drags the scrubber (display value).
    @State private var dragTime: Double?
    /// Set once our item is actually loaded on the receiver — afterwards,
    /// `castingItemID` going nil means remote playback finished.
    @State private var didStartCasting = false

    private var displayTime: Double { dragTime ?? cast.position }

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
            theme.bg.ignoresSafeArea()
            backdrop

            VStack(spacing: 0) {
                topBar
                Spacer()

                if let message = cast.loadError {
                    errorPanel(message)
                } else {
                    titleBlock
                    Spacer().frame(height: phone ? 28 : 44)
                    transport
                    Spacer().frame(height: phone ? 26 : 40)
                    scrubberRow
                    if let next = cast.upNext {
                        Spacer().frame(height: phone ? 18 : 26)
                        upNextOffer(next)
                    }
                    Spacer().frame(height: phone ? 26 : 36)
                    PillButton(label: "Stop casting", icon: "stop.fill", style: .secondary) {
                        cast.stopCasting()
                        store.closePlayer()
                    }
                    .accessibilityIdentifier("cast-stop")
                }

                Spacer()
            }
            .padding(.horizontal, phone ? 22 : 60)
        }
        .statusBarHidden(true)
        .task(id: target.item.id) {
            await cast.load(item: target.item, store: store)
        }
        .onChange(of: cast.castingItemID) { id in
            if id == target.item.id {
                didStartCasting = true
            } else if id == nil, didStartCasting, cast.upNext == nil {
                // Remote playback ended (finished, or stopped from the TV).
                // A pending Up Next offer keeps the screen up as a
                // post-credits choice — play or an explicit close decides.
                store.closePlayer()
            }
        }
        .onChange(of: cast.session) { session in
            // Session died mid-cast (TV off, picker disconnect). With a
            // meaningful live position the manager raised `interrupted` —
            // the handoff alert below decides; otherwise dismiss (RootView
            // would swap in the local player abruptly).
            if session == nil, cast.interrupted == nil {
                store.closePlayer()
            }
        }
        .onChange(of: cast.upNext) { next in
            guard let next else { return }
            Announce.post(theme.copy.castUpNext(upNextTitle(next)))
        }
        // "Continue on this device?" — session loss with a live position.
        // Accepting seeds the local resume state and lets RootView swap in
        // the normal local player at the cast position; declining closes.
        .alert(
            theme.copy.castLostTitle,
            isPresented: Binding(
                get: { cast.interrupted != nil },
                set: { if !$0 { cast.interrupted = nil } }
            ),
            presenting: cast.interrupted
        ) { session in
            Button(theme.copy.castContinueHere) {
                if let resume = CastHandoff.seededResume(
                    position: session.positionSeconds,
                    duration: session.durationSeconds
                ) {
                    store.setResume(
                        itemID: session.item.id,
                        positionSeconds: resume.positionSeconds,
                        durationSeconds: resume.durationSeconds
                    )
                }
                cast.interrupted = nil
                // playerTarget stays — RootView now mounts the local player,
                // whose resume path picks up the seeded position.
            }
            Button(theme.copy.castContinueDecline, role: .cancel) {
                cast.interrupted = nil
                store.closePlayer()
            }
        } message: { _ in
            Text(theme.copy.castLostMessage)
        }
    }

    private func upNextTitle(_ next: MediaItem) -> String {
        if next.seriesId != nil, let index = next.indexNumber {
            return "Ep \(index): \(next.name)"
        }
        return next.name
    }

    /// "Up next: <title> — Play": shown when the cast item nears its end and
    /// the autoplay rules allowed a next episode.
    private func upNextOffer(_ next: MediaItem) -> some View {
        Button {
            cast.playUpNext(store: store)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.system(size: phone ? 13 : 16, weight: .bold))
                Text("\(theme.copy.castUpNext(upNextTitle(next)))")
                    .font(theme.body(phone ? 13 : 16, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundColor(theme.bg)
            .padding(.horizontal, phone ? 16 : 22)
            .padding(.vertical, phone ? 10 : 13)
            .background(Capsule().fill(theme.accent))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("\(theme.copy.castUpNext(upNextTitle(next))). Play")
        .accessibilityIdentifier("cast-upnext-play")
    }

    // MARK: Pieces

    private var backdrop: some View {
        GeometryReader { geo in
            Group {
                if let url = store.imageURL(for: target.item, kind: .backdrop, maxWidth: 1200)
                    ?? store.imageURL(for: target.item, kind: .primary, maxWidth: 800) {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .overlay(theme.bg.opacity(0.78))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: phone ? 11 : 18) {
            // Close: dismiss the overlay, leave the TV playing. Closing is
            // also how a held post-credits Up Next offer is declined.
            Button {
                cast.dismissUpNext()
                store.closePlayer()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: phone ? 16 : 22, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                    .background(Circle().fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel("Close — keeps playing on the TV")
            .accessibilityIdentifier("cast-close")

            Spacer()

            HStack(spacing: 8) {
                Image(systemName: "tv.fill")
                    .font(.system(size: phone ? 12 : 15, weight: .bold))
                Text("Playing on \(cast.session?.deviceName ?? "TV")")
                    .font(theme.body(phone ? 13 : 16, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundColor(theme.text)
            .padding(.horizontal, phone ? 14 : 18)
            .padding(.vertical, phone ? 8 : 11)
            .background(Capsule().fill(Color.white.opacity(0.12)))

            Spacer()

            if cast.audioTracks.count > 1 {
                audioMenu
            }
            if !cast.subtitleTracks.isEmpty {
                subtitlesMenu
            }
            if cast.audioTracks.count <= 1 && cast.subtitleTracks.isEmpty {
                // Keep the device pill centered.
                Spacer().frame(width: phone ? 38 : 56)
            }
        }
        .padding(.top, phone ? 12 : 26)
    }

    /// Audio-track picker: re-resolves the stream with the chosen
    /// AudioStreamIndex and reloads the receiver at the live position
    /// (mirrors the subtitle menu's pattern).
    private var audioMenu: some View {
        Menu {
            ForEach(cast.audioTracks) { track in
                Button {
                    Task { await cast.selectAudioTrack(index: track.index) }
                } label: {
                    if cast.activeAudioStreamIndex == track.index {
                        Label(track.displayName, systemImage: "checkmark")
                    } else {
                        Text(track.displayName)
                    }
                }
            }
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(.white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(Color.white.opacity(0.16)))
        }
        .accessibilityLabel("Audio language")
        .accessibilityIdentifier("cast-audio")
    }

    private var subtitlesMenu: some View {
        Menu {
            Button {
                cast.selectSubtitle(trackID: nil)
            } label: {
                if cast.activeSubtitleTrackID == nil {
                    Label("Off", systemImage: "checkmark")
                } else {
                    Text("Off")
                }
            }
            ForEach(cast.subtitleTracks) { track in
                Button {
                    cast.selectSubtitle(trackID: track.trackID)
                } label: {
                    if cast.activeSubtitleTrackID == track.trackID {
                        Label(track.name, systemImage: "checkmark")
                    } else {
                        Text(track.name)
                    }
                }
            }
        } label: {
            Image(systemName: cast.activeSubtitleTrackID == nil
                ? "captions.bubble"
                : "captions.bubble.fill")
                .font(.system(size: phone ? 16 : 22, weight: .bold))
                .foregroundColor(.white)
                .frame(width: phone ? 38 : 56, height: phone ? 38 : 56)
                .background(Circle().fill(Color.white.opacity(0.16)))
        }
        .accessibilityLabel("Subtitles")
        .accessibilityIdentifier("cast-subtitles")
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            Text(titleText)
                .font(theme.display(phone ? 24 : 34, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if let subtitleText {
                Text(subtitleText)
                    .font(theme.body(phone ? 14 : 18, weight: .bold))
                    .foregroundColor(theme.dim)
                    .lineLimit(1)
            }
        }
    }

    private var transport: some View {
        HStack(spacing: phone ? 34 : 50) {
            skipButton(label: "Back 10 seconds", icon: "gobackward.10", delta: -10)

            Button {
                cast.togglePlayPause()
            } label: {
                Group {
                    if cast.remoteState == .buffering {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: theme.bg))
                            .scaleEffect(1.3)
                    } else {
                        Image(systemName: cast.remoteState == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: phone ? 30 : 36, weight: .bold))
                    }
                }
                .foregroundColor(theme.bg)
                .frame(width: phone ? 76 : 84, height: phone ? 76 : 84)
                .background(Circle().fill(theme.accent))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(cast.remoteState == .playing ? "Pause" : "Play")
            .accessibilityIdentifier("cast-playpause")

            skipButton(label: "Forward 10 seconds", icon: "goforward.10", delta: 10)
        }
    }

    private func skipButton(label: String, icon: String, delta: Double) -> some View {
        Button {
            cast.skip(by: delta)
        } label: {
            Image(systemName: icon)
                .font(.system(size: phone ? 22 : 30, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: phone ? 52 : 72, height: phone ? 52 : 72)
                .background(Circle().fill(Color.white.opacity(0.16)))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(label)
    }

    private var scrubberRow: some View {
        HStack(spacing: phone ? 10 : 18) {
            Text(Self.formatTime(displayTime))
                .font(theme.display(phone ? 11.5 : 17, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(theme.text)
                .frame(width: phone ? 40 : 64, alignment: .leading)

            scrubber

            Text("−" + Self.formatTime(max(0, cast.duration - displayTime)))
                .font(theme.display(phone ? 11.5 : 17, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(theme.dim)
                .frame(width: phone ? 44 : 64, alignment: .trailing)
        }
    }

    private var scrubber: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let trackHeight: CGFloat = phone ? 5 : 14
            let knob: CGFloat = phone ? 18 : 26
            let fraction = cast.duration > 0
                ? min(1, max(0, displayTime / cast.duration))
                : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.2))
                    .frame(height: trackHeight)
                Capsule()
                    .fill(theme.accent)
                    .frame(width: max(trackHeight, width * fraction), height: trackHeight)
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
                        guard cast.duration > 0 else { return }
                        let fraction = min(1, max(0, value.location.x / max(1, width)))
                        dragTime = fraction * cast.duration
                    }
                    .onEnded { _ in
                        if let time = dragTime {
                            cast.seek(to: time)
                        }
                        dragTime = nil
                    }
            )
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: cast.skip(by: 10)
            case .decrement: cast.skip(by: -10)
            @unknown default: break
            }
        }
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "tv.slash")
                .font(.system(size: 46, weight: .semibold))
                .foregroundColor(theme.accent)
            Text(message)
                .font(theme.display(24, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)
            PillButton(label: "Go back", icon: "chevron.left", style: .primary) {
                store.closePlayer()
            }
        }
        .padding(40)
        .frame(maxWidth: 520)
    }

    /// Shared hour-aware formatter — long movies read "2:05:00", not "125:00".
    private static func formatTime(_ seconds: Double) -> String {
        TimeText.compact(seconds)
    }
}
