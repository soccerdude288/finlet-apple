import Foundation

// MARK: - Jellyfin LAN discovery
//
// Jellyfin servers answer a UDP datagram "who is JellyfinServer?" sent to
// port 7359 with a JSON payload `{ Address, Id, Name, EndpointAddress }`,
// where `Address` is the server's full base URL (e.g. "http://192.168.1.42:8096").
//
// WHY A BSD SOCKET AND NOT NWConnection: the reply does not come
// back from the address the probe was sent to. The probe goes to the broadcast
// address; the server answers from its own unicast address. An `NWConnection`
// is a *connected* UDP socket, so the kernel drops every datagram whose source
// isn't the connected peer — 255.255.255.255 never sends anything, so nothing
// is ever delivered. Verified on the LAN: the NWConnection send succeeds and
// the server demonstrably replies, and the connection receives zero messages
// while an unconnected socket on the same machine receives them all. That is
// why discovery had never worked on any target, entitlement or not.
//
// Notes for device builds: broadcasting from a physical device requires the
// `com.apple.developer.networking.multicast` entitlement, and iOS's local
// network privacy gate (`NSLocalNetworkUsageDescription` plus the user
// allowing the prompt) applies to BSD sockets exactly as it does to Network
// framework. Either one missing means no replies, which this type treats as
// "nothing found" — manual address entry is the fallback path. Because the
// first datagram can be swallowed while that prompt is still on screen, the
// probe is retransmitted across the window.

public final class ServerDiscovery: ServerDiscovering {
    public init() {}

    /// Broadcasts the discovery probe and collects replies until `timeout`
    /// elapses. Never throws — any failure (no permission, no network,
    /// malformed replies) yields whatever was found so far, or `[]`.
    public func discover(timeout: TimeInterval) async -> [DiscoveredServer] {
        let session = DiscoverySession()
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    session.start(timeout: timeout, continuation: continuation)
                }
            },
            onCancel: {
                session.cancel()
            }
        )
    }
}

// MARK: - Reply parsing

/// The wire format, split out from the socket so it can be tested without one.
enum DiscoveryReplyParser {
    /// A server, or nil when the payload isn't a usable Jellyfin reply.
    /// Falls back to the address string for the id and the host for the name,
    /// since only `Address` is truly required to connect.
    static func server(from data: Data) -> DiscoveredServer? {
        guard
            let reply = try? JSONDecoder().decode(DiscoveryReply.self, from: data),
            let addressString = reply.address,
            let url = URL(string: addressString),
            let host = url.host, !host.isEmpty
        else { return nil }

        return DiscoveredServer(
            id: reply.id ?? addressString,
            name: reply.name ?? host,
            url: url
        )
    }

    private struct DiscoveryReply: Decodable {
        var address: String?
        var id: String?
        var name: String?
        var endpointAddress: String?

        enum CodingKeys: String, CodingKey {
            case address = "Address"
            case id = "Id"
            case name = "Name"
            case endpointAddress = "EndpointAddress"
        }
    }
}

// MARK: - One round

/// One discovery round: owns the UDP socket, accumulates deduped replies, and
/// resumes its continuation exactly once (on timeout, failure, or
/// cancellation). Everything below runs on `queue`.
private final class DiscoverySession {
    private static let probeMessage = "who is JellyfinServer?"
    private static let discoveryPort: UInt16 = 7359
    /// Fractions of the window at which the probe is (re)sent. UDP loss —
    /// or a local-network prompt eating the first datagram — is otherwise
    /// indistinguishable from "no server here".
    private static let probeSchedule: [Double] = [0, 0.25, 0.6]

    private let queue = DispatchQueue(label: "movietime.server-discovery")
    private var readSource: DispatchSourceRead?
    private var continuation: CheckedContinuation<[DiscoveredServer], Never>?
    private var cancelled = false
    /// Replies deduped by server Id, in arrival order.
    private var foundByID: [String: DiscoveredServer] = [:]
    private var arrivalOrder: [String] = []

