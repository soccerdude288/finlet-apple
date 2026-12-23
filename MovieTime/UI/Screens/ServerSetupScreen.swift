import SwiftUI

// MARK: - ServerSetupScreen
//
// First-run / add-server flow.
// Phases: scan → found | manual → connecting. Centered 560pt panel on the app
// background with the brand lockup above it.

struct ServerSetupScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Phase: Equatable {
        case scan
        case found(DiscoveredServer)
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
    /// can abandon it (a wrong address otherwise pins you on a spinner for
    /// the full timeout).
    @State private var connectTask: Task<Void, Never>?

    private var isConnecting: Bool {
        if case .connecting = phase { return true }
        return false
    }

    var body: some View {
        ZStack {
            theme.bg.ignoresSafeArea()

            VStack(spacing: 36) {
                brandLockup

                panel

                if !store.servers.isEmpty && !isConnecting {
                    Button(action: { store.showServerSetup = false }) {
                        Text("Cancel")
                            .font(theme.display(16, weight: .semibold))
                            .foregroundColor(theme.dim)
                            .frame(minWidth: 120, minHeight: 44)
                    }
                }
            }
            .frame(maxWidth: 560)
            .padding(Metrics.contentPadding)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 24)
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

    // MARK: Brand lockup

    private var brandLockup: some View {
        BrandLockup(tileSize: 48, wordmarkSize: 28)
    }

    // MARK: Panel

    private var panel: some View {
        Group {
            switch phase {
            case .scan:
                scanView
            case .found(let server):
                foundView(server)
            case .manual:
                manualView
            case .connecting(let host):
                connectingView(host: host)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 38)
        .padding(.horizontal, 40)
        .background(
            RoundedRectangle(cornerRadius: Metrics.panelRadius, style: .continuous)
                .fill(theme.surface)
                .shadow(color: .black.opacity(0.45), radius: 35, y: 28)
        )
    }

    // MARK: Scan phase

    private var scanView: some View {
        VStack(spacing: 0) {
            RadarRings(animate: !reduceMotion)
                .padding(.bottom, 22)

            Text("Looking for your Jellyfin server…")
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)

            Text("Searching your home network. This only takes a moment.")
                .font(theme.body(16, weight: .bold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)
                .padding(.bottom, 12)

            ghostButton("Enter address manually") { setPhase(.manual) }
        }
    }

    private func runScan() async {
        guard case .scan = phase else { return }
        scanCameUpEmpty = false
        let results = await store.discoverServers()
        guard !Task.isCancelled, case .scan = phase else { return }
        if let first = results.first {
            setPhase(.found(first))
        } else {
            scanCameUpEmpty = true
            setPhase(.manual)
        }
    }

    // MARK: Found phase

    private func foundView(_ server: DiscoveredServer) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Palette.good.opacity(0.16))
                Image(systemName: "checkmark")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(Palette.good)
            }
            .frame(width: 64, height: 64)
            .padding(.bottom, 18)

