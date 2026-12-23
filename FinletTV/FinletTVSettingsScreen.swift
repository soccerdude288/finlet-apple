import SwiftUI

// MARK: - FinletTVSettingsScreen
// One `Form`, the sections the iOS fork spreads over five sub-screens.
// tvOS Settings reads top to bottom; a drill-down per section would put a
// second push between a parent and the row they came for.
//
// Profile identity and switching stay above the gate. Every actual setting
// remains behind `settingsAccessGranted`, which keys off identity.
//
// Every write lands on the same `AppStore` setter the iOS fork calls, with
// the same proof wrapped around it: `requestParentProof` before any
// parental change, so the proof gate says the same thing here that it says
// there, and nothing is proved that the iOS fork does not prove.

struct FinletTVSettingsScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    @State private var confirmSignOut = false
    @State private var confirmClearDownloads = false
    /// The viewing report being shown: one kid, or nil for every profile.
    @State private var report: ReportTarget?
    /// Whose picture is being chosen. Your own opens freely (Profile, even
    /// while Settings is locked); a kid's opens from its section after the
    /// proof, as in the 16 app.
    @State private var pictureUser: JellyfinUser?
    @FocusState private var settingsFocus: FinletTVSettingsFocus?
    @State private var didClaimSettingsFocus = false

    var body: some View {
        Group {
            if store.settingsAccessGranted {
                unlockedContent
            } else {
                lockedContent
            }
        }
        // Keep the window open while a grown-up is actually here: it
        // relocks on idle, not on every navigation. The twin of the 16
        // app's `.onAppear { store.keepGateAlive() }`.
        .onAppear { store.keepGateAlive() }
        .background(theme.bg.ignoresSafeArea())
        .sheet(item: $pictureUser) { user in
            FinletTVAvatarPicker(user: user)
        }
    }

    private var unlockedContent: some View {
        Form {
            profile
            server
            playback
            downloads
            parental
            ForEach(kidRows) { row in
                kidSection(row)
            }
            extras
            experiments
            about
        }
        .focusSection()
        .defaultFocus($settingsFocus, .firstRow, priority: .userInitiated)
        .onAppear { claimSettingsFocusIfNeeded() }
        // Proof then CONFIRM, in that order, as the iOS fork does: the
        // proof so a kid never sees the question, the alert so a grown-up
        // who proved themselves still gets a chance to stop.
        .alert("Sign out of this server?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { store.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This Apple TV forgets the sign-in for this server.")
        }
        .alert("Delete all downloads?", isPresented: $confirmClearDownloads) {
            Button("Delete All", role: .destructive) { store.clearAllDownloads() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything saved for offline watching on this Apple TV will be removed.")
        }
        .sheet(item: $report) { target in
            FinletTVViewingReportSheet(userID: target.userID) {
                report = nil
            }
        }
    }

    private var lockedContent: some View {
        FinletTVSettingsGate()
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Profile")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    profileIdentity
                    changePictureButton()
                    switchProfileButton()
                }
                .padding(18)
                .frame(width: 500, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding(.leading, 72)
                // Clear of the gate's keypad now that the panel has three
                // rows.
                .padding(.top, 40)
                .focusSection()
            }
    }

    // MARK: Downloads

    @ViewBuilder private var downloads: some View {
        Section {
            Picker("Download Quality", selection: $store.settings.quality) {
                ForEach(DownloadQuality.allCases, id: \.self) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }
            .accessibilityIdentifier("settings-download-quality")
            // Wi-Fi Only is inert on tvOS: DownloadManager only sets
            // `URLRequest.allowsCellularAccess`, and Apple TV has no cellular.
            // Hide the row rather than keep a toggle that cannot affect anything.
        } footer: {
            Text("Download quality for new saves on this Apple TV.")
        }

        Section {
            LabeledContent("Storage Used", value: storageUsedText)
            Button("Clear All Downloads", role: .destructive) {
                store.requestParentProof(reason: "clear all downloads") {
                    confirmClearDownloads = true
                }
            }
            .disabled(store.storageBytesUsed == 0 && store.downloadsByID.isEmpty)
            .accessibilityIdentifier("settings-clear-downloads")
        } footer: {
            Text("Everything saved for offline watching on this Apple TV.")
        }
    }

    private var storageUsedText: String {
        ByteCountFormatter.string(
            fromByteCount: store.storageBytesUsed, countStyle: .file
        )
    }

    /// TabView lands on the Settings tab pill; reclaim onto the first Form
    /// action. Short loop only — a long reclaim poisons tab Left/Right.
    private func claimSettingsFocusIfNeeded() {
        guard store.settingsAccessGranted else { return }
        if !didClaimSettingsFocus {
            didClaimSettingsFocus = true
            Task { @MainActor in
                for _ in 0..<4 {
                    settingsFocus = .firstRow
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
        } else {
            settingsFocus = .firstRow
        }
    }

    // MARK: Server

    @ViewBuilder private var server: some View {
        Section {
            if let server = store.activeServer {
                LabeledContent("Name", value: server.name)
                LabeledContent("Status", value: store.offline ? "Offline" : "Connected")
                if let address = store.effectiveAddress {
                    LabeledContent("Connected Via", value: address.label)
                }
            } else {
                LabeledContent("Name", value: "Not connected")
            }
            // Behind identity, no proof: the 16 app's settings screen sits
            // entirely behind `settingsAccessGranted` and changes servers
            // with a plain call. A PIN here would be inventing policy.
            Button("Change Server") { store.beginAddServer() }
                .accessibilityIdentifier("settings-change-server")
        } header: {
            Text("Server")
        }

        // One server, several ways in. Select is the whole story on tvOS:
        // adding an address means typing one, which belongs on a phone.
        if let server = store.activeServer, server.addresses.count > 1 {
            Section {
                ForEach(server.addresses) { address in
                    let preferred = server.activeAddressID == address.id
                    Button {
                        guard !preferred else { return }
                        Task { await store.selectConnection(addressID: address.id) }
                    } label: {
                        LabeledContent {
                            HStack(spacing: 12) {
                                Text(reachabilityText(for: address))
                                    .foregroundStyle(.secondary)
                                if preferred {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("Preferred")
                                }
                            }
                        } label: {
                            Text(address.label)
                            Text(address.url.absoluteString)
                        }
                    }
                }
            } header: {
                Text("Connections")
            } footer: {
                Text("Finlet uses whichever of these answers, preferring the home network.")
            }
        }
    }

    private func reachabilityText(for address: ServerAddress) -> String {
        if store.effectiveAddress?.id == address.id { return "In use" }
        switch store.connectionStates[address.id] {
        case .some(true): return "Reachable"
        case .some(false): return "Unreachable"
        case .none: return "Unknown"
        }
    }

    // MARK: Profile

    private var profile: some View {
        Section {
            profileIdentity
            // First focusable row on the screen, so arriving here does not scroll
            // past the Profile card to a row halfway down.
            changePictureButton(claimsFocus: true)
            switchProfileButton(claimsFocus: store.profile == nil)
        } header: {
            Text("Profile")
        }
    }

    private var profileIdentity: some View {
        HStack(spacing: 20) {
            ZStack {
                Circle().fill(.quaternary)
                if let art = store.avatarArt(for: store.profile?.id) {
                    // Emoji at the old `.title` size (~38pt on tvOS).
                    AvatarArtView(art: art, side: 72, glyphSize: 38)
                        .clipShape(Circle())
                } else if let user = store.profile,
                          let url = store.serverAvatarURL(for: user, maxWidth: 120) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "person.fill")
                    }
                    .clipShape(Circle())
                } else {
                    Image(systemName: "person.fill")
                }
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Watching as")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(store.profile?.name ?? "None")
                    .font(.title3.weight(.semibold))
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func changePictureButton(claimsFocus: Bool = false) -> some View {
        if let profile = store.profile {
            Button("Change Picture") {
                pictureUser = store.users.first { $0.id == profile.id } ?? profile
            }
            .accessibilityIdentifier("settings-change-picture")
            .modifier(FirstRowFocus(claims: claimsFocus, focus: $settingsFocus))
        }
    }

    private func switchProfileButton(claimsFocus: Bool = false) -> some View {
        Button("Switch Profile") { Self.openProfilePicker(store: store) }
            .accessibilityIdentifier("settings-switch-profile")
            .modifier(FirstRowFocus(claims: claimsFocus, focus: $settingsFocus))
    }

    static func openProfilePicker(store: AppStore) {
        store.authError = nil
        // Raising the picker closes the grown-up settings window. The picker
        // delegates every selection to AppStore.selectProfile's PIN/password
        // and locked-kid checks.
        store.showProfilePicker = true
    }

    // MARK: Playback

    @ViewBuilder private var playback: some View {
        Section {
            Picker("Streaming Quality", selection: $store.settings.streamQuality) {
                ForEach(StreamQuality.allCases, id: \.self) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }
            Toggle("Play Next Automatically", isOn: $store.settings.autoNextGlobal)
            // Per-profile override of the global default. Tri-state so a
            // profile can also be handed BACK to the global setting.
            if let profile = store.profile {
                Picker("Play Next for \(profile.name)", selection: autoplayNextBinding) {
                    Text("Follow default").tag(AutoplayNextChoice.followGlobal)
                    Text("On").tag(AutoplayNextChoice.on)
                    Text("Off").tag(AutoplayNextChoice.off)
                }
            }
            Toggle("Skip Intros", isOn: $store.settings.autoSkipIntros)
            // Speed is a grown-up's own preference: `PlayerModel` only
            // offers the control on a grown-up profile, so the row follows.
            if store.profileIsGrownUp {
                Picker("Playback Speed", selection: $store.playbackRate) {
                    ForEach(PlaybackSpeed.allCases, id: \.rawValue) { speed in
                        Text(speed.displayName).tag(speed.rawValue)
                    }
                }
            }
        } header: {
            Text("Playback")
        } footer: {
            Text("Skipping intros uses the server's media segments. When it's off, a Skip button appears instead.")
        }

        // The same per-profile `trackPreferences` the player writes when a
        // track is picked mid-playback — a default chosen here and a choice
        // made there are one value, so neither can silently override the
        // other.
        Section {
            Picker("Subtitles", selection: subtitleBinding) {
                Text("Last used").tag(String?.none)
                Text("Off").tag(String?.some(TrackPreferences.subtitlesOff))
                ForEach(Self.languageChoices, id: \.self) { code in
                    Text(Self.languageName(code)).tag(String?.some(code))
                }
            }
            Picker("Audio", selection: audioBinding) {
                Text("Last used").tag(String?.none)
                ForEach(Self.languageChoices, id: \.self) { code in
                    Text(Self.languageName(code)).tag(String?.some(code))
                }
            }
            Picker("Caption Size", selection: $store.settings.captionSize) {
                ForEach(CaptionSize.allCases, id: \.self) { size in
                    Text(size.displayName).tag(size)
                }
            }
        } header: {
            Text("Subtitles & Audio")
        } footer: {
            Text("Applies to \(store.profile?.name ?? "this profile"). \"Last used\" follows whatever was picked during playback.")
        }
    }

    /// Per-profile autoplay is a parental row only for KID profiles — a
    /// grown-up setting their own preference is not parental config, and
    /// the 16 app skips the proof for exactly that case.
    private var autoplayNextBinding: Binding<AutoplayNextChoice> {
        let base = Binding(
            get: { store.autoplayNextChoice },
            set: { store.setAutoplayNextChoice($0) }
        )
        guard !store.profileIsGrownUp else { return base }
        return provenBinding(base, reason: "change autoplay")
    }

    private var subtitleBinding: Binding<String?> {
        Binding(
            get: { Self.normalized(store.trackPreferences.subtitleLanguage, keepingOff: true) },
            set: { store.trackPreferences.subtitleLanguage = $0 }
        )
    }

    private var audioBinding: Binding<String?> {
        Binding(
            get: { Self.normalized(store.trackPreferences.audioLanguage, keepingOff: false) },
            set: { store.trackPreferences.audioLanguage = $0 }
        )
    }

    /// A stored language the picker does not list (the player can record
    /// any track's language) reads as "Last used" rather than as an empty
    /// selection; picking anything overwrites it.
    static func normalized(_ stored: String?, keepingOff: Bool) -> String? {
        guard let stored else { return nil }
        if keepingOff && stored == TrackPreferences.subtitlesOff { return stored }
        guard let code = LanguageCodes.alpha3(stored), languageChoices.contains(code) else { return nil }
        return code
    }

    /// ISO 639-2/T codes, the form `LanguageCodes.alpha3` produces and the
    /// resolver compares against.
    static let languageChoices = ["eng", "spa", "fra", "deu", "ita", "por", "jpn", "kor", "zho", "hin"]

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    // MARK: Parental controls

    // Reaching this screen already required IDENTITY. These rows carry a
    // SECOND check through `requestParentProof`, which applies the change
    // immediately when no PIN is set and otherwise demands the PIN — even
    // from a grown-up profile, because an unattended session must not hand
    // a kid the switches. Row-for-row with the iOS fork, including what it
    // does NOT prove: "Lock Kids Mode" is a direct binding there too.
    @ViewBuilder private var parental: some View {
        Section {
            Button {
                store.requestParentProof(reason: "see the viewing report") {
                    report = ReportTarget(userID: nil)
                }
            } label: {
                LabeledContent("Viewing Report", value: "All profiles")
            }
            .accessibilityIdentifier("settings-viewing-report")

            Toggle("Limit by Rating", isOn: provenBinding(
                $store.settings.ratingLimitOn, reason: "change the rating limit"
            ))
            Toggle("Lock Kids Mode", isOn: $store.settings.lockKidsMode)
            Toggle("Stay Signed In", isOn: provenBinding(
                $store.settings.rememberGrownUps, reason: "change sign-in memory"
            ))

            // Proof BEFORE the setup screen, not inside it: the setup only
            // ever asks for the NEW code, so without a prior proof anyone
            // holding an unlocked session could overwrite the PIN.
            Button {
                store.requestParentProof(reason: "change the parent PIN") {
                    store.beginPINSetup()
                }
            } label: {
                LabeledContent("Parent PIN", value: store.parentPINIsSet ? "Change" : "Set Up")
            }
            .accessibilityIdentifier("settings-parent-pin")
        } header: {
            Text("Parental Controls")
        } footer: {
            Text(
                store.parentPINIsSet
                    ? "The PIN guards grown-up profiles and these controls. Locking Kids Mode asks a grown-up before leaving it."
                    : "Set a 4-digit code to guard grown-up profiles and these controls. Locking Kids Mode asks a grown-up before leaving it."
            )
        }
    }

    /// Kid profiles with their current parental values — the same pure
    /// derivation the iOS fork uses (FinletParentalModel), so the defaults
    /// (`.pg`, an off curfew, unlocked) are stated once.
    private var kidRows: [FinletKidParentalRow] {
        FinletKidParentalRow.rows(
            users: store.users,
            ratings: store.kidRatings,
            curfews: store.kidCurfews,
            lockedIDs: store.lockedProfileIDs
        )
    }

    /// One section per kid: rating, curfew, viewing report, profile lock.
    /// Home-row curation is the one iOS row missing — a staged drag-to-
    /// reorder editor has no tvOS shape yet (see the report).
    @ViewBuilder private func kidSection(_ row: FinletKidParentalRow) -> some View {
        let user = row.user
        Section {
            // Only meaningful while the limit is on — offering a picker that
            // changes nothing is worse than no picker.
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

            Button {
                store.requestParentProof(reason: "change \(user.name)'s picture") {
                    pictureUser = user
                }
            } label: {
                HStack {
                    Text("Picture")
                    Spacer()
                    if let art = store.avatarArt(for: user.id) {
                        ZStack {
                            Circle().fill(.quaternary)
                            AvatarArtView(art: art, side: 48, glyphSize: 26)
                        }
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                    } else {
                        Text("None").foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("settings-kid-picture-\(user.id)")

            Button {
                store.requestParentProof(reason: "see the viewing report") {
                    report = ReportTarget(userID: user.id)
                }
            } label: {
                Text("Viewing Report")
            }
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
                    : "Turn on Limit by Rating to set a maximum rating. Locking the profile asks for the grown-up check before it opens."
            )
        }
    }

    // MARK: Bedtime curfew (per kid)

    /// The window binding is proven as a WHOLE, exactly as the iOS fork's
    /// `curfewBinding` is: the first change (usually the toggle) proves, and
    /// the proof window covers the steps that follow. Proving each step
    /// separately would be a PIN prompt per press.
    private func curfewBinding(for user: JellyfinUser) -> Binding<CurfewWindow> {
        provenBinding(
            Binding(
                get: { store.kidCurfews[user.id] ?? CurfewWindow() },
                set: { store.kidCurfews[user.id] = $0 }
            ),
            reason: "change \(user.name)'s bedtime curfew"
        )
    }

    /// Toggle, then the two bounds only while the curfew is on. tvOS has
    /// no `DatePicker`, so each bound is the 16 app's TV control: a time
    /// with two focusable earlier/later chevrons, stepping by
    /// `CurfewWindow.stepped` so the wrap at midnight is one rule.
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
            FinletTVCurfewBoundRow(title: "Watch From", minute: Binding(
                get: { binding.wrappedValue.startMinute },
                set: { minute in
                    var next = binding.wrappedValue
                    next.startMinute = minute
                    binding.wrappedValue = next
                }
            ))
            FinletTVCurfewBoundRow(title: "Until", minute: Binding(
                get: { binding.wrappedValue.endMinute },
                set: { minute in
                    var next = binding.wrappedValue
                    next.endMinute = minute
                    binding.wrappedValue = next
                }
            ))
        }
    }

    /// Routes a parental change through the parent gate. The control's
    /// state moves ONLY after proof succeeds — never optimistically with
    /// the proof confirming afterward.
    private func provenBinding<Value>(_ binding: Binding<Value>, reason: String) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                store.requestParentProof(reason: reason) { binding.wrappedValue = newValue }
            }
        )
    }

    // MARK: Extras

    private var extras: some View {
        Section {
            Toggle("Read Aloud", isOn: $store.settings.readAloud)
            Toggle("Theme Music", isOn: $store.settings.themeMusic)
        } footer: {
            Text("Read Aloud speaks titles as they're opened. Theme Music plays a title's theme on its page.")
        }
    }

    // MARK: Experiments

    /// Ungated like Theme Music — the store only shelves `visibleItems`.
    /// Below the RealityKit floor the row stays visible but inert.
    private var experiments: some View {
        Section {
            if store.rentalStoreAvailable {
                Toggle("Video store (3D)", isOn: $store.settings.rentalStoreEnabled)
                    .accessibilityIdentifier(FinletTVRentalStoreChrome.experimentsRowID)
            } else {
                LabeledContent("Video store (3D)", value: "Needs a newer Apple TV software version")
                    .accessibilityIdentifier(FinletTVRentalStoreChrome.experimentsRowID)
            }
        } header: {
            Text("Experiments")
        } footer: {
            Text(
                store.rentalStoreAvailable
                    ? "Walk the aisles of a little rental shop of your library"
                    : "Requires tvOS 26."
            )
        }
    }

    // MARK: About

    @ViewBuilder private var about: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.finletTVVersionString)
        } header: {
            Text("About")
        }

        // Sign-out composes the SAME two checks the iOS fork composes:
        // identity decides whether the row exists (this whole screen),
        // proof decides whether it fires, because signing out discards
        // every stored token on this Apple TV.
        Section {
            Button("Sign Out of This Server", role: .destructive) {
                store.requestParentProof(reason: "sign out") {
                    confirmSignOut = true
                }
            }
            .accessibilityIdentifier("settings-sign-out")
        } footer: {
            Text("This Apple TV forgets the sign-in for this server.")
        }
    }

    private struct ReportTarget: Identifiable {
        let userID: String?
        var id: String { userID ?? "all" }
    }
}

