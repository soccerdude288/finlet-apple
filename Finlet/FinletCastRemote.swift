import SwiftUI

// MARK: - FinletCastRemoteScreen
// What this device shows while the TV is doing the playing.
//
// The 16 app's `CastRemoteScreen` is 445 lines of hand-built chrome —
// PillButtons, a custom scrubber, a bespoke track picker. Both of its
// dependencies happen to compile in this target, so importing it would have
// worked. It is deliberately not imported, for the same reason the fork wrote
// its own player instead of porting `PlayerScreen`: a remote control is a
// title, a time, a scrubber and some buttons, and every one of those is a
// standard control here.
//
// `CastManager` IS shared, verbatim. It is the SDK integration — session
// lifecycle, transport, track selection, Up Next, the interrupted-session
// hand-back — and none of that is presentation. Re-writing a
// GCKSessionManager wrapper would be exactly the duplication the fork avoided
// with PlayerModel.
//
// NOTHING here re-decides a playback rule. `playUpNext` goes through
// `store.play`, so rating filtering and the curfew still apply to whatever
// the TV is asked to play next.

struct FinletCastRemoteScreen: View {
    let target: PlayerTarget

    @EnvironmentObject private var store: AppStore
    @ObservedObject private var cast = FinletComposition.cast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Local scrubbing position: while a drag is in flight the slider must
    /// follow the finger, not the receiver's status updates arriving every
    /// second behind it.
    @State private var scrubbing: Double?
    @State private var showHandBack = false

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    private var item: MediaItem { target.item }

