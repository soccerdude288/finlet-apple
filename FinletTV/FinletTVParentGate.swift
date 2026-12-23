import SwiftUI

// MARK: - FinletTVParentGate
// The TV fork's one grown-up gate: the wall in front of Settings, the
// opt-in-locked kid profile, and every `requestParentProof` action (curfew
// override, PIN change, parental rows, sign out).
//
// PRESENTATION ONLY, on the same terms as the iOS fork's FinletProofSheet.
// `mathChallenge()` makes the problem, `unlockSettings(answer:guess:)` and
// `verifyParentPIN(_:)` judge the answer and feed the SAME 3-strike ladder,
// `gateLockoutRemaining` reports the cooldown. Nothing here re-decides any of
// that: the iOS fork and this target must never disagree on a parental rule.
//
// The two methods are the 16 app's two gates, kept apart on purpose:
// `.pinOrMath` is `requestParentProof`'s own rule (the PIN when one is set,
// the sum when not); `.mathOnly` is the settings wall and the kid-profile
// wall, which ask for the sum even on a device with a PIN — the PIN exists
// to authorise parental CHANGES, not to open the room.
//
// Why a digit grid and not a `TextField`: on tvOS a text field opens the
// full-screen keyboard, which is the wrong affordance for one to four
// digits. A grid of system buttons is what the Apple TV's own passcode
// screens do, and it is what the 16 app's TVMathGate does; the behaviours
// (entry, delete, submit, re-roll on a miss, lockout with a way out) are
// copied from there, the drawing is not.

struct FinletTVParentGate: View {
    enum Method {
        /// The parent PIN when one is set, the math challenge when not.
        case pinOrMath
        /// Math always. The settings wall and the kid-profile wall.
        case mathOnly
    }

    enum Chrome {
        /// Bare, for a screen that IS the gate. No Cancel: the tab bar
        /// stays focusable, so there is no dead end to guard against.
        case inline
        /// Presented over something. Carries a Cancel button, and keeps a
        /// focusable "Go back" during a lockout so the focus engine is
        /// never stranded on a keypad-less panel.
        case overlay(onCancel: () -> Void)
    }

    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let method: Method
    /// A verb phrase: "watch as Nina", "open grown-up settings".
    let reason: String
    let onProved: () -> Void
    let chrome: Chrome

    @State private var entry = ""
    @State private var challenge: (question: String, answer: Int)?
    @State private var missed = false
    @State private var wrongAttempts = 0
    @State private var lockoutRemaining: TimeInterval = 0

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Pinned to the target's one voice, like the theme.
    private var copy: AppCopy { AppCopy(mode: .grownup) }

    private var usesPIN: Bool {
        switch method {
        case .pinOrMath: return store.parentPINIsSet
        case .mathOnly: return false
        }
    }

    private var lockedOut: Bool { lockoutRemaining > 0 }

