import SwiftUI

// MARK: - PhoneProfilesScreen ("Who's watching?")
// Profiles: brand lockup (58 gradient tile + name), centered avatar
// row (94px gradient tiles, lock badge on the parent), "Read to me" chip in
// kid mode, server badge bottom. Kid taps enter immediately; the parent gets
// a password sheet (verified against the server, same as the iPad flow).

struct PhoneProfilesScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false
    @State private var usersLoaded = false
    @State private var showManualSignIn = false
    /// Another profile's avatar edit waiting on the grown-up check.
    @State private var avatarGateUser: JellyfinUser?

    var body: some View {
        ZStack {
            theme.bg.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    brandLockup
                        .padding(.top, 54)
                        .padding(.bottom, 28)

                    Text("Who's watching?")
                        .font(theme.display(27, weight: theme.mode == .kid ? .semibold : .medium))
                        .foregroundColor(theme.text)
                        .padding(.bottom, 26)

                    if store.users.isEmpty {
                        if usersLoaded {
                            PhoneManualSignInPanel()
                                .padding(.horizontal, 24)
                        } else {
                            loadingView
                        }
                    } else {
                        avatarGrid
                            .padding(.horizontal, 24)
                            .padding(.bottom, 22)

                        if store.authError != nil {
                            authErrorBanner
                                .padding(.bottom, 16)
                                .transition(.opacity)
                        }

                        if theme.mode == .kid {
                            readAloudChip
                                .padding(.bottom, 14)
                        }

                        Button {
                            store.authError = nil
                            showManualSignIn = true
                        } label: {
                            Text("Sign in with a different account")
                                .font(theme.body(12.5, weight: .bold))
                                .foregroundColor(theme.dim)
                                .frame(minHeight: 44)
                                .padding(.horizontal, 16)
                        }
                    }

                    Spacer(minLength: 120)
                }
                .frame(maxWidth: .infinity)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 18)

            // Server badge + change-server, pinned at the bottom.
            VStack(spacing: 10) {
                if let server = store.activeServer {
                    HStack(spacing: 7) {
                        ConnectionDot(reachable: !store.offline)
                        Text(server.name)
                            .font(theme.body(11.5, weight: .bold))
                            .foregroundColor(theme.dim)
                    }
                    .accessibilityElement(children: .combine)
                }
                Button(action: changeServerTapped) {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Change server")
                            .font(theme.body(11.5, weight: .bold))
                    }
                    .foregroundColor(theme.dim.opacity(0.8))
                    .frame(minHeight: 38)
                    .padding(.horizontal, 14)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 18)

            // Way back into the app when a session already exists.
            if store.profile != nil {
                Button {
                    store.authError = nil
                    store.showProfilePicker = false
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(theme.text)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(theme.card))
                }
                .buttonStyle(CardPressStyle())
                .padding(.leading, PhoneMetrics.pad)
                .padding(.top, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityLabel("Go back")
                .accessibilityIdentifier("picker-close")
            }

            if let user = store.pendingAuthUser {
                PhonePasswordSheet(user: user)
                    .transition(.opacity)
                    .zIndex(1)
            }

            if showManualSignIn {
                Color.black.opacity(0.7)
                    .ignoresSafeArea()
                    .onTapGesture { showManualSignIn = false }
                    .zIndex(2)
                PhoneManualSignInPanel(onCancel: { showManualSignIn = false })
                    .padding(.horizontal, 24)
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: store.pendingAuthUser)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showManualSignIn)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: store.pendingKidGateUser)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: store.authError)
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

    // MARK: Brand lockup

    private var brandLockup: some View {
        VStack(spacing: 10) {
            FinMarkTile(
                variant: theme.mode == .grownup ? .grownUp : .sunset,
                size: 58,
                cornerRadius: 18
            )
            .shadow(color: .black.opacity(0.4), radius: 17, y: 10)
            FinletWordmark(mode: theme.mode, size: 20, color: theme.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Finlet")
    }

    // MARK: Avatars

    private var avatarGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 94, maximum: 110), spacing: 22, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: 22) {
            ForEach(Array(store.users.enumerated()), id: \.element.id) { index, user in
                let isActive = user.id == store.profile?.id
                VStack(spacing: 9) {
                    ZStack(alignment: .bottomTrailing) {
                        Button(action: { select(user) }) {
                            ProfileAvatar(
                                name: user.name,
                                index: index,
                                locked: store.requiresAuthToEnter(user) && !isActive,
                                size: 94,
                                character: store.avatarCharacter(for: user.id),
                                art: store.avatarArt(for: user.id),
                                imageURL: store.serverAvatarURL(for: user)
                            )
                        }
                        .buttonStyle(CardPressStyle())
                        .accessibilityLabel(user.isGrownUp ? "\(user.name), grown-up profile" : user.name)

                        editAvatarBadge(for: user)
                    }

                    VStack(spacing: 2) {
                        Text(user.name)
                            .font(theme.display(14, weight: .semibold))
                            .foregroundColor(theme.text)
                            .lineLimit(1)
                        if isActive {
                            Text("Watching now")
                                .font(theme.body(10.5, weight: .bold))
                                .foregroundColor(theme.accent)
                        }
                    }
                }
            }
        }
    }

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
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(theme.text)
            }
            .frame(width: 30, height: 30)
            .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
            // ≥44pt hit target around the 30pt badge.
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(CardPressStyle())
        // The 44pt hit frame pads the 30pt visual by 7pt per side, so the
        // old flush-corner offset (7,7) needs that padding added back for
        // the VISIBLE badge to land where the 30pt one did.
        .offset(x: 14, y: 14)
        .accessibilityLabel("Change \(user.name)'s picture")
        .accessibilityIdentifier("avatar-edit-\(user.name)")
    }

    // MARK: Read-aloud chip

    private var readAloudChip: some View {
        Button {
            store.settings.readAloud.toggle()
            ReadAloud.shared.enabled = store.readAloudActive
            if store.settings.readAloud {
                ReadAloud.shared.speak("I'll read titles out loud")
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: store.settings.readAloud ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(store.settings.readAloud ? theme.accent : theme.dim)
                Text("Read to me: \(store.settings.readAloud ? "on" : "off")")
                    .font(theme.body(12, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 15)
            .frame(minHeight: 38)
            .background(Capsule().fill(theme.surface))
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("picker-read-aloud")
    }

    // MARK: Bits

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(theme.accent)
                .scaleEffect(1.3)
            Text("Finding your family's profiles…")
                .font(theme.body(13.5, weight: .bold))
                .foregroundColor(theme.dim)
        }
        .frame(height: 150)
    }

    private var authErrorBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Palette.alert)
            Text(theme.copy.passwordFailed)
                .font(theme.display(14, weight: .semibold))
                .foregroundColor(theme.text)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(Capsule().fill(theme.card))
        .accessibilityIdentifier("picker-auth-error")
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

