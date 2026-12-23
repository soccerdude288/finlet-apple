import SwiftUI

// MARK: - Parent PIN (shared across iPhone / iPad / Apple TV)
// The PIN is the real auth boundary for grown-up profile entry; the math
// gate stays a kid-friendly speed bump for Settings. The keypad below is the
// one keypad for both gates — extracted from MathGate / TVMathGate so the
// styling stays identical everywhere.

// MARK: - GateKey / GateKeypad

enum GateKey: Hashable {
    case digit(String)
    case clear
    case delete
    case submit

    /// 1–9, C, 0, ⌫ — the iOS math gate + the PIN pad on every platform.
    static let standardLayout: [GateKey] =
        (1...9).map { .digit(String($0)) } + [.clear, .digit("0"), .delete]

    /// 1–9, ⌫, 0, ✓ — the tvOS math gate (explicit submit key).
    static let submitLayout: [GateKey] =
        (1...9).map { .digit(String($0)) } + [.delete, .digit("0"), .submit]

    var accessibilityLabel: String {
        switch self {
        case .digit(let d): return d
        case .clear: return "Clear"
        case .delete: return "Delete"
        case .submit: return "Unlock"
        }
    }

    /// Matches the identifiers the UI tests already use ("pad-7", "pad-⌫").
    var accessibilityIdentifier: String {
        switch self {
        case .digit(let d): return "pad-\(d)"
        case .clear: return "pad-C"
        case .delete: return "pad-⌫"
        case .submit: return "pad-ok"
        }
    }
}

/// The shared gate keypad. iOS renders the MathGate card keys (58pt rows);
/// tvOS renders the focusable TVMathGate keys (84pt rows) and grabs focus on
/// appear.
struct GateKeypad: View {
    @Environment(\.theme) private var theme

    var keys: [GateKey] = GateKey.standardLayout
    /// Whether the hidden hardware-keyboard bridge mounts (iOS). Exactly ONE
    /// live keypad may own the unmodified digit/⌫/Return shortcuts: with two
    /// gates on screen (the locked-Settings math card under an overlay gate,
    /// or under the profile picker) the invisible one can swallow digits and
    /// let Return submit an empty entry — a silent wrong attempt that
    /// escalates the persisted lockout ladder. Background keypads pass false.
    var hardwareKeysActive: Bool = true
    var onKey: (GateKey) -> Void

    #if os(tvOS)
    @FocusState private var focusedIndex: Int?
    private let keySpacing: CGFloat = 14
    private let keyHeight: CGFloat = 84
    private let keyRadius: CGFloat = 20
    #else
    private let keySpacing: CGFloat = 12
    private let keyHeight: CGFloat = 58
    private let keyRadius: CGFloat = 18
    #endif

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: keySpacing), count: 3),
            spacing: keySpacing
        ) {
            ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                keyButton(key, index: index)
            }
        }
        #if os(tvOS)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if focusedIndex == nil { focusedIndex = 0 }
            }
        }
        #endif
        #if os(iOS)
        .background { if hardwareKeysActive { hardwareKeys } }
        #endif
    }

    #if os(iOS)
    // MARK: Hardware keyboard bridge (iPad)
    // iOS 16 has no .onKeyPress (that's iOS 17+), so hidden zero-size
    // buttons with unmodified .keyboardShortcut key equivalents map the
    // hardware keys onto the same onKey path the on-screen pad uses:
    // digits type, ⌫ deletes, Return submits (the math gate's Unlock / the
    // PIN pad's explicit submit — auto-submit at 4 digits still applies).
    // Verified technique on iOS 16: shortcuts register from any attached
    // button; visibility and size don't matter.
    private var hardwareKeys: some View {
        ZStack {
            ForEach(0...9, id: \.self) { digit in
                Button("") { onKey(.digit(String(digit))) }
                    .keyboardShortcut(KeyEquivalent(Character("\(digit)")), modifiers: [])
            }
            Button("") { onKey(.delete) }
                .keyboardShortcut(.delete, modifiers: [])
            Button("") { onKey(.submit) }
                .keyboardShortcut(.defaultAction)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
    #endif

    @ViewBuilder private func keyButton(_ key: GateKey, index: Int) -> some View {
        #if os(tvOS)
        Button {
            onKey(key)
        } label: {
            keyLabel(key)
                .frame(maxWidth: .infinity)
                .frame(height: keyHeight)
                .background(
                    RoundedRectangle(cornerRadius: keyRadius, style: .continuous)
                        .fill(key == .submit ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.card))
                )
                .tvPillFocus(radius: keyRadius)
        }
        .buttonStyle(TVNakedButtonStyle())
        .focused($focusedIndex, equals: index)
        .accessibilityLabel(key.accessibilityLabel)
        .accessibilityIdentifier(key.accessibilityIdentifier)
        #else
        Button {
            onKey(key)
        } label: {
            keyLabel(key)
                .frame(maxWidth: .infinity, minHeight: keyHeight)
                .background(
                    RoundedRectangle(cornerRadius: keyRadius, style: .continuous)
                        .fill(key == .submit ? AnyShapeStyle(theme.accent) : AnyShapeStyle(theme.card))
                )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(key.accessibilityLabel)
        .accessibilityIdentifier(key.accessibilityIdentifier)
        #endif
    }

    @ViewBuilder private func keyLabel(_ key: GateKey) -> some View {
        #if os(tvOS)
        switch key {
        case .digit(let d):
            Text(d)
                .font(theme.display(34, weight: .semibold))
                .foregroundColor(theme.text)
        case .clear:
            Text("C")
                .font(theme.display(34, weight: .semibold))
                .foregroundColor(theme.dim)
        case .delete:
            Image(systemName: "delete.left")
                .font(.system(size: 30, weight: .semibold))
                .foregroundColor(theme.dim)
        case .submit:
            Image(systemName: "checkmark")
                .font(.system(size: 32, weight: .heavy))
                .foregroundColor(TVMetrics.inkOnAccent)
        }
        #else
        switch key {
        case .digit(let d):
            Text(d)
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
        case .clear:
            Text("C")
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.dim)
        case .delete:
            Text("⌫")
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
        case .submit:
            Image(systemName: "checkmark")
                .font(.system(size: 24, weight: .heavy))
                .foregroundColor(theme.bg)
        }
        #endif
    }
}

