import SwiftUI

// MARK: - ProfilePickerScreen ("Who's watching?")
//
// Full-screen overlay listing the
// Jellyfin users on the active server. Kid (password-less) users enter
// immediately; grown-ups go through the PasswordModal.

struct ProfilePickerScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false
    @State private var usersLoaded = false
    @State private var showManualSignIn = false
    /// Screen width for the wrapping profile grid.
    @State private var pickerWidth: CGFloat = 0
    /// Another profile's avatar edit waiting on the grown-up check.
    @State private var avatarGateUser: JellyfinUser?

    var body: some View {
        ZStack {
            theme.bg.ignoresSafeArea()
                .measureWidth($pickerWidth)

            // Brand lockup + connection badge, pinned top-center.
            VStack(spacing: 14) {
                BrandLockup(tileSize: 38, wordmarkSize: 24)

                ConnectionBadge()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, Metrics.contentPadding)

            // Centered heading + profiles.
            VStack(spacing: 50) {
                Text("Who's watching?")
                    .font(theme.display(46, weight: .semibold))
                    .foregroundColor(theme.text)

                if store.users.isEmpty {
                    if usersLoaded {
                        ManualSignInPanel()
                    } else {
                        loadingView
                    }
                } else {
                    // Scroll only when needed: a big family (13+ profiles)
                    // outgrows a smaller iPad's height — the wrapped grid
                    // stays centered while it fits, and falls back to a
                    // vertical scroll instead of overflowing off-screen.
                    ViewThatFits(in: .vertical) {
                        profilesRow
                        ScrollView(.vertical, showsIndicators: false) {
                            profilesRow
                        }
                    }

                    if store.authError != nil {
                        authErrorBanner
                            .transition(.opacity)
                    }

                    Button {
                        if store.changeServerNeedsGate {
                            store.requestParentProof(reason: "sign in with a different account") {
                                showManualSignIn = true
                            }
                        } else {
                            showManualSignIn = true
                        }
                    } label: {
                        Text("Sign in with a different account")
                            .font(theme.display(16, weight: .semibold))
                            .foregroundColor(theme.dim)
                            .frame(minHeight: 44)
                            .padding(.horizontal, 16)
                    }
                }
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 24)

            // Low-key change-server affordance at the bottom. With a session
            // active (or Kids Mode locked), it sits behind the grown-up gate;
            // first-run setup (no profile yet) stays one tap away.
            Button(action: changeServerTapped) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Change server")
                        .font(theme.display(15, weight: .semibold))
                }
                .foregroundColor(theme.dim)
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 36)

            // Big friendly way back to the shell — only when a session exists
            // (RootView keeps MainShell alive underneath this overlay).
            if store.profile != nil {
                Button(action: {
                    store.authError = nil
                    store.showProfilePicker = false
                }) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(theme.text)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(theme.card))
                }
                .buttonStyle(CardPressStyle())
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityLabel("Go back")
                .accessibilityIdentifier("picker-close")
            }

            // Grown-up password gate.
            if let user = store.pendingAuthUser {
                PasswordModal(user: user)
                    .transition(.opacity)
                    .zIndex(1)
            }

            // Manual sign-in for an account not shown in the picker.
            if showManualSignIn {
                Color.black.opacity(0.7)
                    .ignoresSafeArea()
                    .onTapGesture { showManualSignIn = false }
                    .zIndex(2)
                ManualSignInPanel(onCancel: { showManualSignIn = false })
                    .transition(.opacity)
                    .zIndex(3)
            }

            // Grown-up profile entry: the parent PIN is the wall.
            if let user = store.pendingPINUser {
                PinGateModal(user: user)
                    .zIndex(4)
            }

            // Opt-in-locked kid profile: the grown-up check is enough. The
            // store raises this from `selectProfile`, so every picker (iOS,
            // phone, tvOS) shares one decision.
            if let user = store.pendingKidGateUser {
                MathGateModal(
                    subtitle: "Solve this to watch as \(user.name)",
                    onUnlocked: {
                        // The solved gate opened the grown-up window, so the
                        // re-selection passes the store's check and enters.
                        Task { await store.selectProfile(user) }
                    },
                    onCancel: { store.cancelKidGate() }
                )
                .zIndex(4)
            }

            // Editing ANOTHER profile's avatar needs the grown-up check;
            // a kid changing their own picture stays free.
            if let user = avatarGateUser {
                MathGateModal(
                    subtitle: "Solve this to change \(user.name)'s picture",
                    onUnlocked: {
                        avatarGateUser = nil
                        store.avatarPickerUser = user
                    },
                    onCancel: { avatarGateUser = nil }
                )
                .zIndex(4)
            }
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.25),
            value: store.pendingAuthUser
        )
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.25),
            value: store.pendingKidGateUser
        )
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.25),
            value: store.authError
        )
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            }
        }
        .task {
            await store.refreshUsers()
            usersLoaded = true
        }
    }

    private var loadingView: some View {
        VStack(spacing: 18) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(theme.accent)
                .scaleEffect(1.5)
            Text("Finding your family's profiles…")
                .font(theme.body(17, weight: .bold))
                .foregroundColor(theme.dim)
        }
        .frame(height: 190)
    }

    /// One centered row at ≤6 profiles (the original HStack feel — fixed
    /// cells make the LazyVGrid hug its content, so it stays centered);
    /// 7+ profiles wrap onto more rows instead of running off the screen.
    private var profilesRow: some View {
        // 170pt cell (150 avatar + name breathing room) at a 36pt gap ≈ the
        // old 150-wide avatars with 56pt spacing.
        let itemWidth: CGFloat = 170
        let gap: CGFloat = 36
        let usable = (pickerWidth > 0 ? pickerWidth : 1100) - Metrics.contentPadding * 2
        let perRow = max(1, min(
            max(store.users.count, 1),
            Int((usable + gap) / (itemWidth + gap))
        ))
        return LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(itemWidth), spacing: gap, alignment: .top), count: perRow),
            spacing: 34
        ) {
            ForEach(Array(store.users.enumerated()), id: \.element.id) { index, user in
                let isActive = user.id == store.profile?.id
                VStack(spacing: 16) {
                    ZStack(alignment: .bottomTrailing) {
                        Button(action: { select(user) }) {
                            ProfileAvatar(
                                name: user.name,
                                index: index,
                                // The active profile re-enters with no gate, so
                                // it never wears the lock; otherwise the badge
                                // tracks whether entry needs the grown-up check
                                // (all grown-ups + opt-in-locked kids).
                                locked: store.requiresAuthToEnter(user) && !isActive,
                                character: store.avatarCharacter(for: user.id),
                                art: store.avatarArt(for: user.id),
                                imageURL: store.serverAvatarURL(for: user)
                            )
                        }
                        .buttonStyle(CardPressStyle())
                        .accessibilityLabel(accessibilityLabel(for: user, isActive: isActive))

                        editAvatarBadge(for: user)
                    }

                    Button(action: { select(user) }) {
                        VStack(spacing: 3) {
                            Text(user.name)
                                .font(theme.display(20, weight: .semibold))
                                .foregroundColor(theme.text)
                            if isActive {
                                Text("Watching now")
                                    .font(theme.body(13, weight: .bold))
                                    .foregroundColor(theme.accent)
                            }
                        }
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityHidden(true)
                }
            }
        }
    }

    /// Little pencil in the avatar's corner — change your picture without
    /// entering the profile (the first thing kids try to do).
    private func editAvatarBadge(for user: JellyfinUser) -> some View {
        Button {
            // Your own (active-profile) avatar is free to change; anyone
            // else's goes through the grown-up check.
            guard user.id == store.profile?.id || store.settingsAccessGranted else {
                avatarGateUser = user
                return
            }
            if store.readAloudActive {
                ReadAloud.shared.speak("Pick a picture")
            }
            store.avatarPickerUser = user
        } label: {
            ZStack {
                Circle().fill(theme.card)
                Image(systemName: "pencil")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(theme.text)
            }
            .frame(width: 44, height: 44)
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
        }
        .buttonStyle(CardPressStyle())
        .offset(x: 10, y: 10)
        .accessibilityLabel("Change \(user.name)'s picture")
        .accessibilityIdentifier("avatar-edit-\(user.name)")
    }

    private func accessibilityLabel(for user: JellyfinUser, isActive: Bool) -> String {
        if isActive { return "\(user.name), watching now" }
        return user.isGrownUp ? "\(user.name), grown-up profile" : user.name
    }

    /// Friendly, kid-readable feedback when signing in didn't work (the raw
    /// store.authError text only renders inside the grown-up modals).
    private var authErrorBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 26, weight: .semibold))
                .foregroundColor(Palette.alert)
            Text(theme.copy.passwordFailed)
                .font(theme.display(20, weight: .semibold))
                .foregroundColor(theme.text)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
        .background(Capsule().fill(theme.card))
        .accessibilityIdentifier("picker-auth-error")
        .onAppear {
            if store.readAloudActive {
                ReadAloud.shared.speak(theme.copy.passwordFailed)
            }
        }
    }

    private func select(_ user: JellyfinUser) {
        store.authError = nil
        if store.readAloudActive {
            ReadAloud.shared.speak(user.name)
        }
        // The store decides what gate (if any) this entry needs — locked
        // kids get the math gate, grown-ups the PIN/password.
        Task { await store.selectProfile(user) }
    }

    private func changeServerTapped() {
        if store.changeServerNeedsGate {
            // Parent proof: the PIN when one is set, else the math gate.
            store.requestParentProof(reason: "change servers") {
                store.beginAddServer()
            }
        } else {
            store.beginAddServer()
        }
    }
}

