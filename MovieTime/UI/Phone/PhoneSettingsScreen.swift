import SwiftUI

// MARK: - PhoneSettingsScreen ("Grown-ups" / "Settings")
// Settings: math-gated for kid profiles; grouped panels (surface
// bg, hairline, panel radius) — Look & feel, Downloads, Streaming, Kids,
// Server, Profile — mirroring the iPad settings' functionality reorganized
// for one-handed phone use.

struct PhoneSettingsScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    /// Parent viewing report sheet (raised through the parent proof).
    @State private var showViewingReport = false
    /// The kid profile whose Home rows are being curated (sheet).
    @State private var curationUser: JellyfinUser?
    /// Mirror of UIApplication.alternateIconName — UIKit state isn't
    /// observable, so the row re-renders off this.
    @State private var grownIconActive = UIApplication.shared.alternateIconName != nil

    var body: some View {
        Group {
            // Gate on identity, never presentation: a grown-up PROFILE
            // authenticated to get in, so settings open directly; a kid
            // profile needs the math-gate window (the "Grown-up look"
            // override is purely cosmetic and unlocks nothing).
            if store.settingsAccessGranted {
                unlockedContent
            } else {
                ScrollView(showsIndicators: false) {
                    // Mute the hardware-keyboard bridge while any overlay
                    // gate is up — one live keypad at a time (see
                    // GateKeypad.hardwareKeysActive).
                    MathGateCard(hardwareKeysActive: !store.overlayGateUp)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                        .padding(.horizontal, PhoneMetrics.pad)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bg)
        .onAppear {
            // Keep the grown-up window alive while a parent is here; it
            // relocks on idle, not on every navigation.
            store.keepGateAlive()
        }
        .onChange(of: store.settings.readAloud) { _ in
            ReadAloud.shared.enabled = store.readAloudActive
        }
        .sheet(isPresented: $showViewingReport) {
            ViewingReportScreen()
        }
        .sheet(item: $curationUser) { user in
            RowCurationScreen(user: user)
        }
    }

    private var unlockedContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text(theme.copy.settings)
                    .font(theme.display(24, weight: theme.mode == .kid ? .semibold : .medium))
                    .foregroundColor(theme.text)
                    .padding(.horizontal, PhoneMetrics.pad)
                    .padding(.top, 10)
                    .padding(.bottom, 18)

                appearancePanel
                downloadsPanel
                streamingPanel
                kidsPanel
                PhoneServerPanel()
                profilePanel
                experimentsPanel

                Spacer(minLength: PhoneMetrics.tabBarClearance)
            }
        }
    }

    // MARK: Look & feel

    private var appearancePanel: some View {
        PhonePanel(title: "Look & feel") {
            PhoneSettingRow(
                label: "Mode",
                sub: "Auto follows the profile — grown-up profiles get the calm look"
            ) {
                PhoneSeg(
                    options: UIModeOverride.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.uiModeOverride
                )
            }
            if theme.mode == .grownup {
                PhoneDivider()
                PhoneSettingRow(label: "Accent", sub: "Highlight color for the grown-up look") {
                    PhoneSeg(
                        options: GrownUpAccent.allCases.map { ($0.displayName, $0) },
                        selection: $store.settings.grownUpAccent
                    )
                }
            }
            // Alternate app icon — identity-gated: only a grown-up PROFILE
            // sees the row (the cosmetic look override grants nothing).
            if store.profileIsGrownUp && UIApplication.shared.supportsAlternateIcons {
                PhoneDivider()
                PhoneSettingRow(label: "App icon", sub: "Quiet brass-on-ink for a grown-up's device") {
                    PhoneSeg(
                        options: [("Playful", false), ("Brass", true)],
                        selection: Binding(
                            get: { grownIconActive },
                            set: { wantsGrown in
                                grownIconActive = wantsGrown
                                UIApplication.shared.setAlternateIconName(
                                    wantsGrown ? "AppIconGrown" : nil
                                ) { error in
                                    guard error != nil else { return }
                                    // Failed: revert the pills and surface
                                    // the shared error alert (RootView).
                                    // Completion may arrive off-main.
                                    DispatchQueue.main.async {
                                        grownIconActive = !wantsGrown
                                        store.downloadError = theme.copy.appIconChangeFailed
                                    }
                                }
                            }
                        )
                    )
                }
            }
        }
    }

    // MARK: Downloads

    private var downloadsPanel: some View {
        PhonePanel(title: "Downloads") {
            PhoneSettingRow(label: "Wi-Fi only", sub: "Never download over cellular") {
                Toggle("", isOn: $store.settings.wifiOnly)
                    .labelsHidden()
                    .tint(theme.accent)
            }
            PhoneDivider()
            PhoneSettingRow(label: "Download quality") {
                PhoneSeg(
                    options: DownloadQuality.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.quality
                )
            }
            PhoneDivider()
            PhoneStorageRow()
        }
    }

    // MARK: Streaming

    private var streamingPanel: some View {
        PhonePanel(title: "Streaming") {
            PhoneSettingRow(
                label: "Streaming quality",
                sub: "Auto plays files as-is; lower tiers shrink video for slow connections"
            ) {
                PhoneSeg(
                    options: StreamQuality.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.streamQuality
                )
            }
            PhoneDivider()
            PhoneSettingRow(label: "Skip intros automatically", sub: "Jump past marked intros without asking") {
                Toggle("", isOn: $store.settings.autoSkipIntros)
                    .labelsHidden()
                    .tint(theme.accent)
            }
            PhoneDivider()
            PhoneSettingRow(label: theme.copy.captionSizeTitle, sub: theme.copy.captionSizeSubtitle,
                            stacksAtAccessibilitySizes: true) {
                PhoneSeg(
                    options: CaptionSize.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.captionSize
                )
            }
            PhoneDivider()
            // The "Follow global" default the profile row below falls back to
            // (it used to sit under Downloads as "Auto-save next episodes").
            PhoneSettingRow(label: "Autoplay next by default", sub: "Profiles set to Follow global start the next episode on their own") {
                Toggle("", isOn: $store.settings.autoNextGlobal)
                    .labelsHidden()
                    .tint(theme.accent)
            }
            PhoneDivider()
            PhoneSettingRow(label: theme.copy.autoplayNextTitle, sub: theme.copy.autoplayNextSubtitle,
                            stacksAtAccessibilitySizes: true) {
                PhoneSeg(
                    options: [
                        (theme.copy.autoplayFollowGlobal, AutoplayNextChoice.followGlobal),
                        (theme.copy.autoplayOn, .on),
                        (theme.copy.autoplayOff, .off),
                    ],
                    selection: autoplayNextBinding
                )
            }
        }
    }

    /// Per-profile autoplay, tri-state so an override can also return to
    /// "follow global". A parental row for kid profiles: changing it from a
    /// kid session needs the parent gate.
    private var autoplayNextBinding: Binding<AutoplayNextChoice> {
        let base = Binding(
            get: { store.autoplayNextChoice },
            set: { store.setAutoplayNextChoice($0) }
        )
        guard store.profile?.isGrownUp != true else { return base }
        return provenBinding(base, reason: theme.copy.changeAutoplayReason)
    }

    // MARK: Kids

    /// Routes a parental-control change through the parent gate (the PIN
    /// when one is set): the control's state only moves once proof succeeds,
    /// and a recent proof (5-minute window) lets a parent adjust several
    /// switches with a single check.
    private func provenBinding<Value>(_ binding: Binding<Value>, reason: String) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                store.requestParentProof(reason: reason) { binding.wrappedValue = newValue }
            }
        )
    }

    private var kidsPanel: some View {
        PhonePanel(title: "Kids") {
            PhoneSettingRow(
                label: "Read titles aloud",
                sub: "Speak names when kids tap things — kids can also flip this from the online status popover"
            ) {
                Toggle("", isOn: $store.settings.readAloud)
                    .labelsHidden()
                    .tint(theme.accent)
            }
            PhoneDivider()
            PhoneSettingRow(label: "Limit content by rating", sub: "Hide shows above each kid's rating") {
                Toggle("", isOn: provenBinding($store.settings.ratingLimitOn, reason: "change the rating limit"))
                    .labelsHidden()
                    .tint(theme.accent)
            }
            PhoneDivider()
            // Re-entry convenience (proof-gated to change): waives ONLY the
            // relaunch/background re-proof for an already-proved grown-up.
            // Kid→grown-up switching and parental actions still gate.
            PhoneSettingRow(
                label: "Stay signed in",
                sub: "Skip the PIN when coming back — switching profiles still asks"
            ) {
                Toggle("", isOn: provenBinding($store.settings.rememberGrownUps, reason: "change sign-in memory"))
                    .labelsHidden()
                    .tint(theme.accent)
                    .accessibilityIdentifier("settings-remember-grownups")
            }
            if store.settings.ratingLimitOn {
                ForEach(store.users.filter { !$0.isGrownUp }) { user in
                    PhoneDivider()
                    PhoneSettingRow(label: user.name, sub: "Maximum rating") {
                        PhoneSeg(
                            options: KidRating.allCases.map { ($0.rawValue, $0) },
                            selection: provenBinding(
                                Binding(
                                    get: { store.kidRatings[user.id] ?? .pg },
                                    set: { store.kidRatings[user.id] = $0 }
                                ),
                                reason: "change \(user.name)'s rating"
                            )
                        )
                    }
                }
            }
            PhoneDivider()
            PhoneSettingRow(
                label: "Parent PIN",
                sub: store.parentPINIsSet
                    ? "Guards grown-up profiles and these controls"
                    : "Set a 4-digit code to guard grown-up profiles"
            ) {
                Button {
                    store.requestParentProof(reason: "change the parent PIN") {
                        store.beginPINSetup()
                    }
                } label: {
                    Text(store.parentPINIsSet ? "Change" : "Set up")
                        .font(theme.body(11.5, weight: .heavy))
                        .foregroundColor(theme.text)
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                                .fill(theme.card)
                        )
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("settings-parent-pin")
            }
            // Bedtime curfew: per-kid allowed watch window (off by default).
            ForEach(store.users.filter { !$0.isGrownUp }) { user in
                PhoneDivider()
                curfewRows(for: user)
            }
            // Parent-curated Home rows, one editor per kid profile.
            ForEach(store.users.filter { !$0.isGrownUp }) { user in
                PhoneDivider()
                PhoneSettingRow(
                    label: "\(user.name)'s Home rows",
                    sub: "Pick which shelves show on their Home"
                ) {
                    smallCardButton("Edit") {
                        store.requestParentProof(reason: "change \(user.name)'s Home rows") {
                            curationUser = user
                        }
                    }
                }
            }
            PhoneDivider()
            // Local viewing report (this device's watch time, all profiles).
            PhoneSettingRow(
                label: "Viewing",
                sub: "Watch time per profile, from this \(AppCopy.deviceWord)"
            ) {
                smallCardButton("See report") {
                    store.requestParentProof(reason: "see the viewing report") {
                        showViewingReport = true
                    }
                }
            }
            PhoneDivider()
            PhoneSettingRow(
                label: "Lock into Kids Mode",
                sub: "Require the grown-up check to switch profiles or servers"
            ) {
                Toggle("", isOn: $store.settings.lockKidsMode)
                    .labelsHidden()
                    .tint(theme.accent)
            }
            // Grown-up profiles are always locked (PIN/password); the
            // opt-in lock is for kid profiles — e.g. keeping a younger
            // sibling out of an older kid's profile.
            ForEach(store.users.filter { !$0.isGrownUp }) { user in
                PhoneDivider()
                PhoneSettingRow(
                    label: "Lock \(user.name)'s profile",
                    sub: "Require the grown-up check to open this profile"
                ) {
                    Toggle("", isOn: provenBinding(
                        Binding(
                            get: { store.isProfileLocked(user.id) },
                            set: { store.setProfileLocked($0, for: user.id) }
                        ),
                        reason: "change \(user.name)'s profile lock"
                    ))
                    .labelsHidden()
                    .tint(theme.accent)
                }
            }
        }
    }

    // MARK: Bedtime curfew rows (per kid)

    /// The small pill-ish button the phone settings rows use ("Set up",
    /// "Switch", …) — one shared shape for the new rows.
    private func smallCardButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(theme.body(11.5, weight: .heavy))
                .foregroundColor(theme.text)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                        .fill(theme.card)
                )
        }
        .buttonStyle(CardPressStyle())
    }

    private func curfewWindow(for userID: String) -> CurfewWindow {
        store.kidCurfews[userID] ?? CurfewWindow()
    }

    /// Proof-gated window binding — the first change proves, the 5-minute
    /// proof window covers the rest of the adjustment session.
    private func curfewBinding(for user: JellyfinUser) -> Binding<CurfewWindow> {
        provenBinding(
            Binding(
                get: { curfewWindow(for: user.id) },
                set: { store.kidCurfews[user.id] = $0 }
            ),
            reason: "change \(user.name)'s bedtime curfew"
        )
    }

    @ViewBuilder
    private func curfewRows(for user: JellyfinUser) -> some View {
        let binding = curfewBinding(for: user)
        PhoneSettingRow(
            label: "\(user.name)'s bedtime curfew",
            sub: "Shows only start inside their watch hours"
        ) {
            Toggle("", isOn: Binding(
                get: { binding.wrappedValue.enabled },
                set: { on in
                    var window = binding.wrappedValue
                    window.enabled = on
                    binding.wrappedValue = window
                }
            ))
            .labelsHidden()
            .tint(theme.accent)
        }
        if curfewWindow(for: user.id).enabled {
            PhoneSettingRow(label: "Watch hours", sub: nil, stacksAtAccessibilitySizes: true) {
                VStack(alignment: .trailing, spacing: 6) {
                    CurfewTimeStepper(
                        label: "From",
                        minute: Binding(
                            get: { binding.wrappedValue.startMinute },
                            set: { minute in
                                var window = binding.wrappedValue
                                window.startMinute = minute
                                binding.wrappedValue = window
                            }
                        )
                    )
                    CurfewTimeStepper(
                        label: "Until",
                        minute: Binding(
                            get: { binding.wrappedValue.endMinute },
                            set: { minute in
                                var window = binding.wrappedValue
                                window.endMinute = minute
                                binding.wrappedValue = window
                            }
                        )
                    )
                }
            }
        }
    }

    // MARK: Profile

    // MARK: Experiments

    private var experimentsPanel: some View {
        PhonePanel(title: "Experiments") {
            // Deliberately not proof-gated (like Theme music on tvOS): the
            // store only ever shows visibleItems-filtered titles. Below the
            // RealityKit floor the row stays visible but inert, explaining
            // itself instead of vanishing.
            if store.rentalStoreAvailable {
                PhoneSettingRow(
                    label: "Video store (3D)",
                    sub: "Walk the aisles of a little rental shop of your library"
                ) {
                    Toggle("", isOn: $store.settings.rentalStoreEnabled)
                        .labelsHidden()
                        .tint(theme.accent)
                        .accessibilityIdentifier("experiments-rental-store")
                }
            } else {
                PhoneSettingRow(
                    label: "Video store (3D)",
                    sub: "Needs a newer software version on this device"
                ) {
                    Text("Unavailable")
                        .font(theme.body(11.5, weight: .heavy))
                        .foregroundColor(theme.dim)
                        .accessibilityIdentifier("experiments-rental-store-unavailable")
                }
            }
        }
    }

    private var profilePanel: some View {
        PhonePanel(title: "Profile") {
            PhoneSettingRow(
                label: "Watching as \(store.profile?.name ?? "—")",
                sub: "Switch who's watching"
            ) {
                Button {
                    store.authError = nil
                    store.showProfilePicker = true
                } label: {
                    Text("Switch")
                        .font(theme.body(11.5, weight: .heavy))
                        .foregroundColor(theme.text)
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                                .fill(theme.card)
                        )
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("settings-switch-profile")
            }
        }
    }
}

