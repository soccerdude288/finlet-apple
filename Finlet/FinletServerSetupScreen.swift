import SwiftUI
import Observation

/// Only the current connection attempt may change setup after it finishes.
struct FinletServerConnectAttempt {
    private var generation = 0
    private(set) var connectingTo: String?

    mutating func begin(host: String) -> Int {
        generation += 1
        connectingTo = host
        return generation
    }

    mutating func cancel() {
        generation += 1
        connectingTo = nil
    }

    @discardableResult
    mutating func finish(generation: Int, succeeded: Bool) -> Bool {
        guard generation == self.generation else { return false }
        if !succeeded { connectingTo = nil }
        return true
    }
}

/// Owns the task behind the setup screen's Stop trying button.
@Observable @MainActor
final class FinletServerConnectAction {
    private var attempt = FinletServerConnectAttempt()
    private(set) var connectTask: Task<Void, Never>?

    var connectingTo: String? { attempt.connectingTo }

    @discardableResult
    func begin(
        to url: URL,
        host: String,
        connect: @escaping @MainActor (URL) async -> Bool
    ) -> Task<Void, Never> {
        let generation = attempt.begin(host: host)
        let task = Task {
            guard !Task.isCancelled else { return }
            let succeeded = await connect(url)
            if attempt.finish(generation: generation, succeeded: succeeded) {
                connectTask = nil
            }
        }
        connectTask = task
        return task
    }

    func cancel(clearError: () -> Void) {
        connectTask?.cancel()
        connectTask = nil
        attempt.cancel()
        clearError()
    }
}

/// Only the newest discovery task may publish its servers or stop the spinner.
struct FinletServerDiscoveryScan {
    private var generation = -1
    private(set) var found: [DiscoveredServer] = []
    private(set) var scanning = true

    mutating func begin(generation: Int) {
        guard generation >= self.generation else { return }
        self.generation = generation
        scanning = true
    }

    mutating func finish(generation: Int, servers: [DiscoveredServer], cancelled: Bool) {
        guard !cancelled, generation == self.generation else { return }
        found = servers
        scanning = false
    }
}

// MARK: - FinletServerSetupScreen
// First run, and "change servers" afterwards. The 16 app spends 542 lines
// (ServerSetupScreen) + 590 (PhoneServerSetupScreen) on two idioms of a
// centered custom panel with a radar animation and hand-built fields. This is
// the same flow as one `Form`, which adapts to both idioms on its own.
//
// The decisions are all AppStore's and Core's, unchanged: `discoverServers()`
// broadcasts and collects, `ConnectionResolver.normalizeUserInput` turns
// whatever a parent types into a URL, `connect(to:)` probes it and publishes
// `connectError`. This screen picks none of that apart.
//
// NOTE ON DISCOVERY: two things have to hold for the list to fill. The UDP
// broadcast needs the multicast entitlement, which this target declares.
// Apple has to grant that entitlement to your team; a build signed without
// it finds nothing here. And iOS's local network
// privacy gate has to have been allowed for *this* bundle ID; the fork asks
// for it on the first scan, and a parent who declined leaves the list empty
// until Settings > Privacy & Security > Local Network turns Finlet back on.
// Either way the typed-address path below still works.

