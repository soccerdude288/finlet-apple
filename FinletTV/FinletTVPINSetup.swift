import SwiftUI

// MARK: - FinletTVPINSetup
// The TV fork's host for `AppStore.showPINSetup`: create-and-confirm on the
// digit pad, the same shape as the 16 app's PinSetupModal and the iOS
// fork's FinletSettingsPINSetupSheet (which is iOS layout — text field,
// detents — and so is not compiled here).
//
// PRESENTATION ONLY. Storage, hashing, the declined-flag memory and the
// deferred deep link all live on `AppStore`; this calls
// `completePINSetup(_:)` and `dismissPINSetup()` and re-decides nothing.
// Two store contracts it must keep:
//
//  * `completePINSetup` RETURNS FALSE when the PIN could not be stored (no
//    active server). The screen stays up and starts over — closing on a
//    PIN that was never saved would tell a parent the device is protected
//    when it is not.
//  * `dismissPINSetup()` PERSISTS a declined flag. Every dismissal path —
//    "Not now", the Menu button — has to go through it, which is what the
//    host's binding below guarantees.

struct FinletTVPINSetup: View {
    @EnvironmentObject private var store: AppStore

    /// The first entry, held while the second is typed. nil = step one.
    @State private var firstEntry: String?
    @State private var entry = ""
    @State private var mismatched = false

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    private var confirming: Bool { firstEntry != nil }

    private var prompt: String {
        if confirming { return copy.pinConfirmPrompt }
        return mismatched ? copy.pinMismatch : copy.pinSetupPrompt
    }

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "lock.shield.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text(copy.pinSetupTitle)
                .font(.title.weight(.semibold))

            Text(prompt)
                .foregroundStyle(mismatched && !confirming ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .multilineTextAlignment(.center)

            FinletTVEntryDots(count: entry.count, length: AppStore.parentPINLength)
                .accessibilityLabel(Self.dotsLabel(
                    confirming: confirming, count: entry.count, length: AppStore.parentPINLength
                ))

            FinletTVDigitPad(entry: $entry, maxLength: AppStore.parentPINLength, onSubmit: submit)
                .accessibilityIdentifier("pin-setup-pad")
                // A full code moves on by itself; Enter is there for anyone
                // who expects to press it. Short of that, say how far along
                // the code is — focus stays on the pad.
                .onChange(of: entry) { _, value in
                    if value.count == AppStore.parentPINLength {
                        submit()
                        return
                    }
                    if let progress = FinletTVDigitPad.progressAnnouncement(
                        entry: value, maxLength: AppStore.parentPINLength, masked: true
                    ) {
                        Announce.post(progress)
                    }
                }

            // "Not now" rather than "Cancel", because the store remembers
            // this answer across sessions.
            Button(copy.pinNotNow, role: .cancel) { store.dismissPINSetup() }
                .accessibilityIdentifier("pin-setup-not-now")
        }
        .frame(maxWidth: 720)
        .padding(48)
        .focusSection()
        .accessibilityAddTraits(.isModal)
    }

    private func submit() {
        guard Self.isCompleteEntry(entry) else { return }
        let typed = entry
        entry = ""

        guard let first = firstEntry else {
            mismatched = false
            firstEntry = typed
            // The prompt changes on screen; say so, since focus is on the pad.
            Announce.post(copy.pinConfirmPrompt)
            return
        }

        guard typed == first else {
            // Both entries are thrown away on a mismatch — confirming
            // against a half-remembered first code is how a wrong PIN gets
            // stored twice in a row.
            firstEntry = nil
            mismatched = true
            Announce.post(copy.pinMismatch)
            return
        }

        // False means the store refused to save it: start over with the
        // screen still up rather than closing on a PIN that does not exist.
        guard store.completePINSetup(typed) else {
            firstEntry = nil
            mismatched = false
            return
        }
    }

    /// "New PIN, 1 of 4 digits" / "Confirm PIN, 1 of 4 digits" — the dots
    /// are identical on both steps, so the label carries which one this is.
    static func dotsLabel(confirming: Bool, count: Int, length: Int) -> String {
        FinletTVEntryDots.accessibilityLabel(
            step: confirming ? "Confirm PIN" : "New PIN", count: count, length: length
        )
    }

    /// The length is READ from the store rather than restated, because a
    /// rule written down twice is a rule that will eventually disagree
    /// with itself.
    static func isCompleteEntry(_ entry: String) -> Bool {
        entry.count == AppStore.parentPINLength && entry.allSatisfy(\.isNumber)
    }
}

// MARK: - Host

extension View {
    /// Mounts PIN setup on `store.showPINSetup`. Applied once, by
    /// FinletTVRoot, because `enterSession` raises the flag from the
    /// profile picker as well as from the Settings row.
    func finletTVPINSetupHost() -> some View {
        modifier(FinletTVPINSetupHost())
    }
}

private struct FinletTVPINSetupHost: ViewModifier {
    @EnvironmentObject private var store: AppStore

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: presented) {
            FinletTVPINSetup()
                .finletTVCoverBackground()
        }
    }

    /// A successful setup clears the flag itself, so the getter flips
    /// false and SwiftUI dismisses without calling the setter: no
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
