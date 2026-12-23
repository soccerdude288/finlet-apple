import SwiftUI

// MARK: - FinletProofSheet
// The fork's one grown-up gate, presented from wherever the gate is needed.
//
// PRESENTATION ONLY. Every rule lives on AppStore and is exercised by the 16
// app's tests: `mathChallenge()` makes the problem, `unlockSettings(answer:
// guess:)` and `verifyParentPIN(_:)` judge the answer and feed the SAME
// 3-strike ladder (60s → 5min → 15min, persisted per server in the Keychain so
// a force-quit does not reset the clock), and `gateLockoutRemaining` reports
// the cooldown. Nothing here re-decides any of that; a second implementation
// of a security rule is how the two drift.
//
// Why a `method` rather than one rule: the 16 app deliberately uses TWO gates.
// `ParentProofModal` asks for the PIN when one is set and falls back to the
// math challenge when none is; `MathGateModal` — the wall in front of an
// opt-in-locked kid profile — is math ALWAYS, even on a device with a parent
// PIN. Collapsing them here would silently tighten (or loosen) a parental
// policy the fork's job is to inherit.
//
// The chrome is the fork's own: a `.sheet` with a detent instead of the
// hand-built modal scaffold, and a system number pad instead of the custom
// keypad, which was carrying kid ergonomics that iOS 26 gives natively.
//
// TWO chromes, ONE implementation. The 16 app renders this gate
// two ways: as an overlay (`MathGateModal`, `ParentProofModal`) and INLINE, as
// the whole body of a settings screen whose content is withheld
// (`SettingsScreen:31`, `PhoneSettingsScreen:27`, `TVSettingsScreen:34`). The
// fork needs both for the same reasons. `Chrome` is therefore a presentation
// switch over the same state, prompt, judging and lockout — a second copy of
// the entry logic for the inline case is exactly the drift this file's first
// paragraph exists to prevent.

struct FinletProofSheet: View {
    /// Where this gate is drawn. The RULES do not vary with it.
    enum Chrome {
        /// A sheet: navigation bar, Cancel, Unlock in the toolbar, medium detent.
        case sheet(onCancel: () -> Void)
        /// Bare, for a screen that IS the gate. No Cancel — there is nothing
        /// to dismiss back to, which is the point of a wall.
        case inline
    }

    enum Method {
        /// The parent PIN when one is set, the math challenge when not —
        /// `requestParentProof`'s own rule.
        case pinOrMath
        /// Math always. The kid-profile gate, which never asks for the PIN.
        case mathOnly
    }

    @EnvironmentObject private var store: AppStore

    let method: Method
    /// A verb phrase: "watch as Nina", "change servers". Captured at
    /// presentation — reading it from the store during teardown would blank
    /// the prompt for a frame as the request clears.
    let reason: String
    let onProved: () -> Void
    let chrome: Chrome

    @State private var entry = ""
    @State private var challenge: (question: String, answer: Int)?
    @State private var missed = false
    @State private var lockoutRemaining: TimeInterval = 0
    @FocusState private var fieldFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Nil until the reader drags: the sheet opens at `.medium`, or straight
    /// at `.large` under accessibility type sizes, where the prompt, the
    /// challenge and the field no longer share a half-height sheet.
    @State private var chosenDetent: PresentationDetent?

    private var detent: Binding<PresentationDetent> {
        Binding(
            get: { chosenDetent ?? (dynamicTypeSize.isAccessibilitySize ? .large : .medium) },
            set: { chosenDetent = $0 }
        )
    }

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Pinned to match the shell's one theme — see FinletShell. The gate's
    /// RULES still key off identity; only its wording is fixed here.
    private var copy: AppCopy { AppCopy(mode: .grownup) }

    /// The PIN is only ever asked for by `.pinOrMath`, and only when one is
    /// actually set. `.mathOnly` ignores the PIN entirely — see the note above.
    private var usesPIN: Bool {
        switch method {
        case .pinOrMath: return store.parentPINIsSet
        case .mathOnly: return false
        }
    }

    private var lockedOut: Bool { lockoutRemaining > 0 }