// MARK: - PhonePasswordSheet (parent profile)

private struct PhonePasswordSheet: View {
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
            Color.black.opacity(0.6)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                ProfileAvatar(
                    name: user.name,
                    index: avatarIndex,
                    locked: true,
                    size: 64,
                    character: store.avatarCharacter(for: user.id),
                    art: store.avatarArt(for: user.id)
                )
                .padding(.bottom, 12)

                Text(user.name)
                    .font(theme.display(18, weight: .semibold))
                    .foregroundColor(theme.text)
                    .padding(.bottom, 4)

                Text("Enter the password for this profile")
                    .font(theme.body(11.5, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .padding(.bottom, 14)

                if store.offline {
                    Text(theme.copy.passwordOfflineHint)
                        .font(theme.body(11, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 12)
                }

                SecureField("Password", text: $password)
                    .textFieldStyle(.plain)
                    .font(theme.body(15, weight: .semibold))
                    .foregroundColor(theme.text)
                    .multilineTextAlignment(.center)
                    .focused($fieldFocused)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                store.authError == nil ? theme.hairline : Palette.alert,
                                lineWidth: 1.5
                            )
                    )
                    .modifier(ShakeEffect(animatableData: shakes))
                    .onChange(of: password) { _ in store.authError = nil }
                    .padding(.bottom, 12)

                if let error = store.authError {
                    Text(error)
                        .font(theme.body(12, weight: .bold))
                        .foregroundColor(Palette.alert)
                        .padding(.bottom, 10)
                }

                HStack(spacing: 9) {
                    Button {
                        store.cancelPasswordGate()
                    } label: {
                        Text("Cancel")
                            .font(theme.display(14, weight: .semibold))
                            .foregroundColor(theme.dim)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .background(
                                RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 10, style: .continuous)
                                    .fill(theme.card)
                            )
                    }
                    .buttonStyle(CardPressStyle())

                    Button(action: submit) {
                        Group {
                            if working {
                                ProgressView().tint(Brand.inkOnAccent)
                            } else {
                                Text("Unlock")
                                    .font(theme.display(14, weight: .semibold))
                            }
                        }
                        .foregroundColor(Brand.inkOnAccent)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(
                            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 10, style: .continuous)
                                .fill(theme.accent)
                        )
                        .opacity(password.isEmpty && !working ? 0.5 : 1)
                    }
                    .buttonStyle(CardPressStyle())
                    .disabled(password.isEmpty || working)
                }
            }
            .padding(.vertical, 24)
            .padding(.horizontal, 20)
            .frame(maxWidth: 300)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(theme.surface)
                    .shadow(color: .black.opacity(0.55), radius: 35, y: 25)
            )
            .padding(.horizontal, 24)
        }
        .onAppear { fieldFocused = true }
        .onChange(of: store.authError) { error in
            guard error != nil else { return }
            password = ""
            if !reduceMotion {
                withAnimation(.linear(duration: 0.4)) { shakes += 1 }
            }
        }
    }

    private func submit() {
        let entered = password
        guard !entered.isEmpty, !working else { return }
        working = true
        Task {
            await store.submitPassword(entered)
            working = false
        }
    }
}