// MARK: - ConnectionBadge

/// Small capsule with a reachability dot + the active server's name
/// (compact form).
private struct ConnectionBadge: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        if let server = store.activeServer {
            HStack(spacing: 10) {
                ConnectionDot(reachable: !store.offline)
                Text(server.name)
                    .font(theme.display(14, weight: .semibold))
                    .foregroundColor(theme.text)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Capsule().fill(theme.card))
        }
    }
}

// MARK: - PasswordModal

/// Grown-up password gate:
/// dark blurred overlay, centered panel with the user's avatar, a SecureField
/// that shakes + turns red on a wrong password, Cancel + Unlock.
private struct PasswordModal: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let user: JellyfinUser

    @State private var password = ""
    @State private var shakes: CGFloat = 0
    /// True while a submit is in flight — the Unlock button shows a spinner
    /// and further submits are ignored (double-tapping the button raced two
    /// authentications).
    @State private var working = false
    @FocusState private var fieldFocused: Bool

    private var avatarIndex: Int {
        store.users.firstIndex(of: user) ?? 0
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.7).ignoresSafeArea()

            VStack(spacing: 0) {
                ProfileAvatar(
                    name: user.name,
                    index: avatarIndex,
                    locked: true,
                    size: 84,
                    character: store.avatarCharacter(for: user.id),
                    art: store.avatarArt(for: user.id)
                )
                .padding(.bottom, 16)

                Text("Hi, \(user.name)")
                    .font(theme.display(24, weight: .semibold))
                    .foregroundColor(theme.text)
                    .padding(.bottom, 6)

                Text("Enter your password")
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(theme.dim)
                    .padding(.bottom, 18)

                if store.offline {
                    Text(theme.copy.passwordOfflineHint)
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 14)
                }

                SecureField("", text: $password)
                    .textFieldStyle(.plain)
                    .font(theme.body(19, weight: .bold))
                    .foregroundColor(theme.text)
                    .multilineTextAlignment(.center)
                    .focused($fieldFocused)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .padding(.vertical, 16)
                    .padding(.horizontal, 18)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.25))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                store.authError == nil ? theme.hairline : Palette.alert,
                                lineWidth: 2
                            )
                    )
                    .modifier(ShakeEffect(animatableData: shakes))
                    .onChange(of: password) { _ in store.authError = nil }

                if let error = store.authError {
                    Text(error)
                        .font(theme.body(15, weight: .bold))
                        .foregroundColor(Palette.alert)
                        .padding(.top, 12)
                }

                HStack(spacing: 12) {
                    Button(action: { store.cancelPasswordGate() }) {
                        Text("Cancel")
                            .font(theme.display(18, weight: .semibold))
                            .foregroundColor(theme.text)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(theme.card)
                            )
                    }
                    .buttonStyle(CardPressStyle())
                    // Hardware Escape backs out (parity with the other modals).
                    .escapeCancels()

                    Button(action: submit) {
                        Group {
                            if working {
                                ProgressView().tint(Color(hex: 0x1A1207))
                            } else {
                                Text("Unlock")
                                    .font(theme.display(18, weight: .semibold))
                            }
                        }
                        .foregroundColor(Color(hex: 0x1A1207))
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(theme.accent)
                        )
                    }
                    .buttonStyle(CardPressStyle())
                    .disabled(working)
                }
                .padding(.top, 18)
            }
            .padding(.vertical, 36)
            .padding(.horizontal, 40)
            .frame(width: 400)
            .background(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(theme.surface)
                    .shadow(color: .black.opacity(0.5), radius: 35, y: 30)
            )
        }
        .onAppear { fieldFocused = true }
        .onChange(of: store.authError) { error in
            guard error != nil else { return }
            password = ""
            if reduceMotion {
                // Red border + message carry the signal without movement.
            } else {
                withAnimation(.linear(duration: 0.4)) { shakes += 1 }
            }
        }
    }

    private func submit() {
        let entered = password
        guard !working else { return }
        working = true
        Task {
            await store.submitPassword(entered)
            working = false
        }
    }
}