// MARK: - PinDots

struct PinDots: View {
    @Environment(\.theme) private var theme

    var filled: Int
    var total: Int = AppStore.parentPINLength

    #if os(tvOS)
    private let size: CGFloat = 24
    private let gap: CGFloat = 22
    #else
    private let size: CGFloat = 16
    private let gap: CGFloat = 16
    #endif

    var body: some View {
        HStack(spacing: gap) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index < filled ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.clear))
                    .overlay(
                        Circle().strokeBorder(
                            index < filled ? Color.clear : theme.dim.opacity(0.6),
                            lineWidth: 2
                        )
                    )
                    .frame(width: size, height: size)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(filled) of \(total) digits entered")
    }
}

// MARK: - PinEntryPanel (dots + keypad + shake, auto-submits at 4 digits)

struct PinEntryPanel: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Called when the last digit lands. Return false to shake and clear.
    var onComplete: (String) -> Bool

    @State private var entry = ""
    @State private var wrongAttempts = 0
    /// Latch: while the 150ms delayed submit is in flight, further keys are
    /// ignored, so one visual attempt can never fire `onComplete` twice
    /// (e.g. delete + re-type inside the delay window).
    @State private var submitting = false

    var body: some View {
        VStack(spacing: 22) {
            PinDots(filled: entry.count)
                .modifier(ShakeEffect(animatableData: CGFloat(wrongAttempts)))

            GateKeypad(keys: GateKey.standardLayout) { key in
                press(key)
            }
        }
    }

    private func press(_ key: GateKey) {
        guard !submitting else { return }
        switch key {
        case .digit(let d):
            guard entry.count < AppStore.parentPINLength else { return }
            entry += d
            if entry.count == AppStore.parentPINLength {
                submit()
            }
        case .clear:
            entry = ""
        case .delete:
            entry = String(entry.dropLast())
        case .submit:
            if entry.count == AppStore.parentPINLength { submit() }
        }
    }

    private func submit() {
        guard !submitting else { return }
        submitting = true
        let pin = entry
        // Let the 4th dot render before the panel reacts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if !onComplete(pin) {
                // Shake (unless Reduce Motion) + a spoken reason.
                if reduceMotion {
                    wrongAttempts += 1
                } else {
                    withAnimation(.easeInOut(duration: 0.4)) { wrongAttempts += 1 }
                }
                Announce.post(theme.copy.wrongPIN)
            }
            entry = ""
            submitting = false
        }
    }
}

// MARK: - PinModalScaffold (shared chrome for the PIN gates)

