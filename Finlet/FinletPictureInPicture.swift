import SwiftUI
import AVKit

// MARK: - FinletPictureInPicture
// In-app Picture in Picture: the video shrinks to the corner AND the player
// gets out of the way, so the rest of Finlet can be browsed while it plays.
// Tapping the PiP window's restore button brings the full player back.
//
// AVKit already did PiP before this (the button, and swipe-home auto-PiP via
// the `audio` background mode), but the full-screen cover stayed up behind
// it — a black "playing in Picture in Picture" placeholder with no way past
// it except closing the player, which tore the engine down and ended PiP.
//
// The fix is ownership. A cover's content dies when the cover goes down, so
// the engine (`PlayerModel`) and AVKit's controller now live HERE, one per
// `playerTarget` item, and the screen borrows them. Closing the cover for PiP
// (`isMinimized`) no longer ends anything; the store's `playerTarget` stays
// set throughout, because the store still wants the item played — which also
// means every path that ends playback (`closePlayer`, an aged-out grown-up
// session, an auth failure, a new Play) ends PiP with it, through
// `playerTargetChanged`. Nothing here re-decides a playback rule.
//
// AVPlayerViewController ties PiP to the controller instance, so restoring
// must hand back the SAME controller (Apple's "Adopting Picture in Picture in
// a Standard Player"). The parked one is reused once it is out of the old
// cover's hierarchy; until then (the cover's mount/unmount/remount wobble,
// see FinletPlayerScreen.onDisappear) a fresh one is made.
//
// Accepted limitation, same as the 16 app's PiPCoordinator: PiP does not
// survive the Up Next boundary. The next episode is a new engine with a new
// AVPlayer, so the player comes back full screen for it instead.

@MainActor
final class FinletPictureInPicture: NSObject, ObservableObject {
    static let shared = FinletPictureInPicture()

    /// The player is in the PiP window and the cover is down.
    @Published private(set) var isMinimized = false

    private var itemID: String?
    private var engine: PlayerModel?
    private var controller: FinletPlayerViewController?
    /// AVKit's restore handler, held until the controller is back on screen.
    private var pendingRestore: ((Bool) -> Void)?

    /// The engine for `target`: the live one when it is the same item (the
    /// cover's remount, a restore from PiP), otherwise a fresh one. Not
    /// @Published — this is called from the cover's body.
    func engine(for target: PlayerTarget) -> PlayerModel {
        if let engine, itemID == target.item.id { return engine }
        releaseEngine()
        let fresh = PlayerModel()
        engine = fresh
        itemID = target.item.id
        return fresh
    }

    /// The controller to host the current engine's video in. See the header
    /// for why it is reused only once it has no parent.
    func hostController() -> FinletPlayerViewController {
        if let controller, controller.parent == nil, controller.presentingViewController == nil {
            return controller
        }
        let fresh = FinletPlayerViewController()
        fresh.allowsPictureInPicturePlayback = true
        fresh.canStartPictureInPictureAutomaticallyFromInline = true
        fresh.updatesNowPlayingInfoCenter = true
        fresh.delegate = self
        controller = fresh
        return fresh
    }

    /// The store's `playerTarget` moved. Anything but the item we hold means
    /// that engine is finished — and if it was in the PiP window, the window
    /// goes too (and the cover comes back for a new item).
    func playerTargetChanged(to id: String?) {
        guard id != itemID else { return }
        releaseEngine()
    }

    /// Casting took over: the local video must stop, not keep playing behind
    /// the remote. A hand-back later remounts the screen, which gets a fresh
    /// engine for the same item.
    func endLocalPlayback() {
        releaseEngine()
    }

    /// The controller is back in a window — finish a pending restore.
    func controllerDidAppear(_ appeared: FinletPlayerViewController) {
        guard appeared === controller, let handler = pendingRestore else { return }
        pendingRestore = nil
        handler(true)
    }

    private func releaseEngine() {
        engine?.teardown()
        // Clearing the player is what closes a PiP window still showing it.
        controller?.player = nil
        engine = nil
        controller = nil
        itemID = nil
        // Guarded: this also runs from the cover's body (a new item), where
        // publishing an unchanged value would still be a publish.
        if isMinimized { isMinimized = false }
        if let handler = pendingRestore {
            pendingRestore = nil
            handler(false)
        }
    }
}

extension FinletPictureInPicture: AVPlayerViewControllerDelegate {
    /// AVKit's own dismissal only knows a controller presented modally; ours
    /// sits inside a SwiftUI cover, which `isMinimized` lowers instead.
    nonisolated func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(
        _ playerViewController: AVPlayerViewController
    ) -> Bool {
        false
    }

    nonisolated func playerViewControllerWillStartPictureInPicture(
        _ playerViewController: AVPlayerViewController
    ) {
        MainActor.assumeIsolated {
            guard playerViewController === controller else { return }
            isMinimized = true
        }
    }

    nonisolated func playerViewController(
        _ playerViewController: AVPlayerViewController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        MainActor.assumeIsolated {
            guard playerViewController === controller else { return }
            isMinimized = false
        }
    }

    nonisolated func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated {
            guard playerViewController === controller, isMinimized else {
                completionHandler(true)
                return
            }
            // Raise the cover; `controllerDidAppear` answers AVKit once the
            // controller is actually in a window to animate back into.
            pendingRestore = completionHandler
            isMinimized = false
        }
    }

    /// PiP ended WITHOUT a restore — the window's own close button. That is
    /// the viewer leaving the video, so it closes like the player's X does:
    /// final report, then the store's close.
    nonisolated func playerViewControllerDidStopPictureInPicture(
        _ playerViewController: AVPlayerViewController
    ) {
        MainActor.assumeIsolated {
            guard playerViewController === controller, isMinimized, pendingRestore == nil else { return }
            engine?.finishAndClose()
        }
    }
}