struct FinletServerSetupScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var discovery = FinletServerDiscoveryScan()
    /// Bumped to re-run the `.task` when a parent asks to look again.
    @State private var scanGeneration = 0

    @State private var address = ""
    @State private var portText = "8096"
    @State private var useHTTPS = false
    @State private var addressError: String?

    /// Holds the task so Stop trying can abandon a wrong address promptly.
    @State private var connectAction = FinletServerConnectAction()

    /// Setup can only be backed out of when there is somewhere to go back to.
    private var canCancel: Bool { !store.servers.isEmpty && connectAction.connectingTo == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Finlet")
                            .font(.largeTitle.weight(.bold))
                        Text("Connect to your Jellyfin server to start watching.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
                }

                // "Change servers": say what is configured now before asking
                // for something else. First run has no server and no section.
                if let current = store.activeServer {
                    currentServerSection(current)
                }

                if let connectingTo = connectAction.connectingTo {
                    Section {
                        // Progress beside the host at default sizes; stacked
                        // once a long host name shares the row with AX type.
                        statusLine(
                            text: "Connecting to \(connectingTo)…",
                            stacks: FinletServerSetupStatus.stacks(
                                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                            )
                        )
                        Button("Stop trying", role: .cancel) {
                            connectAction.cancel { store.connectError = nil }
                        }
                    }
                } else {
                    discoveredSection
                    manualSection
                }
            }
            .navigationTitle("Find your server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { store.showServerSetup = false }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Look again", systemImage: "arrow.clockwise") {
                        discovery.begin(generation: scanGeneration + 1)
                        scanGeneration += 1
                    }
                    .disabled(discovery.scanning || connectAction.connectingTo != nil)
                }
            }
        }
        .task(id: scanGeneration) { await scan() }
    }

    // MARK: Current server

    @ViewBuilder private func currentServerSection(_ server: ServerRecord) -> some View {
        let status = store.finletConnectionStatus
        Section {
            LabeledContent("Server", value: server.name)
            ForEach(server.addresses) { address in
                let inUse = store.effectiveAddress?.id == address.id
                LabeledContent {
                    if inUse {
                        Label("In use", systemImage: "checkmark.circle.fill")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.green)
                            .font(.footnote)
                    }
                } label: {
                    Text(address.label)
                    Text(Self.hostLabel(for: address.url))
                }
            }
            LabeledContent("Status") {
                if status == .checking {
                    ProgressView()
                } else {
                    Text(status.isOffline ? status.title(serverName: nil) : "Connected")
                        .foregroundStyle(status.isOffline ? .secondary : .primary)
                }
            }
            if status.canRetry {
                Button("Check Again", systemImage: "arrow.clockwise") {
                    Task { await store.recheckConnection() }
                }
                .disabled(store.isCheckingConnection)
            }
        } header: {
            Text("Connected now")
        } footer: {
            Text("The same server at a new address adds that address. A different server signs you out of this one.")
        }
        .accessibilityIdentifier("setup-current-server")
    }

    /// The discovered row that IS the server already configured: same
    /// Jellyfin id, or an address that shares the host.
    static func isCurrent(_ found: DiscoveredServer, in current: ServerRecord?) -> Bool {
        guard let current else { return false }
        if found.id == current.id { return true }
        return current.addresses.contains {
            $0.url.host?.lowercased() == found.url.host?.lowercased() && found.url.host != nil
        }
    }

    // MARK: Discovered

    @ViewBuilder private var discoveredSection: some View {
        Section {
            if discovery.scanning {
                statusLine(
                    text: "Looking for your Jellyfin server…",
                    stacks: FinletServerSetupStatus.stacks(
                        isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                    ),
                    secondary: true
                )
            } else if discovery.found.isEmpty {
                Text("Nothing found on this network. Type the address below.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                ForEach(discovery.found) { server in
                    Button {
                        connect(to: server.url, host: server.name)
                    } label: {
                        LabeledContent {
                            if Self.isCurrent(server, in: store.activeServer) {
                                Text("Current")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                        } label: {
                            Text(server.name)
                            Text(Self.hostLabel(for: server.url))
                        }
                    }
                }
            }
        } header: {
            Text("On this network")
        }
    }

    // MARK: Manual entry

    @ViewBuilder private var manualSection: some View {
        Section {
            TextField("192.168.1.42", text: $address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(connectManually)
            TextField("Port", text: $portText)
                .keyboardType(.numberPad)
            Toggle("Use HTTPS", isOn: $useHTTPS)
            Button("Connect", action: connectManually)
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("Enter an address")
        } footer: {
            // The store's message wins when it has one: it knows whether the
            // address was unreachable, refused, or not a Jellyfin server.
            if let message = addressError ?? store.connectError {
                Text(message).foregroundStyle(.red)
            }
        }
    }

    // MARK: Actions

    private func scan() async {
        let generation = scanGeneration
        discovery.begin(generation: generation)
        let servers = await store.discoverServers()
        discovery.finish(generation: generation, servers: servers, cancelled: Task.isCancelled)
    }

    private func connectManually() {
        let port = Int(portText) ?? 8096
        guard let url = ConnectionResolver.normalizeUserInput(
            address,
            defaultPort: port,
            https: useHTTPS
        ) else {
            addressError = "That address doesn't look right. Try something like 192.168.1.42."
            return
        }
        connect(to: url, host: url.host ?? address)
    }

    private func connect(to url: URL, host: String) {
        addressError = nil
        store.connectError = nil
        // On success the store moves everyone along (setup closes, the
        // picker opens); on failure its error appears on the editable form.
        connectAction.begin(to: url, host: host) { url in
            await store.connect(to: url)
        }
    }

    /// Spinner + status copy: beside each other at default sizes, stacked
    /// once the host name outgrows a single phone line at accessibility
    /// type sizes.
    @ViewBuilder private func statusLine(
        text: String,
        stacks: Bool,
        secondary: Bool = false
    ) -> some View {
        let layout: AnyLayout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            ProgressView()
            if secondary {
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "192.168.1.42:8096" — the part a parent recognizes, without the scheme
    /// noise. Pure, so the formatting is testable without a server.
    static func hostLabel(for url: URL) -> String {
        let host = url.host ?? url.absoluteString
        guard let port = url.port else { return host }
        return "\(host):\(port)"
    }
}

// MARK: - Status line at accessibility type sizes

enum FinletServerSetupStatus {
    static func stacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }
}