    /// A PIN is exactly `parentPINLength` digits; a sum's answer is at most
    /// two (9 + 9, 5 × 5), with a third allowed so a slip can be deleted
    /// rather than silently ignored.
    private var maxLength: Int { usesPIN ? AppStore.parentPINLength : 3 }

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: lockedOut ? "hourglass" : "lock.fill")
                .font(.title)
                .foregroundStyle(.secondary)

            Text(usesPIN ? copy.pinTitle : copy.mathGateTitle)
                .font(.title.weight(.semibold))

            Text(usesPIN ? copy.pinProofPrompt(reason) : copy.mathProofPrompt(reason))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if lockedOut {
                lockoutContent
            } else {
                entryContent
            }
        }
        .frame(maxWidth: 840)
        .padding(.horizontal, 48)
        .padding(.vertical, 24)
        .modifier(ShakeEffect(animatableData: CGFloat(wrongAttempts)))
        .focusSection()
        .task {
            challenge = store.mathChallenge()
            lockoutRemaining = store.gateLockoutRemaining
        }
        .onReceive(ticker) { _ in
            let remaining = store.gateLockoutRemaining
            // The cooldown ending deals a fresh problem so the one the kid
            // was grinding on is gone with the strikes.
            if lockoutRemaining > 0 && remaining == 0 {
                challenge = store.mathChallenge()
                entry = ""
                Announce.post(copy.lockoutEnded)
            }
            lockoutRemaining = remaining
        }
    }

    @ViewBuilder private var entryContent: some View {
        if usesPIN {
            FinletTVEntryDots(count: entry.count, length: AppStore.parentPINLength)
                .accessibilityLabel(FinletTVEntryDots.accessibilityLabel(
                    step: "PIN", count: entry.count, length: AppStore.parentPINLength
                ))
        } else if let challenge {
            HStack(spacing: 0) {
                Text("\(challenge.question) = ")
                Text(entry.isEmpty ? "?" : entry)
                    .foregroundStyle(.tint)
                    .monospacedDigit()
            }
            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AppCopy.spokenMath(challenge.question) + " equals")
            .accessibilityValue(entry.isEmpty ? "nothing typed yet" : entry)
        }

        FinletTVDigitPad(entry: $entry, maxLength: maxLength, onSubmit: submit)
            // A full PIN submits itself, the way the Apple TV's own passcode
            // entry does; a sum waits for Enter because "1" may be the start
            // of "12". Focus stays on the key that was pressed, so the dots
            // / sum updating in the tree is not something VoiceOver reads on
            // its own — say the progress out loud.
            .onChange(of: entry) { _, value in
                if usesPIN, value.count == AppStore.parentPINLength {
                    submit()
                    return
                }
                if let progress = FinletTVDigitPad.progressAnnouncement(
                    entry: value, maxLength: maxLength, masked: usesPIN
                ) {
                    Announce.post(progress)
                }
            }

        if missed {
            Text(usesPIN ? copy.wrongPIN : "That's not right — try again.")
                .foregroundStyle(.red)
        }

        if case let .overlay(onCancel) = chrome {
            Button(copy.cancel, role: .cancel, action: onCancel)
        }
    }

    @ViewBuilder private var lockoutContent: some View {
        Text(Self.lockoutText(remaining: lockoutRemaining))
            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            .monospacedDigit()
            // A live value, so the tick can be re-read without re-reading
            // the title; the start of the cooldown is announced in `submit`.
            .accessibilityLabel(copy.lockoutTitle)
            .accessibilityValue(Self.lockoutText(remaining: lockoutRemaining))
        Text("\(copy.lockoutTitle). The gate reopens on its own.")
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        if case let .overlay(onCancel) = chrome {
            Button("Go back", role: .cancel, action: onCancel)
        }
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

        // A miss re-rolls the question so a kid cannot grind one problem,
        // and re-reads the lockout the store may have just started.
        missed = true
        entry = ""
        challenge = store.mathChallenge()
        lockoutRemaining = store.gateLockoutRemaining
        if reduceMotion {
            wrongAttempts += 1
        } else {
            withAnimation(.easeInOut(duration: 0.45)) { wrongAttempts += 1 }
        }
        if lockedOut {
            Announce.post("\(copy.lockoutTitle) \(copy.lockoutCountdown(Int(lockoutRemaining.rounded(.up))))")
        } else if usesPIN {
            Announce.post(copy.wrongPIN)
        } else if let fresh = challenge {
            Announce.post(copy.wrongAnswer(newQuestion: fresh.question))
        }
    }

    /// mm:ss for the cooldown. The iOS fork's `FinletProofSheet.lockoutText`
    /// restated: that file is iOS layout and is not compiled here.
    static func lockoutText(remaining: TimeInterval) -> String {
        let total = max(0, Int(remaining.rounded(.up)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - FinletTVDigitPad (the remote's number entry)

/// Twelve system buttons in two rows of six — 1–6, then 7–9, 0, delete,
/// enter — the shape of the Apple TV's own passcode strip, and short
/// enough to sit under a title and a sum without scrolling. The remote's
/// Select on a key appends; there is no text field, so nothing ever raises
/// the keyboard. `maxLength` is a hard cap — a press past it is ignored
/// rather than shifting digits out.
struct FinletTVDigitPad: View {
    @Binding var entry: String
    let maxLength: Int
    let onSubmit: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 6)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(1...9, id: \.self) { digit in
                key(String(digit)) { append(String(digit)) }
            }
            key("0") { append("0") }
            Button {
                entry = String(entry.dropLast())
            } label: {
                Image(systemName: "delete.left")
                    .frame(maxWidth: .infinity)
            }
            .accessibilityLabel("Delete")
            Button(action: onSubmit) {
                Image(systemName: "return")
                    .frame(maxWidth: .infinity)
            }
            .accessibilityLabel("Enter")
        }
        .frame(maxWidth: 760)
        .font(.title2)
    }

    private func key(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
        }
    }

    private func append(_ digit: String) {
        guard entry.count < maxLength else { return }
        entry += digit
    }

    /// What to say after a key press while focus stays on the pad. A PIN
    /// is masked, so it is "2 of 4 digits"; a sum is read back as typed,
    /// "72". Nil for an empty entry: every host clears `entry` on a miss
    /// or a step change and announces THAT — "0 of 4" on top of it would
    /// only talk over the message that matters.
    static func progressAnnouncement(entry: String, maxLength: Int, masked: Bool) -> String? {
        guard !entry.isEmpty else { return nil }
        return masked ? "\(entry.count) of \(maxLength) digits" : entry
    }
}

// MARK: - FinletTVEntryDots (masked PIN progress)

struct FinletTVEntryDots: View {
    let count: Int
    let length: Int