// ShakeEffect lives in UI/Components/Controls.swift and is shared.

// MARK: - Preview

/// Shown when the server hides every user from the login screen
/// (`/Users/Public` is empty) — a grown-up signs in once by name and the
/// full family list is fetched and cached for the picker.
private struct ManualSignInPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var onCancel: (() -> Void)?

    @State private var username = ""
    @State private var password = ""
    @State private var working = false
    /// True while the panel shows the Quick Connect code instead of the
    /// username/password fields.
    @State private var showQuickConnect = false

    var body: some View {
        VStack(spacing: 16) {
            if showQuickConnect {
                QuickConnectPanel(onCancel: { showQuickConnect = false })
            } else {
                signInFields
            }
        }
        .padding(28)
        .frame(width: 380)
        .background(
            RoundedRectangle(cornerRadius: Metrics.panelRadius)
                .fill(theme.surface)
        )
        .task { await store.refreshQuickConnectAvailability() }
    }

    @ViewBuilder
    private var signInFields: some View {
            Text("Your server keeps profiles private — sign in once and we'll remember everyone.")
                .font(theme.body(15, weight: .bold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)

            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(theme.body(18, weight: .bold))
                .foregroundColor(theme.text)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(theme.bg.opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(theme.hairline, lineWidth: 1)
                        )
                )

            SecureField("Password", text: $password)
                .font(theme.body(18, weight: .bold))
                .foregroundColor(theme.text)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(theme.bg.opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(theme.hairline, lineWidth: 1)
                        )
                )
                .onSubmit { submit() }

            if let error = store.authError {
                Text(error)
                    .font(theme.body(14, weight: .bold))
                    .foregroundColor(Palette.alert)
            }

            Button(action: submit) {
                Group {
                    if working {
                        ProgressView().tint(theme.bg)
                    } else {
                        Text("Sign in")
                            .font(theme.display(18, weight: .semibold))
                    }
                }
                .foregroundColor(theme.bg)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(theme.accent))
                .opacity(username.isEmpty ? 0.45 : 1)
            }
            .disabled(username.isEmpty || working)

            // Code sign-in — no password typing. Hidden when the server has
            // Quick Connect off.
            if store.quickConnectAvailable == true {
                Button {
                    showQuickConnect = true
                } label: {
                    Text(theme.copy.quickConnectButton)
                        .font(theme.display(15, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 16)
                }
                .accessibilityIdentifier("signin-quickconnect")
            }

            if let onCancel {
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(theme.display(16, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 16)
                }
            }
    }

    private func submit() {
        guard !username.isEmpty, !working else { return }
        working = true
        Task {
            await store.signIn(username: username, password: password)
            working = false
        }
    }
}

struct ProfilePickerScreen_Previews: PreviewProvider {
    static var previews: some View {
        let api = JellyfinClient()
        let store = AppStore(
            api: api,
            downloads: DownloadManager(api: api),
            discovery: ServerDiscovery(),
            prober: ConnectionProber(),
            persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("PreviewState", isDirectory: true)),
            keychain: KeychainStore(useUserDefaults: true)
        )
        store.users = [
            JellyfinUser(id: "u1", name: "Maya"),
            JellyfinUser(id: "u2", name: "Ivy"),
            JellyfinUser(id: "u3", name: "Grown-up", hasPassword: true),
        ]
        return ProfilePickerScreen()
            .environmentObject(store)
            .environment(\.theme, .playful)
            .previewInterfaceOrientation(.landscapeLeft)
            .previewDevice("iPad Pro (11-inch) (4th generation)")
    }
}
