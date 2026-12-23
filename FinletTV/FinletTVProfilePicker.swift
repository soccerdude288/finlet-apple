import SwiftUI

// MARK: - FinletTVProfilePicker
// Who is watching. A row of large avatar tiles, the gates that stand in
// front of some of them, and the two ways in for a server that hides its
// accounts (a typed sign-in, Quick Connect).
//
// EVERY gate decision belongs to `AppStore.selectProfile`: this screen
// calls it for every press and renders whichever pending state came back.
//
//   - `pendingPINUser`     → a grown-up profile on a device with a parent PIN.
//   - `pendingAuthUser`    → the account password (no PIN yet, or the PIN gate
//                            fell through because this user has never signed
//                            in on this Apple TV).
//   - `pendingKidGateUser` → an opt-in-locked kid profile. Math ALWAYS, even
//                            when a PIN exists — the 16 app's own rule.
//
// Back: a picker raised EXPLICITLY over a live session returns to it on
// Menu. A picker raised BY the Back cascade (`profilePickerRaisedByBack`)
// and the first-run picker leave Menu unhandled, so it falls through to
// the system and repeated presses reach the Apple TV Home Screen.

struct FinletTVProfilePicker: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    /// Gates this screen raises itself, as opposed to the ones the store
    /// publishes — kept apart so the store stays the only thing that
    /// decides whether a PROFILE is walled.
    private enum LocalGate {
        case manualSignIn
        case quickConnect
        case changeServer
    }

    @State private var localGate: LocalGate?
    @State private var loaded = false
    @Namespace private var pickerNS
    private let copy = FinletCopy()

    /// Avatar side tracks `.title` so the glyph never clips when Dynamic
    /// Type grows; tile width is derived from it so every tile in the
    /// focus row stays the same width.
    @ScaledMetric(relativeTo: .title) private var avatarSide: CGFloat = baseAvatarSide

    private var overlayUp: Bool { activeGate != nil }

    var body: some View {
        VStack(spacing: 44) {
            Text(copy.whosWatchingTitle)
                .font(.largeTitle.weight(.semibold))

            if !loaded && store.users.isEmpty {
                ProgressView()
                    .frame(maxHeight: .infinity)
            } else if store.users.isEmpty {
                emptyUsers
            } else {
                tiles
            }

            secondaryActions

            if let error = Self.displayedAuthError(
                storeError: store.authError,
                offline: store.offline,
                overlayUp: overlayUp
            ) {
                Text(error)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 80)
        .padding(.vertical, 60)
        .safeAreaInset(edge: .bottom) { serverBadge }
        .background(theme.bg.ignoresSafeArea())
        .disabled(overlayUp)
        .modifier(FinletTVConditionalExit(
            enabled: store.profile != nil && !overlayUp && !store.profilePickerRaisedByBack
        ) {
            store.authError = nil
            store.showProfilePicker = false
        })
        // Presented on a Bool, with the gate read INSIDE — not `item:`.
        // The store moves a user BETWEEN gates on purpose (a PIN gate falls
        // through to the password gate, "Forgot PIN?" does the same), and
        // SwiftUI does not exchange a presented cover's content when an
        // item's identity changes.
        .fullScreenCover(isPresented: gatePresented) {
            if let gate = activeGate {
                gateContent(gate)
                    .finletTVCoverBackground()
            }
        }
        .task {
            await store.refreshUsers()
            await store.refreshQuickConnectAvailability()
            loaded = true
        }
        // The availability check reads as "off" while the store is still
        // offline — at launch the network monitor has not always reported
        // by the time the task above runs. Re-ask once it has.
        .onChange(of: store.offline) { _, offline in
            guard !offline, store.quickConnectAvailable != true else { return }
            Task { await store.refreshQuickConnectAvailability() }
        }
    }

    // MARK: Tiles

    /// A plain row, as the 16 app draws it: a family server has a handful
    /// of profiles, and a scroll view would pin them to the leading edge.
    private var tiles: some View {
        HStack(alignment: .top, spacing: 56) {
            ForEach(Array(store.users.enumerated()), id: \.element.id) { index, user in
                profileTile(user)
                    .prefersDefaultFocus(index == 0, in: pickerNS)
            }
        }
        .padding(40)
        .focusSection()
        .focusScope(pickerNS)
    }

    private func profileTile(_ user: JellyfinUser) -> some View {
        let isActive = user.id == store.profile?.id
        // A wall the kid can see before they press it. `isActive` never
        // shows one: re-entering the profile you are in asks for nothing.
        let locked = store.requiresAuthToEnter(user) && !isActive
        return VStack(spacing: 20) {
            Button {
                store.authError = nil
                Task { await store.selectProfile(user) }
            } label: {
                avatar(for: user)
                    .overlay(alignment: .bottomTrailing) {
                        if locked {
                            Image(systemName: "lock.fill")
                                .font(.title3)
                                .padding(14)
                                .background(.thinMaterial, in: Circle())
                                .padding(12)
                        }
                    }
            }
            // The system card: focus lifts, tilts and lights the whole
            // tile, and the avatar fills it so there is no plate showing
            // behind a shape.
            .buttonStyle(.card)
            .accessibilityLabel(Self.accessibilityLabel(name: user.name, locked: locked, isActive: isActive))

            // Two lines under a fixed tile rather than one hard ellipsis.
            // Hidden from VoiceOver: the button above already speaks the
            // name, and a second stop would only repeat it.
            Text(user.name)
                .font(.title3)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .accessibilityHidden(true)
        }
        .frame(width: Self.tileWidth(forAvatarSide: avatarSide))
    }

    @ViewBuilder private func avatar(for user: JellyfinUser) -> some View {
        let side = avatarSide
        ZStack {
            Rectangle().fill(.quaternary)
            if let art = store.avatarArt(for: user.id) {
                AvatarArtView(art: art, side: side, glyphSize: Self.avatarGlyphSize(side: side))
            } else if let url = store.serverAvatarURL(for: user, maxWidth: Self.avatarImageMaxWidth) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    initialText(for: user, side: side)
                }
            } else {
                initialText(for: user, side: side)
            }
        }
        .frame(width: side, height: side)
        .clipped()
        // The glyph is the tile's art, sized to fill the scaled circle, not
        // text to be read: the button's label carries the name.
        .accessibilityHidden(true)
    }

    private func initialText(for user: JellyfinUser, side: CGFloat) -> some View {
        Text(Self.initial(of: user.name))
            .font(.system(size: Self.avatarInitialSize(side: side), weight: .semibold, design: .rounded))
    }

    /// Servers that hide every user from the login screen still need a way
    /// in: a typed sign-in, and Quick Connect when the server offers it —
    /// no remote-keyboard password. When the server itself is mute, say so —
    /// do not blame the password for a reachability failure.
    private var emptyUsers: some View {
        ContentUnavailableView {
            Label(
                store.offline ? copy.cannotReachServerTitle : copy.noProfilesTitle,
                systemImage: store.offline
                    ? "wifi.exclamationmark"
                    : "person.crop.circle.badge.questionmark"
            )
        } description: {
            Text(
                store.offline
                    ? copy.cannotReachServerHint
                    : copy.tvNoProfilesHint
            )
        }
    }

    private var secondaryActions: some View {
        HStack(spacing: 24) {
            if store.users.isEmpty {
                Button(copy.signInWithUsername, systemImage: "person.fill") {
                    localGate = .manualSignIn
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button(copy.signInWithName, systemImage: "person.badge.key") {
                    localGate = .manualSignIn
                }
            }
            // Code sign-in: the first-run rescue for Siri Remote typing.
            // Hidden when the server has Quick Connect off.
            if store.quickConnectAvailable == true {
                Button(AppCopy(mode: .grownup).quickConnectButton, systemImage: "qrcode") {
                    localGate = .quickConnect
                }
            }
            Button(copy.changeServer, systemImage: "externaldrive.badge.wifi") {
                changeServerTapped()
            }
        }
        .focusSection()
    }

    private var serverBadge: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(store.offline ? Color.red : Color.green)
                .frame(width: 12, height: 12)
            Text(store.activeServer?.name ?? copy.noServer)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 40)
        .accessibilityElement(children: .combine)
    }

    // MARK: Gates

    /// One cover slot, so two gates can never race each other onto the
    /// screen. Checked in the order the store can move between them.
    private var activeGate: GateKind? {
        if let user = store.pendingPINUser { return .pin(user) }
        if let user = store.pendingAuthUser { return .password(user) }
        if let user = store.pendingKidGateUser { return .kid(user) }
        if let local = localGate { return .local(local) }
        return nil
    }

    private var gatePresented: Binding<Bool> {
        Binding(
            get: { activeGate != nil },
            set: { isPresented in
                guard !isPresented else { return }
                // The Menu button must tear the gate down through the
                // store, or the pending user stays set and the next press
                // looks dead.
                if store.pendingPINUser != nil { store.cancelPINGate() }
                else if store.pendingAuthUser != nil { store.cancelPasswordGate() }
                else if store.pendingKidGateUser != nil { store.cancelKidGate() }
                if localGate == .quickConnect { store.cancelQuickConnect() }
                localGate = nil
            }
        )
    }

    private enum GateKind {
        case pin(JellyfinUser)
        case password(JellyfinUser)
        case kid(JellyfinUser)
        case local(LocalGate)
    }

    @ViewBuilder private func gateContent(_ gate: GateKind) -> some View {
        switch gate {
        case .pin(let user):
            FinletTVPINEntryGate(user: user)
        case .password(let user):
            FinletTVPasswordGate(user: user, onDone: {})
        case .kid(let user):
            FinletTVParentGate(
                method: .mathOnly,
                reason: copy.proofReasonWatchAs(user.name),
                onProved: {
                    // The solved gate opened the grown-up window, so
                    // re-selecting now passes the store's own check.
                    Task { await store.selectProfile(user) }
                },
                chrome: .overlay(onCancel: { store.cancelKidGate() })
            )
            .accessibilityAddTraits(.isModal)
        case .local(.manualSignIn):
            FinletTVPasswordGate(user: nil, onDone: { localGate = nil })
        case .local(.quickConnect):
            FinletTVQuickConnectGate(onClose: { localGate = nil })
        case .local(.changeServer):
            FinletTVParentGate(
                method: .pinOrMath,
                reason: copy.proofReasonChangeServers,
                onProved: {
                    localGate = nil
                    store.beginAddServer()
                },
                chrome: .overlay(onCancel: { localGate = nil })
            )
            .accessibilityAddTraits(.isModal)
        }
    }

    /// Gated whenever a session is active or Kids Mode is locked — the
    /// store's rule (`changeServerNeedsGate`), not this screen's.
    private func changeServerTapped() {
        store.authError = nil
        if store.changeServerNeedsGate {
            localGate = .changeServer
        } else {
            store.beginAddServer()
        }
    }

    // MARK: Pure helpers

    /// Default avatar side at the standard text size; `@ScaledMetric` grows it.
    static let baseAvatarSide: CGFloat = 220
    /// Default tile width — 20pt gutter past the avatar so captions align.
    static let baseTileWidth: CGFloat = 240
    /// Fixed server primary image width — Dynamic Type must not change the
    /// URL (and miss the image cache) when the tile side scales.
    static let avatarImageMaxWidth: Int = 440

    /// Glyph fills half the circle; always strictly inside `side`.
    static func avatarGlyphSize(side: CGFloat) -> CGFloat { side * 0.5 }

    /// Initial letter — same fraction as the old fixed 80pt-in-220pt circle.
    static func avatarInitialSize(side: CGFloat) -> CGFloat { side * (80.0 / 220.0) }

    /// Tile width that keeps the 20pt gutter when the avatar side scales.
    static func tileWidth(forAvatarSide side: CGFloat) -> CGFloat {
        side + (baseTileWidth - baseAvatarSide)
    }

    /// Offline / unreachable server must not reuse the password-failure line.
    static func displayedAuthError(
        storeError: String?,
        offline: Bool,
        overlayUp: Bool
    ) -> String? {
        guard !overlayUp, storeError != nil else { return nil }
        if offline {
            return FinletCopy().serverUnreachableError
        }
        return storeError
    }

    static func initial(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(first).uppercased()
    }

    static func accessibilityLabel(name: String, locked: Bool, isActive: Bool) -> String {
        let copy = FinletCopy()
        if isActive { return copy.profileWatchingNow(name) }
        return locked ? copy.profileLocked(name) : name
    }
}

