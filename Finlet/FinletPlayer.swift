import SwiftUI
import AVKit
import AVFoundation

// MARK: - FinletPlayer
// The fork's playback surface: the SYSTEM player, plus the handful of
// overlays the system has no way to express.
//
// Until this landed, `store.play(item)` set `playerTarget` and nothing in the
// fork was watching it — every Play button in the app was a button that did
// nothing at all. That is what this file fixes, and it is the reason it also
// hosts the other two outcomes of `play()` (see `finletPlaybackHost`): the
// curfew panel and the group-play failure alert are raised by the same call,
// and a fork that mounts one but not the others just moves the silence.
//
// Why AVPlayerViewController rather than the 16 app's 995-line PlayerScreen:
// transport, scrubbing, PiP, AirPlay routing, the captions and audio menus for
// embedded tracks, remote/lock-screen controls, and every gesture and
// VoiceOver behavior around them are what the system already does, and does
// better than a hand-rolled copy. The 16 app keeps its custom chrome on the
// phone for a design reason the fork does not inherit (see RootView), and
// `NativePlayerScreen`
// is already the native path there for iPad grown-ups. The fork ships one
// look, so everyone gets the native one.
//
// NOTHING here re-decides a playback rule. `PlayerModel` (unchanged,
// now compiled into this target — see project.yml) owns resume,
// progress reporting, next-episode chaining, media-segment skips, trickplay,
// track selection, the stall watchdog and the diagnostics; `AppStore` owns
// rating filtering, the curfew, and autoplay-next. This file resolves nothing
// and judges nothing.

struct FinletPlayerScreen: View {
    let target: PlayerTarget

    /// Owned by `FinletPictureInPicture`, not by this view: the cover goes
    /// down while the video plays in the PiP window, and the engine must
    /// outlive it. One engine per item, exactly as `@StateObject` gave.
    @ObservedObject var model: PlayerModel

    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// One namespace for the corner cluster so its glass shapes morph in
    /// and out together as track menus appear and the cast receiver comes
    /// and goes (see `cornerControls`).
    @Namespace private var chromeNamespace

    /// `model.isStalled`, held back by `stallHUDDelay` — see `stallHUD`.
    /// View-local on purpose: the model's flag is the shared engine's and
    /// feeds the watchdog, which must not wait; only the DRAWING waits.
    @State private var showStallHUD = false