    var body: some View {
        switch chrome {
        case let .sheet(onCancel):
            // Title and toolbar belong to THIS branch, inside the stack.
            // Outside it they find no navigation container to attach to and
            // are silently dropped — verified on the simulator, and with a
            // .numberPad field there is no Return key, so losing Unlock
            // leaves the sheet with no way to submit at all. On `content`
            // they would instead leak into the Settings tab's own bar in the
            // inline case, complete with a Cancel that has nothing to cancel.
            NavigationStack {
                content
                    .navigationTitle(usesPIN ? copy.pinTitle : copy.mathGateTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", action: onCancel)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Unlock", action: submit)
                                .disabled(entry.isEmpty || lockedOut)
                        }
                    }
            }
            .presentationDetents([.medium, .large], selection: detent)
        case .inline:
            // No chrome of its own: the host screen keeps its title, the way
            // the 16 app's settings screens keep theirs while the gate
            // stands in for their content.
            content
        }
    }

    /// Scrolls only at accessibility sizes, the way the 16 app's MathGate
    /// does: the stack outgrows even a `.large` sheet there, and the field
    /// must stay reachable above the number pad.
    @ViewBuilder private var content: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView(.vertical, showsIndicators: false) {
                gateStack
            }
        } else {
            gateStack
        }
    }

    private var gateStack: some View {
        VStack(spacing: 20) {
            Image(systemName: lockedOut ? "hourglass" : "lock.fill")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)

            Text(usesPIN ? copy.pinProofPrompt(reason) : copy.mathProofPrompt(reason))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if lockedOut {
                lockoutContent
            } else {
                entryContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding()
        .task {
            challenge = store.mathChallenge()
            lockoutRemaining = store.gateLockoutRemaining
            // Sheets are a deliberate interrupt — focus the field. The inline
            // Settings wall must not: autofocus raises the number pad over
            // the tab bar before a kid can read why the screen changed.
            if Self.shouldAutofocusEntry(chrome: chrome) {
                fieldFocused = true
            }
        }
        .onReceive(ticker) { _ in
            lockoutRemaining = store.gateLockoutRemaining
        }
    }

    @ViewBuilder private var entryContent: some View {
        if !usesPIN, let challenge {
            // A text style, so the sum tracks the reader's type size; the
            // rounded design is kept as it was, not decided here.
            Text(challenge.question)
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .monospacedDigit()
        }

        Group {
            if usesPIN {
                SecureField("PIN", text: $entry)
            } else {
                TextField("Answer", text: $entry)
            }
        }
        .textFieldStyle(.roundedBorder)
        .keyboardType(.numberPad)
        .multilineTextAlignment(.center)
        .font(.title2)
        .frame(maxWidth: 200)
        .focused($fieldFocused)
        .onSubmit(submit)

        if missed {
            Text("That's not right — try again.")
                .font(.footnote)
                .foregroundStyle(.red)
        }

        // The sheet carries Unlock in its toolbar; inline there is no bar to
        // put it in, and .onSubmit alone would strand anyone using Dictation
        // or the number pad, which has no Return key.
        if case .inline = chrome {
            Button("Unlock", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(entry.isEmpty || lockedOut)
        }
    }

    @ViewBuilder private var lockoutContent: some View {
        Text(Self.lockoutText(remaining: lockoutRemaining))
            .font(.title2.monospacedDigit())
        Text("Too many tries. The gate reopens on its own.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private func submit() {
        guard !entry.isEmpty, !lockedOut else { return }

        let proved: Bool
        if usesPIN {
            proved = store.verifyParentPIN(entry)
        } else if let challenge, let guess = Int(entry) {
            proved = store.unlockSettings(answer: challenge.answer, guess: guess)
        } else {
            proved = false
        }

        if proved {
            onProved()
            return
        }

        // A miss re-rolls the question, so a kid cannot grind one problem, and
        // re-reads the lockout the store may have just started.
        missed = true
        entry = ""
        challenge = store.mathChallenge()
        lockoutRemaining = store.gateLockoutRemaining
    }

    /// mm:ss for the cooldown. Pure, so it can be tested without a store.
    static func lockoutText(remaining: TimeInterval) -> String {
        let total = max(0, Int(remaining.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Inline Settings gate keeps the keyboard down on arrival; sheet gates
    /// still autofocus so a parent can type immediately.
    static func shouldAutofocusEntry(chrome: Chrome) -> Bool {
        if case .sheet = chrome { return true }
        return false
    }
}
