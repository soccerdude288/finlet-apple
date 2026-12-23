import XCTest
@testable import MovieTime

// MARK: - Recorder

/// Clocks are injected (never Date()/systemUptime in tests) so every
/// timestamp and report offset is deterministic.
@MainActor
final class PlaybackDiagnosticsTests: XCTestCase {

    private var uptime: Double = 1000
    private var wallDate = Date(timeIntervalSince1970: 1_754_300_000) // 2025-08-04T09:33:20Z
    private var diagnostics: PlaybackDiagnostics!

    override func setUp() {
        super.setUp()
        uptime = 1000
        diagnostics = PlaybackDiagnostics(
            uptime: { [unowned self] in self.uptime },
            now: { [unowned self] in self.wallDate }
        )
    }

    // MARK: Ring buffer

    func testRingCapsAt400DroppingOldest() {
        for i in 0..<450 {
            uptime = 1000 + Double(i)
            diagnostics.record(.network, "event \(i)")
        }
        let events = diagnostics.recentEvents(limit: 1000)
        XCTAssertEqual(events.count, 400)
        XCTAssertEqual(events.first?.detail, "event 50", "oldest 50 must be dropped")
        XCTAssertEqual(events.last?.detail, "event 449")
    }

    func testEventsKeepInsertionOrderAndStampedClock() {
        uptime = 1000
        diagnostics.record(.resolve, "directPlay")
        uptime = 1002.5
        diagnostics.record(.stallDetected, "buffer empty")

        let events = diagnostics.recentEvents(limit: 10)
        XCTAssertEqual(events.map(\.kind), [.resolve, .stallDetected])
        XCTAssertEqual(events[0].wallClock, 1000)
        XCTAssertEqual(events[1].wallClock, 1002.5)
    }

    // MARK: recentEvents

    func testRecentEventsLimitReturnsNewestOldestFirst() {
        for i in 0..<5 {
            uptime = 1000 + Double(i)
            diagnostics.record(.seek, "seek \(i)")
        }
        let recent = diagnostics.recentEvents(limit: 2)
        XCTAssertEqual(recent.map(\.detail), ["seek 3", "seek 4"])
        XCTAssertEqual(diagnostics.recentEvents(limit: 0), [])
    }

    // MARK: beginSession

    func testBeginSessionRecordsLifecycleMarkerAndKeepsPriorTail() {
        uptime = 990
        diagnostics.record(.error, "old session stall")
        uptime = 1000
        diagnostics.beginSession(context: "item=abc method=directStream host=media-server")

        let events = diagnostics.recentEvents(limit: 10)
        XCTAssertEqual(events.count, 2, "prior tail must survive beginSession")
        XCTAssertEqual(events[0].detail, "old session stall")
        XCTAssertEqual(events[1].kind, .lifecycle)
        XCTAssertEqual(events[1].detail, "beginSession: item=abc method=directStream host=media-server")
        XCTAssertEqual(events[1].wallClock, 1000)
    }

    // MARK: report

    func testReportFormatting() {
        uptime = 990
        diagnostics.record(.network, "wifi -> ethernet")   // pre-session tail
        uptime = 1000
        diagnostics.beginSession(context: "item=abc")
        uptime = 1123.44
        diagnostics.record(.stallDetected, "playhead frozen 4s")

        let report = diagnostics.report(context: "Finlet build 13 / tvOS / item abc / directStream / 192.168.1.50")

        // Header: caller-supplied context, absolute session date, count.
        XCTAssertTrue(report.contains("Finlet build 13 / tvOS / item abc / directStream / 192.168.1.50"))
        XCTAssertTrue(report.contains("2025-08-04T09:33:20Z"), "session start must print as an absolute date:\n\(report)")
        XCTAssertTrue(report.contains("Events: 3"))

        // Events: "+123.4s [kind] detail", relative to session start,
        // pre-session tail negative, most recent last.
        XCTAssertTrue(report.contains("-10.0s [network] wifi -> ethernet"), report)
        XCTAssertTrue(report.contains("+0.0s [lifecycle] beginSession: item=abc"), report)
        XCTAssertTrue(report.contains("+123.4s [stallDetected] playhead frozen 4s"), report)

        let lines = report.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.last, "+123.4s [stallDetected] playhead frozen 4s")
    }

    func testReportWithoutSessionAnchorsOnFirstEvent() {
        uptime = 500
        diagnostics.record(.resolve, "localFile")
        uptime = 501.2
        diagnostics.record(.lifecycle, "player appeared")

        let report = diagnostics.report(context: "ctx")
        XCTAssertTrue(report.contains("Session start: (no session begun)"), report)
        XCTAssertTrue(report.contains("+0.0s [resolve] localFile"), report)
        XCTAssertTrue(report.contains("+1.2s [lifecycle] player appeared"), report)
    }
}

