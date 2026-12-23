import SwiftUI

/// A completion may update setup only while it still owns the current attempt.
struct FinletTVServerConnectAttempt {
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

struct FinletTVServerDiscovery {
    private(set) var found: [DiscoveredServer] = []
    private(set) var scanning = true
    private(set) var generation = 0
    private var active = true

    mutating func begin() -> Int {
        active = true
        scanning = true
        return generation
    }

    mutating func refresh() {
        generation += 1
        scanning = true
    }

    mutating func cancel() {
        active = false
        scanning = false
    }

    mutating func finish(generation: Int, servers: [DiscoveredServer], isCancelled: Bool) {
        guard active, !isCancelled, generation == self.generation else { return }
        found = servers
        scanning = false
    }
}

struct FinletTVServerSetupScreen: View {
    @EnvironmentObject private var store: AppStore

    @State private var discovery = FinletTVServerDiscovery()
    @State private var address = ""
    @State private var portText = "8096"
    @State private var useHTTPS = false
    @State private var addressError: String?
    /// Held so Cancel can abandon an in-flight connect: a wrong address
    /// otherwise pins a parent on a spinner for the whole timeout.
    @State private var connectTask: Task<Void, Never>?
    @State private var connectAttempt = FinletTVServerConnectAttempt()

    var body: some View {
        NavigationStack {
            Form {
                if let connectingTo = connectAttempt.connectingTo {
                    Section {
                        HStack {
                            ProgressView()
                            Text("Connecting to \(connectingTo)")
                        }
                        Button("Stop trying", role: .cancel) {
                            Self.stopTrying(
                                connectTask: &connectTask,
                                connectAttempt: &connectAttempt
                            ) {
                                store.connectError = nil
                            }
                        }
                    }
                } else {
                    Section {
                        if discovery.scanning {
                            HStack {
                                ProgressView()
                                Text("Looking for Jellyfin")
                            }
                        } else if discovery.found.isEmpty {
                            Text("Nothing found. Enter an address below.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(discovery.found) { server in
                                Button(server.name) {
                                    connect(to: server.url, host: server.name)
                                }
                            }
                        }
                    } header: {
                        Text("On this network")
                    }

                    Section {
                        TextField("192.168.1.42", text: $address)
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            .onSubmit(connectManually)
                        TextField("Port", text: $portText)
                        Toggle("Use HTTPS", isOn: $useHTTPS)
                        Button("Connect", action: connectManually)
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    } header: {
                        Text("Server")
                    } footer: {
                        if let message = addressError ?? store.connectError {
                            Text(message).foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("Find your server")
            .toolbar {
                if !store.servers.isEmpty && connectAttempt.connectingTo == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            discovery.cancel()
                            store.showServerSetup = false
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Look again", systemImage: "arrow.clockwise") {
                        discovery.refresh()
                    }
                    .disabled(discovery.scanning || connectAttempt.connectingTo != nil)
                }
            }
        }
        .task(id: discovery.generation) { await scan() }
        .onDisappear { discovery.cancel() }
        // Back cascade: Menu returns to the saved server only when there
        // is one to return to. On first run the press is left unhandled so
        // it falls through to the system, like the profile picker's.
        .modifier(FinletTVConditionalExit(
            enabled: !store.servers.isEmpty && connectAttempt.connectingTo == nil
        ) {
            store.connectError = nil
            discovery.cancel()
            store.showServerSetup = false
        })
    }

    private func scan() async {
        let generation = discovery.begin()
        let servers = await store.discoverServers()
        discovery.finish(generation: generation, servers: servers, isCancelled: Task.isCancelled)
    }

    private func connectManually() {
        let port = Int(portText) ?? 8096
        guard let url = ConnectionResolver.normalizeUserInput(
            address,
            defaultPort: port,
            https: useHTTPS
        ) else {
            addressError = "That address doesn't look right."
            return
        }
        connect(to: url, host: url.host ?? address)
    }

    private func connect(to url: URL, host: String) {
        addressError = nil
        store.connectError = nil
        let generation = connectAttempt.begin(host: host)
        connectTask = Task {
            let ok = await store.connect(to: url)
            if connectAttempt.finish(generation: generation, succeeded: ok) {
                connectTask = nil
            }
        }
    }

    static func stopTrying(
        connectTask: inout Task<Void, Never>?,
        connectAttempt: inout FinletTVServerConnectAttempt,
        clearError: () -> Void
    ) {
        connectTask?.cancel()
        connectTask = nil
        connectAttempt.cancel()
        clearError()
    }
}
