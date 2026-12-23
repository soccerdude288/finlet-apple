import SwiftUI

// MARK: - SettingsScreen ("Grown-up settings", math-gated)
// Shown by MainShell for Route.settings. Until the math challenge is solved,
// only the gate is visible; the screen re-locks itself on disappear.

struct SettingsScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appeared = false
    /// Parent viewing report sheet (raised through the parent proof).
    @State private var showViewingReport = false
    /// The kid profile whose Home rows are being curated (sheet).
    @State private var curationUser: JellyfinUser?
    #if os(iOS)
    /// Mirror of UIApplication.alternateIconName — UIKit state isn't
    /// observable, so the row re-renders off this.
    @State private var grownIconActive = UIApplication.shared.alternateIconName != nil
    #endif

    init() {}

    var body: some View {
        Group {
            // Gate on identity, never presentation: a grown-up PROFILE
            // authenticated to get in, so settings open directly; a kid
            // profile needs the math-gate window (the "Grown-up look"
            // override is purely cosmetic and unlocks nothing).
            if store.settingsAccessGranted {
                unlockedContent
                    .transition(.opacity)
            } else {
                // The inline gate mutes its hardware-keyboard bridge while
                // any overlay gate is up: only the TOP keypad may own
                // the digit/Return shortcuts, or the invisible one swallows
                // digits and Return submits empty — silently escalating the
                // persisted lockout ladder.
                MathGateCard(hardwareKeysActive: !store.overlayGateUp)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 14)
        .onAppear {
            withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            // Keep the grown-up window open while a parent is actively here;
            // it relocks on idle, not the instant you navigate away.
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

    // MARK: Unlocked content

    private var unlockedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(theme.copy.settingsTitle)
                        .font(theme.display(46, weight: .semibold))
                        .foregroundColor(theme.text)
                    Text("Parental controls, downloads, and profiles.")
                        .font(theme.body(17, weight: .bold))
                        .foregroundColor(theme.dim)
                }

                appearanceSection
                downloadsSection
                streamingSection
                parentalSection
                experimentsSection
                ServerConnectionsSection()
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, Metrics.contentPadding)
            .padding(.top, 30)
            .padding(.bottom, 50)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        SettingsSection(title: "Appearance") {
            SettingRowShell(
                title: "Look & feel",
                subtitle: "Auto follows the profile: grown-up profiles get the calm grown-up look"
            ) {
                SegmentedPills(
                    options: UIModeOverride.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.uiModeOverride
                )
            }
            if theme.mode == .grownup {
                SettingRowShell(
                    title: "Accent",
                    subtitle: "The highlight color used across the grown-up look"
                ) {
                    SegmentedPills(
                        options: GrownUpAccent.allCases.map { ($0.displayName, $0) },
                        selection: $store.settings.grownUpAccent
                    )
                }
            }
            #if os(iOS)
            // Alternate app icon (iOS only — tvOS has no alternate icons).
            // Identity-gated: only a grown-up PROFILE sees the row.
            if store.profileIsGrownUp && UIApplication.shared.supportsAlternateIcons {
                SettingRowShell(
                    title: "App icon",
                    subtitle: "Quiet brass-on-ink for a grown-up's device"
                ) {
                    SegmentedPills(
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
            #endif
        }
    }

    // MARK: Downloads

    private var downloadsSection: some View {
        SettingsSection(title: "Downloads") {
            SettingToggleRow(
                title: "Only download on Wi-Fi",
                subtitle: "Never use cellular data",
                isOn: $store.settings.wifiOnly
            )
            SettingRowShell(
                title: "Download quality",
                subtitle: "Lower quality saves space"
            ) {
                SegmentedPills(
                    options: DownloadQuality.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.quality
                )
            }
            StorageRow()
        }
    }

    // MARK: Streaming

    private var streamingSection: some View {
        SettingsSection(title: "Streaming") {
            SettingRowShell(
                title: "Streaming quality",
                subtitle: "Auto plays your files as-is; lower tiers ask the server to shrink the video for slow connections away from home"
            ) {
                SegmentedPills(
                    options: StreamQuality.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.streamQuality
                )
            }
            SettingToggleRow(
                title: "Skip intros automatically",
                subtitle: "Jump past marked intros without asking — off shows a Skip intro button instead",
                isOn: $store.settings.autoSkipIntros
            )
            SettingRowShell(
                title: theme.copy.captionSizeTitle,
                subtitle: theme.copy.captionSizeSubtitle
            ) {
                SegmentedPills(
                    options: CaptionSize.allCases.map { ($0.displayName, $0) },
                    selection: $store.settings.captionSize
                )
            }
            // The "Follow global" default the profile row below falls back
            // to. It used to sit under Downloads as "Auto-save next
            // episodes" — but it only ever governed playback, and while
            // it did double as a download switch it turned one saved episode
            // into the whole series. Saving ahead is per series now.
            SettingToggleRow(
                title: "Autoplay next episode by default",
                subtitle: "Profiles set to Follow global start the next episode on their own",
                isOn: $store.settings.autoNextGlobal
            )
            SettingRowShell(
                title: theme.copy.autoplayNextTitle,
                subtitle: theme.copy.autoplayNextSubtitle
            ) {
                SegmentedPills(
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

    // MARK: Parental controls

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

    // MARK: Bedtime curfew rows (per kid)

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
        SettingToggleRow(
            title: "\(user.name)'s bedtime curfew",
            subtitle: "Only allow starting shows inside their watch hours",
            isOn: Binding(
                get: { binding.wrappedValue.enabled },
                set: { on in
                    var window = binding.wrappedValue
                    window.enabled = on
                    binding.wrappedValue = window
                }
            )
        )
        if curfewWindow(for: user.id).enabled {
            SettingRowShell(
                title: "\(user.name)'s watch hours",
                subtitle: "Shows only start between these times — one already playing always finishes"
            ) {
                HStack(spacing: 18) {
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

    // MARK: Experiments

    private var experimentsSection: some View {
        SettingsSection(title: "Experiments") {
            // Deliberately not proof-gated (like Theme music on tvOS): the
            // store only ever shows visibleItems-filtered titles. Below the
            // RealityKit floor the row stays visible but inert, explaining
            // itself instead of vanishing.
            if store.rentalStoreAvailable {
                SettingToggleRow(
                    title: "Video store (3D)",
                    subtitle: "Walk the aisles of a little rental shop of your library",
                    isOn: $store.settings.rentalStoreEnabled
                )
                .accessibilityIdentifier("experiments-rental-store")
            } else {
                SettingRowShell(
                    title: "Video store (3D)",
                    subtitle: "Needs a newer software version on this device"
                ) {
                    Text("Unavailable")
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                .accessibilityIdentifier("experiments-rental-store-unavailable")
            }
        }
    }

    private var parentalSection: some View {
        SettingsSection(title: "Parental controls") {
            SettingToggleRow(
                title: "Limit content by rating",
                subtitle: "Hide titles above each kid's allowed rating",
                isOn: provenBinding($store.settings.ratingLimitOn, reason: "change the rating limit")
            )
            // Re-entry convenience (proof-gated to change): waives ONLY the
            // relaunch/background re-proof for an already-proved grown-up.
            // Kid→grown-up switching and parental actions still gate.
            SettingToggleRow(
                title: "Stay signed in",
                subtitle: "Skip the PIN when coming back to the app — switching profiles still asks",
                isOn: provenBinding($store.settings.rememberGrownUps, reason: "change sign-in memory")
            )
            .accessibilityIdentifier("settings-remember-grownups")
            if store.settings.ratingLimitOn {
                ForEach(store.users.filter { !$0.isGrownUp }) { user in
                    SettingRowShell(
                        title: "\(user.name)'s max rating",
                        subtitle: "Highest rating this profile can see"
                    ) {
                        SegmentedPills(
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
            SettingRowShell(
                title: "Parent PIN",
                subtitle: store.parentPINIsSet
                    ? "Guards grown-up profiles and these controls"
                    : "Set a 4-digit code to guard grown-up profiles and these controls"
            ) {
                PillButton(
                    label: store.parentPINIsSet ? "Change PIN" : "Set up",
                    style: .secondary
                ) {
                    store.requestParentProof(reason: "change the parent PIN") {
                        store.beginPINSetup()
                    }
                }
            }
            // Bedtime curfew: per-kid allowed watch window (off by default).
            ForEach(store.users.filter { !$0.isGrownUp }) { user in
                curfewRows(for: user)
            }
            // Parent-curated Home rows, one editor per kid profile.
            ForEach(store.users.filter { !$0.isGrownUp }) { user in
                SettingRowShell(
                    title: "\(user.name)'s Home rows",
                    subtitle: "Pick which shelves show on their Home, and their order"
                ) {
                    PillButton(label: "Edit rows", style: .secondary) {
                        store.requestParentProof(reason: "change \(user.name)'s Home rows") {
                            curationUser = user
                        }
                    }
                }
            }
            // Local viewing report (this device's watch time, all profiles).
            SettingRowShell(
                title: "Viewing",
                subtitle: "Watch time and most-watched titles per profile, from this device"
            ) {
                PillButton(label: "See report", style: .secondary) {
                    store.requestParentProof(reason: "see the viewing report") {
                        showViewingReport = true
                    }
                }
            }
            SettingToggleRow(
                title: "Read titles aloud",
                subtitle: "Speaks show names when your kid taps them — great for pre-readers. Kids can also flip this themselves from the online status popover",
                isOn: $store.settings.readAloud
            )
            SettingToggleRow(
                title: "Lock into Kids Mode",
                subtitle: "Require the grown-up check to switch profiles or change servers, not just to open settings",
                isOn: $store.settings.lockKidsMode
            )
            // Grown-up profiles are always locked (PIN/password); the opt-in
            // lock is for kid profiles — e.g. keeping a younger sibling out
            // of an older kid's profile.
            ForEach(store.users.filter { !$0.isGrownUp }) { user in
                SettingToggleRow(
                    title: "Lock \(user.name)'s profile",
                    subtitle: "Require the grown-up check to open this profile",
                    isOn: provenBinding(
                        Binding(
                            get: { store.isProfileLocked(user.id) },
                            set: { store.setProfileLocked($0, for: user.id) }
                        ),
                        reason: "change \(user.name)'s profile lock"
                    )
                )
            }
        }
    }
}

// MARK: - Storage row (used GB + clear-all with confirmation)

private struct StorageRow: View {
    @EnvironmentObject var store: AppStore
    @State private var confirmClear = false

    private var usedText: String {
        let gigabytes = Double(store.storageBytesUsed) / 1_073_741_824
        return String(format: "%.1f GB", gigabytes)
    }

    var body: some View {
        SettingRowShell(
            title: "Storage used: \(usedText)",
            subtitle: "Downloads saved on this iPad"
        ) {
            DestructivePill(label: "Clear all downloads") {
                // Destroying every download is parent territory: PIN (when
                // set) or math gate first, then the confirmation alert.
                store.requestParentProof(reason: "clear all downloads") {
                    confirmClear = true
                }
            }
        }
        .alert("Delete all downloads?", isPresented: $confirmClear) {
            Button("Delete all", role: .destructive) {
                store.clearAllDownloads()
            }
            Button("Keep them", role: .cancel) {}
        } message: {
            Text("Everything saved for offline watching will be removed from this iPad.")
        }
    }
}

// MARK: - Server & connections section

private struct ServerConnectionsSection: View {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Server & connections")
                .font(theme.display(20, weight: .semibold))
                .foregroundColor(theme.accent)

            if let server = store.activeServer {
                VStack(spacing: 0) {
                    headerRow(server)
                    divider

                    ForEach(server.addresses) { address in
                        connectionRow(address, server: server)
                        divider
                    }

                    if addingConnection {
                        addConnectionForm
                    } else {
                        linkRow(
                            icon: "plus",
                            label: "Add a connection (e.g. Tailscale for when you're away)",
                            color: theme.accent
                        ) {
                            addingConnection = true
                        }
                    }
                    divider

                    SettingToggleRow(
                        title: "Simulate being away from home",
                        subtitle: "Turns off Wi-Fi reach so failover to a remote connection is visible",
                        isOn: Binding(
                            get: { store.awaySimulation },
                            set: { value in Task { await store.setAwaySimulation(value) } }
                        )
                    )
                    .padding(14)
                    divider

                    // Manual escape hatch for "it kept freezing last night":
                    // ships the playback diagnostics report to the server's
                    // client-log endpoint so the admin can read it.
                    linkRow(
                        icon: "paperplane",
                        label: reportSendState.label,
                        color: reportSendState == .failed ? Palette.alert : theme.accent
                    ) {
                        sendPlaybackReport()
                    }
                    .disabled(reportSendState == .sending)
                    .accessibilityIdentifier("settings-send-playback-report")
                    divider

                    linkRow(icon: "plus", label: "Add another server", color: theme.accent) {
                        store.beginAddServer()
                    }
                    divider

                    linkRow(
                        icon: "chevron.left",
                        label: "Sign out of this server",
                        color: Palette.alert
                    ) {
                        // Signing out nukes every stored token — parent
                        // proof first, then the confirmation alert.
                        store.requestParentProof(reason: "sign out") {
                            confirmSignOut = true
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(theme.surface)
                )
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            } else {
                Text("No server connected.")
                    .font(theme.body(16, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(theme.surface)
                    )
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

    private var divider: some View {
        Rectangle()
            .fill(theme.hairline)
            .frame(height: 1)
    }

    private func sendPlaybackReport() {
        guard reportSendState != .sending else { return }
        reportSendState = .sending
        let api = store.api
        Task { @MainActor in
            let ok = await PlayerModel.sendPlaybackReport(
                api: api, context: "manual send from Settings (iPad)"
            )
            reportSendState = ok ? .sent : .failed
        }
    }

    private func headerRow(_ server: ServerRecord) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(server.name)
                    .font(theme.display(19, weight: .semibold))
                    .foregroundColor(theme.text)
                Text("\(server.addresses.count) connection\(server.addresses.count == 1 ? "" : "s") saved")
                    .font(theme.body(14, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            Spacer()
            HStack(spacing: 8) {
                ConnectionDot(reachable: store.effectiveAddress != nil)
                Text(server.name)
                    .font(theme.body(14, weight: .bold))
                    .foregroundColor(theme.dim)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(theme.card))
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
    }

    private func connectionRow(_ address: ServerAddress, server: ServerRecord) -> some View {
        HStack(spacing: 14) {
            // Radio select — filled when this is the chosen address.
            Button {
                Task { await store.selectConnection(addressID: address.id) }
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(
                            server.activeAddressID == address.id ? theme.accent : theme.dim,
                            lineWidth: 2
                        )
                        .frame(width: 26, height: 26)
                    if server.activeAddressID == address.id {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 12, height: 12)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel("Use \(address.label)")

            ConnectionDot(reachable: store.connectionStates[address.id] ?? false)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(address.label)
                        .font(theme.display(17, weight: .semibold))
                        .foregroundColor(theme.text)
                    Text("· \(address.type == .lan ? "Local" : "Remote")")
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                Text(address.url.absoluteString)
                    .font(theme.body(13, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button {
                Task { await store.removeConnection(addressID: address.id) }
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .disabled(server.addresses.count <= 1)
            .opacity(server.addresses.count <= 1 ? 0.3 : 1)
            .accessibilityLabel("Remove \(address.label)")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private var addConnectionForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("Name (e.g. Tailscale)", text: $newLabel)
                    .font(theme.body(16, weight: .semibold))
                    .foregroundColor(theme.text)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.card)
                    )
                    .frame(width: 200)

                TextField("https://… or 100.x.y.z:8096", text: $newURLText)
                    .font(theme.body(16, weight: .semibold))
                    .foregroundColor(theme.text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.card)
                    )
            }

            HStack(spacing: 10) {
                PillButton(label: "Cancel", style: .secondary) {
                    addingConnection = false
                    newURLText = ""
                }
                PillButton(label: "Save connection", style: .primary) {
                    guard let url = normalizedNewURL else { return }
                    let label = newLabel
                    Task { await store.addConnection(label: label, url: url) }
                    addingConnection = false
                    newLabel = ""
                    newURLText = ""
                }
                .disabled(normalizedNewURL == nil)
                .opacity(normalizedNewURL == nil ? 0.45 : 1)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private func linkRow(
        icon: String,
        label: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                Text(label)
                    .font(theme.display(16, weight: .semibold))
                Spacer()
            }
            .foregroundColor(color)
            .padding(.horizontal, 22)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
    }
}

// MARK: - Shared section / row scaffolding

private struct SettingsSection<Content: View>: View {
    @Environment(\.theme) private var theme

    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(theme.display(20, weight: .semibold))
                .foregroundColor(theme.accent)
            VStack(spacing: 10) {
                content
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(theme.surface)
            )
        }
    }
}

/// Same chrome as SettingToggleRow but with arbitrary trailing content
/// (segmented pills, destructive buttons, …).
private struct SettingRowShell<Trailing: View>: View {
    @Environment(\.theme) private var theme

    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(theme.body(17, weight: .bold))
                    .foregroundColor(theme.text)
                if let subtitle {
                    Text(subtitle)
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
    }
}

private struct SegmentedPills<Value: Hashable>: View {
    @Environment(\.theme) private var theme

    var options: [(String, Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let (label, value) = options[index]
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        selection = value
                    }
                } label: {
                    Text(label)
                        .font(theme.display(15, weight: .semibold))
                        .foregroundColor(selection == value ? theme.bg : theme.dim)
                        .padding(.horizontal, 16)
                        // ≥44pt segment hit target.
                        .frame(minHeight: 44)
                        .background(
                            Capsule().fill(selection == value ? theme.accent : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selection == value ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.black.opacity(0.25)))
    }
}

private struct DestructivePill: View {
    @Environment(\.theme) private var theme

    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(theme.display(15, weight: .semibold))
                .foregroundColor(Palette.alert)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Capsule().fill(Palette.alert.opacity(0.16)))
        }
        .buttonStyle(CardPressStyle())
    }
}
