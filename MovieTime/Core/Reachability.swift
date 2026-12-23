import Foundation
import Network
import Combine

// MARK: - Connection probing

/// Checks whether a Jellyfin base URL answers `GET {url}/System/Info/Public`
/// within a short timeout. Used to verify discovered/typed servers and to
/// drive multi-address failover (see `ConnectionResolver`).
///
/// For a plain-http `.local` name it also does the LAN's failover itself.
/// A dual-stack Mac advertises IPv6 addresses over mDNS that Jellyfin never
/// listens on, and every new connection to the NAME then pays Happy
/// Eyeballs: measured against my server with Apple's own `nscurl`, a
/// cold connection to `media-server.local:8096` cost 0.76–1.07 s against
/// 0.03 s for `192.168.1.50:8096` — and the API client, the image loader
/// and the player each open their own pool of those connections. So
/// `reachableEndpoint` resolves the name, races the family that answered
/// last time (IPv4 until something else has) ahead of the rest, and hands
/// back the literal that won for the session's base URL.
public final class ConnectionProber: ConnectionProbing {
    public enum AddressFamily: String {
        case v4, v6
    }

    /// Head start the preferred family gets before the other family's
    /// literals are tried — the same idea as Happy Eyeballs' attempt delay,
    /// but pointed at the family that last worked instead of at IPv6.
    public static let familyHeadStart: TimeInterval = 0.15
    private static let preferredFamilyKeyPrefix = "ConnectionProber.preferredFamily."

    public typealias Probe = @Sendable (URL, TimeInterval) async -> Bool
    public typealias Resolver = @Sendable (String) async -> [String]

    private let defaults: UserDefaults
    private let probeOverride: Probe?
    private let resolver: Resolver
    private let headStart: TimeInterval

    public convenience init() {
        self.init(defaults: .standard, resolver: Self.systemResolve, probe: nil)
    }

    /// Test seam: a fake resolver/probe and a scratch `UserDefaults` so the
    /// race and the remembered family are deterministic.
    public init(
        defaults: UserDefaults,
        resolver: @escaping Resolver,
        probe: Probe?,
        headStart: TimeInterval = ConnectionProber.familyHeadStart
    ) {
        self.defaults = defaults
        self.resolver = resolver
        self.probeOverride = probe
        self.headStart = headStart
    }

    public func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool {
        if let probeOverride { return await probeOverride(url, timeout) }
        return await Self.probe(url, timeout: timeout)
    }

    public func reachableEndpoint(for url: URL, timeout: TimeInterval) async -> URL? {
        guard Self.pinsLiteral(url), let host = url.host else {
            return await isReachable(url, timeout: timeout) ? url : nil
        }
        let preferred = Self.preferredFamily(for: host, defaults: defaults)
        let winner = await race(url, host: host, preferred: preferred, timeout: timeout)
        if let winner, let family = Self.family(ofLiteralHost: winner.host) {
            Self.remember(family, for: host, defaults: defaults)
        }
        return winner
    }

    // MARK: Pure planning

    /// Only mDNS names over plain http get pinned: that is where the
    /// refused-IPv6 cost lives, and a `.local` name is one machine, so no
    /// reverse proxy is keying a vhost off the Host header. https keeps
    /// its name for SNI and certificate checks; an IP literal is already
    /// a literal.
    public static func pinsLiteral(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased(), host.hasSuffix(".local")
        else { return false }
        return family(ofLiteralHost: host) == nil
    }

