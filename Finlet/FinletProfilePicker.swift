import SwiftUI

// MARK: - FinletProfilePicker
// Who is watching. The 16 app's ProfilePickerScreen is 680 lines; the shape
// here is a grid of tappable profiles plus the gates that stand in front of
// some of them.
//
// EVERY gate decision belongs to `AppStore.selectProfile`, which is why this
// screen calls it for every tap and then renders whichever pending state came
// back. Deciding here which profiles need a wall — rather than asking the
// store — is precisely the drift the fork's parental work has been avoiding:
//
//   - `pendingPINUser`  → a grown-up profile on a device with a parent PIN.
//   - `pendingAuthUser` → the account password (no PIN yet, or the PIN gate
//     fell through because this user has never signed in on this device).
//   - `pendingKidGateUser` → an opt-in-locked kid profile. Math ALWAYS, even
//     when a PIN exists — the 16 app's own rule (`MathGateModal`), inherited
//     rather than re-decided.
//
// Tapping the ACTIVE profile is not a sign-in at all; the store short-circuits
// it back to the shell, which is what keeps "go back" instant and offline.

struct FinletProfilePicker: View {
    @EnvironmentObject private var store: AppStore

    /// Gates this screen raises itself, as opposed to the ones the store
    /// publishes. Kept separate so the store stays the only thing that
    /// decides whether a PROFILE is walled.
    private enum LocalGate: Identifiable {
        case manualSignIn
        case changeServer
        var id: Int { self == .manualSignIn ? 0 : 1 }
    }

    @State private var localGate: LocalGate?
    @State private var loaded = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Wording comes from `FinletCopy` so the picker's sign-in labels match
    /// Home, Browse, and Settings.
    private let copy = FinletCopy()

