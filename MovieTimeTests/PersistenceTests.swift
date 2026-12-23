import XCTest
@testable import MovieTime

final class PersistenceTests: XCTestCase {
    private var directory: URL!
    private var store: PersistenceStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersistenceTests-\(UUID().uuidString)", isDirectory: true)
        store = PersistenceStore(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private struct Sample: Codable, Equatable {
        var name: String
        var count: Int
        var when: Date
    }

    func testRoundTrip() {
        let value = Sample(name: "The Sleepy Dragon", count: 3, when: Date(timeIntervalSince1970: 1_700_000_000))
        store.save(value, key: "sample")

        let loaded: Sample? = store.load("sample")
        XCTAssertEqual(loaded, value)

        // A fresh store over the same directory sees the same data.
        let reopened = PersistenceStore(directory: directory)
        let reloaded: Sample? = reopened.load("sample")
        XCTAssertEqual(reloaded, value)
    }

    func testMissingKeyReturnsNil() {
        let loaded: Sample? = store.load("never-saved")
        XCTAssertNil(loaded)
    }

    func testCorruptFileReturnsNil() throws {
        let url = store.fileURL(for: "corrupt")
        try Data("not json {{{".utf8).write(to: url)

        let loaded: Sample? = store.load("corrupt")
        XCTAssertNil(loaded)
    }

    func testWrongShapeReturnsNil() {
        store.save(["just", "strings"], key: "shape")
        let loaded: Sample? = store.load("shape")
        XCTAssertNil(loaded)
    }

    func testAtomicOverwrite() {
        let first = Sample(name: "first", count: 1, when: Date(timeIntervalSince1970: 0))
        let second = Sample(name: "second", count: 2, when: Date(timeIntervalSince1970: 60))
        store.save(first, key: "value")
        store.save(second, key: "value")

        let loaded: Sample? = store.load("value")
        XCTAssertEqual(loaded, second)

        // Exactly one file backs the key — the atomic temp file is gone.
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        XCTAssertEqual(files.filter { $0.hasPrefix("value") }.count, 1)
    }

    func testRemove() {
        store.save(7, key: "number")
        let before: Int? = store.load("number")
        XCTAssertEqual(before, 7)

        store.remove("number")
        let after: Int? = store.load("number")
        XCTAssertNil(after)
    }

    func testBackfillMirrorsExistingDurableFilesSoAnEvictionKeepsThem() throws {
        let suite = "PersistenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = KeychainStore(useUserDefaults: true, userDefaults: defaults)

        // Written by a build that had no mirror.
        store.save("server-1", key: "servers")
        store.save([1, 2], key: "cachedHomeRows")

        let mirrored = PersistenceStore(directory: directory, durable: keychain, durableKeys: ["servers"])
        XCTAssertNil(keychain.data(key: "servers"))
        mirrored.backfillDurableMirror()
        XCTAssertNotNil(keychain.data(key: "servers"))
        XCTAssertNil(keychain.data(key: "cachedHomeRows"), "only durable keys are mirrored")

        // tvOS evicts Application Support: the durable key comes back.
        try FileManager.default.removeItem(at: directory)
        let afterEviction = PersistenceStore(directory: directory, durable: keychain, durableKeys: ["servers"])
        let server: String? = afterEviction.load("servers")
        XCTAssertEqual(server, "server-1")
    }
}
