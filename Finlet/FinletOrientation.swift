import SwiftUI
import UIKit

// MARK: - FinletOrientationGate
// Landscape, but only while the player is up.
//
// The fork shipped without this and nobody could see it, because a screenshot
// of a portrait app looks like a portrait app. Launching straight into the
// player against the mock server is what showed it: the video drew as a
// 16:9 strip in the middle of a portrait screen, and the scene log said
// `Scene updated orientation preferences: none -> ( Pu )` — portrait upright,
// and nothing else, forever. A phone that cannot turn is a phone that cannot
// watch a movie, which makes this the one genuinely broken thing in the core
// content path rather than a refinement of it.
//
// The 16 app has always had this (`OrientationGate` in MovieTimeApp.swift,
// driven from RootView:53). The fork excludes that file — it is the 16 app's
// composition root — so the gate could not be imported, only restated. This
// is the same three moving parts in the same shapes, and deliberately not an
// improvement on them:
//
//   1. the delegate answers `supportedInterfaceOrientationsFor` per window,
//   2. `setPlayerActive` flips a static and asks UIKit to re-ask,
//   3. deactivating SNAPS BACK to portrait before it re-asks.
//
// (3) is the one that looks optional and is not. The shell behind the player
// is portrait-only; without the snap-back a phone left in landscape when the
// player closes lands on a Home screen that has no landscape layout, and
// UIKit will not rotate it back on its own because nothing asked it to.
//
// And a fourth, which the 16 app does NOT have:
//
//   4. the player TURNS the window to landscape once it is on screen.
//
// Widening the mask only says what is now allowed; it does not turn
// anything. UIKit re-asks, sees landscape is permitted, and leaves the
// window where the phone physically is — which for a phone held upright
// (every kid on a sofa, and every simulator, which is never rotated) is
// still portrait, with the video drawn as a strip across the middle third.
// The gate had shipped, the mask was right, and the
// phone still never turned. The player is a landscape surface, so the app
// asks for landscape — but WHEN it asks matters, and the obvious moment is
// wrong. Asking from `setPlayerActive`, the instant the cover is requested,
// was tried and logged: the window turned, UIKit then narrowed the scene's
// preferences back to portrait for the length of the cover's presentation
// transition (a modal in flight does not rotate), snapped the window back,
// and turned it again once the transition ended — three rotations in a
// second. `playerDidAppear` is the cover's content saying the transition is
// over, and asking there is one rotation of a black pre-roll screen that
// nobody sees move.
//
// The Info.plist does NOT need landscape added for this to work, which is
// worth writing down because it is the obvious first thing to try. The 16
// app's plist is `UIInterfaceOrientationPortrait` alone on iPhone too, and it
// rotates in the player anyway: the plist declares what the APP supports and
// the delegate answers for a WINDOW inside that, with the delegate winning.
// Widening the plist instead would let the shell rotate as well, which is the
// bug this exists to prevent.

enum FinletOrientationGate {
    private(set) static var playerIsOnScreen = false

    /// iPad is landscape throughout and never consults this; the guard keeps
    /// an iPad from paying for a phone's state change. The 16 app guards on
    /// the same idiom check for the same reason.
    ///
    /// Its second condition — `active != playerIsOnScreen` — is not a
    /// micro-optimisation. `requestGeometryUpdate` on a scene that is already
    /// portrait still animates, so a redundant deactivate is a visible twitch.
    static func setPlayerActive(_ active: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              active != playerIsOnScreen else { return }
        playerIsOnScreen = active
        if !active, let turn = turnRequest(idiom: .phone, playerIsOnScreen: false) {
            // Snap back upright — the shell behind the player is portrait-only.
            activeScene?.requestGeometryUpdate(.iOS(interfaceOrientations: turn))
        }
        refreshSupportedOrientations()
    }

    /// The player's own view controller has appeared — the cover's
    /// presentation transition is over and rotation is unlocked. Turn now,
    /// if the gate is open and the phone is not already sideways. The second
    /// guard is what makes this safe to call more than once: AVKit re-fires
    /// `viewDidAppear` after Picture in Picture hands the video back, and a
    /// phone the viewer has meanwhile turned upright on purpose is left
    /// there — `requestGeometryUpdate` for the orientation a scene already
    /// has still animates, and one for a different one would fight them.
    ///
    /// Re-asks before it asks: the scene's preferences were narrowed for
    /// the transition, and a geometry request outside them is refused.
    static func playerDidAppear() {
        guard let scene = activeScene, playerIsOnScreen,
              let turn = turnRequest(idiom: UIDevice.current.userInterfaceIdiom, playerIsOnScreen: true),
              !scene.effectiveGeometry.interfaceOrientation.isLandscape
        else { return }
        refreshSupportedOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: turn))
    }

    /// What the delegate answers. Split out so the rule can be read (and
    /// tested) without a UIWindow: the mask is a pure function of the idiom
    /// and whether the player is up.
    static func mask(idiom: UIUserInterfaceIdiom, playerIsOnScreen: Bool) -> UIInterfaceOrientationMask {
        guard idiom == .phone else { return .landscape }
        return playerIsOnScreen ? .allButUpsideDown : .portrait
    }

    /// The orientation the app ASKS for, or nil when it asks for nothing.
    /// Split out for the same reason as `mask`: the request is the
    /// decision, `requestGeometryUpdate` is plumbing. A phone turns to
    /// landscape once the player is on screen (either side — the system
    /// picks the one closest to how the phone is held) and back to portrait
    /// when it goes; an iPad is never asked to turn.
    static func turnRequest(idiom: UIUserInterfaceIdiom, playerIsOnScreen: Bool) -> UIInterfaceOrientationMask? {
        guard idiom == .phone else { return nil }
        return playerIsOnScreen ? .landscape : .portrait
    }

    private static func refreshSupportedOrientations() {
        activeScene?.keyWindow?.rootViewController?
            .setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

// MARK: - The delegate

/// The fork's only AppDelegate, and it exists for exactly one callback.
/// `supportedInterfaceOrientationsFor` has no SwiftUI equivalent — the scene
/// modifiers that look like one either fix an orientation or request a
/// rotation, neither of which is "widen what is allowed, for this window,
/// while a condition holds".
final class FinletAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        FinletOrientationGate.mask(
            idiom: UIDevice.current.userInterfaceIdiom,
            playerIsOnScreen: FinletOrientationGate.playerIsOnScreen
        )
    }
}