    /// Tiles widen at accessibility type sizes so a name like "Ivy" can
    /// still wrap on a word boundary instead of mid-word: at AX5 `.callout`
    /// is ~51pt, and a 110pt-minimum cell would break every name apart.
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 200 : 110), spacing: 24)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if !loaded && store.users.isEmpty {
                    ProgressView()
                        .padding(.top, 80)
                } else if store.users.isEmpty {
                    ContentUnavailableView {
                        Label(copy.noProfilesTitle, systemImage: "person.crop.circle.badge.questionmark")
                    } description: {
                        Text(copy.noProfilesHint)
                    } actions: {
                        Button(copy.signInTitle) { localGate = .manualSignIn }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 40)
                } else {
                    LazyVGrid(columns: columns, spacing: 28) {
                        ForEach(store.users) { user in
                            profileTile(user)
                        }
                    }
                    .padding(24)
                }
            }
            .navigationTitle(copy.whosWatchingTitle)
            // Which server these profiles belong to — the question a parent
            // has just before tapping Change Server.
            .navigationSubtitle(store.activeServer?.name ?? "")
            // The shell's banner sits behind this cover, so say it here too.
            .safeAreaInset(edge: .top, spacing: 0) { FinletConnectionBanner() }
            .toolbar {
                // Only offered when there is a session to go back TO; on first
                // run this screen is the only thing standing.
                if store.profile != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(copy.done) {
                            store.authError = nil
                            store.showProfilePicker = false
                        }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(copy.changeServer, systemImage: "externaldrive.badge.wifi") {
                            changeServerTapped()
                        }
                        if !store.users.isEmpty {
                            Button(copy.signInWithName, systemImage: "person.badge.key") {
                                localGate = .manualSignIn
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        // Presented on a Bool, with the gate read INSIDE — not
        // `.sheet(item:)`. The store moves a user BETWEEN gates on purpose:
        // `submitPIN` falls through to the password gate when this user has
        // never signed in on this device, and "Forgot PIN?" does the same by
        // design. SwiftUI does not exchange a presented sheet's content when
        // the item's identity changes, so `item:` would leave a parent staring
        // at the PIN pad they just asked to get past. Same trap, same fix, as
        // the entry cover in FinletEntry.swift.
        .sheet(isPresented: gatePresented) {
            if let gate = activeGate { gateSheet(gate) }
        }
        .task {
            await store.refreshUsers()
            loaded = true
        }
    }

    // MARK: Tiles

    private func profileTile(_ user: JellyfinUser) -> some View {
        let isActive = user.id == store.profile?.id
        return Button {
            store.authError = nil
            Task { await store.selectProfile(user) }
        } label: {
            VStack(spacing: 10) {
                avatar(for: user)
                    .overlay(alignment: .bottomTrailing) {
                        // A wall the kid can see before they tap it. `isActive`
                        // never shows one: re-entering the profile you are
                        // already in asks for nothing.
                        if store.requiresAuthToEnter(user) && !isActive {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .padding(6)
                                .background(.thinMaterial, in: Circle())
                        }
                    }
                // The name IS the identity the tile offers; it wraps rather
                // than clips.
                Text(user.name)
                    .font(.callout)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.accessibilityLabel(
            name: user.name,
            locked: store.requiresAuthToEnter(user) && !isActive,
            isActive: isActive
        ))
    }

    @ViewBuilder private func avatar(for user: JellyfinUser) -> some View {
        // Widens with accessibility type the same way opt-in cards do, so
        // the glyph tracks AX preference without being clipped by a 96pt
        // circle.
        let diameter = FinletProfileAvatar.diameter(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        let glyph = FinletProfileAvatar.glyphPointSize(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        let initialSize = FinletProfileAvatar.initialPointSize(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        ZStack {
            Circle().fill(Self.tileColor(for: user))
            if let art = store.avatarArt(for: user.id) {
                AvatarArtView(art: art, side: diameter, glyphSize: glyph)
            } else if let url = store.serverAvatarURL(for: user) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Text(Self.initial(of: user.name))
                            .font(.system(size: initialSize, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                }
            } else {
                Text(Self.initial(of: user.name))
                    .font(.system(size: initialSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
    }

    /// Stable colour per profile so two "A" tiles are not identical grey
    /// circles. Uses the same gradient palette as the 16-app avatars.
    static func tileColor(for user: JellyfinUser) -> Color {
        let pairs = Palette.avatarGradients
        // FNV-1a gives the same palette index across app launches.
        let hash = user.id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        let index = Int(hash % UInt64(pairs.count))
        return pairs[index].0
    }

    // MARK: Gates

    /// One sheet slot, so two gates can never race each other onto the screen.
    /// Checked in the order the store can move between them: the PIN gate can
    /// hand a user straight to the password gate.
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
                // A swipe-down must tear the gate down through the store, or
                // the pending user stays set and the next tap looks dead.
                if store.pendingPINUser != nil { store.cancelPINGate() }
                else if store.pendingAuthUser != nil { store.cancelPasswordGate() }
                else if store.pendingKidGateUser != nil { store.cancelKidGate() }
                localGate = nil
            }
        )
    }

    private enum GateKind: Identifiable {
        case pin(JellyfinUser)
        case password(JellyfinUser)
        case kid(JellyfinUser)
        case local(LocalGate)

        var id: String {
            switch self {
            case .pin(let u): return "pin-\(u.id)"
            case .password(let u): return "password-\(u.id)"
            case .kid(let u): return "kid-\(u.id)"
            case .local(let l): return "local-\(l.id)"
            }
        }
    }

    @ViewBuilder private func gateSheet(_ gate: GateKind) -> some View {
        switch gate {
        case .pin(let user):
            FinletPINGateSheet(user: user)
        case .password(let user):
            FinletPasswordGateSheet(user: user)
        case .kid(let user):
            FinletProofSheet(
                method: .mathOnly,
                reason: copy.proofReasonWatchAs(user.name),
                onProved: {
                    // The solved gate opened the grown-up window, so
                    // re-selecting now passes the store's own check.
                    Task { await store.selectProfile(user) }
                },
                chrome: .sheet(onCancel: { store.cancelKidGate() })
            )
        case .local(.manualSignIn):
            FinletManualSignInSheet(onDone: { localGate = nil })
        case .local(.changeServer):
            FinletProofSheet(
                method: .pinOrMath,
                reason: copy.proofReasonChangeServers,
                onProved: {
                    localGate = nil
                    store.beginAddServer()
                },
                chrome: .sheet(onCancel: { localGate = nil })
            )
        }
    }

    private func changeServerTapped() {
        if store.changeServerNeedsGate {
            localGate = .changeServer
        } else {
            store.beginAddServer()
        }
    }

    // MARK: Pure helpers (tested)

    /// First letter, uppercased — the fallback when a profile has neither a
    /// chosen character nor a server picture.
    static func initial(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(first).uppercased()
    }

    static func accessibilityLabel(name: String, locked: Bool, isActive: Bool) -> String {
        let copy = FinletCopy()
        if isActive { return copy.profileWatchingNow(name) }
        return locked ? copy.profileLocked(name) : name
    }

    /// Known-user password gate: empty must not fire an auth request.
    static func canSubmitKnownUserPassword(_ password: String) -> Bool {
        !password.isEmpty
    }
}

// MARK: - Avatar size at accessibility type sizes

/// Circle and glyph sizes for a profile tile. Widens with the same
/// `CardDynamicTypeWidth.accessibilityScale` step the shelf cards use, so
/// decorative type tracks AX preference without clipping.
enum FinletProfileAvatar {
    static let baseDiameter: CGFloat = 96
    static let baseGlyph: CGFloat = 48
    static let baseInitial: CGFloat = 40

    static func diameter(isAccessibilitySize: Bool) -> CGFloat {
        isAccessibilitySize
            ? baseDiameter * CardDynamicTypeWidth.accessibilityScale
            : baseDiameter
    }

    static func glyphPointSize(isAccessibilitySize: Bool) -> CGFloat {
        isAccessibilitySize
            ? baseGlyph * CardDynamicTypeWidth.accessibilityScale
            : baseGlyph
    }

    static func initialPointSize(isAccessibilitySize: Bool) -> CGFloat {
        isAccessibilitySize
            ? baseInitial * CardDynamicTypeWidth.accessibilityScale
            : baseInitial
    }
}

// MARK: - Grown-up profile: the parent PIN is the wall

private struct FinletPINGateSheet: View {
    @EnvironmentObject private var store: AppStore
    let user: JellyfinUser

    @State private var pin = ""
    @State private var working = false
    @FocusState private var focused: Bool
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

    /// Pinned, like the theme: the fork has one look, so it has one voice.
    /// Mode-aware copy would swap "Who's watching?" for the playful wording
    /// on a kid profile, which is the dual UI coming back through the text.
    private var copy: AppCopy { AppCopy(mode: .grownup) }
    /// The fork's own table for the strings `AppCopy` has no PIN-gate form of.
    private let finlet = FinletCopy()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text(copy.pinEnterPrompt(name: user.name))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                SecureField(finlet.pinField, text: $pin)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.title2)
                    .frame(maxWidth: 200)
                    .focused($focused)
                    .onSubmit { submit() }

                if let error = store.authError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }

                // Leaves the PIN in place: only a successful password sign-in
                // clears it. Cancelling the password gate changes nothing.
                Button(copy.pinForgot) { store.forgotParentPIN() }
                    .font(.footnote)

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(copy.pinTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(finlet.cancel) { store.cancelPINGate() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(finlet.unlock) { submit() }
                        .disabled(pin.isEmpty || working)
                }
            }
        }
        .presentationDetents([.medium, .large], selection: detent)
        .task { focused = true }
    }

    private func submit() {
        guard !pin.isEmpty, !working else { return }
        working = true
        Task {
            // The store verifies, feeds the shared 3-strike ladder, and either
            // enters with the stored token or falls through to the password
            // gate. A wrong PIN leaves this sheet standing.
            let ok = await store.submitPIN(pin)
            if !ok {
                store.authError = finlet.wrongPIN
                pin = ""
            }
            working = false
        }
    }
}

// MARK: - Account password

private struct FinletPasswordGateSheet: View {
    @EnvironmentObject private var store: AppStore
    let user: JellyfinUser

    @State private var password = ""
    @State private var working = false
    @FocusState private var focused: Bool
    private let copy = FinletCopy()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(copy.passwordField, text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .onSubmit { submit() }
                } header: {
                    Text(copy.passwordFor(user.name))
                } footer: {
                    if let error = store.authError {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(copy.signInTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.cancel) { store.cancelPasswordGate() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy.signInConfirm) { submit() }
                        .disabled(!FinletProfilePicker.canSubmitKnownUserPassword(password) || working)
                }
            }
        }
        .presentationDetents([.medium])
        .task { focused = true }
    }

    private func submit() {
        guard FinletProfilePicker.canSubmitKnownUserPassword(password), !working else { return }
        working = true
        Task {
            await store.submitPassword(password)
            // Only on failure: a success enters the session and closes the
            // picker, and this sheet is on its way out.
            if store.pendingAuthUser != nil {
                password = ""
                working = false
            }
        }
    }
}

// MARK: - Manual sign-in (servers that hide their accounts)

private struct FinletManualSignInSheet: View {
    @EnvironmentObject private var store: AppStore
    let onDone: () -> Void

    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    private let copy = FinletCopy()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(copy.usernameField, text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(copy.passwordField, text: $password)
                        .textContentType(.password)
                } footer: {
                    if let error = store.authError {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(copy.signInTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.cancel) {
                        store.authError = nil
                        onDone()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy.signInConfirm) { submit() }
                        .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || working)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func submit() {
        guard !working else { return }
        working = true
        Task {
            await store.signIn(username: username, password: password)
            // A successful sign-in enters the session; the store closes the
            // picker on its own, so this sheet only has to clear itself.
            if store.authError == nil { onDone() }
            working = false
        }
    }
}
