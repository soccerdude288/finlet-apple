import SwiftUI

// MARK: - Live TV session (iOS / iPadOS)
//
// The open Live TV player, held ABOVE the screen that shows it, so the
// picture can go into the Picture in Picture window while the rest of Finlet
// is browsed — the same move FinletPictureInPicture makes for the VOD player.
// The engine (`FinletLiveTVPlayback`) used to be the player screen's
// @StateObject, and a full-screen cover's content dies when the cover goes
// down, taking the tuner with it.
//
// The cover itself is hosted at the shell (`finletPlaybackHost`), not by the
// Live TV tab: a viewer in PiP may be on Home when they tap restore, and the
// guide screen that tuned the channel is no longer mounted then.
//
// Restore vs close: VLCKit 4 reports only "PiP stopped", not why, and AVKit
// pauses the media for both. The engine watches AVKit's restore request
// itself (`pictureInPictureRestoreRequested`); a stop with one brings the
// player back, a stop without one (the window's X) closes it.

@MainActor
final class FinletLiveTVSession: ObservableObject {
    static let shared = FinletLiveTVSession()

    struct Current: Identifiable {
        let id = UUID()
        let channel: LiveTVChannel
        let playback: FinletLiveTVPlayback
        let guide: FinletLiveTVGuideModel
    }

    @Published private(set) var current: Current?
    /// The picture is in the PiP window and the cover is down.
    @Published private(set) var isMinimized = false

    /// Opens the player on `channel`, closing whatever was open before.
    func open(
        channel: LiveTVChannel,
        api: LiveTVAPI,
        guide: FinletLiveTVGuideModel,
        isAllowed: @escaping () -> Bool
    ) {
        close()
        let playback = FinletLiveTVPlayback(api: api, isAllowed: isAllowed)
        playback.onPictureInPictureChange = { [weak self, weak playback] started in
            guard let self, let playback, playback === self.current?.playback else { return }
            self.pictureInPictureChanged(started, playback: playback)
        }
        current = Current(channel: channel, playback: playback, guide: guide)
    }

    /// Releases the tuner and takes the player (and any PiP window) down.
    /// Safe to call when nothing is open.
    func close() {
        current?.playback.stop()
        current = nil
        isMinimized = false
    }

    private func pictureInPictureChanged(_ started: Bool, playback: FinletLiveTVPlayback) {
        if started {
            isMinimized = true
            return
        }
        guard isMinimized else { return }
        // Closed from the PiP window: nobody is watching. From the
        // background there is nothing to restore into either.
        if playback.pictureInPictureRestoreRequested,
           UIApplication.shared.applicationState != .background {
            isMinimized = false
        } else {
            close()
        }
    }
}

// MARK: - Hosting

/// The Live TV player cover, mounted once at the shell by
/// `finletPlaybackHost`. Kept on its own (clear) view so it never shares a
/// presentation slot with the VOD player's cover.
struct FinletLiveTVCoverHost: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var session = FinletLiveTVSession.shared

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .fullScreenCover(isPresented: presented) {
                if let current = session.current {
                    FinletLiveTVPlayerScreen(
                        playback: current.playback,
                        guide: current.guide,
                        channel: current.channel,
                        close: { session.close() }
                    )
                    .environmentObject(store)
                }
            }
            // Starting a show stops live: two pictures talking over each
            // other is never what pressing Play meant.
            .onChange(of: store.playerTarget?.item.id) { _, id in
                if id != nil { session.close() }
            }
            // Live TV is a grown-up's, and the tuner was opened for THIS
            // profile; a switch (or an aged-out session) ends it, PiP too.
            .onChange(of: store.profile?.id) { _, _ in session.close() }
            .onChange(of: store.profileIsGrownUp) { _, grownUp in
                if !grownUp { session.close() }
            }
    }

    private var presented: Binding<Bool> {
        Binding(
            get: { session.current != nil && !session.isMinimized },
            set: { shown in
                if !shown && !session.isMinimized { session.close() }
            }
        )
    }
}