// MARK: - Server panel (connections, away simulation, sign out)

private struct PhoneServerPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    @State private var addingConnection = false
    @State private var newLabel = ""
    @State private var newURLText = ""
    @State private var confirmSignOut = false
    @State private var reportSendState: PlaybackReportSendState = .idle

    private var normalizedNewURL: URL? {
        ConnectionResolver.normalizeUserInput(newURLText)
    }

    private func sendPlaybackReport() {
        guard reportSendState != .sending else { return }
        reportSendState = .sending
        let api = store.api
        Task { @MainActor in
            let ok = await PlayerModel.sendPlaybackReport(
                api: api, context: "manual send from Settings (iPhone)"
            )
            reportSendState = ok ? .sent : .failed
        }
    }

    var body: some View {
        PhonePanel(title: "Server") {
            if let server = store.activeServer {
                PhoneSettingRow(
                    label: server.name,
                    sub: store.awaySimulation
                        ? "Away — using \(remoteAddressText(server))"
                        : activeAddressText
                ) {
                    ConnectionDot(reachable: !store.offline)
                }

                ForEach(server.addresses) { address in
                    PhoneDivider()
                    connectionRow(address, server: server)
                }

                PhoneDivider()
                if addingConnection {
                    addConnectionForm
                } else {
                    linkRow(icon: "plus", label: "Add a connection", color: theme.accent) {
                        addingConnection = true
                    }
                }

                PhoneDivider()
                PhoneSettingRow(
                    label: "Simulate being away",
                    sub: "Fail over to the remote address"
                ) {
                    Toggle("", isOn: Binding(
                        get: { store.awaySimulation },
                        set: { value in Task { await store.setAwaySimulation(value) } }
                    ))
                    .labelsHidden()
                    .tint(theme.accent)
                }

                PhoneDivider()
                // Manual escape hatch for "it kept freezing": ships the
                // playback diagnostics report to the server's client-log
                // endpoint so the admin can read it.
                linkRow(
                    icon: "paperplane",
                    label: reportSendState.label,
                    color: reportSendState == .failed ? Palette.alert : theme.accent
                ) {
                    sendPlaybackReport()
                }
                .disabled(reportSendState == .sending)
                .accessibilityIdentifier("settings-send-playback-report")

                PhoneDivider()
                linkRow(icon: "plus", label: "Add another server", color: theme.accent) {
                    store.beginAddServer()
                }

                PhoneDivider()
                linkRow(icon: "rectangle.portrait.and.arrow.right", label: "Sign out of this server", color: Palette.alert) {
                    // Signing out nukes every stored token — parent proof
                    // first, then the confirmation alert.
                    store.requestParentProof(reason: "sign out") {
                        confirmSignOut = true
                    }
                }
            } else {
                PhoneSettingRow(label: "No server connected") {
                    EmptyView()
                }
            }
        }
        .alert("Sign out of this server?", isPresented: $confirmSignOut) {
            Button("Sign out", role: .destructive) {
                store.signOut()
            }
            Button("Stay signed in", role: .cancel) {}
        } message: {
            Text("You'll need to connect and sign in again to watch from this server.")
        }
    }

    private var activeAddressText: String {
        if let address = store.effectiveAddress {
            return "\(address.type == .lan ? "On your network" : "Away") — \(address.url.absoluteString)"
        }
        return "Not reachable right now"
    }

    private func remoteAddressText(_ server: ServerRecord) -> String {
        server.addresses.first { $0.type == .remote }?.url.absoluteString ?? "remote address"
    }

    private func connectionRow(_ address: ServerAddress, server: ServerRecord) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await store.selectConnection(addressID: address.id) }
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(
                            server.activeAddressID == address.id ? theme.accent : theme.dim,
                            lineWidth: 2
                        )
                        .frame(width: 22, height: 22)
                    if server.activeAddressID == address.id {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 10, height: 10)
                    }
                }
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel("Use \(address.label)")

            ConnectionDot(reachable: store.connectionStates[address.id] ?? false)

            VStack(alignment: .leading, spacing: 1) {
                Text("\(address.label) · \(address.type == .lan ? "Local" : "Remote")")
                    .font(theme.body(12.5, weight: .bold))
                    .foregroundColor(theme.text)
                Text(address.url.absoluteString)
                    .font(theme.body(11, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)

            Button {
                Task { await store.removeConnection(addressID: address.id) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .disabled(server.addresses.count <= 1)
            .opacity(server.addresses.count <= 1 ? 0.3 : 1)
            .accessibilityLabel("Remove \(address.label)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var addConnectionForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name (e.g. Tailscale)", text: $newLabel)
                .font(theme.body(13.5, weight: .semibold))
                .foregroundColor(theme.text)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.card))
            TextField("https://… or 100.x.y.z:8096", text: $newURLText)
                .font(theme.body(13.5, weight: .semibold))
                .foregroundColor(theme.text)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.card))
            HStack(spacing: 8) {
                Button("Cancel") {
                    addingConnection = false
                    newURLText = ""
                }
                .font(theme.body(12.5, weight: .bold))
                .foregroundColor(theme.dim)
                .frame(height: 38)
                .padding(.horizontal, 14)
                .background(Capsule().fill(theme.card))

                Button("Save connection") {
                    guard let url = normalizedNewURL else { return }
                    let label = newLabel
                    Task { await store.addConnection(label: label, url: url) }
                    addingConnection = false
                    newLabel = ""
                    newURLText = ""
                }
                .font(theme.body(12.5, weight: .bold))
                .foregroundColor(Brand.inkOnAccent)
                .frame(height: 38)
                .padding(.horizontal, 14)
                .background(Capsule().fill(theme.accent))
                .disabled(normalizedNewURL == nil)
                .opacity(normalizedNewURL == nil ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func linkRow(
        icon: String,
        label: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                Text(label)
                    .font(theme.body(13, weight: .bold))
                Spacer()
            }
            .foregroundColor(color)
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
    }
}

