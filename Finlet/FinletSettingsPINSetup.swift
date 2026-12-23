import SwiftUI

// MARK: - FinletSettingsPINSetupSheet
//
// The fork's host for `AppStore.showPINSetup` — two-step create-and-confirm,
// the same shape as the 16 app's `PinSetupModal` with the hand-built card and
// custom keypad replaced by a `.sheet` and a system number pad.
//
// PRESENTATION ONLY, on the same terms as FinletProofSheet. Storage, hashing,
// the salted keychain blob, the "not now" memory and the deferred deep link
// all live on `AppStore`; this view calls `completePINSetup(_:)` and
// `dismissPINSetup()` and re-decides nothing.
//
// Two store behaviours it would be easy to break by treating this as an
// ordinary sheet:
//
//  * `completePINSetup` RETURNS FALSE when the PIN could not be stored (no
//    active server). The modal must stay up and start over in that case —
//    closing on a PIN that was never saved would tell a parent their device
//    is protected when it is not.
//  * `dismissPINSetup()` PERSISTS a declined flag, so the offer is not
//    re-raised on every sign-in. That means a swipe-down is not a no-op, and
//    every dismissal path has to go through the store. The 16 app's overlay
//    had no swipe gesture, so this hole is one the fork creates by choosing a
//    sheet; the binding below is what closes it — the same trap FinletShell's
//    `proofPresented` documents for the proof gate.

struct FinletSettingsPINSetupSheet: View {
    @EnvironmentObject private var store: AppStore

    /// The first entry, held while the second is typed. nil = still on step
    /// one.
    @State private var firstEntry: String?
    @State private var entry = ""
    @State private var mismatched = false
    @FocusState private var fieldFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Nil until the reader drags: opens at `.medium`, or straight at
    /// `.large` under accessibility type sizes — same shape as
    /// `FinletProofSheet`.
    @State private var chosenDetent: PresentationDetent?

    private var detent: Binding<PresentationDetent> {
        Binding(
            get: { chosenDetent ?? (dynamicTypeSize.isAccessibilitySize ? .large : .medium) },
            set: { chosenDetent = $0 }
        )
    }

    /// Pinned to the shell's one look — see FinletShell. Only wording comes
    /// from here; nothing about the PIN's rules does.
    private var copy: AppCopy { AppCopy(mode: .grownup) }

    private var confirming: Bool { firstEntry != nil }

    private var prompt: String {
        if confirming { return copy.pinConfirmPrompt }
        return mismatched ? copy.pinMismatch : copy.pinSetupPrompt
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)

                Text(prompt)
                    .font(.callout)
                    .foregroundStyle(mismatched && !confirming ? Color.red : Color.secondary)
                    .multilineTextAlignment(.center)

                SecureField("PIN", text: $entry)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.title2)
                    .frame(maxWidth: 200)
                    .focused($fieldFocused)
                    .onSubmit(submit)
                    .accessibilityIdentifier("pin-setup-field")

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(copy.pinSetupTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // "Not now" rather than "Cancel", because the store
                    // remembers this answer across sessions.
                    Button(copy.pinNotNow) { store.dismissPINSetup() }
                        .accessibilityIdentifier("pin-setup-not-now")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirming ? "Save" : "Next", action: submit)
                        .disabled(!FinletSettingsPINSetupSheet.isCompleteEntry(entry))
                }
            }
        }
        .presentationDetents([.medium, .large], selection: detent)
        .task { fieldFocused = true }
    }

    private func submit() {
        guard Self.isCompleteEntry(entry) else { return }
        let typed = entry
        entry = ""

        guard let first = firstEntry else {
            mismatched = false
            firstEntry = typed
            return
        }

        guard typed == first else {
            // Both entries are thrown away on a mismatch — confirming
            // against a half-remembered first code is how a wrong PIN gets
            // stored twice in a row.
            firstEntry = nil
            mismatched = true
            return
        }

        // False means the store refused to save it. Start over with the
        // sheet still up rather than closing on a PIN that does not exist.
        guard store.completePINSetup(typed) else {
            firstEntry = nil
            mismatched = false
            return
        }
    }

    /// `setParentPIN` rejects anything that is not exactly
    /// `AppStore.parentPINLength` digits, so enabling Save before then would
    /// offer a write that silently fails. The length is READ from the store
    /// rather than restated as a literal, because a rule written down twice
    /// is a rule that will eventually disagree with itself.
    static func isCompleteEntry(_ entry: String) -> Bool {
        entry.count == AppStore.parentPINLength && entry.allSatisfy(\.isNumber)
    }
}

// MARK: - Host

extension View {
    /// Mounts the PIN setup sheet on `store.showPINSetup`.
    ///
    /// Applied in two places. The settings sub-screen hosts it for the
    /// Parent PIN row. `FinletShell` hosts it above the tabs, next to
    /// `.finletEntryCover()`, the way `RootView` hosts `PinSetupModal`,
    /// because `AppStore.enterSession` also raises `showPINSetup` on its
    /// own, right after a grown-up signs in with a password on a device
    /// with no PIN yet. That path fires from the profile picker, nowhere
    /// near the settings screen, and a raised flag with no host is not
    /// merely a missing offer — `deepLinkBlockingOverlayUp` reads it, so a
    /// deep link arriving afterwards stashes itself and never replays.
    ///
    /// The modifier is shaped to be applied twice without harm: a sheet
    /// whose `isPresented` is already false does nothing.
    func finletPINSetupHost() -> some View {
        modifier(FinletSettingsPINSetupHost())
    }
}

private struct FinletSettingsPINSetupHost: ViewModifier {
    @EnvironmentObject private var store: AppStore

    func body(content: Content) -> some View {
        content.sheet(isPresented: presented) {
            FinletSettingsPINSetupSheet()
        }
    }

    /// Every dismissal path — the toolbar button, a swipe-down, a
    /// programmatic close — lands in `dismissPINSetup()`, which persists the
    /// declined flag and replays a stashed deep link. A successful setup
    /// clears the flag itself, so the getter flips false and SwiftUI
    /// dismisses without calling the setter: no double dismiss, and no
    /// "declined" recorded for someone who actually created a PIN.
    private var presented: Binding<Bool> {
        Binding(
            get: { store.showPINSetup },
            set: { presented in
                if !presented { store.dismissPINSetup() }
            }
        )
    }
}
