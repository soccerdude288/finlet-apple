import SwiftUI

// MARK: - FinletSettingsGate
// The ENTRY gate: the wall a kid profile meets where Settings would be.
//
// This closes the half of `settingsAccessGranted` the fork never had.
// `profile?.isGrownUp == true` has worked since the profile picker landed
// (a69b1a3); `settingsUnlocked` did not, because the only `openGate()` call in
// the fork was `FinletLaunchHooks`, DEBUG-only in full since 3992197. So a
// grown-up on a KID profile had no way in at all, and the fork's only answer
// was "go back and switch profiles" — a real regression against the 16 app,
// where solving one arithmetic problem opens a timed window.
//
// PRESENTATION ONLY, on the same terms as FinletProofSheet — which is
// literally what draws it. `unlockSettings(answer:guess:)` already calls
// `openGate()` itself on success, so there is nothing for this file to decide:
// no new predicate, no new policy branch, no second copy of the 3-strike
// ladder. It chooses a chrome and a reason string.
//
// THE SHAPE IS THE 16 APP'S, DELIBERATELY. All three of its settings screens
// render the gate INLINE, in place of the content, rather than presenting it
// over a visible screen (`SettingsScreen:31`, `PhoneSettingsScreen:27`,
// `TVSettingsScreen:34`). PhoneShell additionally refuses the tab switch, but
// that is a phone-tab-bar affordance the system TabView owns here — and the
// inline wall is the one that cannot be bypassed, which is why it is the
// backstop in all three. The fork takes the wall and lets the tab switch land.
//
// The reason string reproduces the 16 app's own subtitle verbatim:
// `mathProofPrompt` renders "Solve this to \(reason)", and MathGateCard's
// default subtitle is "Solve this to open grown-up settings".

struct FinletSettingsGate: View {
    var body: some View {
        FinletProofSheet(
            // Math ALWAYS, never the PIN. This is the same choice the 16 app
            // makes: MathGateCard is the settings wall even on a device with
            // a parent PIN set, because the PIN exists to authorise parental
            // CHANGES, not to open the room. Asking for it here would tighten
            // a rule the fork's job is to inherit — the near-miss the
            // connections work already recorded once.
            method: .mathOnly,
            reason: "open grown-up settings",
            // Nothing to do: a solved gate opened the window, so
            // `settingsAccessGranted` flips and the screen swaps itself out.
            onProved: {},
            chrome: .inline
        )
    }

    /// The fork's analogue of `AppStore.relockIfLeftSettings()`.
    ///
    /// That method's contract is "any navigation that leaves `.settings` out
    /// of the route stack relocks immediately", and it is `router`-based — the
    /// one piece of AppStore the fork deliberately does not use. Without a
    /// replacement the fork would hold the window open for the full
    /// `gateUnlockSeconds` (300) no matter where the user went, which is
    /// LOOSER than the app it inherits from.
    ///
    /// The tab is the right boundary, not the path: pushing Playback or
    /// Parental keeps `.settings` selected, exactly as those sub-screens keep
    /// `.settings` in the 16 app's route stack.
    ///
    /// Pure, so the rule can be pinned without a store or a view.
    static func shouldRelock(arrivingAt tab: FinletTab, unlocked: Bool) -> Bool {
        unlocked && tab != .settings
    }
}