// MARK: - Grown-up profile: the parent PIN is the wall

private struct FinletTVPINEntryGate: View {
    @EnvironmentObject private var store: AppStore
    let user: JellyfinUser

    @State private var pin = ""
    @State private var working = false
    @State private var wrongAttempts = 0
    @State private var lockoutRemaining: TimeInterval = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var copy: AppCopy { AppCopy(mode: .grownup) }
    private var lockedOut: Bool { lockoutRemaining > 0 }

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: lockedOut ? "hourglass" : "lock.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(copy.pinTitle)
                .font(.title.weight(.semibold))
            Text(copy.pinEnterPrompt(name: user.name))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if lockedOut {
                Text(FinletTVParentGate.lockoutText(remaining: lockoutRemaining))
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                Text(FinletCopy().pinLockoutReopens(copy.lockoutTitle))
                    .foregroundStyle(.secondary)
            } else {
                FinletTVEntryDots(count: pin.count, length: AppStore.parentPINLength)
                    .accessibilityLabel(FinletTVEntryDots.accessibilityLabel(
                        step: FinletCopy().pinField, count: pin.count, length: AppStore.parentPINLength
                    ))
                FinletTVDigitPad(entry: $pin, maxLength: AppStore.parentPINLength, onSubmit: submit)
                    // Same pad, same rule as the parent gate: focus stays on
                    // the key, so the progress is spoken.
                    .onChange(of: pin) { _, value in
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
                if let error = store.authError {
                    Text(error).foregroundStyle(.red)
                }
            }

            HStack(spacing: 24) {
                Button(copy.cancel, role: .cancel) { store.cancelPINGate() }
                // Leaves the PIN in place: only a successful password
                // sign-in clears it. Cancelling the password gate changes
                // nothing.
                Button(copy.pinForgot) { store.forgotParentPIN() }
            }
        }
        .frame(maxWidth: 720)
        .padding(48)
        .modifier(ShakeEffect(animatableData: CGFloat(wrongAttempts)))
        .focusSection()
        .accessibilityAddTraits(.isModal)
        .task { lockoutRemaining = store.gateLockoutRemaining }
        .onReceive(ticker) { _ in lockoutRemaining = store.gateLockoutRemaining }
    }

    private func submit() {
        guard pin.count == AppStore.parentPINLength, !working, !lockedOut else { return }
        working = true
        Task {
            // The store verifies, feeds the shared 3-strike ladder, and
            // either enters with the stored token or falls through to the
            // password gate. A wrong PIN leaves this gate standing.
            let ok = await store.submitPIN(pin)
            if !ok {
                store.authError = FinletCopy().wrongPIN
                pin = ""
                lockoutRemaining = store.gateLockoutRemaining
                if reduceMotion {
                    wrongAttempts += 1
                } else {
                    withAnimation(.easeInOut(duration: 0.45)) { wrongAttempts += 1 }
                }
                Announce.post(copy.wrongPIN)
            }
            working = false
        }
    }
}

