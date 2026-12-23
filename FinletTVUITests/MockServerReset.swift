import XCTest

/// Puts `scripts/mock_jellyfin.py` back to its seeded state (`POST /Mock/Reset`).
///
/// `scripts/test-all.sh` runs every UI suite against one mock process, and
/// tests change its state: playback reports move resume points, card menus
/// clear them, and favorites and played flags stick. Each mock-backed test
/// class calls this in `setUpWithError` so a test sees the same catalog
/// whatever ran before it.
enum MockServerReset {
    static func reset(_ mockURL: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = try XCTUnwrap(URL(string: mockURL)?.appendingPathComponent("Mock/Reset"), file: file, line: line)
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        let done = XCTestExpectation(description: "mock reset")
        var status = 0
        var failure: Error?
        URLSession.shared.dataTask(with: request) { _, response, error in
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            failure = error
            done.fulfill()
        }.resume()
        guard XCTWaiter().wait(for: [done], timeout: 15) == .completed else {
            XCTFail("mock reset timed out", file: file, line: line)
            return
        }
        if let failure { throw failure }
        XCTAssertEqual(status, 204, "mock reset answered \(status)", file: file, line: line)
    }
}
