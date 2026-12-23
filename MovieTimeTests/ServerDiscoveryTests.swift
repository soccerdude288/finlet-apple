import XCTest
@testable import MovieTime

/// Covers the wire format only. The socket half is verified on a real LAN —
/// see the header of ServerDiscovery.swift — not with a fixture.
final class ServerDiscoveryTests: XCTestCase {
    private func parse(_ json: String) -> DiscoveredServer? {
        DiscoveryReplyParser.server(from: Data(json.utf8))
    }

    /// Byte-for-byte what my server answers, `null` included.
    func testParsesRealServerReply() {
        let server = parse("""
        {"Address":"http://192.168.1.50:8096","Id":"0f1e2d3c4b5a69788796a5b4c3d2e1f0","Name":"media-server","EndpointAddress":null}
        """)
        XCTAssertEqual(server?.id, "0f1e2d3c4b5a69788796a5b4c3d2e1f0")
        XCTAssertEqual(server?.name, "media-server")
        XCTAssertEqual(server?.url, URL(string: "http://192.168.1.50:8096"))
    }

    func testFallsBackToAddressAndHostWhenIdAndNameAreMissing() {
        let server = parse(#"{"Address":"http://192.168.1.50:8096"}"#)
        XCTAssertEqual(server?.id, "http://192.168.1.50:8096")
        XCTAssertEqual(server?.name, "192.168.1.50")
    }

    func testRejectsRepliesWithNoUsableAddress() {
        XCTAssertNil(parse(#"{"Id":"abc","Name":"media-server"}"#), "no Address")
        XCTAssertNil(parse(#"{"Address":"not a url"}"#), "no host to connect to")
        XCTAssertNil(parse("who is JellyfinServer?"), "our own probe, echoed back")
        XCTAssertNil(parse(""), "empty datagram")
    }

    /// A round that finds nothing must still come back, not hang.
    func testDiscoverReturnsWithinTheWindow() async {
        let started = Date()
        _ = await ServerDiscovery().discover(timeout: 0.5)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}
