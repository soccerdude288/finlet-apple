import Foundation

// MARK: - Multi-address failover
//
// A server is one Jellyfin instance reachable via several base URLs
// (LAN + Tailscale/remote). The resolver probes every saved address and
// picks the effective one: the preferred (active) address if it answers,
// else the first reachable LAN address, else the first reachable remote
// address. `nil` means nothing answered → the app enters offline mode.

public struct ConnectionResolver {
    public init() {}

    // MARK: Pure selection logic

    /// Picks the address to use given probe results.
    ///
    /// Order: `preferred` (if reachable and present in `addresses`) →
    /// first reachable `.lan` → first reachable `.remote` → `nil`.
    /// "First" follows the order of `addresses`.
    public static func choose(
        addresses: [ServerAddress],
        reachable: Set<UUID>,
        preferred: UUID?
    ) -> ServerAddress? {
        if let preferred,
           reachable.contains(preferred),
           let match = addresses.first(where: { $0.id == preferred }) {
            return match
        }
        if let lan = addresses.first(where: { $0.type == .lan && reachable.contains($0.id) }) {
            return lan
        }
        return addresses.first(where: { $0.type == .remote && reachable.contains($0.id) })
    }

    // MARK: Async wrapper

    /// Probes all of the server's addresses concurrently, then applies
    /// `choose` with the server's active address as the preference.
    public func resolve(
        server: ServerRecord,
        prober: ConnectionProbing,
        timeout: TimeInterval
    ) async -> ServerAddress? {
        guard !server.addresses.isEmpty else { return nil }

        let probes: [(id: UUID, url: URL)] = server.addresses.map { ($0.id, $0.url) }
        var reachable: Set<UUID> = []
        await withTaskGroup(of: (UUID, Bool).self) { group in
            for probe in probes {
                group.addTask {
                    (probe.id, await prober.isReachable(probe.url, timeout: timeout))
                }
            }
            for await (id, isUp) in group where isUp {
                reachable.insert(id)
            }
        }

        return Self.choose(
            addresses: server.addresses,
            reachable: reachable,
            preferred: server.activeAddressID
        )
    }

    // MARK: User input normalization

    /// Turns what a grown-up types into the Server-address field into a
    /// proper base URL.
    ///
    /// - Adds a scheme when missing (`https` flag decides http vs https).
    /// - Appends `defaultPort` (8096) only when the user supplied no
    ///   explicit port AND the effective scheme is plain http. An https URL
    ///   without a port is left alone (default 443 is usually intended).
    /// - Trims whitespace and trailing slashes; keeps any reverse-proxy
    ///   path (e.g. "https://example.com/jellyfin").
    /// - Returns `nil` for empty input, non-http(s) schemes, or anything
    ///   without a parseable host. Otherwise best-effort.
    public static func normalizeUserInput(
        _ raw: String,
        defaultPort: Int = 8096,
        https: Bool = false
    ) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Prepend a scheme so "host:8096" parses as host+port rather than
        // scheme "host". An explicit scheme in the input always wins.
        let withScheme = trimmed.contains("://")
            ? trimmed
            : (https ? "https://" : "http://") + trimmed

        guard
            var components = URLComponents(string: withScheme),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = components.host,
            !host.isEmpty
        else { return nil }

        components.scheme = scheme
        if components.port == nil, scheme == "http" {
            components.port = defaultPort
        }

        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path

        return components.url
    }
}