    var body: some View {
        NavigationStack {
            remoteBody
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { close() }
                }
                ToolbarItem(placement: .primaryAction) {
                    // The SDK's own picker handles both connect and
                    // disconnect, so one control covers stopping too.
                    Button {
                        cast.presentDeviceDialog()
                    } label: {
                        Image(systemName: "tv.badge.wifi")
                    }
                    .accessibilityLabel("Cast to a different TV")
                }
            }
        }
        // The receiver owns playback; this screen must not also start it.
        .task { await cast.load(item: item, store: store) }
        // A session that dies with a live position offers the hand-back.
        .onChange(of: cast.interrupted != nil) { _, interrupted in
            showHandBack = interrupted
        }
        .alert(copy.castLostTitle, isPresented: $showHandBack) {
            Button(copy.castContinueHere) { handBack() }
            Button(copy.castContinueDecline, role: .cancel) { cast.interrupted = nil }
        } message: {
            Text(copy.castLostMessage)
        }
        // Up Next on the receiver: the same offer the local player makes,
        // routed through the store so the rules still run.
        .alert(upNextTitle, isPresented: upNextPresented) {
            Button("Play") { cast.playUpNext(store: store) }
            Button("Not now", role: .cancel) { cast.dismissUpNext() }
        } message: {
            if let next = cast.upNext { Text(next.name) }
        }
    }

    // MARK: Pieces

    /// Split out of `body` because the type-checker times out on a stack this
    /// deep with this many inferred modifiers in one expression.
    private var remoteBody: some View {
        VStack(spacing: 24) {
            artwork
            titleBlock
            scrubber
            transport
            trackPickers
            errorLine
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .frame(maxWidth: .infinity)
    }

    private var navigationTitle: String {
        if let name = cast.session?.deviceName { return "Playing on \(name)" }
        return "Cast"
    }

    @ViewBuilder private var errorLine: some View {
        if let message = cast.loadError {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        }
    }


    private var artwork: some View {
        ItemImageView(
            remoteURL: store.imageURL(for: item),
            localURL: store.localImageURL(for: item),
            seedText: item.name,
            aspect: Metrics.posterAspect,
            blurHash: item.primaryBlurHash
        )
        .frame(maxWidth: 220)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(radius: 12, y: 6)
        .accessibilityHidden(true)
    }

    private var titleBlock: some View {
        VStack(spacing: 4) {
            Text(item.name)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let series = item.seriesName, item.type == .episode {
                Text(series)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var scrubber: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { scrubbing ?? cast.position },
                    set: { scrubbing = $0 }
                ),
                in: 0...max(cast.duration, 1),
                onEditingChanged: { editing in
                    guard !editing, let value = scrubbing else { return }
                    cast.seek(to: value)
                    scrubbing = nil
                }
            )
            .disabled(cast.duration <= 0)
            HStack {
                Text(Self.clock(scrubbing ?? cast.position))
                Spacer()
                Text("-" + Self.clock(max(cast.duration - (scrubbing ?? cast.position), 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    /// The one thing on this screen the user actually operates, drawn the
    /// way the system's own TV Remote draws its buttons: three glass circles
    /// in one `GlassEffectContainer`, so they read as a single control
    /// surface rather than three glyphs floating on a sheet. `.interactive()`
    /// on each because each is a touch target. The track pickers below stay
    /// `.bordered` on purpose — they are inline menus on a flat background,
    /// and glass there would be glass for its own sake.
    private var transport: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 24) {
                Button { cast.skip(by: -10) } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title2.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .padding(14)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Back 10 seconds")

                Button { cast.togglePlayPause() } label: {
                    Image(systemName: cast.remoteState == .playing ? "pause.fill" : "play.fill")
                        .font(.largeTitle.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .padding(16)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(cast.remoteState == .playing ? "Pause" : "Play")

                Button { cast.skip(by: 10) } label: {
                    Image(systemName: "goforward.10")
                        .font(.title2.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .padding(14)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Forward 10 seconds")
            }
            .buttonStyle(.plain)
        }
        .overlay(alignment: .center) {
            if cast.remoteState == .buffering {
                ProgressView()
            }
        }
    }

    /// Menus rather than a custom picker, and hidden entirely when there is
    /// nothing to choose — the receiver often carries one audio track and no
    /// side-loaded text.
    ///
    /// Side by side at the default sizes; one column once both menus outgrow
    /// a phone row at accessibility type sizes. The transport glyph boxes
    /// above stay fixed on purpose.
    private var trackPickers: some View {
        let layout: AnyLayout = FinletCastRemoteLayout.stacks(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if !cast.subtitleTracks.isEmpty {
                Menu {
                    Button("Off") { cast.selectSubtitle(trackID: nil) }
                    ForEach(cast.subtitleTracks) { track in
                        Button(track.name) { cast.selectSubtitle(trackID: track.trackID) }
                    }
                } label: {
                    Label("Subtitles", systemImage: "captions.bubble")
                }
            }
            if cast.audioTracks.count > 1 {
                Menu {
                    ForEach(cast.audioTracks) { track in
                        Button(track.displayName) {
                            Task { await cast.selectAudioTrack(index: track.index) }
                        }
                    }
                } label: {
                    Label("Audio", systemImage: "waveform")
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: Actions

    /// h:mm:ss past an hour, m:ss below it — there is no shared formatter in
    /// the project, and a DateComponentsFormatter per render is wasteful.
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, sec)
            : String(format: "%d:%02d", m, sec)
    }

    private var upNextTitle: String {
        cast.upNext.map { copy.castUpNext($0.name) } ?? ""
    }

    private var upNextPresented: Binding<Bool> {
        Binding(
            get: { cast.upNext != nil },
            set: { if !$0 { cast.dismissUpNext() } }
        )
    }

    /// Closing the remote leaves the TV playing — stopping the receiver is
    /// the picker's job, and a parent walking away from the phone should not
    /// kill the show the kids are watching.
    private func close() {
        cast.dismissUpNext()
        store.closePlayer()
    }

    /// "Continue on this device": drop the interrupted marker and let the
    /// normal player mount for the same target, which the host already does
    /// once `cast.session` and `interrupted` are both nil.
    private func handBack() {
        cast.interrupted = nil
    }
}

// MARK: - Track pickers at accessibility type sizes

enum FinletCastRemoteLayout {
    static func stacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }
}

// MARK: - FinletCastButton
// The way in. Hidden entirely until the SDK has actually found a receiver —
// a cast button on a network with no Chromecast is a control that can only
// disappoint, and `devicesAvailable` is exactly that signal.
//
// A plain SF Symbol rather than `GCKUICastButton`: the SDK's own button
// cannot be styled to sit in a SwiftUI toolbar, and tapping ours calls the
// same `presentDeviceDialog()` it would. The dialog handles connect when idle
// and disconnect when a session is live, so one control covers both.

struct FinletCastButton: View {
    @ObservedObject private var cast = FinletComposition.cast

    /// Non-nil → the player's glass circle, a member of the corner cluster
    /// whose namespace this is. Nil (the default, and the toolbar use on the
    /// detail screen) draws a plain glyph and lets the system chrome around
    /// it do the glass. The glass is applied INSIDE the `devicesAvailable`
    /// branch on purpose: a frame and a glass effect wrapped around this
    /// view from outside would still draw a blank disc when there is no
    /// receiver, which is exactly the control this view refuses to show.
    var glassNamespace: Namespace.ID?

    var body: some View {
        if cast.devicesAvailable {
            if let glassNamespace {
                button
                    .font(.body.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .padding(7)
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("cast", in: glassNamespace)
            } else {
                button
            }
        }
    }

    private var button: some View {
        Button {
            cast.presentDeviceDialog()
        } label: {
            Image(systemName: cast.session != nil ? "tv.fill" : "tv")
        }
        .accessibilityLabel(cast.session != nil ? "Casting — tap to manage" : "Cast to TV")
        .accessibilityIdentifier("cast-button")
    }
}
