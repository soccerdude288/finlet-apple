import XCTest
@testable import Finlet

final class FinletConnectionStatusTests: XCTestCase {
    private func resolve(
        server: Bool = true, network: Bool = true, address: Bool = true, checking: Bool = false
    ) -> FinletConnectionStatus {
        .resolve(hasServer: server, networkAvailable: network, hasReachableAddress: address, checking: checking)
    }

    func testReachableServerIsOnline() {
        XCTAssertEqual(resolve(), .online)
        // A recheck in flight over a healthy connection must not flash a banner.
        XCTAssertEqual(resolve(checking: true), .online)
    }

    func testNoServerConfiguredIsNotOffline() {
        XCTAssertEqual(resolve(server: false, network: false, address: false), .online)
    }

    func testNoNetworkIsDistinctFromAnUnreachableServer() {
        XCTAssertEqual(resolve(network: false, address: false), .noNetwork)
        XCTAssertEqual(resolve(network: true, address: false), .serverUnreachable)
    }

    func testStaleAddressWithoutNetworkIsStillOffline() {
        // The store keeps `effectiveAddress` while the device drops off the
        // network; the OS flag is the truth.
        XCTAssertEqual(resolve(network: false, address: true), .noNetwork)
    }

    func testCheckingShowsOnlyWhileOffline() {
        XCTAssertEqual(resolve(address: false, checking: true), .checking)
        XCTAssertEqual(resolve(network: false, address: false, checking: true), .checking)
    }

    func testOnlyAnUnreachableServerOffersRetry() {
        XCTAssertTrue(FinletConnectionStatus.serverUnreachable.canRetry)
        XCTAssertFalse(FinletConnectionStatus.noNetwork.canRetry)
        XCTAssertFalse(FinletConnectionStatus.checking.canRetry)
        XCTAssertFalse(FinletConnectionStatus.online.canRetry)
    }

    func testTitleNamesTheServer() {
        XCTAssertEqual(FinletConnectionStatus.serverUnreachable.title(serverName: "media-server"), "Can't reach media-server")
        XCTAssertEqual(FinletConnectionStatus.serverUnreachable.title(serverName: nil), "Can't reach your server")
    }

    func testRowStatePrefersInUseThenProbeResult() {
        typealias S = FinletServerConnectionsScreen
        XCTAssertEqual(S.rowState(inUse: true, reachable: true, checking: false), .inUse)
        XCTAssertEqual(S.rowState(inUse: false, reachable: true, checking: false), .reachable)
        XCTAssertEqual(S.rowState(inUse: false, reachable: false, checking: false), .unreachable)
        XCTAssertEqual(S.rowState(inUse: false, reachable: nil, checking: false), .unknown)
        XCTAssertEqual(S.rowState(inUse: false, reachable: false, checking: true), .checking)
    }

    func testSetupMarksTheServerAlreadyConfigured() {
        let address = ServerAddress(label: "Local", url: URL(string: "http://192.168.1.50:8096")!, type: .lan)
        let record = ServerRecord(id: "abc", name: "media-server", addresses: [address], activeAddressID: address.id)
        let sameID = DiscoveredServer(id: "abc", name: "media-server", url: URL(string: "http://media-server.local:8096")!)
        let sameHost = DiscoveredServer(id: "x", name: "?", url: URL(string: "http://192.168.1.50:8096")!)
        let other = DiscoveredServer(id: "zzz", name: "Other", url: URL(string: "http://10.0.0.5:8096")!)
        XCTAssertTrue(FinletServerSetupScreen.isCurrent(sameID, in: record))
        XCTAssertTrue(FinletServerSetupScreen.isCurrent(sameHost, in: record))
        XCTAssertFalse(FinletServerSetupScreen.isCurrent(other, in: record))
        XCTAssertFalse(FinletServerSetupScreen.isCurrent(sameID, in: nil))
    }
}
