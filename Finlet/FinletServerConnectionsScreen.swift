import SwiftUI

// MARK: - FinletServerConnectionsScreen
// Settings > Server. One server, several ways in (LAN, Tailscale, a reverse
// proxy). This screen answers the three questions a parent comes here with,
// in the order they ask them:
//
//   1. Am I connected, and through what?          → the status section
//   2. It isn't working — can I make it try?      → Check Again
//   3. Which address does Finlet use, and can I   → the connection rows, each
//      change that?                                 with ITS OWN actions
//
// It used to be a list inside Settings > About whose tap meant "prefer this
// one" and whose only way to remove was a swipe nothing hinted at. A check
// mark meant "preferred" while the caption said "In use", and the two differ
// whenever the preferred address is down. Both facts get their own words
// now, and the verbs are a visible menu on each row.
//
// GATED ON IDENTITY, as the 16 app gates it: add, prefer and remove need
// `settingsAccessGranted`. The state and Check Again read for anyone who is
// allowed on the screen — a retry is read-only and never a parental matter.

struct FinletServerConnectionsScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var addingConnection = false
    @State private var newConnectionLabel = ""
    @State private var newConnectionAddress = ""

    var body: some View {
        Group {
            if store.settingsAccessGranted {
                content
            } else {
                // A pushed screen outlives the check that allowed the push;
                // same re-check the settings sub-screens make.
                FinletSettingsGate()
            }
        }
        .navigationTitle("Server")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.keepGateAlive() }
        // Rows read "Unknown" until something probes. Probe on arrival so
        // the list is true when it is first looked at.
        .task { await store.resolveConnection() }
        .refreshable { await store.recheckConnection() }
    }

    private var content: some View {
        Form {
            if let server = store.activeServer {
                statusSection(server)
                connectionsSection(server)
            }
        }
    }

    // MARK: Status

    @ViewBuilder private func statusSection(_ server: ServerRecord) -> some View {
        let status = store.finletConnectionStatus
        Section {
            LabeledContent("Server", value: server.name)
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    if status == .checking {
                        ProgressView()
                    }
                    Text(status.isOffline ? status.title(serverName: nil) : "Connected")
                        .foregroundStyle(status.isOffline ? Color.orange : Color.green)
                }
            }
            if let address = store.effectiveAddress {
                LabeledContent("Connected via", value: address.label)
            }
            // Offered in every offline state: the OS's "no network" can be
            // wrong (a VPN, a captive network), and the cost of asking is
            // one short probe.
            if status.isOffline || store.isCheckingConnection {
                Button {
                    Task { await store.recheckConnection() }
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .disabled(store.isCheckingConnection)
                .accessibilityIdentifier("settings-check-connection")
            }
        } footer: {
            if status.isOffline {
                Text("Finlet keeps trying in the background and reconnects on its own. Pull down to check now.")
            }
        }
    }

    // MARK: Connections

    @ViewBuilder private func connectionsSection(_ server: ServerRecord) -> some View {
        Section {
            ForEach(server.addresses) { address in
                connectionRow(address, server: server)
                    .swipeActions {
                        if server.addresses.count > 1 {
                            Button("Remove", role: .destructive) {
                                Task { await store.removeConnection(addressID: address.id) }
                            }
                        }
                    }
            }

            if addingConnection {
                addConnectionForm
            } else {
                Button("Add a connection") { addingConnection = true }
                    .accessibilityIdentifier("settings-add-connection")
            }
        } header: {
            Text("Connections")
        } footer: {
            Text("Finlet tries the preferred connection first. If it doesn't answer, it falls back to the others, home network before away. Add a Tailscale address to keep watching when you're away.")
        }
    }

    private func connectionRow(_ address: ServerAddress, server: ServerRecord) -> some View {
        let preferred = server.activeAddressID == address.id
        let state = Self.rowState(
            inUse: store.effectiveAddress?.id == address.id,
            reachable: store.connectionStates[address.id],
            checking: store.isCheckingConnection
        )
        let stacks = FinletConnectionRowLayout.stacks(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        let layout: AnyLayout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(address.label)
                Text(address.url.absoluteString)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if preferred {
                    Text("Preferred")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                }
            }
            if !stacks { Spacer(minLength: 8) }
            HStack(spacing: 10) {
                Label(state.title, systemImage: state.symbol)
                    .labelStyle(.titleAndIcon)
                    .font(.footnote)
                    .foregroundStyle(state.color)
                rowMenu(address, server: server, preferred: preferred)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The verbs, visible: a menu per row instead of a bare tap and a swipe.
    private func rowMenu(_ address: ServerAddress, server: ServerRecord, preferred: Bool) -> some View {
        Menu {
            if !preferred {
                Button("Use This First", systemImage: "star") {
                    Task { await store.selectConnection(addressID: address.id) }
                }
            }
            if server.addresses.count > 1 {
                // The last address is the only way back to the server;
                // removing it would strand the app offline with no route
                // to setup.
                Button("Remove", systemImage: "trash", role: .destructive) {
                    Task { await store.removeConnection(addressID: address.id) }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("Options for \(address.label)")
        }
        .disabled(preferred && server.addresses.count <= 1)
    }

    /// Label is optional — `addConnection` names an unlabelled address
    /// "Local" or "Remote" from the URL, which is the right answer often
    /// enough that demanding a name would be friction for nothing.
    @ViewBuilder private var addConnectionForm: some View {
        TextField("Name (e.g. Tailscale)", text: $newConnectionLabel)
            .autocorrectionDisabled()
        TextField("Address (e.g. server.example.com:8096)", text: $newConnectionAddress)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("settings-new-connection-address")

        Button("Save connection") {
            guard let url = normalizedNewConnection else { return }
            let label = newConnectionLabel
            Task { await store.addConnection(label: label, url: url) }
            resetConnectionForm()
        }
        .disabled(normalizedNewConnection == nil)

        Button("Cancel", role: .cancel, action: resetConnectionForm)
    }

    private var normalizedNewConnection: URL? {
        ConnectionResolver.normalizeUserInput(newConnectionAddress)
    }

    private func resetConnectionForm() {
        addingConnection = false
        newConnectionLabel = ""
        newConnectionAddress = ""
    }

    // MARK: Row state (pure, tested)

    enum RowState: Equatable {
        case inUse, reachable, unreachable, checking, unknown

        var title: String {
            switch self {
            case .inUse: return "In use"
            case .reachable: return "Reachable"
            case .unreachable: return "No answer"
            case .checking: return "Checking…"
            case .unknown: return "Not checked"
            }
        }

        var symbol: String {
            switch self {
            case .inUse: return "checkmark.circle.fill"
            case .reachable: return "checkmark.circle"
            case .unreachable: return "xmark.circle"
            case .checking: return "arrow.triangle.2.circlepath"
            case .unknown: return "circle.dashed"
            }
        }

        var color: Color {
            switch self {
            case .inUse: return .green
            case .reachable: return .secondary
            case .unreachable: return .orange
            case .checking, .unknown: return .secondary
            }
        }
    }

    /// `inUse` wins over a probe result; a running check shows over a stale
    /// answer rather than a row claiming something that may have changed.
    static func rowState(inUse: Bool, reachable: Bool?, checking: Bool) -> RowState {
        if checking { return inUse ? .inUse : .checking }
        if inUse { return .inUse }
        switch reachable {
        case .some(true): return .reachable
        case .some(false): return .unreachable
        case .none: return .unknown
        }
    }
}

// MARK: - Connection row at accessibility type sizes

enum FinletConnectionRowLayout {
    static func stacks(isAccessibilitySize: Bool) -> Bool {
        isAccessibilitySize
    }
}