/// Sheet chrome around `FinletTVViewingReportScreen`. The empty
/// "Nothing recorded yet" body has no focusable control; Done is the
/// dismiss target without editing the report screen itself.
private struct FinletTVViewingReportSheet: View {
    let userID: String?
    let onDismiss: () -> Void

    var body: some View {
        FinletTVViewingReportScreen(userID: userID)
            .safeAreaInset(edge: .bottom) {
                Button("Done", action: onDismiss)
                    .buttonStyle(.borderedProminent)
                    .padding(.bottom, 28)
            }
            .focusSection()
    }
}

// MARK: - FinletTVCurfewBoundRow (earlier / later)

/// One curfew bound: the time, and two chevrons that are each focusable
/// so a parent can go either way (a one-way cycle
/// through 48 half-hours is 47 presses to go back one).
private struct FinletTVCurfewBoundRow: View {
    let title: String
    @Binding var minute: Int

    private static let step = 30

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Button {
                minute = CurfewWindow.stepped(minute: minute, by: -Self.step)
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("Earlier")
            Text(CurfewWindow.timeLabel(minute: minute))
                .monospacedDigit()
                .frame(minWidth: 160)
            Button {
                minute = CurfewWindow.stepped(minute: minute, by: Self.step)
            } label: {
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel("Later")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(CurfewWindow.timeLabel(minute: minute))")
    }
}

extension Bundle {
    /// "1.0 (3)". The iOS fork's `appVersionString` lives in a file that
    /// is not compiled here.
    var finletTVVersionString: String {
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }
}

enum FinletTVSettingsFocus: Hashable {
    case firstRow
}

/// Tags one control as the screen's default-focus row; a no-op on the rest.
private struct FirstRowFocus: ViewModifier {
    let claims: Bool
    var focus: FocusState<FinletTVSettingsFocus?>.Binding

    func body(content: Content) -> some View {
        if claims {
            content.focused(focus, equals: .firstRow)
        } else {
            content
        }
    }
}