/// Dim layer + card with icon, title, prompt, entry panel, and the shared
/// lockout state. During a lockout the keypad disappears, so the card keeps
/// a focusable "Go back" pill on tvOS — the focus engine must never strand
/// the user on a control-less overlay.
private struct PinModalScaffold<Footer: View>: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var title: String
    var prompt: String
    /// Called with the finished entry; return false to shake and clear.
    var onSubmit: (String) -> Bool
    var onCancel: () -> Void
    @ViewBuilder var footer: Footer

    @State private var lockoutRemaining: TimeInterval = 0
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var lockedOut: Bool { lockoutRemaining > 0 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                // Decorative dim layer — the card is the modal content.
                .accessibilityHidden(true)

            card
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            #if !os(tvOS)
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
            .accessibilityIdentifier("pin-gate-close")
            #endif
        }
        #if os(tvOS)
        .onExitCommand { onCancel() }
        #endif
        .transition(.opacity)
        .onAppear { lockoutRemaining = store.gateLockoutRemaining }
        .onReceive(ticker) { _ in
            let remaining = store.gateLockoutRemaining
            if lockoutRemaining > 0 && remaining == 0 {
                Announce.post(theme.copy.lockoutEnded)
            }
            lockoutRemaining = remaining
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
                Text(title)
                    .font(theme.display(PinMetrics.pinTitleSize, weight: .semibold))
                    .foregroundColor(theme.text)
                Text(prompt)
                    .font(theme.body(PinMetrics.pinBodySize, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .multilineTextAlignment(.center)
            }

            if lockedOut {
                Text(theme.copy.lockoutTitle)
                    .font(theme.display(PinMetrics.pinTitleSize, weight: .semibold))
                    .foregroundColor(theme.text)
                Text(theme.copy.lockoutCountdown(Int(lockoutRemaining.rounded(.up))))
                    .font(theme.body(PinMetrics.pinBodySize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(theme.dim)
                    .accessibilityIdentifier("pin-gate-lockout")
                #if os(tvOS)
                // The keypad is gone — keep a focusable way out.
                TVPill(label: "Go back") { onCancel() }
                #endif
            } else {
                PinEntryPanel { pin in
                    let accepted = onSubmit(pin)
                    if !accepted {
                        lockoutRemaining = store.gateLockoutRemaining
                        if lockoutRemaining > 0 {
                            // The strike that started a lockout.
                            Announce.post("\(theme.copy.lockoutTitle) \(theme.copy.lockoutCountdown(Int(lockoutRemaining.rounded(.up))))")
                        }
                    }
                    return accepted
                }

                footer
            }
        }
        .padding(.horizontal, PinMetrics.pinCardHPad)
        .padding(.vertical, PinMetrics.pinCardVPad)
        .frame(maxWidth: PinMetrics.pinCardWidth)
        .background(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .fill(theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
        .accessibilityAddTraits(.isModal)
        #if os(tvOS)
        .focusSection()
        #endif
    }
}

// MARK: - PinGateModal (verify — grown-up profile entry)

/// Full-screen PIN gate over the profile picker for `store.pendingPINUser`.
/// Wrong PINs count toward the shared 3-strike lockout; "Forgot PIN?" moves
/// to the account password with the PIN left intact — only a successful
/// password sign-in clears it (see `AppStore.forgotParentPIN`).
struct PinGateModal: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let user: JellyfinUser

    var body: some View {
        PinModalScaffold(
            title: theme.copy.pinTitle,
            prompt: theme.copy.pinEnterPrompt(name: user.name),
            onSubmit: { pin in
                guard store.verifyParentPIN(pin) else { return false }
                // Verified — submitPIN re-checks and enters with the token.
                Task { await store.submitPIN(pin) }
                return true
            },
            onCancel: { store.cancelPINGate() }
        ) {
            forgotButton
        }
    }

    @ViewBuilder private var forgotButton: some View {
        #if os(tvOS)
        TVPill(label: theme.copy.pinForgot) {
            store.forgotParentPIN()
        }
        #else
        Button {
            store.forgotParentPIN()
        } label: {
            Text(theme.copy.pinForgot)
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)
                .frame(minHeight: 40)
                .padding(.horizontal, 14)
        }
        .accessibilityIdentifier("pin-gate-forgot")
        #endif
    }
}

// MARK: - ParentProofModal (destructive / parental-config actions)

/// The one gate for `store.requestParentProof`: the parent PIN when set,
/// else the math gate ("Ask a grown-up"). Hosted once by RootView /
/// RootView above everything, so any screen can request proof.
struct ParentProofModal: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        if let request = store.parentProofRequest {
            if store.parentPINIsSet {
                PinModalScaffold(
                    title: theme.copy.pinTitle,
                    prompt: theme.copy.pinProofPrompt(request.reason),
                    onSubmit: { pin in
                        guard store.verifyParentPIN(pin) else { return false }
                        store.completeParentProof()
                        return true
                    },
                    onCancel: { store.cancelParentProof() }
                ) {
                    EmptyView()
                }
            } else {
                #if os(tvOS)
                TVMathGateOverlay(
                    subtitle: theme.copy.mathProofPrompt(request.reason),
                    onUnlocked: { store.completeParentProof() },
                    onCancel: { store.cancelParentProof() }
                )
                #else
                MathGateModal(
                    subtitle: theme.copy.mathProofPrompt(request.reason),
                    onUnlocked: { store.completeParentProof() },
                    onCancel: { store.cancelParentProof() }
                )
                #endif
            }
        }
    }
}

