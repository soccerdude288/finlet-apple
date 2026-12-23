import SwiftUI

// MARK: - FinletSettingsScreen
// The screen where custom UI was least defensible: SettingsScreen (895) +
// PhoneSettingsScreen (953) + TVSettingsScreen (733) hand-built inset-grouped
// styling, toggle rows, and segmented pills that `Form` gives for free — and
// the iPhone and iPad versions merge here, because a Form adapts on its own.
//
// The parental section stays gated on IDENTITY (`settingsAccessGranted`),
// never on presentation. The 16 app has the same rule.
//
// 2026-09-03: the WHOLE screen is now behind that check, not just the parental
// rows — which is what the 16 app has always done (`SettingsScreen:31`). Until
// the entry gate landed, `settingsAccessGranted` had only one reachable input
// in the fork (a grown-up profile), so withholding the parental rows and
// showing everything else was the most the screen could do. See
// FinletSettingsGate.
//
// 2026-10-02: one exception, above the wall — the profile header (who is
// watching, and Switch Profile). It decides nothing; see `lockedContent`.

struct FinletSettingsScreen: View {
    @EnvironmentObject private var store: AppStore

    private var parts: [FinletSettingsPart] {
        FinletSettingsPart.resolve(
            hasProfile: store.profile != nil,
            accessGranted: store.settingsAccessGranted
        )
    }

    var body: some View {
        Group {
            if parts.contains(.settings) {
                unlockedContent
            } else {
                lockedContent
            }
        }
        // The title belongs to the SCREEN, not to its unlocked half: the 16
        // app's gate replaces the content under an unchanged "Settings"
        // title, and a tab that renames itself when it locks would read as a
        // different destination.
        .navigationTitle("Settings")
        // Keep the window open while a grown-up is actually here: it relocks
        // on idle, not on every navigation. The twin of the 16 app's
        // `.onAppear { store.keepGateAlive() }` on all three settings screens.
        .onAppear { store.keepGateAlive() }
    }

