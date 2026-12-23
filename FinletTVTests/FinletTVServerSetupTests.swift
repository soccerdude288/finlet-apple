import XCTest
@testable import FinletTV

@MainActor
final class FinletTVServerSetupTests: XCTestCase {
    func testOlderDiscoveryCannotReplaceNewerResultOrEndItsSpinner() {
        var discovery = FinletTVServerDiscovery()
        let oldScan = discovery.begin()
        discovery.refresh()
        let newScan = discovery.begin()
        let oldServer = DiscoveredServer(
            id: "old", name: "Old server", url: URL(string: "http://old.local:8096")!
        )
        let newServer = DiscoveredServer(
            id: "new", name: "New server", url: URL(string: "http://new.local:8096")!
        )

        discovery.finish(generation: newScan, servers: [newServer], isCancelled: false)
        XCTAssertFalse(discovery.scanning)
        XCTAssertEqual(discovery.found, [newServer])

        discovery.finish(generation: oldScan, servers: [oldServer], isCancelled: false)
        XCTAssertFalse(discovery.scanning)
        XCTAssertEqual(discovery.found, [newServer])
    }

    func testOlderDiscoveryCannotEndNewerSpinner() {
        var discovery = FinletTVServerDiscovery()
        let oldScan = discovery.begin()
        discovery.refresh()
        let server = DiscoveredServer(
            id: "old", name: "Old server", url: URL(string: "http://old.local:8096")!
        )

        discovery.finish(generation: oldScan, servers: [server], isCancelled: false)
        XCTAssertTrue(discovery.scanning)
        XCTAssertTrue(discovery.found.isEmpty)
    }

    func testClosedSetupAndCancelledScanCannotPublishDiscovery() {
        let server = DiscoveredServer(
            id: "late", name: "Late server", url: URL(string: "http://late.local:8096")!
        )
        var discovery = FinletTVServerDiscovery()
        let scan = discovery.begin()
        discovery.finish(generation: scan, servers: [server], isCancelled: true)
        XCTAssertTrue(discovery.scanning)
        XCTAssertTrue(discovery.found.isEmpty)

        discovery.cancel()
        discovery.finish(generation: scan, servers: [server], isCancelled: false)
        XCTAssertFalse(discovery.scanning)
        XCTAssertTrue(discovery.found.isEmpty)
    }

    func testCancelledAttemptReturnsToEditableSetup() {
        var attempt = FinletTVServerConnectAttempt()
        let first = attempt.begin(host: "Old server")

        attempt.cancel()

        XCTAssertNil(attempt.connectingTo)
        XCTAssertFalse(attempt.finish(generation: first, succeeded: false))
        XCTAssertNil(attempt.connectingTo)
    }

    func testStopTryingActionCancelsInFlightAttemptAndAllowsRetry() async {
        var attempt = FinletTVServerConnectAttempt()
        let first = attempt.begin(host: "Old server")
        var connectError: String? = "Connection failed"
        let started = expectation(description: "Connection task started")
        let gate = AsyncStream<Void>.makeStream()
        let inFlight = Task {
            started.fulfill()
            for await _ in gate.stream { break }
        }
        var connectTask: Task<Void, Never>? = inFlight
        await fulfillment(of: [started], timeout: 2)

        FinletTVServerSetupScreen.stopTrying(
            connectTask: &connectTask,
            connectAttempt: &attempt
        ) {
            connectError = nil
        }

        XCTAssertTrue(inFlight.isCancelled)
        XCTAssertNil(connectTask)
        XCTAssertNil(connectError)
        XCTAssertNil(attempt.connectingTo)

        let second = attempt.begin(host: "New server")
        gate.continuation.finish()
        await inFlight.value
        XCTAssertFalse(attempt.finish(generation: first, succeeded: true))
        XCTAssertEqual(attempt.connectingTo, "New server")
        XCTAssertTrue(attempt.finish(generation: second, succeeded: true))
    }

    func testOldCompletionCannotClearNewAttemptsProgressOrResult() {
        var attempt = FinletTVServerConnectAttempt()
        let first = attempt.begin(host: "Old server")
        attempt.cancel()
        let second = attempt.begin(host: "New server")

        XCTAssertFalse(attempt.finish(generation: first, succeeded: false))
        XCTAssertEqual(attempt.connectingTo, "New server")

        XCTAssertTrue(attempt.finish(generation: second, succeeded: true))
        XCTAssertFalse(attempt.finish(generation: first, succeeded: false))
        XCTAssertEqual(attempt.connectingTo, "New server")
    }

    func testOnlyNewAttemptsFailureReturnsToEditableSetup() {
        var attempt = FinletTVServerConnectAttempt()
        let first = attempt.begin(host: "Old server")
        attempt.cancel()
        let second = attempt.begin(host: "New server")

        XCTAssertFalse(attempt.finish(generation: first, succeeded: false))
        XCTAssertEqual(attempt.connectingTo, "New server")
        XCTAssertTrue(attempt.finish(generation: second, succeeded: false))
        XCTAssertNil(attempt.connectingTo)
    }
}