// MARK: - Storage row

private struct PhoneStorageRow: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @State private var confirmClear = false

    private var usedText: String {
        store.storageUsedText
    }

    var body: some View {
        PhoneSettingRow(label: "Storage used", sub: "\(usedText) on this \(AppCopy.deviceWord)") {
            Button {
                // Destroying every download is parent territory: PIN (when
                // set) or math gate first, then the confirmation alert.
                store.requestParentProof(reason: "clear all downloads") {
                    confirmClear = true
                }
            } label: {
                Text("Clear all")
                    .font(theme.body(11.5, weight: .heavy))
                    .foregroundColor(Palette.alertSoft)
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                            .fill(Palette.alert.opacity(0.14))
                    )
            }
            .buttonStyle(CardPressStyle())
        }
        .alert("Delete all downloads?", isPresented: $confirmClear) {
            Button("Delete all", role: .destructive) {
                store.clearAllDownloads()
            }
            Button("Keep them", role: .cancel) {}
        } message: {
            Text("Everything saved for offline watching will be removed from this \(AppCopy.deviceWord).")
        }
    }
}

// MARK: - Panel / row scaffolding (prototype IPPanel / IPSettingRow / IPSeg)

struct PhonePanel<Content: View>: View {
    @Environment(\.theme) private var theme

    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if theme.mode == .kid {
                    Text(title)
                        .font(theme.display(16, weight: .semibold))
                        .foregroundColor(theme.text)
                } else {
                    Text(title.uppercased())
                        .font(theme.body(12.5, weight: .semibold))
                        .tracking(1.1)
                        .foregroundColor(theme.dim)
                }
            }
            .padding(.leading, 2)

            VStack(spacing: 0) {
                content
            }
            .background(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .fill(theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .strokeBorder(theme.hairline, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous))
        }
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.bottom, 18)
    }
}

