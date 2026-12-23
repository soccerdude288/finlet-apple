import XCTest
@testable import MovieTime

final class ConnectionResolverTests: XCTestCase {
    // MARK: - Helpers

    private func address(_ label: String, _ url: String, _ type: AddressType) -> ServerAddress {
        ServerAddress(label: label, url: URL(string: url)!, type: type)
    }

    /// Reachability decided purely by URL host — no network involved.
    private struct StubProber: ConnectionProbing {
        let reachableHosts: Set<String>

        func isReachable(_ url: URL, timeout: TimeInterval) async -> Bool {
            reachableHosts.contains(url.host ?? "")
        }
    }

    // MARK: - choose: preference & fallback order

    func testChoosePicksPreferredWhenReachable() {
        let lan = address("Home Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let chosen = ConnectionResolver.choose(
            addresses: [lan, remote],
            reachable: [lan.id, remote.id],
            preferred: remote.id
        )
        // Preference beats the LAN-first rule when the preferred address answers.
        XCTAssertEqual(chosen?.id, remote.id)
    }

    func testChooseFallsBackToFirstReachableLanWhenPreferredUnreachable() {
        let lanA = address("Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let chosen = ConnectionResolver.choose(
            addresses: [lanA, remote],
            reachable: [lanA.id],
            preferred: remote.id
        )
        XCTAssertEqual(chosen?.id, lanA.id)
    }

    func testChooseFallsBackToRemoteWhenAllLanAddressesDead() {
        let lan = address("Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let chosen = ConnectionResolver.choose(
            addresses: [lan, remote],
            reachable: [remote.id],
            preferred: lan.id
        )
        XCTAssertEqual(chosen?.id, remote.id)
    }

    func testChooseReturnsNilWhenNothingReachable() {
        let lan = address("Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let chosen = ConnectionResolver.choose(
            addresses: [lan, remote],
            reachable: [],
            preferred: lan.id
        )
        XCTAssertNil(chosen, "no reachable address means offline mode")
    }

    func testChoosePicksFirstReachableLanInListOrderWhenSeveralAnswer() {
        let lanA = address("Wi-Fi 5GHz", "http://192.168.1.42:8096", .lan)
        let lanB = address("Wi-Fi 2.4GHz", "http://192.168.1.43:8096", .lan)
        let lanC = address("Ethernet", "http://192.168.1.44:8096", .lan)
        let chosen = ConnectionResolver.choose(
            addresses: [lanA, lanB, lanC],
            reachable: [lanB.id, lanC.id],
            preferred: nil
        )
        XCTAssertEqual(chosen?.id, lanB.id, "lanA is dead, so the first *reachable* LAN wins")
    }

    func testChooseWithNilPreferredUsesLanFirstOrder() {
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let lan = address("Wi-Fi", "http://192.168.1.42:8096", .lan)
        // Remote listed first, but LAN still wins when no preference is set.
        let chosen = ConnectionResolver.choose(
            addresses: [remote, lan],
            reachable: [remote.id, lan.id],
            preferred: nil
        )
        XCTAssertEqual(chosen?.id, lan.id)
    }

    func testChooseIgnoresPreferredIDThatIsNotInTheAddressList() {
        let lan = address("Wi-Fi", "http://192.168.1.42:8096", .lan)
        let stale = UUID()
        let chosen = ConnectionResolver.choose(
            addresses: [lan],
            reachable: [lan.id, stale],
            preferred: stale
        )
        XCTAssertEqual(chosen?.id, lan.id, "a stale activeAddressID falls through to normal order")
    }

    func testChooseWithEmptyAddressListReturnsNil() {
        XCTAssertNil(ConnectionResolver.choose(addresses: [], reachable: [], preferred: UUID()))
    }

    // MARK: - normalizeUserInput: scheme & port rules