    /// Pinned like the rest of the fork (see FinletShell) — wording only.
    private var copy: AppCopy { AppCopy(mode: .grownup) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            FinletVideoPlayer(
                player: model.player,
                // Playback speed is a grown-up control in the 16 app
                // (`PlayerModel.setPlaybackRate` refuses for a kid profile).
                // AVKit's own speed menu would hand a kid the same dial from
                // the other side, so it is withheld by IDENTITY — never by
                // appearance. Grown-ups get the system menu, and the model's
                // `reconcileExternalRate` persists whatever they pick, so the
                // choice still sticks per profile exactly as it does in the
                // custom transport.
                allowsSpeedControl: store.profileIsGrownUp
            )
            .ignoresSafeArea()

            overlays
        }
        // The overlays live on top of video and the system's own dark
        // transport, so they are dark whatever the device is set to. This is
        // not a second theme: it is the one place in the fork where the
        // background is a picture rather than a system material, and AVKit's
        // chrome makes the same call for the same reason.
        .environment(\.colorScheme, .dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // Started from an UNSTRUCTURED task, not `.task`. `.task` ties the
        // work to the view's lifetime, and the remount described below
        // cancels it mid-flight: the PlaybackInfo request came back as
        // NSURLErrorCancelled and the engine, already latched by
        // `hasStarted`, would not try again. `start()` is one-shot by design
        // (`hasStarted` here, `didTeardown` inside), so a second onAppear is
        // a no-op and teardown is what stops the work — exactly the contract
        // the model was written to.
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            Task { await model.start(store: store, target: target) }
        }
        // Teardown is conditional, and that condition is load-bearing.
        // `.fullScreenCover` mounts its content, then IMMEDIATELY unmounts
        // and remounts it while the presentation settles — measured here as
        // an onAppear/onDisappear/onAppear inside 20ms on a fresh launch. An
        // unconditional teardown in that gap kills the engine before it has
        // resolved a URL, and `PlayerModel` is deliberately one-shot
        // (`hasStarted` and `didTeardown` both latch), so the remounted view
        // reuses the same dead @StateObject and the screen sits on a spinner
        // forever. That was the first thing this player did, and no build
        // error would ever have said so.
        //
        // The honest test is whether the STORE still wants this item played.
        // It does during the remount; it does not when the player closed
        // (target nil) or when Up Next chained to the next episode (target
        // swapped, which is also the moment the old engine must go).
        //
        // The same test is what lets the cover go down for Picture in
        // Picture: the target is unchanged, so nothing is torn down and the
        // engine (held by FinletPictureInPicture) keeps playing.
        .onDisappear {
            guard store.playerTarget?.item.id != target.item.id else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            model.teardown()
        }
        .onChange(of: store.networkAvailable) { _, online in
            // Wifi came back while parked on the stall or error panel —
            // recover without demanding a tap.
            if online { model.networkBecameReachable() }
        }
        // The stall HUD waits out a blip before it draws — see `stallHUD`.
        // `.task(id:)` cancels the pending reveal the moment the stall
        // clears, so a one-second hiccup never shows anything at all.
        .task(id: model.isStalled) {
            guard model.isStalled else {
                showStallHUD = false
                return
            }
            try? await Task.sleep(for: Self.stallHUDDelay)
            guard !Task.isCancelled, model.isStalled else { return }
            showStallHUD = true
        }
        // Up Next artwork, ahead of Up Next. Once the first frame is up the
        // video pipeline has what it needs, and the next episode's thumb
        // is one small image — fetched now, it is in the cache by the time
        // the card appears, so the card lands with art rather than with a
        // blurhash that sharpens a beat later. Agreement 5, applied to the
        // one card in the player that shows a picture.
        .onChange(of: model.isLoading) { _, loading in
            if !loading { prefetchUpNextArtwork() }
        }
        .animation(.easeInOut(duration: 0.2), value: model.skipPillLabel)
        .animation(.easeInOut(duration: 0.2), value: model.skipToast)
        .animation(.easeInOut(duration: 0.2), value: model.upNext)
        .animation(.easeInOut(duration: 0.2), value: showStallHUD)
    }

    /// How long a mid-stream stall runs before the HUD says so. AVPlayer
    /// reports `waitingToPlayAtSpecifiedRate` for buffer blips that resolve
    /// in well under a second, and one of
    /// those would flash the HUD over a painted frame for a moment.
    /// The watchdog's own escalation is untouched — it counts from the
    /// model's flag, not from this.
    static let stallHUDDelay: Duration = .milliseconds(750)

    /// The width the Up Next card asks `thumbImageURL` for. One constant,
    /// because the prefetch and the card must ask for the SAME url or the
    /// cache the prefetch warmed is never consulted.
    static let upNextThumbWidth = 480

    /// Kicks the next episode's thumb into `ImageLoader`'s cache. The
    /// lookup is the store's own `nextEpisode(after:)` — the same call the
    /// model makes when the episode ends, so this can never warm art for
    /// an episode the chain would not play. Fire-and-forget, like every
    /// other `prefetchArtwork` in the fork.
    private func prefetchUpNextArtwork() {
        Task { [weak store] in
            guard let store, let next = await store.nextEpisode(after: target.item),
                  let url = store.thumbImageURL(for: next, maxWidth: Self.upNextThumbWidth)
            else { return }
            ImageLoader.shared.prefetch([url])
        }
    }

    // MARK: Overlays

    @ViewBuilder private var overlays: some View {
        // A takeover panel replaces everything else: there is nothing useful
        // to skip, mute or route while the pipeline is broken.
        if let message = model.error {
            errorPanel(message)
        } else if model.stalledOut {
            stallPanel
        } else {
            // Before `start()` resolves a URL there is no AVPlayer for AVKit
            // to draw a spinner in — the screen would be plain black. Once
            // the player exists the system owns loading, so this steps aside
            // and only a genuine mid-playback stall speaks up.
            //
            // Two states, two shapes. Pre-roll there is nothing painted and
            // a bare spinner on black is the honest picture. A stall has a
            // frame behind it, so it gets the HUD — a glass panel, and only
            // once the stall has outlived a blip.
            if model.player == nil {
                bufferingIndicator
            } else if showStallHUD {
                stallHUD
            }

            if let next = model.upNext {
                upNextCard(next)
            } else if let label = model.skipPillLabel {
                skipPill(label)
            }

            // NO close button once AVKit has a player to draw chrome for:
            // its own X is the close affordance, and drawing a second one on
            // top of it was exactly that — two X buttons overlapping in the
            // same corner. iOS 26's AVKit added a close button to the
            // embedded control set; the 16 app's NativePlayerScreen uses this
            // same custom-X-over-AVPlayerViewController pattern and never
            // collided because iOS 16 drew none.
            //
            // Before the URL resolves there IS no AVPlayer, so AVKit draws
            // nothing and there would be no way out of a hung PlaybackInfo
            // call. That window is the only place this still belongs.
            if model.player == nil {
                closeButton
            }
            cornerControls

            if let toast = model.skipToast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    // HUD over video: bound the type so a long skip label
                    // stays a capsule, not a banner. The
                    // 30pt glyph boxes around it stay fixed on purpose.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    // A passive HUD: glass, but not `.interactive()` —
                    // nothing here responds to touch.
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 24)
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Pre-roll only: a spinner on black, before there is any player.
    private var bufferingIndicator: some View {
        ProgressView()
            .controlSize(.large)
            .tint(.white)
    }

    /// A mid-stream stall, over a frame that is already painted. Glass
    /// rather than bare text, because bare white text over a
    /// bright frame has nothing to sit on and reads as debris. The same passive
    /// HUD shape as `skipToast`: glass, not `.interactive()`, nothing to
    /// touch.
    private var stallHUD: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text(PlayerModel.bufferingMessage)
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .glassEffect(.regular, in: .rect(cornerRadius: 20, style: .continuous))
        .transition(.opacity)
        .allowsHitTesting(false)
        .accessibilityIdentifier("player-stall-hud")
    }

    /// The pre-roll escape hatch, and nothing more — see the condition at
    /// the call site. Top-leading, where AVKit puts its own once it has one,
    /// so the affordance does not move under the user when the video starts.
    ///
    /// Still routed through `finishAndClose()`: at this point `teardown()`
    /// has no `.onDisappear` to fire from yet, and an expired session has to
    /// land on the profile picker rather than the shell. Once AVKit's X takes
    /// over, that same work happens through the cover dismissing —
    /// `closePlayer()` nils the target, `.onDisappear` sees the change and
    /// calls `teardown()`, which is what files the final progress report.
    private var closeButton: some View {
        Button {
            model.finishAndClose()
        } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .frame(width: 30, height: 30)
                .padding(7)
        }
        .buttonStyle(.plain)
        // Alone in its corner, so no container: there is nothing for it to
        // merge with.
        .glassEffect(.regular.interactive(), in: .circle)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("player-close")
    }

    // MARK: Corner cluster

    /// The top-trailing controls as ONE group: the server-side track menus
    /// and the cast hand-off. They used to be two overlays aimed at the
    /// same corner and kept apart by a 56pt trailing offset that only
    /// budgeted for one menu — with both menus and a receiver on the
    /// network they overlapped. One `HStack` in one `GlassEffectContainer`
    /// is how the system's own players group corner chrome: the shapes
    /// sample the video together and morph rather than pop when a member
    /// appears or leaves. Each member is `.interactive()` because each is
    /// something the user touches.
    private var cornerControls: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 10) {
                serverTrackMenus
                // Hand off mid-playback: starting a session swaps this
                // whole screen for the remote (see finletPlaybackHost).
                // The namespace opts it into the cluster's glass; the view
                // applies it inside its own "is there a receiver" check, so
                // no receiver means no disc at all — see FinletCastButton.
                FinletCastButton(glassNamespace: chromeNamespace)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    // MARK: Server-side track switches

    /// Only the tracks AVKit cannot reach. A remuxed or transcoded stream
    /// exposes ONE audio track and at most one subtitle to AVPlayer, so the
    /// system's own menus physically cannot offer the rest — those switches
    /// have to go back to the server. Embedded tracks on a direct-played file
    /// stay with the system menus, which is why this filters on
    /// `streamIndex != nil` rather than listing everything twice.
    private var subtitleServerChoices: [PlayerModel.SubtitleChoice] {
        model.subtitleChoices.filter { $0.streamIndex != nil }
    }

    private var audioServerChoices: [PlayerModel.AudioChoice] {
        model.audioChoices.filter { $0.streamIndex != nil }
    }

    /// Members of `cornerControls` — no layout of their own.
    @ViewBuilder private var serverTrackMenus: some View {
        if !subtitleServerChoices.isEmpty {
            Menu {
                ForEach([PlayerModel.SubtitleChoice.off] + subtitleServerChoices) { choice in
                    Button {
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
                    .font(.body.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .padding(7)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID("subtitles", in: chromeNamespace)
            .accessibilityLabel("Subtitles")
            .accessibilityIdentifier("player-subtitles")
        }

        if !audioServerChoices.isEmpty {
            Menu {
                ForEach(model.audioChoices) { choice in
                    Button {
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
                Image(systemName: "speaker.wave.2")
                    .font(.body.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .padding(7)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .glassEffectID("audio", in: chromeNamespace)
            .accessibilityLabel("Audio language")
            .accessibilityIdentifier("player-audio")
        }
    }

    // MARK: Skip intro / skip credits

    /// Bottom-trailing, clear of the system transport, which is where the
    /// platform's own players put it. Driven entirely by
    /// `PlayerModel.skipPillLabel` (Media Segments API) — the pill appears
    /// and disappears on playhead position, so there is no visibility state
    /// of our own to get out of sync.
    private func skipPill(_ label: String) -> some View {
        Button {
            model.skipActiveSegment()
        } label: {
            Label(label, systemImage: "forward.fill")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        // A single floating action, the shape the platform's own players
        // give it. Regular rather than tinted: the pill sits on whatever
        // the video is doing, and glass is what keeps it legible there.
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 20)
        .padding(.bottom, 96)
        .transition(.opacity)
        .accessibilityIdentifier("player-skip-segment")
    }

    // MARK: Up next

    /// Next-episode autoplay. The countdown, the chaining and the "returns to
    /// credits" distinction are all the model's; this only draws them.
    ///
    /// The thumb is the tvOS panel's, phone-sized: the same
    /// `thumbImageURL` / `localThumbImageURL` / blurhash trio every card
    /// in the fork draws with, so a downloaded next episode shows its
    /// cached art offline and an online one shows the still the Home row
    /// already fetched. Text alone is not enough: a card that
    /// says "Ep 2" tells a kid who cannot read yet nothing at all.
    private func upNextCard(_ next: MediaItem) -> some View {
        let stacks = FinletUpNextLayout.stacks(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        let buttonsLayout: AnyLayout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return HStack(alignment: .top, spacing: 14) {
            ItemImageView(
                remoteURL: store.thumbImageURL(for: next, maxWidth: Self.upNextThumbWidth),
                localURL: store.localThumbImageURL(for: next),
                seedText: next.seriesName ?? next.name,
                aspect: 16.0 / 9.0,
                blurHash: next.thumbBlurHash
            )
            .frame(width: 128, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text("Up Next")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(next.indexNumber.map { "Ep \($0): \(next.name)" } ?? next.name)
                    .font(.headline)
                    .lineLimit(FinletUpNextLayout.titleLineLimit(
                        isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                    ))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Starting in \(max(1, model.upNextSecondsLeft))…")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                buttonsLayout {
                    Button {
                        model.playUpNextNow()
                    } label: {
                        Label(copy.upNextPlayNow, systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("player-upnext-play")

                    Button(
                        model.upNextReturnsToCredits ? copy.upNextWatchCredits : copy.upNextDone
                    ) {
                        model.cancelUpNext()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("player-upnext-cancel")
                }
                .padding(.top, 2)
            }
        }
        .padding(20)
        .frame(maxWidth: 420, alignment: .leading)
        // The panel is the glass; the two buttons inside it stay bordered,
        // because glass on glass is the thing to avoid and the panel is
        // not itself something the user touches.
        .glassEffect(.regular, in: .rect(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(20)
        .transition(.opacity)
        .accessibilityIdentifier("player-upnext")
    }

    // MARK: Failure panels

    /// A long stall the watchdog gave up on. `ContentUnavailableView` is the
    /// system's shape for "there is nothing to show and here is why", which
    /// is exactly what a dead pipeline is.
    private var stallPanel: some View {
        ContentUnavailableView {
            Label(PlayerModel.stallMessage, systemImage: "wifi.exclamationmark")
        } actions: {
            Button(copy.tryAgain) { model.retry() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("player-retry")
            Button(copy.goBack) { model.finishAndClose() }
                .accessibilityIdentifier("player-stall-back")
        }
        .accessibilityIdentifier("player-stall")
    }

    /// `canRetryFromError` is false for an auth failure — retrying with a
    /// dead token can only fail again, and `finishAndClose()` routes that
    /// case to the profile picker so a real token can be fetched. When there
    /// is nothing to retry, "Go back" IS the primary action.
    private func errorPanel(_ message: String) -> some View {
        ContentUnavailableView {
            Label(message, systemImage: "exclamationmark.triangle")
        } actions: {
            if model.canRetryFromError {
                Button(copy.tryAgain) { model.retryFromError() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("player-error-retry")
                Button(copy.goBack) { model.finishAndClose() }
                    .accessibilityIdentifier("player-error-back")
            } else {
                Button(copy.goBack) { model.finishAndClose() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("player-error-back")
            }
        }
        .accessibilityIdentifier("player-error")
    }
}

// MARK: - AVPlayerViewController host

/// The system player. PiP and the Now Playing info centre are AVKit's here —
/// `PlayerModel.enableNowPlaying()` is deliberately NOT called, because the
/// two would fight over the same lock-screen controls. That is the same split
/// `NativePlayerScreen` makes, and it is only safe because nothing in the fork
/// arms the sleep timer: `bedtimeReached` (the one state the model's own
/// remote-command handlers exist to protect) can never fire here.
private struct FinletVideoPlayer: UIViewControllerRepresentable {
    var player: AVPlayer?
    var allowsSpeedControl: Bool

    /// The controller comes from `FinletPictureInPicture` (PiP flags and the
    /// delegate are set there): restoring from the PiP window must put the
    /// SAME instance back on screen.
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = FinletPictureInPicture.shared.hostController()
        if controller.player !== player {
            controller.player = player
        }
        applySpeeds(to: controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
        applySpeeds(to: controller)
    }

    /// An empty `speeds` list removes the speed row from the system menu
    /// entirely. Withholding the control is the whole point: see the identity
    /// note at the call site.
    private func applySpeeds(to controller: AVPlayerViewController) {
        controller.speeds = allowsSpeedControl ? AVPlaybackSpeed.systemDefaultSpeeds : []
    }
}

/// AVKit's controller with one addition: it tells the orientation gate when
/// it has landed. `viewDidAppear` on the cover's content is the only signal
/// that the presentation transition is over — SwiftUI's `fullScreenCover`
/// has no completion — and the gate must not ask the phone to turn before
/// then (see FinletOrientation's header for the three-rotation wobble that
/// asking early produced). It is also the signal a PiP restore waits on
/// before telling AVKit the player is back. Nothing else is overridden; the
/// chrome, the gestures and PiP are still entirely AVKit's.
final class FinletPlayerViewController: AVPlayerViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        FinletOrientationGate.playerDidAppear()
        FinletPictureInPicture.shared.controllerDidAppear(self)
    }
}

// MARK: - Hosting

extension View {
    /// Mounts every outcome of `AppStore.play()`. One modifier, because the
    /// three are one decision: the store either starts a player, refuses on
    /// the curfew, or fails to find anything playable inside a group.
    func finletPlaybackHost() -> some View {
        modifier(FinletPlaybackHost())
    }
}

private struct FinletPlaybackHost: ViewModifier {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var cast = FinletComposition.cast
    @ObservedObject private var pip = FinletPictureInPicture.shared

    /// Set by the curfew panel's override button and consumed in the sheet's
    /// `onDismiss`. The gate CANNOT be raised while the curfew panel is still
    /// on screen: FinletShell hosts the one proof sheet, and a second sheet
    /// asked for while the first is still animating out simply never appears.
    /// So the override is sequential — panel down, then the gate.
    @State private var overrideAfterCurfew = false

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    func body(content: Content) -> some View {
        content
            // Live TV's player, hosted here for the same reason this one is:
            // a picture in the PiP window must outlive the screen it came from.
            .background(FinletLiveTVCoverHost())
            // Presented on a Bool with the target read INSIDE, for the reason
            // FinletEntryHost documents: SwiftUI does not exchange a
            // presented cover's content when an `item`'s identity changes,
            // and next-episode autoplay changes the target while the cover is
            // up. `.id(item.id)` inside is what actually rebuilds the screen —
            // and it must, because each episode needs a fresh `@StateObject`
            // engine (the outgoing one is torn down). RootView keys its
            // player the same way and for the same reason.
            .fullScreenCover(isPresented: playerPresented) {
                if let target = store.playerTarget {
                    // A live cast session takes the slot: Play went to the
                    // TV, so this device shows a remote rather than a second
                    // copy of the video. It also stays mounted through a
                    // session LOSS (`interrupted`) so the hand-back offer can
                    // run before the local player takes over.
                    if cast.session != nil || cast.interrupted != nil {
                        FinletCastRemoteScreen(target: target)
                            .id(target.item.id)
                    } else {
                        FinletPlayerScreen(target: target, model: pip.engine(for: target))
                            .id(target.item.id)
                    }
                }
            }
            // Landscape is allowed only while the player is up, and this is
            // the signal that says so: the same `playerTarget` that mounts
            // the cover, watched from the same place. Driving it from the
            // player view's own onAppear/onDisappear instead would tie a
            // window-level permission to a view lifecycle that also fires on
            // the next-episode remount — a rotation flicker between episodes.
            // RootView:53 drives the 16 app's gate off the same value.
            .onChange(of: store.playerTarget?.item.id) { _, id in
                // A different item (or none) finishes the engine held for
                // the old one — including one playing in the PiP window.
                pip.playerTargetChanged(to: id)
                // Casting replaces the local player with the portrait remote,
                // so the landscape window closes with it — the same condition
                // RootView:53 uses. So does PiP: the shell is back on screen.
                updateOrientationGate()
                cast.notePlayerTargetChanged(store.playerTarget)
            }
            // A session ending mid-item hands playback back to this device.
            .onChange(of: cast.session != nil) { _, casting in
                // The engine is no longer the cover's to keep alive, so it
                // must be stopped here or it plays on behind the remote.
                if casting { pip.endLocalPlayback() }
                updateOrientationGate()
            }
            // Into the PiP window (portrait shell) and back (landscape).
            .onChange(of: pip.isMinimized) { _, _ in
                updateOrientationGate()
            }
            // Bedtime curfew. `play()` raises this INSTEAD of playing, so a
            // fork that did not host it turned a curfewed tap into silence —
            // and left `grantCurfewException`, the parent-proofed override,
            // with no way to be reached at all. The rule itself is the
            // store's; this is the wind-down screen it needs.
            .sheet(isPresented: curfewPresented, onDismiss: raiseDeferredOverride) {
                FinletCurfewSheet(onOverride: {
                    overrideAfterCurfew = true
                    // Lowered through the FLAG the getter reads, not through
                    // `dismissCurfewPanel()`: that clears `curfewBlockedItem`,
                    // and the item is what `grantCurfewException()` plays. A
                    // getter-driven dismissal skips the binding's setter, the
                    // same way the proof sheet in FinletShell does.
                    store.showCurfewPanel = false
                })
            }
            // The other silent failure at the same choke point: a series or
            // box set whose Play finds no playable child sets `downloadError`
            // and returns. RootView answers it with an alert; without one,
            // a hero Play is a dead button.
            .alert(
                store.downloadError ?? "",
                isPresented: Binding(
                    get: { store.downloadError != nil },
                    set: { if !$0 { store.downloadError = nil } }
                )
            ) {
                Button(copy.ok, role: .cancel) {}
            }
    }

    /// Dismissal routes through `closePlayer()` rather than nilling the
    /// target, so the session-scoped sleep timer is cleared with it — the
    /// same reason FinletShell's proof sheet binds through
    /// `cancelParentProof()`. A gesture must not be able to strand state.
    ///
    /// The cover is also down while the video plays in the PiP window — the
    /// target stays set (the store still wants it played), so the getter
    /// says so and the setter must not read that dismissal as a close.
    private var playerPresented: Binding<Bool> {
        Binding(
            get: { store.playerTarget != nil && !pip.isMinimized },
            set: { presented in
                if !presented && !pip.isMinimized { store.closePlayer() }
            }
        )
    }

    private func updateOrientationGate() {
        FinletOrientationGate.setPlayerActive(
            store.playerTarget != nil && cast.session == nil && !pip.isMinimized
        )
    }

    private var curfewPresented: Binding<Bool> {
        Binding(
            get: { store.showCurfewPanel },
            set: { presented in
                // Swipe-down: the panel is refused, so the blocked item goes
                // with it. The override path never reaches here (see above).
                if !presented { store.dismissCurfewPanel() }
            }
        )
    }

    /// Runs once the curfew panel is actually off screen. `requestParentProof`
    /// keeps its own fast path — an already-open grown-up window grants
    /// straight away and no gate is raised at all — so this must go through
    /// the store rather than presenting a gate itself.
    private func raiseDeferredOverride() {
        guard overrideAfterCurfew else { return }
        overrideAfterCurfew = false
        store.requestParentProof(reason: copy.curfewOverrideReason) {
            store.grantCurfewException()
        }
    }
}

// MARK: - Curfew wind-down

/// Raised when `play()` lands outside a kid profile's allowed watch window.
/// Presentation only: `curfewAllowsPlayback` decided, `grantCurfewException`
/// grants, and the override is proof-gated exactly as the 16 app's panel
/// gates it — the fork must not make the way past bedtime any easier.
struct FinletCurfewSheet: View {
    @EnvironmentObject private var store: AppStore

    /// Asks the host to lower this panel and then raise the gate. The gate
    /// itself is never presented from here — see the host's comment.
    let onOverride: () -> Void

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    var body: some View {
        ContentUnavailableView {
            Label(copy.curfewTitle, systemImage: "moon.stars.fill")
        } description: {
            Text(copy.curfewMessage)
        } actions: {
            Button(copy.curfewOkay) { store.dismissCurfewPanel() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("curfew-okay")

            // Watching past bedtime is a PARENTAL decision, so it goes
            // through the gate — and it stays a low-emphasis, plain button,
            // because the fork must not make the way past bedtime look like
            // the expected answer.
            Button(copy.curfewOverride, action: onOverride)
                .accessibilityIdentifier("curfew-override")
        }
        .accessibilityIdentifier("curfew-panel")
    }
}

// MARK: - Up Next at accessibility type sizes

/// The Up Next card's Dynamic Type decisions, off the view so they can be
/// pinned: title clamp lifts, and the two action buttons stack rather than
/// compress inside the maxWidth card.
enum FinletUpNextLayout {
    static func stacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }

    static func titleLineLimit(isAccessibilitySize: Bool) -> Int? {
        isAccessibilitySize ? nil : 2
    }
}