// MARK: - uploadClientLog (JellyfinClient)

/// Exercises the real request build through the same MockURLProtocol seam
/// JellyfinClientTests uses — no network.
final class ClientLogUploadTests: XCTestCase {

    private static let defaultsSuite = "ClientLogUploadTests"
    private var client: JellyfinClient!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()

        let defaults = UserDefaults(suiteName: Self.defaultsSuite)!
        defaults.removePersistentDomain(forName: Self.defaultsSuite)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        client = JellyfinClient(session: URLSession(configuration: configuration), defaults: defaults)
        client.baseURL = URL(string: "http://192.168.1.42:8096")!
        client.userID = "user-1"
        client.accessToken = "tok123"
    }

    override func tearDown() {
        MockURLProtocol.reset()
        UserDefaults(suiteName: Self.defaultsSuite)?
            .removePersistentDomain(forName: Self.defaultsSuite)
        client = nil
        super.tearDown()
    }

    private func stub(status: Int, body: String) {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return (response, Data(body.utf8))
        }
    }

    func testUploadBuildsPlainTextAuthedPOST() async throws {
        stub(status: 200, body: #"{"FileName":"finlet-server-side.log"}"#)

        let name = try await client.uploadClientLog(filename: "local.log", contents: "line1\nline2")
        XCTAssertEqual(name, "finlet-server-side.log", "server-assigned name wins over the request filename")

        let captured = try XCTUnwrap(MockURLProtocol.capturedRequests.last)
        let request = captured.request
        XCTAssertEqual(request.url?.path, "/ClientLog/Document")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        XCTAssertEqual(captured.body.map { String(decoding: $0, as: UTF8.self) }, "line1\nline2")

        let auth = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(auth.hasPrefix("MediaBrowser Client=\"MovieTime\""), auth)
        XCTAssertTrue(auth.contains("Token=\"tok123\""), "upload must carry the session token")
    }

    func testUploadToleratesEmptySuccessBody() async throws {
        stub(status: 200, body: "")
        let name = try await client.uploadClientLog(filename: "local.log", contents: "x")
        XCTAssertEqual(name, "local.log")
    }

    func testUploadToleratesNonJSONSuccessBody() async throws {
        stub(status: 200, body: "OK")
        let name = try await client.uploadClientLog(filename: "local.log", contents: "x")
        XCTAssertEqual(name, "local.log")
    }

    func testUploadThrowsHTTPErrorWithStatus() async {
        // 403 is the expected failure when the server-side "Allow client
        // log upload" setting is off — must surface as a typed error.
        stub(status: 403, body: "")
        do {
            _ = try await client.uploadClientLog(filename: "local.log", contents: "x")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? JellyfinError, .http(403))
        }
    }

    // MARK: Response parser (pure)

    func testFileNameParserVariants() {
        func parse(_ s: String) -> String? {
            JellyfinClient.clientLogFileName(fromResponse: Data(s.utf8))
        }
        XCTAssertEqual(parse(#"{"FileName":"a.log"}"#), "a.log")
        XCTAssertEqual(parse(#"{"fileName":"b.log"}"#), "b.log", "camelCase tolerated")
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("not json"))
        XCTAssertNil(parse(#"{"Other":1}"#))
        XCTAssertNil(parse("[1,2,3]"), "non-object JSON yields nil, not a crash")
    }

    // MARK: Protocol extension default

    func testProtocolDefaultThrowsNotSupported() async {
        // StubJellyfinAPI (DownloadManagerTests) has no uploadClientLog of
        // its own — proves the extension default keeps stubs compiling and
        // fails loudly instead of pretending the upload happened.
        let stub: JellyfinAPI = StubJellyfinAPI()
        do {
            _ = try await stub.uploadClientLog(filename: "f.log", contents: "x")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? JellyfinError, .notSupported)
        }
    }
}