    func testNormalizeBareIPGetsHTTPSchemeAndDefaultPort() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("192.168.1.42")?.absoluteString,
            "http://192.168.1.42:8096"
        )
    }

    func testNormalizeBareHostnameGetsHTTPSchemeAndDefaultPort() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("jellyfin.local")?.absoluteString,
            "http://jellyfin.local:8096"
        )
    }

    func testNormalizeHostWithExplicitPortKeepsThatPort() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("jellyfin.local:9000")?.absoluteString,
            "http://jellyfin.local:9000"
        )
    }

    func testNormalizeFullHTTPURLWithPortIsUnchanged() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("http://192.168.1.42:8096")?.absoluteString,
            "http://192.168.1.42:8096"
        )
    }

    func testNormalizeHTTPURLWithoutPortGetsDefaultPort() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("http://jellyfin.local")?.absoluteString,
            "http://jellyfin.local:8096"
        )
    }

    func testNormalizeHTTPSFlagProducesHTTPSWithoutAppendingDefaultPort() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("jellyfin.example.com", https: true)?.absoluteString,
            "https://jellyfin.example.com"
        )
    }

    func testNormalizeExplicitHTTPSURLWithoutPortIsLeftAlone() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("https://jellyfin.example.com")?.absoluteString,
            "https://jellyfin.example.com"
        )
    }

    func testNormalizeHTTPSWithExplicitPortKeepsThatPort() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("https://jellyfin.example.com:8920")?.absoluteString,
            "https://jellyfin.example.com:8920"
        )
    }

    func testNormalizeHTTPSFlagDoesNotOverrideExplicitHTTPScheme() {
        // Documented behavior: a typed scheme always wins over the toggle.
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("http://jellyfin.local", https: true)?.absoluteString,
            "http://jellyfin.local:8096"
        )
    }

    func testNormalizeCustomDefaultPortIsHonored() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("jellyfin.local", defaultPort: 8097)?.absoluteString,
            "http://jellyfin.local:8097"
        )
    }

    // MARK: - normalizeUserInput: trimming

    func testNormalizeTrimsSurroundingWhitespace() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("  jellyfin.local \n")?.absoluteString,
            "http://jellyfin.local:8096"
        )
    }

    func testNormalizeStripsTrailingSlashes() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("http://192.168.1.42:8096/")?.absoluteString,
            "http://192.168.1.42:8096"
        )
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("jellyfin.local///")?.absoluteString,
            "http://jellyfin.local:8096"
        )
    }

    func testNormalizeKeepsReverseProxyPathButTrimsItsTrailingSlash() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("https://example.com/jellyfin/")?.absoluteString,
            "https://example.com/jellyfin"
        )
    }

    func testNormalizeUppercaseSchemeIsLowercased() {
        XCTAssertEqual(
            ConnectionResolver.normalizeUserInput("HTTP://jellyfin.local")?.absoluteString,
            "http://jellyfin.local:8096"
        )
    }

    // MARK: - normalizeUserInput: rejected garbage (documented behavior: nil)

    func testNormalizeEmptyStringReturnsNil() {
        XCTAssertNil(ConnectionResolver.normalizeUserInput(""))
    }

    func testNormalizeWhitespaceOnlyReturnsNil() {
        XCTAssertNil(ConnectionResolver.normalizeUserInput("   \n\t "))
    }

    func testNormalizeSchemeWithNoHostReturnsNil() {
        XCTAssertNil(ConnectionResolver.normalizeUserInput("http://"))
    }

    func testNormalizeNonHTTPSchemeReturnsNil() {
        XCTAssertNil(ConnectionResolver.normalizeUserInput("ftp://jellyfin.local"))
    }

    func testNormalizeUnparseableSchemeSeparatorGarbageReturnsNil() {
        XCTAssertNil(ConnectionResolver.normalizeUserInput("://nope"))
    }

    // MARK: - resolve (async, stub prober, no network)

    func testResolveFailsOverToRemoteWhenPreferredLanIsDead() async {
        let lan = address("Home Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let server = ServerRecord(
            id: "srv-1",
            name: "Living Room Server",
            addresses: [lan, remote],
            activeAddressID: lan.id
        )
        let prober = StubProber(reachableHosts: ["server.example.com"])

        let chosen = await ConnectionResolver().resolve(server: server, prober: prober, timeout: 1)

        XCTAssertEqual(chosen?.id, remote.id)
        XCTAssertEqual(chosen?.type, .remote)
    }

    func testResolveKeepsPreferredAddressWhenItAnswers() async {
        let lan = address("Home Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let server = ServerRecord(
            id: "srv-1",
            name: "Living Room Server",
            addresses: [lan, remote],
            activeAddressID: remote.id
        )
        let prober = StubProber(reachableHosts: ["192.168.1.42", "server.example.com"])

        let chosen = await ConnectionResolver().resolve(server: server, prober: prober, timeout: 1)

        XCTAssertEqual(chosen?.id, remote.id, "the active address sticks while it is reachable")
    }

    func testResolveReturnsNilWhenNoAddressAnswers() async {
        let lan = address("Home Wi-Fi", "http://192.168.1.42:8096", .lan)
        let remote = address("Tailscale", "http://server.example.com:8096", .remote)
        let server = ServerRecord(
            id: "srv-1",
            name: "Living Room Server",
            addresses: [lan, remote],
            activeAddressID: lan.id
        )
        let prober = StubProber(reachableHosts: [])

        let chosen = await ConnectionResolver().resolve(server: server, prober: prober, timeout: 1)

        XCTAssertNil(chosen, "nothing reachable → offline mode")
    }

    func testResolveWithNoSavedAddressesReturnsNil() async {
        let server = ServerRecord(id: "srv-1", name: "Empty", addresses: [])
        let prober = StubProber(reachableHosts: ["192.168.1.42"])

        let chosen = await ConnectionResolver().resolve(server: server, prober: prober, timeout: 1)

        XCTAssertNil(chosen)
    }

    // MARK: - ConnectionProber: `.local` failover to the family that answers

    private static let familySuite = "ConnectionResolverTests.prober"

    private func scratchDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: Self.familySuite)!
        defaults.removePersistentDomain(forName: Self.familySuite)
        return defaults
    }

    private let miniLiterals = [
        "fe80::c61:c1d3:e736:a3a3%en0",          // link-local: never a URL host
        "fd55:53e3:4280:4842:c02:d720:99a2:9ac8", // ULA IPv6 the server does not listen on
        "192.168.1.50",
    ]

    func testProbeWavesLeadWithIPv4UntilAFamilyIsRemembered() {
        let url = URL(string: "http://media-server.local:8096/jellyfin?x=1")!
        let waves = ConnectionProber.probeWaves(for: url, literals: miniLiterals, preferred: nil)
        XCTAssertEqual(
            waves.map { $0.map(\.absoluteString) },
            [["http://192.168.1.50:8096/jellyfin?x=1"],
             ["http://[fd55:53e3:4280:4842:c02:d720:99a2:9ac8]:8096/jellyfin?x=1"]],
            "IPv4 leads by default, link-local is dropped, port/path/query survive"
        )
        let v6First = ConnectionProber.probeWaves(for: url, literals: miniLiterals, preferred: .v6)
        XCTAssertEqual(v6First.first?.first?.host, "fd55:53e3:4280:4842:c02:d720:99a2:9ac8",
                       "a remembered family leads the next race")
    }

    func testOnlyPlainHttpLocalNamesArePinned() {
        XCTAssertTrue(ConnectionProber.pinsLiteral(URL(string: "http://media-server.local:8096")!))
        XCTAssertFalse(ConnectionProber.pinsLiteral(URL(string: "https://media-server.local:8920")!),
                       "https keeps its name for SNI and the certificate")
        XCTAssertFalse(ConnectionProber.pinsLiteral(URL(string: "http://192.168.1.50:8096")!),
                       "a literal is already a literal")
        XCTAssertFalse(ConnectionProber.pinsLiteral(URL(string: "http://jellyfin.home.arpa:8096")!),
                       "a DNS name may be a reverse-proxy vhost that needs its Host header")
    }

    func testRefusedIPv6DoesNotHoldUpTheIPv4Literal() async {
        let defaults = scratchDefaults()
        let url = URL(string: "http://media-server.local:8096")!
        // The LAN that showed the bug: v6 refuses at once, the name itself only answers
        // after Happy Eyeballs, v4 answers fast. Start with v6 remembered so
        // the race has to fall through to the other family.
        ConnectionProber.remember(.v6, for: "media-server.local", defaults: defaults)
        let prober = ConnectionProber(
            defaults: defaults,
            resolver: { [miniLiterals] _ in miniLiterals },
            probe: { candidate, _ in
                switch ConnectionProber.family(ofLiteralHost: candidate.host) {
                case .v6: return false
                case .v4: try? await Task.sleep(nanoseconds: 20_000_000); return true
                case nil: try? await Task.sleep(nanoseconds: 400_000_000); return true
                }
            },
            headStart: 5 // only a failed lead wave may start the trail here
        )

        let start = Date()
        let endpoint = await prober.reachableEndpoint(for: url, timeout: 2.5)

        XCTAssertEqual(endpoint?.absoluteString, "http://192.168.1.50:8096")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3,
                          "the v4 literal wins as soon as the v6 lead fails — not after the name's round trip")
        XCTAssertEqual(ConnectionProber.preferredFamily(for: "media-server.local", defaults: defaults), .v4,
                       "the family that answered is what leads next time")
        let plain = await prober.isReachable(url, timeout: 1)
        XCTAssertTrue(plain, "the plain probe is untouched")
    }

    func testSystemResolverReturnsNumericLiterals() async {
        // Loopback is the one name every simulator resolves; `.local`
        // names do not resolve inside the simulator at all.
        let literals = await ConnectionProber.systemResolve("localhost")
        XCTAssertTrue(literals.contains("127.0.0.1"), "\(literals)")
        XCTAssertTrue(literals.allSatisfy { ConnectionProber.family(ofLiteralHost: $0) != nil },
                      "numeric hosts only, no names: \(literals)")
    }

    func testNameWinsWhenNothingResolvesAndNothingAnswersMeansNil() async {
        let defaults = scratchDefaults()
        let url = URL(string: "http://media-server.local:8096")!
        let answering = ConnectionProber(
            defaults: defaults,
            resolver: { _ in [] },
            probe: { candidate, _ in candidate.host == "media-server.local" }
        )
        let endpoint = await answering.reachableEndpoint(for: url, timeout: 1)
        XCTAssertEqual(endpoint, url, "no literals → the name itself, exactly as before")
        XCTAssertNil(ConnectionProber.preferredFamily(for: "media-server.local", defaults: defaults),
                     "a win on the name remembers no family")

        let mute = ConnectionProber(
            defaults: defaults,
            resolver: { [miniLiterals] _ in miniLiterals },
            probe: { _, _ in false }
        )
        let none = await mute.reachableEndpoint(for: url, timeout: 1)
        XCTAssertNil(none, "every candidate refused → offline, same as before")

        let literalOnly = ConnectionProber(
            defaults: defaults,
            resolver: { _ in XCTFail("an IP literal is never resolved"); return [] },
            probe: { _, _ in true }
        )
        let literal = URL(string: "http://192.168.1.50:8096")!
        let same = await literalOnly.reachableEndpoint(for: literal, timeout: 1)
        XCTAssertEqual(same, literal)
    }
}
