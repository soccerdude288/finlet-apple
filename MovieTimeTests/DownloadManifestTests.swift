import XCTest
@testable import MovieTime

final class DownloadManifestTests: XCTestCase {
    // MARK: - Helpers

    /// Fresh, not-yet-created directory under tmp; removed after the test.
    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("manifest-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func makeItem(id: String, name: String = "The Sleepy Dragon") -> MediaItem {
        MediaItem(id: id, name: name, type: .movie, overview: "A dragon naps.", runTimeTicks: 36_000_000_000)
    }

    private func makeRecord(id: String, phase: DownloadPhase = .queued) -> DownloadRecord {
        DownloadRecord(itemID: id, phase: phase, item: makeItem(id: id))
    }

    // MARK: - Init

    func testInitCreatesDirectory() {
        let directory = makeTempDirectory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        _ = DownloadManifestStore(directory: directory)

        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testLoadOnFreshStoreReturnsEmptyManifest() {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        XCTAssertTrue(store.load().isEmpty)
    }

    // MARK: - Round trip

    func testSaveLoadRoundTrip() {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        var record = makeRecord(id: "movie-1", phase: .done)
        record.progress = 1
        record.fileName = "movie-1.mp4"
        record.totalBytes = 1234
        record.seriesID = "series-9"

        store.save(["movie-1": record])
        let loaded = store.load()

        XCTAssertEqual(loaded.count, 1)
        let row = loaded["movie-1"]
        XCTAssertEqual(row?.itemID, "movie-1")
        XCTAssertEqual(row?.phase, .done)
        XCTAssertEqual(row?.progress, 1)
        XCTAssertEqual(row?.fileName, "movie-1.mp4")
        XCTAssertEqual(row?.totalBytes, 1234)
        XCTAssertEqual(row?.seriesID, "series-9")
        // The full item snapshot must survive — offline rendering depends on it.
        XCTAssertEqual(row?.item.name, "The Sleepy Dragon")
        XCTAssertEqual(row?.item.overview, "A dragon naps.")
        XCTAssertEqual(row?.item.runTimeTicks, 36_000_000_000)
    }

    func testLegacyManifestWithoutFailureReasonDecodes() throws {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        let record = makeRecord(id: "old", phase: .failed)
        store.save(["old": record])
        let data = try Data(contentsOf: store.manifestURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        json["old"]?.removeValue(forKey: "failureReason")
        try JSONSerialization.data(withJSONObject: json).write(to: store.manifestURL)

        XCTAssertEqual(store.load()["old"]?.phase, .failed)
        XCTAssertNil(store.load()["old"]?.failureReason)
    }

    func testManifestPersistsAcrossStoreInstances() {
        let directory = makeTempDirectory()
        DownloadManifestStore(directory: directory).save(["a": makeRecord(id: "a")])

        let reloaded = DownloadManifestStore(directory: directory).load()
        XCTAssertEqual(reloaded["a"]?.itemID, "a")
    }

    // MARK: - Upsert / remove / removeAll

    func testUpsertInsertsAndUpdates() {
        let store = DownloadManifestStore(directory: makeTempDirectory())

        let inserted = store.upsert(makeRecord(id: "a", phase: .queued))
        XCTAssertEqual(inserted["a"]?.phase, .queued)
        XCTAssertEqual(store.load()["a"]?.phase, .queued)

        var updated = makeRecord(id: "a", phase: .downloading)
        updated.progress = 0.5
        store.upsert(updated)

        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded["a"]?.phase, .downloading)
        XCTAssertEqual(loaded["a"]?.progress, 0.5)
    }

    func testRemoveDeletesOnlyThatRow() {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        store.upsert(makeRecord(id: "a"))
        store.upsert(makeRecord(id: "b"))

        let remaining = store.remove(itemID: "a")

        XCTAssertNil(remaining["a"])
        XCTAssertNotNil(remaining["b"])
        XCTAssertEqual(store.load().count, 1)
    }

    func testRemoveMissingItemIsHarmless() {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        store.upsert(makeRecord(id: "a"))
        XCTAssertEqual(store.remove(itemID: "nope").count, 1)
    }

    func testRemoveAllEmptiesManifestButKeepsFile() {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        store.upsert(makeRecord(id: "a"))
        store.upsert(makeRecord(id: "b"))

        store.removeAll()

        XCTAssertTrue(store.load().isEmpty)
        // The manifest file itself remains (an empty dictionary), so offline
        // rendering still has a well-formed source of truth.
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.manifestURL.path))
    }

    // MARK: - Corruption & atomicity

    func testCorruptedManifestLoadsAsEmpty() throws {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        store.upsert(makeRecord(id: "a"))

        try Data("not json at all {{{".utf8).write(to: store.manifestURL)

        XCTAssertTrue(store.load().isEmpty)
    }

    func testWrongShapeJSONLoadsAsEmpty() throws {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        try Data("[1, 2, 3]".utf8).write(to: store.manifestURL)
        XCTAssertTrue(store.load().isEmpty)
    }

    func testSaveWritesDecodableFileAtManifestURL() throws {
        let store = DownloadManifestStore(directory: makeTempDirectory())
        store.save(["a": makeRecord(id: "a")])

        // Atomic write completed: the file exists and is valid JSON.
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.manifestURL.path))
        let data = try Data(contentsOf: store.manifestURL)
        let object = try JSONSerialization.jsonObject(with: data)
        XCTAssertNotNil(object as? [String: Any])
    }
}