            Text("Found your server!")
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.bottom, 18)

            Button(action: { connect(to: server.url, host: server.url.host ?? server.name) }) {
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(theme.railActive)
                        Image(systemName: "tv")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(theme.accent)
                    }
                    .frame(width: 52, height: 52)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(server.name)
                            .font(theme.display(21, weight: .semibold))
                            .foregroundColor(theme.text)
                        Text("\(hostPort(of: server.url)) · on your network")
                            .font(theme.body(14.5, weight: .bold))
                            .foregroundColor(theme.dim)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text("Connect")
                        .font(theme.display(16, weight: .semibold))
                        .foregroundColor(theme.accent)
                }
                .padding(.vertical, 18)
                .padding(.horizontal, 22)
                .background(
                    RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                        .fill(theme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                        .strokeBorder(theme.accent, lineWidth: 2)
                )
            }
            .buttonStyle(CardPressStyle())
            .padding(.bottom, 8)

            ghostButton("Enter a different address") { setPhase(.manual) }
        }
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
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.bottom, 6)

            Text("Type your server's address. We'll add the port for you.")
                .font(theme.body(16, weight: .bold))
                .foregroundColor(theme.dim)
                .multilineTextAlignment(.center)
                .padding(.bottom, 14)

            if scanCameUpEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(theme.accent)
                        .padding(.top, 2)
                    Text("We searched your network but no server answered. Make sure this iPad is on the same Wi-Fi as your server, or type its address below.")
                        .font(theme.body(14, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .multilineTextAlignment(.leading)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(theme.accent.opacity(0.10))
                )
                .padding(.bottom, 14)
                .accessibilityIdentifier("setup-scan-empty")
            }

            fieldLabel("Server address")

            TextField("192.168.1.42  or  jellyfin.local", text: $address)
                .textFieldStyle(.plain)
                .font(theme.body(19, weight: .bold))
                .foregroundColor(theme.text)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($addressFocused)
                .submitLabel(.go)
                .onSubmit { if canConnect { connectManually() } }
                .padding(.vertical, 16)
                .padding(.horizontal, 18)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.25))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(errorText == nil ? theme.hairline : Palette.alert, lineWidth: 2)
                )
                .onChange(of: address) { _ in
                    localError = nil
                    store.connectError = nil
                }

            // Advanced disclosure
            Button(action: { withAnimation(transitionAnimation) { showAdvanced.toggle() } }) {
                HStack(spacing: 7) {
                    Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                    Text("Advanced (port \(portText.isEmpty ? "8096" : portText)\(useHTTPS ? ", HTTPS" : ""))")
                        .font(theme.display(15, weight: .semibold))
                }
                .foregroundColor(theme.accent)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .padding(.top, 4)

            if showAdvanced {
                HStack(alignment: .bottom, spacing: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        fieldLabel("Port")
                        TextField("8096", text: $portText)
                            .textFieldStyle(.plain)
                            .font(theme.body(19, weight: .bold))
                            .foregroundColor(theme.text)
                            .keyboardType(.numberPad)
                            .onChange(of: portText) { value in
                                let digits = value.filter(\.isNumber)
                                if digits != value { portText = digits }
                            }
                            .padding(.vertical, 16)
                            .padding(.horizontal, 18)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color.black.opacity(0.25))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(theme.hairline, lineWidth: 2)
                            )
                    }

                    Toggle(isOn: $useHTTPS) {
                        Text("HTTPS")
                            .font(theme.display(15, weight: .semibold))
                            .foregroundColor(theme.dim)
                    }
                    .tint(theme.accent)
                    .fixedSize()
                    .padding(.bottom, 16)
                }
                .padding(.bottom, 8)
            }

            if let errorText {
                Text(errorText)
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(Palette.alert)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
            }

            Button(action: connectManually) {
                Text("Connect")
                    .font(theme.display(20, weight: .semibold))
                    .foregroundColor(Color(hex: 0x1A1207))
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(theme.accent)
                    )
            }
            .buttonStyle(CardPressStyle(enabled: canConnect))
            .disabled(!canConnect)
            .opacity(canConnect ? 1 : 0.4)
            .padding(.top, 14)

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
            .font(theme.display(14, weight: .semibold))
            .foregroundColor(theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 2)
            .padding(.bottom, 7)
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
                .scaleEffect(1.8)
                .frame(width: 56, height: 56)
                .padding(.bottom, 22)

            Text("Connecting…")
                .font(theme.display(26, weight: .semibold))
                .foregroundColor(theme.text)
                .padding(.bottom, 8)

            Text("Reaching \(host)")
                .font(theme.body(16, weight: .bold))
                .foregroundColor(theme.dim)

            // A wrong address shouldn't pin you on this spinner for the
            // full timeout — abandon the attempt and go fix the address.
            ghostButton(theme.copy.cancel) { cancelConnect() }
                .accessibilityIdentifier("setup-cancel-connect")
        }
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
        reduceMotion ? nil : .easeInOut(duration: 0.35)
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
                .font(theme.display(16, weight: .semibold))
                .foregroundColor(theme.accent)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .padding(.top, 8)
    }
}

// MARK: - Radar rings (scan animation)

private struct RadarRings: View {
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
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accent, theme.accent2],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "tv")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 48, height: 48)
        }
        .frame(width: 120, height: 120)
        .onAppear { if animate { pinging = true } }
    }
}

// MARK: - Preview

struct ServerSetupScreen_Previews: PreviewProvider {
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
        return ServerSetupScreen()
            .environmentObject(store)
            .environment(\.theme, .playful)
            .previewInterfaceOrientation(.landscapeLeft)
            .previewDevice("iPad Pro (11-inch) (4th generation)")
    }
}