    /// "Confirm PIN, 2 of 4 digits" — the step first, because the dots
    /// look the same on every step and the prompt above is not what
    /// VoiceOver lands on.
    static func accessibilityLabel(step: String, count: Int, length: Int) -> String {
        "\(step), \(count) of \(length) digits"
    }

    var body: some View {
        HStack(spacing: 20) {
            ForEach(0..<length, id: \.self) { index in
                Circle()
                    .fill(index < count ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 22, height: 22)
            }
        }
        .accessibilityElement(children: .ignore)
    }
}

// MARK: - FinletTVSettingsGate (the entry wall)

/// The wall a kid profile meets where Settings would be. Math ALWAYS,
/// never the PIN — the 16 app's own choice for its settings screens, and
/// the iOS fork's (FinletSettingsGate). `unlockSettings` calls `openGate()`
/// on success, so `settingsAccessGranted` flips and the host swaps the
/// content back in; there is nothing for `onProved` to do.
struct FinletTVSettingsGate: View {
    var body: some View {
        // A scroll view, like the Form it stands in for: that is what lets
        // the navigation bar inset the content under the tab's title, and
        // what keeps the pad reachable at accessibility sizes.
        ScrollView {
            FinletTVParentGate(
                method: .mathOnly,
                reason: "open grown-up settings",
                onProved: {},
                chrome: .inline
            )
            .frame(maxWidth: .infinity)
        }
    }

    /// The TV fork's analogue of `AppStore.relockIfLeftSettings()`, which
    /// reads the 16 app's `router` and so never fires here. Without this
    /// the unlock window would ride along to every tab for the full
    /// `gateUnlockSeconds`, which is LOOSER than the app this inherits
    /// from. The tab is the boundary, as it is in the iOS fork. Pure, so
    /// the rule can be pinned without a store.
    static func shouldRelock(arrivingAt tab: FinletTVTab, unlocked: Bool) -> Bool {
        unlocked && tab != .settings
    }
}

// MARK: - Parent proof host

extension View {
    /// Hosts `store.parentProofRequest` ONCE, above everything, so any
    /// screen can call `requestParentProof`, like the iOS fork's sheet in
    /// FinletShell. Applied by FinletTVRoot.
    func finletTVParentProofHost() -> some View {
        modifier(FinletTVParentProofHost())
    }
}

private struct FinletTVParentProofHost: ViewModifier {
    @EnvironmentObject private var store: AppStore

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: presented) {
            FinletTVParentGate(
                method: .pinOrMath,
                reason: store.parentProofRequest?.reason ?? "",
                onProved: { store.completeParentProof() },
                chrome: .overlay(onCancel: { store.cancelParentProof() })
            )
            .accessibilityAddTraits(.isModal)
            .finletTVCoverBackground()
        }
    }

    /// Every dismissal — Cancel, the Menu button, programmatic — lands in
    /// `cancelParentProof()`, which also replays a deep link the overlay was
    /// deferring. A successful proof clears the request itself, so the
    /// getter flips false and SwiftUI dismisses without calling the setter.
    private var presented: Binding<Bool> {
        Binding(
            get: { store.parentProofRequest != nil },
            set: { presented in
                if !presented { store.cancelParentProof() }
            }
        )
    }
}

// MARK: - Cover backdrop

extension View {
    /// tvOS presents a `fullScreenCover` over the presenter with no
    /// background of its own, so a gate would draw straight onto the
    /// screen it guards. A material keeps that screen legible as context
    /// while making it unmistakably behind the gate.
    func finletTVCoverBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial)
            .ignoresSafeArea()
    }
}

// MARK: - Conditional Back handler

/// `.onExitCommand` only while `enabled`. There is no `onExitCommand(nil)`;
/// an unhandled Menu press must fall through to the SYSTEM so repeated
/// presses walk out to the Apple TV Home Screen (the 16 app's
/// TVConditionalExit, which is not compiled into this target).
struct FinletTVConditionalExit: ViewModifier {
    var enabled: Bool
    var action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onExitCommand(perform: action)
        } else {
            content
        }
    }
}

// MARK: - Curfew wind-down, with the parent-proofed override

/// Raised by `play()` when a kid is past bedtime. Presentation only:
/// `curfewAllowsPlayback` decided. "Let them watch anyway" is the 16 app's
/// override — proof first (`requestParentProof`, so a kid never sees the
/// question), then `grantCurfewException`, which plays the blocked item so
/// the kid is not sent hunting for it again.
struct FinletTVCurfewGatePanel: View {
    @EnvironmentObject private var store: AppStore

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
            Button(copy.curfewOverride) {
                store.requestParentProof(reason: copy.curfewOverrideReason) {
                    store.grantCurfewException()
                }
            }
            .accessibilityIdentifier("curfew-override")
        }
        .onExitCommand { store.dismissCurfewPanel() }
        .accessibilityIdentifier("curfew-panel")
    }
}