struct PhoneSettingRow<Trailing: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var label: String
    var sub: String?
    /// True for rows whose trailing control is wide (multi-segment pickers):
    /// at accessibility type sizes the row stacks label-above-control
    /// instead of overflowing horizontally.
    var stacksAtAccessibilitySizes = false
    @ViewBuilder var trailing: Trailing

    private var stacked: Bool {
        stacksAtAccessibilitySizes && dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 10) {
                    labelBlock
                    trailing
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 12) {
                    labelBlock
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 50)
    }

    // Only the label text combines — combining the whole row would swallow
    // interactive trailing controls (the PhoneSeg buttons) into one inert
    // blob under VoiceOver. Mirrors the iPad SettingRowShell: label reads
    // first, then each control focuses individually.
    private var labelBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(theme.body(13.5, weight: .heavy))
                .foregroundColor(theme.text)
            if let sub {
                Text(sub)
                    .font(theme.body(11, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PhoneDivider: View {
    @Environment(\.theme) private var theme

    var body: some View {
        theme.hairline
            .frame(height: 1)
            .padding(.horizontal, 14)
    }
}

struct PhoneSeg<Value: Hashable>: View {
    @Environment(\.theme) private var theme

    var options: [(String, Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options.indices, id: \.self) { index in
                let (label, value) = options[index]
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        selection = value
                    }
                } label: {
                    Text(label)
                        .font(theme.body(11, weight: .heavy))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(selection == value ? Brand.inkOnAccent : theme.dim)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(
                            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 6, style: .continuous)
                                .fill(selection == value ? theme.accent : Color.clear)
                        )
                        // ≥44×44pt hit target; the pill visual stays 30pt.
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selection == value ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                .fill(theme.bg)
        )
    }
}