// MARK: - PinSetupModal (create — offered after a password sign-in)

/// Two-step create-and-confirm PIN setup, raised via `store.showPINSetup`
/// right after a grown-up authenticated with their password on a device with
/// no parent PIN (and from the settings "Parent PIN" row). Dismissible — the
/// password wall keeps working without one, and "Not now" is remembered.
struct PinSetupModal: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    @State private var firstEntry: String?
    @State private var mismatched = false

    private var subtitle: String {
        if firstEntry != nil { return theme.copy.pinConfirmPrompt }
        return mismatched ? theme.copy.pinMismatch : theme.copy.pinSetupPrompt
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(theme.railActive)
                        .frame(width: 64, height: 64)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(theme.accent)
                }

                VStack(spacing: 6) {
                    Text(theme.copy.pinSetupTitle)
                        .font(theme.display(PinMetrics.pinTitleSize, weight: .semibold))
                        .foregroundColor(theme.text)
                    Text(subtitle)
                        .font(theme.body(PinMetrics.pinBodySize, weight: .semibold))
                        .foregroundColor(mismatched && firstEntry == nil ? Palette.alert : theme.dim)
                        .multilineTextAlignment(.center)
                }

                PinEntryPanel { pin in
                    if let first = firstEntry {
                        guard pin == first else {
                            firstEntry = nil
                            mismatched = true
                            return false
                        }
                        // Storage can fail (no active server) — keep the
                        // modal up and start over rather than closing on a
                        // PIN that was never saved.
                        guard store.completePINSetup(pin) else {
                            firstEntry = nil
                            mismatched = false
                            return false
                        }
                        return true
                    }
                    mismatched = false
                    firstEntry = pin
                    return true
                }

                notNowButton
            }
            .padding(.horizontal, PinMetrics.pinCardHPad)
            .padding(.vertical, PinMetrics.pinCardVPad)
            .frame(maxWidth: PinMetrics.pinCardWidth)
            .background(
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .fill(theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .strokeBorder(theme.hairline, lineWidth: 1)
            )
            .accessibilityAddTraits(.isModal)
            #if os(tvOS)
            .focusSection()
            #endif
            .padding(.horizontal, 20)
        }
        #if os(tvOS)
        .onExitCommand { store.dismissPINSetup() }
        #endif
        .transition(.opacity)
        // No container-level identifier here: SwiftUI propagates it to every
        // child, which used to clobber `pin-setup-not-now` and make the
        // decline button unfindable (broke UI-test dismissal on iPad).
    }

    @ViewBuilder private var notNowButton: some View {
        #if os(tvOS)
        TVPill(label: theme.copy.pinNotNow) {
            store.dismissPINSetup()
        }
        #else
        Button {
            store.dismissPINSetup()
        } label: {
            Text(theme.copy.pinNotNow)
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)
                .frame(minHeight: 40)
                .padding(.horizontal, 14)
        }
        // Hardware Escape = "Not now" (parity with the other modals' close).
        .escapeCancels()
        .accessibilityIdentifier("pin-setup-not-now")
        #endif
    }
}

// MARK: - Shared metrics

private enum PinMetrics {
    #if os(tvOS)
    static let pinTitleSize: CGFloat = 40
    static let pinBodySize: CGFloat = 21
    static let pinCardWidth: CGFloat = 620
    static let pinCardHPad: CGFloat = 48
    static let pinCardVPad: CGFloat = 44
    #else
    static let pinTitleSize: CGFloat = 24
    static let pinBodySize: CGFloat = 14
    static let pinCardWidth: CGFloat = 400
    static let pinCardHPad: CGFloat = 32
    static let pinCardVPad: CGFloat = 30
    #endif
}