    /// The family a remembered win belongs to, or `nil` for a name.
    public static func family(ofLiteralHost host: String?) -> AddressFamily? {
        guard let host else { return nil }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var v4 = in_addr()
        if inet_pton(AF_INET, bare, &v4) == 1 { return .v4 }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, bare, &v6) == 1 { return .v6 }
        return nil
    }

    /// The probe order for `url` given what its name resolved to. Wave 1 is
    /// the preferred family's literals (IPv4 when nothing is remembered,
    /// since IPv6 was the side that got refused in my logs); wave 2 is the other
    /// family. Link-local IPv6 is dropped: a `fe80::` literal needs a
    /// scope id that URLs cannot carry reliably. Port, path and query
    /// survive; only the host changes.
    public static func probeWaves(
        for url: URL,
        literals: [String],
        preferred: AddressFamily?
    ) -> [[URL]] {
        let lead = preferred ?? .v4
        var byFamily: [AddressFamily: [URL]] = [.v4: [], .v6: []]
        for literal in literals {
            guard let family = family(ofLiteralHost: literal), !isLinkLocal(literal),
                  let pinned = replacingHost(of: url, with: literal, family: family)
            else { continue }
            if byFamily[family]?.contains(pinned) == false {
                byFamily[family]?.append(pinned)
            }
        }
        let trail: AddressFamily = lead == .v4 ? .v6 : .v4
        return [byFamily[lead] ?? [], byFamily[trail] ?? []].filter { !$0.isEmpty }
    }

    public static func preferredFamily(for host: String, defaults: UserDefaults = .standard) -> AddressFamily? {
        defaults.string(forKey: preferredFamilyKeyPrefix + host.lowercased()).flatMap(AddressFamily.init(rawValue:))
    }

    static func remember(_ family: AddressFamily, for host: String, defaults: UserDefaults) {
        defaults.set(family.rawValue, forKey: preferredFamilyKeyPrefix + host.lowercased())
    }

    private static func isLinkLocal(_ literal: String) -> Bool {
        let lower = literal.lowercased()
        return lower.hasPrefix("fe8") || lower.hasPrefix("fe9")
            || lower.hasPrefix("fea") || lower.hasPrefix("feb")
    }

    private static func replacingHost(of url: URL, with literal: String, family: AddressFamily) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // Foundation brackets an IPv6 literal itself once it is told the
        // host is already encoded; the plain setter percent-encodes the
        // colons and the URL stops being an address.
        if family == .v6 {
            components.percentEncodedHost = "[" + literal + "]"
        } else {
            components.host = literal
        }
        return components.url
    }

    // MARK: The race

    /// The name itself is probed from the start as the safety net (that is
    /// the old behaviour, and it still wins wherever the literal cannot —
    /// resolution failed, or the name really does need Happy Eyeballs).
    /// Literals join as soon as the name resolves: the preferred family
    /// first, the other family after `headStart` or once every preferred
    /// probe has failed. First answer wins; the rest are cancelled.
    private func race(
        _ url: URL,
        host: String,
        preferred: AddressFamily?,
        timeout: TimeInterval
    ) async -> URL? {
        let probe: Probe = probeOverride ?? { await Self.probe($0, timeout: $1) }
        let resolver = self.resolver
        let headStart = self.headStart

        enum Event {
            case answered(URL?)
            case resolved([String])
            case headStartOver
        }

        return await withTaskGroup(of: Event.self) { group in
            group.addTask { .answered(await probe(url, timeout) ? url : nil) }
            group.addTask {
                .resolved(await Self.bounded(resolver, host: host, by: min(timeout, Self.resolveCap)))
            }

            var waves: [[URL]] = []
            var pendingLead = 0
            var trailStarted = false

            func start(_ wave: [URL]) {
                for candidate in wave {
                    group.addTask { .answered(await probe(candidate, timeout) ? candidate : nil) }
                }
            }

            for await event in group {
                switch event {
                case .answered(let winner?):
                    group.cancelAll()
                    return winner
                case .answered(nil):
                    if pendingLead > 0 {
                        pendingLead -= 1
                        if pendingLead == 0, !trailStarted, waves.count > 1 {
                            trailStarted = true
                            start(waves[1])
                        }
                    }
                case .resolved(let literals):
                    waves = Self.probeWaves(for: url, literals: literals, preferred: preferred)
                    guard let lead = waves.first else { continue }
                    pendingLead = lead.count
                    start(lead)
                    if waves.count > 1 {
                        group.addTask {
                            try? await Task.sleep(nanoseconds: UInt64(headStart * 1_000_000_000))
                            return .headStartOver
                        }
                    }
                case .headStartOver:
                    if !trailStarted, waves.count > 1 {
                        trailStarted = true
                        start(waves[1])
                    }
                }
            }
            return nil
        }
    }

    /// A lookup that never comes back (this simulator's mDNS) must not
    /// hold the race open past the name probe's own timeout.
    private static let resolveCap: TimeInterval = 1.0

    private static func bounded(_ resolver: @escaping Resolver, host: String, by cap: TimeInterval) async -> [String] {
        await withTaskGroup(of: [String]?.self) { group in
            group.addTask { await resolver(host) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(cap * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    // MARK: System pieces

    private static func probe(_ url: URL, timeout: TimeInterval) async -> Bool {
        let probeURL = url.appendingPathComponent("System/Info/Public")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: probeURL)
        request.timeoutInterval = timeout
        request.httpMethod = "GET"

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return false
            }
            // Lightweight validation: a decodable PublicSystemInfo, or at
            // minimum a JSON object (older servers vary in optional fields).
            if (try? JSONDecoder().decode(PublicSystemInfo.self, from: data)) != nil {
                return true
            }
            let object = try? JSONSerialization.jsonObject(with: data)
            return object is [String: Any]
        } catch {
            return false
        }
    }

    /// `getaddrinfo` on a background queue, in resolver order. Cancelling
    /// the awaiting task answers `[]` at once — the lookup itself keeps
    /// running to its own end and its late result is dropped.
    public static func systemResolve(_ host: String) async -> [String] {
        let once = ResumeOnce()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.arm(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    once.resume(with: addressLiterals(for: host))
                }
            }
        } onCancel: {
            once.resume(with: [])
        }
    }

    private static func addressLiterals(for host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let head = list else { return [] }
        defer { freeaddrinfo(head) }
        var literals: [String] = []
        var node: UnsafeMutablePointer<addrinfo>? = head
        while let current = node {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen,
                           &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                // A scoped link-local comes back as "fe80::1%en0"; the scope
                // is dropped with the rest of link-local in `probeWaves`.
                literals.append(String(cString: buffer))
            }
            node = current.pointee.ai_next
        }
        return literals
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<[String], Never>?

        func arm(_ continuation: CheckedContinuation<[String], Never>) {
            lock.lock(); defer { lock.unlock() }
            self.continuation = continuation
        }

        func resume(with literals: [String]) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: literals)
        }
    }
}

// MARK: - Network monitor

/// Observable wrapper around `NWPathMonitor`. `isOnline` flips on the main
/// queue so SwiftUI views (the online/offline pill, offline banner) can bind
/// to it directly. Drives "offline mode" together with per-server probing.
public final class NetworkMonitor: ObservableObject {
    @Published public private(set) var isOnline: Bool = true

    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "movietime.network-monitor")

    public init() {}

    deinit {
        monitor?.cancel()
    }

    public func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async {
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        monitor.start(queue: queue)
        self.monitor = monitor
    }

    public func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