// MARK: - PhoneManualSignInPanel
// Shown when the server hides every user from the login screen — a grown-up
// signs in once by name and the family list is fetched and cached.

private struct PhoneManualSignInPanel: View {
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
        VStack(spacing: 12) {
            if showQuickConnect {
                QuickConnectPanel(onCancel: { showQuickConnect = false })
            } else {
                signInFields
            }
        }
        .padding(20)
        .frame(maxWidth: 340)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(theme.surface)
        )
        .task { await store.refreshQuickConnectAvailability() }
    }

    @ViewBuilder
    private var signInFields: some View {
            Text("Your server keeps profiles private — sign in once and we'll remember everyone.")
                .font(theme.body(12.5, weight: .bold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)

            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(theme.body(15, weight: .bold))
                .foregroundColor(theme.text)
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.bg.opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.hairline, lineWidth: 1)
                        )
                )

            SecureField("Password", text: $password)
                .font(theme.body(15, weight: .bold))
                .foregroundColor(theme.text)
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.bg.opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(theme.hairline, lineWidth: 1)
                        )
                )
                .onSubmit { submit() }

            if let error = store.authError {
                Text(error)
                    .font(theme.body(12, weight: .bold))
                    .foregroundColor(Palette.alert)
            }

            Button(action: submit) {
                Group {
                    if working {
                        ProgressView().tint(Brand.inkOnAccent)
                    } else {
                        Text("Sign in")
                            .font(theme.display(15, weight: .semibold))
                    }
                }
                .foregroundColor(Brand.inkOnAccent)
                .frame(maxWidth: .infinity, minHeight: 46)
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
                        .font(theme.body(13, weight: .bold))
                        .foregroundColor(theme.accent)
                        .frame(minHeight: 40)
                        .padding(.horizontal, 16)
                }
                .accessibilityIdentifier("signin-quickconnect")
            }

            if let onCancel {
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(theme.body(13, weight: .bold))
                        .foregroundColor(theme.dim)
                        .frame(minHeight: 40)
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