    /// Who is watching sits ABOVE the wall, not behind it. It
    /// used to be a "Watching as" button in Home's title bar, which crowded
    /// the native bar; Settings is where a profile switch is expected, but
    /// the whole Settings body is gated, so a kid could only reach the
    /// switch by solving the grown-up math first.
    ///
    /// The header is identity plus ONE verb, and that verb only raises the
    /// picker — the same ungated path Home's button was. Every wall that
    /// matters (PIN or password for a grown-up, math for a locked kid) is
    /// `AppStore.selectProfile`'s, inside the picker, and raising the
    /// picker locks the settings window first (`showProfilePicker.didSet`).
    private var lockedContent: some View {
        VStack(spacing: 0) {
            if parts.contains(.profile) {
                FinletSettingsProfileHeader()
                    .padding(16)
                    .background(
                        Color(.secondarySystemBackground),
                        in: .rect(cornerRadius: 26, style: .continuous)
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            FinletSettingsGate()
        }
    }

    private var unlockedContent: some View {
        Form {
            // First, and the same header the locked screen shows, so
            // unlocking adds rows beneath it rather than moving it.
            if parts.contains(.profile) {
                Section {
                    FinletSettingsProfileHeader()
                }
            }

            Section {
                ForEach(SettingsSection.allCases, id: \.self) { section in
                    NavigationLink(value: FinletRoute.settingsSection(section)) {
                        Label(section.title, systemImage: section.symbol)
                    }
                }
            }

            // One row into the screen that owns server state and the
            // connection list; the detail reads the answer without a tap.
            if let server = store.activeServer {
                Section("Server") {
                    NavigationLink(value: FinletRoute.serverConnections) {
                        LabeledContent {
                            Text(serverStatusDetail)
                                .foregroundStyle(store.finletConnectionStatus.isOffline ? Color.orange : Color.secondary)
                        } label: {
                            Label(server.name, systemImage: "server.rack")
                        }
                    }
                    .accessibilityIdentifier("settings-server-connections")
                }
            }
        }
    }

    private var serverStatusDetail: String {
        let status = store.finletConnectionStatus
        return status.isOffline ? status.title(serverName: nil) : "Connected"
    }

    /// The header's one action, as a function so the test drives the same
    /// line the button does. Raises the picker and nothing else: it must
    /// never call `selectProfile` itself, because the picker is where every
    /// profile's gate is decided and drawn.
    @MainActor static func beginProfileSwitch(_ store: AppStore) {
        store.authError = nil
        store.showProfilePicker = true
    }
}

/// What the Settings tab draws, in order. Pure so the parental contract —
/// the profile header is always there, the settings themselves only behind
/// the gate — is pinned without a view.
enum FinletSettingsPart: Equatable {
    case profile, settings, gate

    static func resolve(hasProfile: Bool, accessGranted: Bool) -> [Self] {
        (hasProfile ? [.profile] : []) + [accessGranted ? .settings : .gate]
    }
}

// MARK: - Profile header

/// Avatar, name, and Switch Profile. The avatar resolves exactly as the
/// picker's tiles do — chosen character, then server picture, then initial
/// on the profile's stable colour — so the person you are matches the tile
/// you tapped.
struct FinletSettingsProfileHeader: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var diameter: CGFloat = 56
    /// Your own picture: no proof, as in the 16 app (a kid changing their
    /// own avatar stays free; another profile's is in Parental, gated).
    @State private var choosingPicture: JellyfinUser?

    var body: some View {
        if let profile = store.profile {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        identity(profile)
                        switchButton
                    }
                } else {
                    HStack(spacing: 14) {
                        identity(profile)
                        Spacer(minLength: 8)
                        switchButton
                    }
                }
            }
            .padding(.vertical, 4)
            .sheet(item: $choosingPicture) { user in
                FinletAvatarPicker(user: user)
            }
        }
    }

    private func identity(_ profile: JellyfinUser) -> some View {
        // The picker's record of this user, when there is one: the
        // session's own copy can lack the image tag the user list
        // carries, which would draw an initial here and a picture on
        // the tile the kid just tapped.
        let user = store.users.first { $0.id == profile.id } ?? profile
        return HStack(spacing: 14) {
            Button {
                choosingPicture = user
            } label: {
                avatar(for: user)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .font(.system(size: diameter * 0.36))
                            .offset(x: 3, y: 3)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Change Picture")
            .accessibilityIdentifier("settings-change-picture")
            nameStack(profile)
        }
    }

    private func nameStack(_ profile: JellyfinUser) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(profile.name)
                .font(.title3.weight(.semibold))
                .lineLimit(2)
            Text(profile.isGrownUp ? "Grown-up profile" : "Kid profile")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(FinletCopy().watchingAs(profile.name))
        .accessibilityIdentifier("settings-profile-header")
    }

    private var switchButton: some View {
        Button("Switch Profile") {
            FinletSettingsScreen.beginProfileSwitch(store)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .accessibilityIdentifier("settings-switch-profile")
    }

    @ViewBuilder private func avatar(for user: JellyfinUser) -> some View {
        ZStack {
            Circle().fill(FinletProfilePicker.tileColor(for: user))
            if let art = store.avatarArt(for: user.id) {
                AvatarArtView(art: art, side: diameter, glyphSize: diameter * 0.5)
            } else if let url = store.serverAvatarURL(for: user, maxWidth: 160) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        initial(of: user)
                    }
                }
            } else {
                initial(of: user)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
    }

    private func initial(of user: JellyfinUser) -> some View {
        Text(FinletProfilePicker.initial(of: user.name))
            .font(.system(size: diameter * 0.42, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
    }
}

// MARK: - Sub-screens

struct FinletSettingsSectionScreen: View {
    @EnvironmentObject private var store: AppStore
    /// For the two per-kid rows that open a whole screen (Home rows, the
    /// viewing report): proof first, THEN the push — see `kidSection`.
    @EnvironmentObject private var nav: FinletNavigation
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let section: SettingsSection

    @State private var confirmClearDownloads = false
    @State private var confirmSignOut = false
    /// The kid whose Home rows are being curated (sheet) — raised only
    /// after a proof, as `PhoneSettingsScreen.curationUser` is.
    @State private var curationUser: JellyfinUser?
    /// The kid whose picture is being chosen (sheet), raised after a proof:
    /// another profile's avatar is a grown-up change, as in the 16 app.
    @State private var pictureUser: JellyfinUser?

    var body: some View {
        Group {
            if store.settingsAccessGranted {
                unlockedContent
            } else {
                // A pushed sub-screen outlives the check that allowed the
                // push: the unlock window can expire with Parental already on
                // screen. In the 16 app the sub-screens are inline expansions,
                // so the gate swapping in takes them with it — here they are
                // real pushes and have to make the same check themselves.
                FinletSettingsGate()
            }
        }
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
        // Drilling into a sub-screen is a grown-up still being here. Without
        // this, a parent reading Parental would time out mid-screen; the 16
        // app's single `.onAppear` covers its sub-screens for free because
        // they never leave the screen that made the call.
        .onAppear { store.keepGateAlive() }
        // Screenshot hook only (nil outside DEBUG): the editor is a sheet on
        // this screen's state, so no route can open it. A task rather than
        // `onAppear` because a sheet raised while the push that showed this
        // screen is still animating is dropped by UIKit; the yield lets the
        // transition finish first.
        .task {
            guard section == .parental, curationUser == nil,
                  let kid = FinletLaunchHooks.demoCurationUser(store: store)
            else { return }
            try? await Task.sleep(for: .milliseconds(600))
            curationUser = kid
        }
    }

    private var unlockedContent: some View {
        Form {
            switch section {
            case .playback: playback
            case .downloads: downloads
            case .parental: parental
            case .appearance: appearance
            case .about: about
            }
        }
        // Both destructive verbs are PROOF then CONFIRM, in that order,
        // because that is the order the 16 app uses: `requestParentProof`
        // first (so a kid never even sees the question), the alert second
        // (so a grown-up who proved themselves still gets a chance to stop).
        // The dialogs are hung on the Form rather than on their rows so a
        // section that rebuilds mid-flow cannot dismiss them.
        .confirmationDialog(
            "Delete all downloads?",
            isPresented: $confirmClearDownloads,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) { store.clearAllDownloads() }
        } message: {
            Text("Everything saved for offline watching is removed from this \(AppCopy.deviceWord).")
        }
        .confirmationDialog(
            "Sign out of this server?",
            isPresented: $confirmSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) { store.signOut() }
        } message: {
            Text("You'll need to connect and sign in again to watch from this server.")
        }
        // The PIN setup modal, hosted where its only trigger lives. See
        // FinletSettingsPINSetup for why that is not yet the whole story.
        .finletPINSetupHost()
        // The row-curation editor, hung on the Form for the same reason the
        // dialogs are. `.sheet(item:)` keyed by the kid, as the 16 app does.
        .sheet(item: $curationUser) { user in
            FinletRowCurationSheet(user: user)
        }
        .sheet(item: $pictureUser) { user in
            FinletAvatarPicker(user: user)
        }
    }

    @ViewBuilder private var playback: some View {
        Section {
            Picker("Streaming Quality", selection: $store.settings.streamQuality) {
                ForEach(StreamQuality.allCases, id: \.self) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }
            Toggle("Play Next Automatically", isOn: $store.settings.autoNextGlobal)
            Toggle("Skip Intros", isOn: $store.settings.autoSkipIntros)
        } footer: {
            Text("Skipping intros uses the server's media segments. When it's off, a Skip button appears instead.")
        }

        // Per-profile override of the global default. Tri-state so a profile
        // can also be handed BACK to the global setting — a plain toggle
        // cannot express "follow global", which is why this is a Picker.
        if let profile = store.profile {
            Section {
                Picker("For \(profile.name)", selection: autoplayNextBinding) {
                    Text("Follow default").tag(AutoplayNextChoice.followGlobal)
                    Text("On").tag(AutoplayNextChoice.on)
                    Text("Off").tag(AutoplayNextChoice.off)
                }
            } footer: {
                Text("Overrides the setting above for this profile only.")
            }
        }

        Section("Subtitles") {
            Picker("Caption Size", selection: $store.settings.captionSize) {
                ForEach(CaptionSize.allCases, id: \.self) { size in
                    Text(size.displayName).tag(size)
                }
            }
        }
    }

    /// Per-profile autoplay is a parental row only for KID profiles — a
    /// grown-up setting their own preference is not parental config, and the
    /// 16 app skips the proof for exactly that case. Proving it regardless
    /// would start prompting a parent for their own preference.
    private var autoplayNextBinding: Binding<AutoplayNextChoice> {
        let base = Binding(
            get: { store.autoplayNextChoice },
            set: { store.setAutoplayNextChoice($0) }
        )
        guard !store.profileIsGrownUp else { return base }
        return provenBinding(base, reason: "change autoplay")
    }

    @ViewBuilder private var downloads: some View {
        Section {
            Picker("Download Quality", selection: $store.settings.quality) {
                ForEach(DownloadQuality.allCases, id: \.self) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }
            Toggle("Wi-Fi Only", isOn: $store.settings.wifiOnly)
        } footer: {
            Text("Downloads pause on cellular when Wi-Fi Only is on.")
        }

        // Storage READS for everyone and the destructive verb checks
        // identity, which is the same split the connections section below
        // makes and for the same reason: in the 16 app this row sits inside a
        // screen that is entirely behind `settingsAccessGranted`, so the
        // button is grown-ups-only there too. The fork's Downloads sub-screen
        // is reachable without that check, so the button carries it itself.
        //
        // Then `requestParentProof` on top, exactly as the 16 app's
        // StorageRow does — destroying every download is parent territory,
        // and with a PIN set a grown-up PROFILE alone is not enough (an
        // unattended session must not hand a kid the switch).
        Section {
            LabeledContent("Storage Used", value: storageUsedText)
            if store.settingsAccessGranted {
                Button("Clear All Downloads", role: .destructive) {
                    store.requestParentProof(reason: "clear all downloads") {
                        confirmClearDownloads = true
                    }
                }
                .disabled(store.storageBytesUsed == 0 && store.downloadsByID.isEmpty)
                .accessibilityIdentifier("settings-clear-downloads")
            }
        } footer: {
            Text(
                store.settingsAccessGranted
                    ? "Everything saved for offline watching on this \(AppCopy.deviceWord)."
                    : "Everything saved for offline watching on this \(AppCopy.deviceWord). A grown-up can clear it."
            )
        }
    }

    private var storageUsedText: String {
        ByteCountFormatter.string(
            fromByteCount: store.storageBytesUsed, countStyle: .file
        )
    }

    // Reaching this screen already required IDENTITY (`settingsAccessGranted`).
    // These rows carry a SECOND check, and now that FinletParentProofSheet
    // hosts `parentProofRequest`, the fork enforces it the same way the 16 app
    // does rather than freezing the rows: the write goes through
    // `requestParentProof`, which applies it immediately when no PIN is set
    // and otherwise demands the PIN — even from a grown-up profile, because an
    // unattended session must not hand a kid the switches.
    //
    // Row-for-row parity with the 16 app, including what it does NOT prove:
    // "Lock into Kids Mode" is a direct binding there, so it is one here.
    // Tightening that unilaterally would be inventing parental policy in the
    // fork, which is the thing this file must never do.
    @ViewBuilder private var parental: some View {
        // The 16 app's one report covers every profile watched from this
        // device, and it is the only way a grown-up's OWN ledger is
        // reachable — the per-kid links below narrow the same screen.
        // Same proof, same reason string.
        Section {
            Button {
                store.requestParentProof(reason: "see the viewing report") {
                    nav.push(.viewingReport(userID: nil))
                }
            } label: {
                navigationRowLabel("Viewing Report", detail: "All profiles")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-viewing-report")
        } footer: {
            Text("Watch time per profile, from this \(AppCopy.deviceWord).")
        }

        Section {
            Toggle("Limit by Rating", isOn: provenBinding(
                $store.settings.ratingLimitOn, reason: "change the rating limit"
            ))
            Toggle("Lock Kids Mode", isOn: $store.settings.lockKidsMode)
        } footer: {
            Text("Locking Kids Mode requires a grown-up to unlock before leaving it.")
        }

        Section {
            Toggle("Stay Signed In", isOn: provenBinding(
                $store.settings.rememberGrownUps, reason: "change sign-in memory"
            ))
        } footer: {
            Text("Skips the re-entry check on this device. Profile switches and parental changes still ask.")
        }

        // Proof BEFORE the setup sheet, not inside it: without a prior proof,
        // anyone holding an unlocked session could overwrite the PIN with one
        // of their own, and the setup sheet only ever asks for the NEW code.
        // The 16 app's row does the same thing on the same reasoning.
        Section {
            LabeledContent("Parent PIN") {
                Button(store.parentPINIsSet ? "Change" : "Set Up") {
                    store.requestParentProof(reason: "change the parent PIN") {
                        store.beginPINSetup()
                    }
                }
                .accessibilityIdentifier("settings-parent-pin")
            }
        } footer: {
            Text(
                store.parentPINIsSet
                    ? "The PIN guards grown-up profiles and these controls."
                    : "Set a 4-digit code to guard grown-up profiles and these controls."
            )
        }

        // One section per kid, each the same shape. The 16 app spreads these
        // five rows across five `ForEach`es down its Kids panel (rating,
        // curfew, Home rows, viewing, lock); grouping them by kid is the
        // Form's native reading of the same rules, and every write still
        // lands on the same store policy the 16 app writes.
        ForEach(kidRows) { row in
            kidSection(row)
        }
    }

    /// Kid profiles with their current parental values. A pure derivation so
    /// the defaults (`.pg`, an off curfew, unlocked) are pinned by tests
    /// rather than restated in every binding below.
    private var kidRows: [FinletKidParentalRow] {
        FinletKidParentalRow.rows(
            users: store.users,
            ratings: store.kidRatings,
            curfews: store.kidCurfews,
            lockedIDs: store.lockedProfileIDs
        )
    }

    // MARK: Per-kid rows

    /// Five controls, five proofs. Each write is wrapped in `provenBinding`
    /// or `requestParentProof` with the 16 app's reason string, so the proof
    /// sheet says the same thing here that it says there. Nothing is proved
    /// that the 16 app does not prove, and nothing it proves is skipped.
    @ViewBuilder private func kidSection(_ row: FinletKidParentalRow) -> some View {
        let user = row.user
        Section {
            // Only meaningful while the limit is on — the 16 app shows the
            // per-kid rating pickers under `if ratingLimitOn`, and so does
            // this, rather than offering a picker that changes nothing.
            if store.settings.ratingLimitOn {
                Picker("Maximum Rating", selection: provenBinding(
                    Binding(
                        get: { store.kidRatings[user.id] ?? .pg },
                        set: { store.kidRatings[user.id] = $0 }
                    ),
                    reason: "change \(user.name)'s rating"
                )) {
                    ForEach(KidRating.allCases, id: \.self) { rating in
                        Text(rating.rawValue).tag(rating)
                    }
                }
                .accessibilityIdentifier("settings-kid-rating-\(user.id)")
            }

            curfewRows(for: user)

            // Whole screens in the 16 app, raised behind the proof. A
            // `NavigationLink` cannot be gated — it pushes on tap — so both
            // are the Parent PIN row's shape: Button, proof, then the
            // presentation. The editor is a sheet (it stages edits behind
            // Save / Cancel, see FinletRowCurationSheet); the report is a
            // push (read-only, nothing to discard).
            Button {
                store.requestParentProof(reason: "change \(user.name)'s picture") {
                    pictureUser = user
                }
            } label: {
                pictureRowLabel(for: user)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-kid-picture-\(user.id)")

            Button {
                store.requestParentProof(reason: "change \(user.name)'s Home rows") {
                    curationUser = user
                }
            } label: {
                navigationRowLabel("Home Rows", detail: rowCurationSummary(for: user.id))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-kid-rows-\(user.id)")

            Button {
                store.requestParentProof(reason: "see the viewing report") {
                    nav.push(.viewingReport(userID: user.id))
                }
            } label: {
                navigationRowLabel("Viewing Report", detail: nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-kid-viewing-\(user.id)")

            // Grown-up profiles are always locked; the opt-in lock keeps a
            // younger sibling out of an older kid's profile.
            Toggle("Lock Profile", isOn: provenBinding(
                Binding(
                    get: { store.isProfileLocked(user.id) },
                    set: { store.setProfileLocked($0, for: user.id) }
                ),
                reason: "change \(user.name)'s profile lock"
            ))
            .accessibilityIdentifier("settings-kid-lock-\(user.id)")
        } header: {
            Text(user.name)
        } footer: {
            Text(
                store.settings.ratingLimitOn
                    ? "Locking the profile asks for the grown-up check before it opens."
                    : "Turn on Limit by Rating above to set a maximum rating. Locking the profile asks for the grown-up check before it opens."
            )
        }
    }

    /// A Button dressed as the row a `NavigationLink` would draw, so a gated
    /// push reads the same as an ungated one. `.plain` for the same reason
    /// the connection rows use it: a navigation row is a noun, and the
    /// Form's default button style paints it as a verb.
    private func navigationRowLabel(_ title: String, detail: String?) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    /// "Picture" with the kid's current avatar where other rows show text.
    private func pictureRowLabel(for user: JellyfinUser) -> some View {
        HStack {
            Text("Picture")
                .foregroundStyle(.primary)
            Spacer()
            if let art = store.avatarArt(for: user.id) {
                ZStack {
                    Circle().fill(FinletProfilePicker.tileColor(for: user))
                    AvatarArtView(art: art, side: 30, glyphSize: 17)
                }
                .frame(width: 30, height: 30)
                .clipShape(Circle())
                .accessibilityHidden(true)
            } else {
                Text("None")
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func rowCurationSummary(for userID: String) -> String {
        guard let curation = store.rowCuration(for: userID), !curation.isEmpty else {
            return "Default"
        }
        return "\(curation.entries.count) picked"
    }

    // MARK: Bedtime curfew (per kid)

    /// The window binding is proven as a WHOLE, exactly as the 16 app's
    /// `curfewBinding` is: the first change (usually the toggle) proves, and
    /// the proof window covers the time edits that follow. Proving each
    /// `DatePicker` tick separately would be a PIN prompt per wheel spin.
    private func curfewBinding(for user: JellyfinUser) -> Binding<CurfewWindow> {
        provenBinding(
            Binding(
                get: { store.kidCurfews[user.id] ?? CurfewWindow() },
                set: { store.kidCurfews[user.id] = $0 }
            ),
            reason: "change \(user.name)'s bedtime curfew"
        )
    }

    /// Toggle, then the two times only while the curfew is on. The 16 app's
    /// ± 30-minute steppers exist because tvOS has no `DatePicker`; the fork
    /// is iOS-only and `DatePicker(.hourAndMinute)` is the control the
    /// system uses for exactly this (Screen Time's Downtime).
    ///
    /// Everything here reads the window through the ONE binding — the
    /// toggle, the summary and both pickers — rather than half from the
    /// `kidRows` snapshot, so the rows cannot disagree with each other for
    /// a frame.
    @ViewBuilder private func curfewRows(for user: JellyfinUser) -> some View {
        let binding = curfewBinding(for: user)
        let window = binding.wrappedValue
        Toggle(isOn: Binding(
            get: { binding.wrappedValue.enabled },
            set: { on in
                var next = binding.wrappedValue
                next.enabled = on
                binding.wrappedValue = next
            }
        )) {
            LabeledContent("Bedtime Curfew", value: FinletCurfewClock.summary(window))
        }
        .accessibilityIdentifier("settings-kid-curfew-\(user.id)")

        if window.enabled {
            DatePicker(
                "Watch From",
                selection: Binding(
                    get: { FinletCurfewClock.date(fromMinute: binding.wrappedValue.startMinute) },
                    set: { date in
                        var next = binding.wrappedValue
                        next.startMinute = FinletCurfewClock.minute(from: date)
                        binding.wrappedValue = next
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            DatePicker(
                "Until",
                selection: Binding(
                    get: { FinletCurfewClock.date(fromMinute: binding.wrappedValue.endMinute) },
                    set: { date in
                        var next = binding.wrappedValue
                        next.endMinute = FinletCurfewClock.minute(from: date)
                        binding.wrappedValue = next
                    }
                ),
                displayedComponents: .hourAndMinute
            )
        }
    }

    /// Routes a parental change through the parent gate. The control's state
    /// moves ONLY after proof succeeds — never optimistically with the proof
    /// confirming afterward, which would show a switch flipping and then
    /// silently flipping back.
    private func provenBinding<Value>(_ binding: Binding<Value>, reason: String) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                store.requestParentProof(reason: reason) { binding.wrappedValue = newValue }
            }
        )
    }

    // The Appearance mode picker (Auto / Kid look / Grown-up look) and the
    // Accent picker are BOTH gone. The fork ships one look, so
    // the mode picker had nothing left to switch between and the accent
    // picker tinted a palette the fork's own chrome no longer reads. A
    // setting that changes nothing visible is worse than no setting — it
    // makes a reader doubt what they are seeing.
    //
    // Both still exist on `settings` and are still honoured by the 16 app;
    // the fork simply stops offering them. Nothing is migrated or reset, so
    // a value set over there survives untouched.
    @ViewBuilder private var appearance: some View {
        Section {
            Toggle("Read Aloud", isOn: $store.settings.readAloud)
            Toggle("Theme Music", isOn: $store.settings.themeMusic)
        } footer: {
            Text("Read Aloud speaks titles as they're opened. Finlet follows your device's light or dark appearance.")
        }

        if store.rentalStoreAvailable {
            Section {
                Toggle("3D Rental Store", isOn: $store.settings.rentalStoreEnabled)
            } footer: {
                Text("An experimental walkable store view.")
            }
        }
    }

    @ViewBuilder private var about: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.appVersionString)
        }

        // Server state and the connection list moved to their own screen
        // (FinletServerConnectionsScreen, Settings > Server). They sat here
        // under About, which is not where anyone looks for "why can't I
        // connect". Sign-out stays with the account verbs.
        if store.activeServer != nil {
            // Sign-out composes the SAME two checks the 16 app composes, and
            // both halves matter. Identity decides whether the row exists —
            // over there the whole settings screen is behind
            // `settingsAccessGranted`, so a kid never sees this row either.
            // Proof decides whether it fires, because signing out discards
            // every stored token on this device and a grown-up profile left
            // unattended is not the same thing as a grown-up present.
            if store.settingsAccessGranted {
                Section {
                    Button("Sign Out of This Server", role: .destructive) {
                        store.requestParentProof(reason: "sign out") {
                            confirmSignOut = true
                        }
                    }
                    .accessibilityIdentifier("settings-sign-out")
                } footer: {
                    // Checked against `signOut()` rather than assumed: it
                    // clears this server's tokens, viewing ledgers, Spotlight
                    // index and Top Shelf, and does NOT touch the download
                    // manifest. A footer that guessed the other way would be
                    // a settings row that lies, which is worse than no row.
                    Text("This \(AppCopy.deviceWord) forgets the sign-in for this server. Saved downloads stay put.")
                }
            }
        }
    }
}

extension Bundle {
    var appVersionString: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }
}
