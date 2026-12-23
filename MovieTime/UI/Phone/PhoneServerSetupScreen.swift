import SwiftUI

// MARK: - PhoneServerSetupScreen
//
// First-run / add-server flow, phone idiom: portrait, one column, brand
// lockup up top (same lockup as the profiles screen), content panels in the
// phone design language (panel radius, hairline, 46pt fields, capsule CTA).
// Phases mirror the iPad flow: scan → found (list) | manual → connecting.

struct PhoneServerSetupScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable {
        case scan
        case found([DiscoveredServer])
        case manual
        case connecting(host: String)
    }

    @State private var phase: Phase = .scan
    /// Bumped to restart discovery when the user taps "Search the network instead".
    @State private var scanGeneration = 0
    /// True when a scan finished without finding anything, so the manual
    /// phase can say so instead of appearing out of nowhere.
    @State private var scanCameUpEmpty = false

    // Manual entry
    @State private var address = ""
    @State private var portText = "8096"
    @State private var useHTTPS = false
    @State private var showAdvanced = false
    @State private var localError: String?
    @FocusState private var addressFocused: Bool

    // Entrance
    @State private var appeared = false

    /// The in-flight connect, kept so the connecting phase's Cancel button
    /// can abandon it (a wrong address otherwise pins the kid on a spinner
    /// for the full timeout).
    @State private var connectTask: Task<Void, Never>?

    private var isConnecting: Bool {
        if case .connecting = phase { return true }
        return false
    }

    var body: some View {
        ZStack {
            theme.bg.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    brandLockup
                        .padding(.top, 54)
                        .padding(.bottom, 30)

                    phaseContent
                        .frame(maxWidth: .infinity)

                    if !store.servers.isEmpty && !isConnecting {
                        Button {
                            store.showServerSetup = false
                        } label: {
                            Text("Cancel")
                                .font(theme.body(13, weight: .bold))
                                .foregroundColor(theme.dim)
                                .frame(minWidth: 110, minHeight: 44)
                        }
                        .padding(.top, 18)
                    }

                    Spacer(minLength: 60)
                }
                .padding(.horizontal, PhoneMetrics.pad)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 18)
        }
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            }
        }
        .task(id: scanGeneration) { await runScan() }
    }

    // MARK: Brand lockup (same as the profiles screen)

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

    // MARK: Phases

    @ViewBuilder
    private var phaseContent: some View {
        switch phase {
        case .scan:
            scanView
        case .found(let servers):
            foundView(servers)
        case .manual:
            manualView
        case .connecting(let host):
            connectingView(host: host)
        }
    }

    private func runScan() async {
        guard case .scan = phase else { return }
        scanCameUpEmpty = false
        let results = await store.discoverServers()
        guard !Task.isCancelled, case .scan = phase else { return }
        if results.isEmpty {
            scanCameUpEmpty = true
            setPhase(.manual)
        } else {
            setPhase(.found(results))
        }
    }

    // MARK: Scan phase

    private var scanView: some View {
        VStack(spacing: 0) {
            PhoneRadarRings(animate: !reduceMotion)
                .padding(.bottom, 20)

            Text("Looking for your Jellyfin server…")
                .font(theme.display(21, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)

            Text("Searching your home network. This only takes a moment.")
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)
                .padding(.bottom, 10)

            ghostButton("Enter address manually") { setPhase(.manual) }
        }
        .padding(.top, 14)
    }

    // MARK: Found phase (discovery list)

    private func foundView(_ servers: [DiscoveredServer]) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Palette.good.opacity(0.16))
                Image(systemName: "checkmark")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(Palette.good)
            }
            .frame(width: 54, height: 54)
            .padding(.bottom, 14)

            Text(servers.count == 1 ? "Found your server!" : "Found \(servers.count) servers!")
                .font(theme.display(21, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.bottom, 4)

            Text("Tap one to connect.")
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)
                .padding(.bottom, 16)

            VStack(spacing: 10) {
                ForEach(servers) { server in
                    serverRow(server)
                }
            }

            ghostButton("Enter a different address") { setPhase(.manual) }
        }
    }

    private func serverRow(_ server: DiscoveredServer) -> some View {
        Button {
            connect(to: server.url, host: server.url.host ?? server.name)
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.railActive)
                    Image(systemName: "tv")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(theme.accent)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(theme.display(15.5, weight: .semibold))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                    Text("\(hostPort(of: server.url)) · on your network")
                        .font(theme.body(11.5, weight: .bold))
                        .foregroundColor(theme.dim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("Connect")
                    .font(theme.body(12, weight: .heavy))
                    .foregroundColor(theme.accent)
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 14)
            .background(
                RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                    .fill(theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                    .strokeBorder(theme.accent.opacity(0.8), lineWidth: 1.5)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Connect to \(server.name)")
    }

    private func hostPort(of url: URL) -> String {
        let host = url.host ?? url.absoluteString
        if let port = url.port { return "\(host):\(port)" }
        return host
    }

    // MARK: Manual phase

    private var manualView: some View {
        VStack(spacing: 0) {
            Text("Connect to your server")
                .font(theme.display(21, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.bottom, 4)

            Text("Type your server's address. We'll add the port for you.")
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)
                .padding(.bottom, 14)

            VStack(alignment: .leading, spacing: 0) {
                if scanCameUpEmpty {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(theme.accent)
                            .padding(.top, 2)
                        Text("We searched your network but no server answered. Make sure this \(AppCopy.deviceWord) is on the same Wi-Fi as your server, or type its address below.")
                            .font(theme.body(12, weight: .semibold))
                            .foregroundColor(theme.dim)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.accent.opacity(0.10))
                    )
                    .padding(.bottom, 14)
                    .accessibilityIdentifier("setup-scan-empty")
                }

                fieldLabel("Server address")

                TextField("192.168.1.42  or  jellyfin.local", text: $address)
                    .textFieldStyle(.plain)
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(theme.text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($addressFocused)
                    .submitLabel(.go)
                    .onSubmit { if canConnect { connectManually() } }
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(theme.bg.opacity(0.6))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(errorText == nil ? theme.hairline : Palette.alert, lineWidth: 1.5)
                    )
                    .onChange(of: address) { _ in
                        localError = nil
                        store.connectError = nil
                    }

                // Advanced disclosure
                Button {
                    withAnimation(transitionAnimation) { showAdvanced.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                        Text("Advanced (port \(portText.isEmpty ? "8096" : portText)\(useHTTPS ? ", HTTPS" : ""))")
                            .font(theme.body(12.5, weight: .bold))
                    }
                    .foregroundColor(theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .padding(.top, 2)

                if showAdvanced {
                    HStack(alignment: .bottom, spacing: 14) {
                        VStack(alignment: .leading, spacing: 0) {
                            fieldLabel("Port")
                            TextField("8096", text: $portText)
                                .textFieldStyle(.plain)
                                .font(theme.body(15, weight: .bold))
                                .foregroundColor(theme.text)
                                .keyboardType(.numberPad)
                                .onChange(of: portText) { value in
                                    let digits = value.filter(\.isNumber)
                                    if digits != value { portText = digits }
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(theme.bg.opacity(0.6))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(theme.hairline, lineWidth: 1.5)
                                )
                        }

                        Toggle(isOn: $useHTTPS) {
                            Text("HTTPS")
                                .font(theme.body(12.5, weight: .bold))
                                .foregroundColor(theme.dim)
                        }
                        .tint(theme.accent)
                        .fixedSize()
                        .padding(.bottom, 12)
                    }
                    .padding(.bottom, 6)
                }

                if let errorText {
                    Text(errorText)
                        .font(theme.body(12.5, weight: .bold))
                        .foregroundColor(Palette.alert)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .padding(.top, 8)
                }

                Button(action: connectManually) {
                    Text("Connect")
                        .font(theme.display(16, weight: .semibold))
                        .foregroundColor(Color(hex: 0x1A1207))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            RoundedRectangle(
                                cornerRadius: min(theme.buttonRadius, 25),
                                style: .continuous
                            )
                            .fill(theme.accent)
                        )
                }
                .buttonStyle(CardPressStyle(enabled: canConnect))
                .disabled(!canConnect)
                .opacity(canConnect ? 1 : 0.4)
                .padding(.top, 12)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .fill(theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .strokeBorder(theme.hairline, lineWidth: 1)
            )

            ghostButton("Search the network instead") {
                localError = nil
                store.connectError = nil
                setPhase(.scan)
                scanGeneration += 1
            }
        }
        .onAppear { addressFocused = true }
    }

    private var canConnect: Bool {
        !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var errorText: String? {
        localError ?? store.connectError
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(theme.body(11.5, weight: .heavy))
            .foregroundColor(theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 2)
            .padding(.bottom, 6)
    }

    private func connectManually() {
        let port = Int(portText) ?? 8096
        guard let url = ConnectionResolver.normalizeUserInput(
            address,
            defaultPort: port,
            https: useHTTPS
        ) else {
            localError = "That address doesn't look right. Try something like 192.168.1.42."
            return
        }
        connect(to: url, host: url.host ?? address)
    }

    // MARK: Connecting phase

    private func connectingView(host: String) -> some View {
        VStack(spacing: 0) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(theme.accent)
                .scaleEffect(1.5)
                .frame(width: 50, height: 50)
                .padding(.bottom, 18)

            Text("Connecting…")
                .font(theme.display(21, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.bottom, 6)

            Text("Reaching \(host)")
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)

            // A wrong address shouldn't pin you on this spinner for the
            // full timeout — abandon the attempt and go fix the address.
            ghostButton(theme.copy.cancel) { cancelConnect() }
                .accessibilityIdentifier("setup-cancel-connect")
        }
        .padding(.top, 30)
    }

    private func connect(to url: URL, host: String) {
        localError = nil
        store.connectError = nil
        setPhase(.connecting(host: host))
        connectTask?.cancel()
        connectTask = Task {
            let ok = await store.connect(to: url)
            guard !Task.isCancelled else { return }
            if !ok {
                // store.connectError carries the message; show it inline.
                setPhase(.manual)
            }
            // On success the store flips showServerSetup / shows the profile
            // picker — nothing more to do here.
        }
    }

    private func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
        store.connectError = nil
        setPhase(.manual)
    }

    // MARK: Phase transitions

    private var transitionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.3)
    }

    private func setPhase(_ new: Phase) {
        if let transitionAnimation {
            withAnimation(transitionAnimation) { phase = new }
        } else {
            phase = new
        }
    }

    // MARK: Helpers

    private func ghostButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.accent)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .padding(.top, 8)
    }
}

// MARK: - Radar rings (scan animation, phone-sized)

private struct PhoneRadarRings: View {
    @Environment(\.theme) private var theme

    var animate: Bool
    @State private var pinging = false

    var body: some View {
        ZStack {
            if animate {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .stroke(theme.accent, lineWidth: 2)
                        .scaleEffect(pinging ? 1.0 : 0.42)
                        .opacity(pinging ? 0 : 0.85)
                        .animation(
                            .easeOut(duration: 2)
                                .repeatForever(autoreverses: false)
                                .delay(Double(i) * 0.6),
                            value: pinging
                        )
                }
            } else {
                // Reduced motion: static concentric rings.
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .stroke(theme.accent.opacity(0.5 - Double(i) * 0.15), lineWidth: 2)
                        .scaleEffect(0.55 + CGFloat(i) * 0.22)
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accent, theme.accent2],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "tv")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)
        }
        .frame(width: 104, height: 104)
        .onAppear { if animate { pinging = true } }
    }
}

// MARK: - Preview

struct PhoneServerSetupScreen_Previews: PreviewProvider {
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
        return PhoneServerSetupScreen()
            .environmentObject(store)
            .environment(\.theme, .playful)
            .previewDevice("iPhone 15 Pro")
    }
}
