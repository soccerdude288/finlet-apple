import SwiftUI

// MARK: - Math gate ("Ask a grown-up")
// The shared grown-up check: a multiplication question with a keypad.
// Settings shows `MathGateCard` full-screen; other screens (changing servers,
// switching profiles with Kids Mode locked, grown-up toggles) present
// `MathGateModal` over their content. Wrong guesses shake; after
// `AppStore.maxGateAttempts` misses the store locks the gate for a cooldown
// and the card shows a countdown instead of the keypad.

struct MathGateCard: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var subtitle = "Solve this to open grown-up settings"
    /// Called after a correct answer (store.settingsUnlocked is set too).
    var onUnlocked: () -> Void = {}
    /// Whether this card's keypad owns the hardware-keyboard shortcuts.
    /// The Settings inline card passes false while any overlay gate is up
    /// (see `AppStore.overlayGateUp` / GateKeypad.hardwareKeysActive) so two
    /// live keypads never double-register the digit/Return keys.
    var hardwareKeysActive = true

    @State private var challenge: (question: String, answer: Int)?
    @State private var entry = ""
    @State private var wrongAttempts = 0
    @State private var lockoutRemaining: TimeInterval = 0

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockedOut: Bool { lockoutRemaining > 0 }

    var body: some View {
        // At accessibility type sizes the card outgrows the screen — make
        // its CONTENT scrollable so the keypad stays reachable.
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.vertical, showsIndicators: false) {
                    card
                }
            } else {
                card
            }
        }
    }

    private var card: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(theme.railActive)
                    .frame(width: 64, height: 64)
                Image(systemName: lockedOut ? "hourglass" : "lock.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(theme.accent)
            }

            VStack(spacing: 6) {
                Text(theme.copy.mathGateTitle)
                    .font(theme.display(15, weight: .bold))
                    .kerning(2)
                    .textCase(.uppercase)
                    .foregroundColor(theme.dim)
                Text(subtitle)
                    .font(theme.body(15, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .multilineTextAlignment(.center)
            }

            if lockedOut {
                lockoutContent
            } else {
                challengeContent
            }
        }
        .padding(.horizontal, DeviceIdiom.current == .phone ? 24 : 44)
        .padding(.vertical, DeviceIdiom.current == .phone ? 26 : 36)
        // Fixed 400 on the iPad; shrinks to fit a phone-width screen.
        .frame(maxWidth: 400)
        .background(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(theme.surface)
        )
        .modifier(ShakeEffect(animatableData: CGFloat(wrongAttempts)))
        .onAppear {
            lockoutRemaining = store.gateLockoutRemaining
            if challenge == nil {
                challenge = store.mathChallenge()
            }
        }
        .onReceive(ticker) { _ in
            let remaining = store.gateLockoutRemaining
            if lockoutRemaining > 0 && remaining == 0 {
                // Cooldown just ended — fresh question, fresh start.
                challenge = store.mathChallenge()
                entry = ""
                Announce.post(theme.copy.lockoutEnded)
            }
            lockoutRemaining = remaining
        }
    }

    @ViewBuilder private var challengeContent: some View {
        VStack(spacing: 18) {
            Text("\(challenge?.question ?? "…") = ?")
                .font(theme.display(46, weight: .semibold))
                .foregroundColor(theme.text)

            Text(entry.isEmpty ? " " : entry)
                .font(theme.display(30, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(theme.accent)
                .frame(minWidth: 90)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(height: 3)
                }
        }
        // One element: label "3 times 4 equals", VALUE carries the entry so
        // each typed digit is announced on change.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gateQuestionAccessibilityLabel(question: challenge?.question))
        .accessibilityValue(gateQuestionAccessibilityValue(entry: entry))

        // The shared gate keypad (also used by the parent-PIN pad).
        GateKeypad(keys: GateKey.standardLayout, hardwareKeysActive: hardwareKeysActive) { key in
            press(key)
        }

        PillButton(label: "Unlock", icon: "lock.open.fill", style: .primary) {
            submit()
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var lockoutContent: some View {
        Text(theme.copy.lockoutTitle)
            .font(theme.display(30, weight: .semibold))
            .foregroundColor(theme.text)
        Text(theme.copy.lockoutCountdown(Int(lockoutRemaining.rounded(.up))))
            .font(theme.body(17, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(theme.dim)
            .accessibilityIdentifier("gate-lockout")
    }

    private func press(_ key: GateKey) {
        switch key {
        case .digit(let digit):
            guard entry.count < 4 else { return }
            entry += digit
        case .clear:
            entry = ""
        case .delete:
            entry = String(entry.dropLast())
        case .submit:
            submit()
        }
    }

    private func submit() {
        guard let challenge else { return }
        let unlocked = store.unlockSettings(answer: challenge.answer, guess: Int(entry) ?? -1)
        if unlocked {
            onUnlocked()
        } else {
            // Shake (unless Reduce Motion), wipe the entry, and hand out a
            // fresh challenge — announced for VoiceOver.
            if reduceMotion {
                wrongAttempts += 1
            } else {
                withAnimation(.easeInOut(duration: 0.4)) { wrongAttempts += 1 }
            }
            entry = ""
            lockoutRemaining = store.gateLockoutRemaining
            self.challenge = store.mathChallenge()
            if lockedOut {
                Announce.post("\(theme.copy.lockoutTitle) \(theme.copy.lockoutCountdown(Int(lockoutRemaining.rounded(.up))))")
            } else if let fresh = self.challenge {
                Announce.post(theme.copy.wrongAnswer(newQuestion: fresh.question))
            }
        }
    }
}

/// The gate question element's spoken LABEL — "3 times 4 equals".
/// The typed entry lives in the accessibility VALUE (below), so VoiceOver
/// re-announces it as digits land instead of staying silent (values are
/// announced on change; labels are not). Shared by the iOS card and TV panel.
func gateQuestionAccessibilityLabel(question: String?) -> String {
    "\(AppCopy.spokenMath(question ?? "")) equals"
}

/// The gate question element's accessibility VALUE — the current entry.
func gateQuestionAccessibilityValue(entry: String) -> String {
    entry.isEmpty ? "no answer typed yet" : "your answer: \(entry)"
}

// MARK: - Modal wrapper (gate over any screen, with a big friendly close)

struct MathGateModal: View {
    @Environment(\.theme) private var theme

    var subtitle: String
    var onUnlocked: () -> Void
    var onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }
                // Decorative dim layer — the card is the modal content.
                .accessibilityHidden(true)

            MathGateCard(subtitle: subtitle, onUnlocked: onUnlocked)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(theme.text)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(theme.card))
            }
            .buttonStyle(CardPressStyle())
            // Hardware Escape backs out of the gate (iPad keyboards).
            .escapeCancels()
            .padding(24)
            .accessibilityLabel("Go back")
            .accessibilityIdentifier("gate-close")
        }
        // VoiceOver treats the gate as modal: elements beneath the overlay
        // are ignored while it's up.
        .accessibilityAddTraits(.isModal)
        .transition(.opacity)
    }
}

// ShakeEffect moved to UI/Components/Controls.swift. It is a
// plain geometry effect with seven callers across cards, pin pad, profile
// pickers and detail — nothing gate-specific — and leaving it here meant the
// native fork had to import this whole file, and with it a SECOND math gate
// UI, to get a wiggle.