// MARK: - Account password (one-time grown-up sign-in, or a hidden-users server)

/// `user == nil` is the manual sign-in for servers that hide their user
/// list; otherwise it is `pendingAuthUser`'s one-time password. The system
/// keyboard is the right tool for a password on tvOS — it is the one place
/// this screen types text.
private struct FinletTVPasswordGate: View {
    @EnvironmentObject private var store: AppStore
    let user: JellyfinUser?
    let onDone: () -> Void

    @State private var username = ""
    @State private var password = ""
    @State private var working = false

    private var copy: AppCopy { AppCopy(mode: .grownup) }
    private let finletCopy = FinletCopy()
    private var manual: Bool { user == nil }

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "person.badge.key")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(finletCopy.passwordGateTitle(name: manual ? nil : user?.name))
                .font(.title.weight(.semibold))
            Text(manual
                ? finletCopy.manualSignInPrompt
                : finletCopy.firstTimePasswordPrompt)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if store.offline {
                Text(copy.passwordOfflineHint)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 16) {
                if manual {
                    TextField(finletCopy.usernameField, text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                }
                SecureField(finletCopy.passwordField, text: $password)
                    .textContentType(.password)
                    .onSubmit(submit)
            }
            .frame(maxWidth: 720)

            if let error = store.authError {
                Text(error).foregroundStyle(.red)
            }

            HStack(spacing: 24) {
                Button(copy.cancel, role: .cancel) {
                    store.authError = nil
                    if manual { onDone() } else { store.cancelPasswordGate() }
                }
                Button(working ? finletCopy.signingIn : finletCopy.signInConfirm, action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(manual && username.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(48)
        .focusSection()
        .accessibilityAddTraits(.isModal)
    }

    private func submit() {
        // Double-submit guard: a second Select while the auth round-trip
        // runs must not fire a second one.
        guard !working else { return }
        working = true
        Task {
            if manual {
                await store.signIn(username: username, password: password)
                // A successful sign-in enters the session; the store closes
                // the picker on its own, so this only has to clear itself.
                if store.authError == nil { onDone() }
            } else {
                await store.submitPassword(password)
                // Only on failure: a success enters the session and this
                // gate is on its way out.
                if store.pendingAuthUser != nil { password = "" }
            }
            working = false
        }
    }
}

// MARK: - Quick Connect (big code + poll status)

/// The code stays on screen while the store polls; approval enters the
/// session through the normal path (the picker dismisses itself). Cancel
/// or Menu abandons the attempt through `cancelQuickConnect`.
private struct FinletTVQuickConnectGate: View {
    @EnvironmentObject private var store: AppStore
    let onClose: () -> Void

    /// Big enough to read across the room at the default size, and scaled
    /// with the text setting from there rather than fixed at 96pt.
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 96

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "qrcode")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(copy.quickConnectTitle)
                .font(.title.weight(.semibold))

            switch store.quickConnectPhase {
            case .idle, .starting:
                ProgressView()
                    .padding(.vertical, 20)

            case .waitingForApproval(let code):
                Text(copy.quickConnectInstruction)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text(Self.spaced(code))
                    .font(.system(size: codeSize, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .accessibilityLabel(copy.quickConnectCodeReady(code))
                HStack(spacing: 14) {
                    ProgressView()
                    Text(copy.quickConnectWaiting)
                        .foregroundStyle(.secondary)
                }

            case .failed(let message):
                Text(message)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                Button(copy.quickConnectRetry, systemImage: "arrow.clockwise") {
                    store.beginQuickConnect()
                }
                .buttonStyle(.borderedProminent)
            }

            Button(copy.cancel, role: .cancel) {
                store.cancelQuickConnect()
                onClose()
            }
        }
        .frame(maxWidth: 900)
        .padding(48)
        .focusSection()
        .accessibilityAddTraits(.isModal)
        .onAppear { store.beginQuickConnect() }
    }

    /// "1 2 3 4 5 6" — read off a phone screen a digit at a time.
    /// `QuickConnectPanel.spaced` is not compiled into this target.
    static func spaced(_ code: String) -> String {
        code.map(String.init).joined(separator: " ")
    }
}