    func start(timeout: TimeInterval, continuation: CheckedContinuation<[DiscoveredServer], Never>) {
        queue.async {
            self.continuation = continuation
            if self.cancelled {
                self.finish()
                return
            }

            guard let fd = Self.makeBroadcastSocket() else {
                self.finish()
                return
            }

            // The source owns the descriptor from here on: its cancel handler
            // is the one and only close, which keeps the timeout and an
            // outside cancel() from racing to close the same fd.
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
            source.setEventHandler { [weak self] in self?.drain(fd) }
            source.setCancelHandler { close(fd) }
            self.readSource = source
            source.resume()

            let window = max(0.1, timeout)
            let targets = Self.broadcastTargets()
            for fraction in Self.probeSchedule where fraction * window < window {
                self.queue.asyncAfter(deadline: .now() + fraction * window) { [weak self] in
                    guard let self, self.continuation != nil else { return }
                    Self.sendProbe(on: fd, to: targets)
                }
            }

            self.queue.asyncAfter(deadline: .now() + window) { [weak self] in
                self?.finish()
            }
        }
    }

    /// Safe to call from any thread / multiple times.
    func cancel() {
        queue.async {
            self.cancelled = true
            self.finish()
        }
    }

    // MARK: Socket

    /// A non-blocking, unconnected UDP socket cleared for broadcast. Nil when
    /// the socket can't be created or configured at all.
    private static func makeBroadcastSocket() -> Int32? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }

        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))

        // Non-blocking: the read source tells us when there's something, and
        // `drain` reads until the kernel says it would block.
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// The limited-broadcast address, plus every interface's own directed
    /// broadcast address. Limited broadcast only leaves the default-route
    /// interface, so a device on Wi-Fi behind a VPN — or sharing a hotspot —
    /// needs the directed ones to reach the network the server is actually on.
    private static func broadcastTargets() -> [in_addr] {
        var targets = [in_addr(s_addr: INADDR_BROADCAST)]
        var seen: Set<UInt32> = [INADDR_BROADCAST]

        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return targets }
        defer { freeifaddrs(head) }

        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(interface.pointee.ifa_flags)
            guard
                flags & IFF_UP != 0,
                flags & IFF_BROADCAST != 0,
                flags & IFF_LOOPBACK == 0,
                // For a broadcast interface this union member holds the
                // broadcast address (C spells it `ifa_broadaddr`).
                let broadcast = interface.pointee.ifa_dstaddr,
                broadcast.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }

            let address = broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr
            }
            if seen.insert(address.s_addr).inserted {
                targets.append(address)
            }
        }
        return targets
    }

    private static func sendProbe(on fd: Int32, to targets: [in_addr]) {
        let payload = Data(probeMessage.utf8)
        for target in targets {
            var destination = sockaddr_in()
            destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            destination.sin_family = sa_family_t(AF_INET)
            destination.sin_port = discoveryPort.bigEndian
            destination.sin_addr = target

            // A send that fails (no route on this interface, permission not
            // granted) is not fatal: another target may still answer.
            _ = withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    payload.withUnsafeBytes { buffer in
                        sendto(
                            fd,
                            buffer.baseAddress,
                            buffer.count,
                            0,
                            address,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
        }
    }

    /// Reads every datagram the socket has queued, then returns to the source.
    private func drain(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while continuation != nil {
            var sender = sockaddr_storage()
            var senderSize = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &sender) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    recvfrom(fd, &buffer, buffer.count, 0, address, &senderSize)
                }
            }
            guard count > 0 else { return }
            handleReply(Data(buffer[0..<count]))
        }
    }

    private func handleReply(_ data: Data) {
        guard let server = DiscoveryReplyParser.server(from: data) else { return }
        guard foundByID[server.id] == nil else { return }
        foundByID[server.id] = server
        arrivalOrder.append(server.id)
    }

    /// Idempotent: resumes the continuation at most once and tears down.
    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        readSource?.cancel()   // closes the descriptor
        readSource = nil
        continuation.resume(returning: arrivalOrder.compactMap { foundByID[$0] })
    }
}
