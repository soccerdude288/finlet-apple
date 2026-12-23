import XCTest
@testable import MovieTime

final class MediaVersionsTests: XCTestCase {
    private func source(_ id: String?, name: String? = nil, height: Int? = nil, size: Int64? = nil) -> MediaSourceInfo {
        MediaSourceInfo(
            id: id, name: name, container: "mp4", size: size,
            mediaStreams: height.map { [.init(type: "Video", height: $0)] }
        )
    }

    // MARK: select

    func testSelectFindsTheNamedSource() {
        let sources = [source("a"), source("b")]
        XCTAssertEqual(MediaSourceInfo.select(sources, id: "b")?.id, "b")
    }

    func testSelectFallsBackToTheFirstWhenNothingIsChosen() {
        XCTAssertEqual(MediaSourceInfo.select([source("a"), source("b")], id: nil)?.id, "a")
    }

    func testSelectFallsBackToTheFirstWhenTheChoiceIsGone() {
        // The file was removed from the server since the choice was made.
        XCTAssertEqual(MediaSourceInfo.select([source("a"), source("b")], id: "gone")?.id, "a")
    }

    func testSelectOfNothingIsNil() {
        XCTAssertNil(MediaSourceInfo.select([], id: "a"))
    }

    // MARK: offered

    func testOneVersionIsNotAChoice() {
        XCTAssertTrue(MediaVersions.offered(from: [source("a", name: "2D")]).isEmpty)
        XCTAssertTrue(MediaVersions.offered(from: []).isEmpty)
    }

    func testTwoNamedVersionsAreOfferedInServerOrder() {
        let offered = MediaVersions.offered(from: [
            source("p", name: "2D", height: 466, size: 1_338_921_064),
            source("q", name: "3D", height: 466, size: 780_172_500),
        ])
        XCTAssertEqual(offered.map(\.id), ["p", "q"])
        XCTAssertEqual(offered.map(\.label), ["2D", "3D"])
        XCTAssertTrue(offered[1].detail.hasPrefix("466p · MP4 ·"))
    }

    func testAnUnnamedVersionIsDescribedByItsFile() {
        let offered = MediaVersions.offered(from: [source("p", height: 1080), source("q", height: 2160)])
        XCTAssertEqual(offered.map(\.label), ["1080p · MP4", "2160p · MP4"])
    }

    func testIdenticalNamesAreToldApartByDetail() {
        let offered = MediaVersions.offered(from: [
            source("p", name: "Extended", height: 1080),
            source("q", name: "Extended", height: 2160),
        ])
        XCTAssertEqual(Set(offered.map(\.label)).count, 2)
    }

    func testASourceWithoutAnIdCannotBeOffered() {
        XCTAssertTrue(MediaVersions.offered(from: [source("p", name: "2D"), source(nil, name: "3D")]).isEmpty)
    }

    // MARK: saved copy

    func testASavedPrimaryMatchesNoPreferenceAndTheExplicitPrimary() {
        XCTAssertTrue(MediaVersions.savedCopyMatches(savedSourceID: nil, requestedSourceID: nil, itemID: "item"))
        XCTAssertTrue(MediaVersions.savedCopyMatches(savedSourceID: nil, requestedSourceID: "item", itemID: "item"))
        XCTAssertTrue(MediaVersions.savedCopyMatches(savedSourceID: "item", requestedSourceID: nil, itemID: "item"))
    }

    func testASavedTwoDDoesNotStandInForTheChosenThreeD() {
        XCTAssertFalse(MediaVersions.savedCopyMatches(savedSourceID: nil, requestedSourceID: "src-3d", itemID: "item"))
        XCTAssertFalse(MediaVersions.savedCopyMatches(savedSourceID: "src-3d", requestedSourceID: nil, itemID: "item"))
        XCTAssertTrue(MediaVersions.savedCopyMatches(savedSourceID: "src-3d", requestedSourceID: "src-3d", itemID: "item"))
    }

    // MARK: decoding

    func testMediaSourceNameDecodes() throws {
        let json = #"{"Id":"x","Name":"3D","Container":"mp4"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(MediaSourceInfo.self, from: json)
        XCTAssertEqual(decoded.name, "3D")
    }

    /// A manifest written before versions existed has no `mediaSourceID`.
    func testDownloadRecordFromBeforeVersionsDecodes() throws {
        let item = MediaItem(id: "item", name: "Old", type: .movie)
        var record = DownloadRecord(itemID: "item", phase: .done, item: item)
        record.mediaSourceID = "src-3d"
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any]
        )
        object.removeValue(forKey: "mediaSourceID")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(DownloadRecord.self, from: old)
        XCTAssertNil(decoded.mediaSourceID)
        XCTAssertEqual(decoded.itemID, "item")
    }
}

final class SavedCopyNoteTests: XCTestCase {
    private let versions = [
        MediaVersion(id: "item", label: "2D", detail: ""),
        MediaVersion(id: "src-3d", label: "3D", detail: ""),
    ]

    private func note(saved: String?, selected: String, has: Bool = true) -> String? {
        MediaVersions.savedCopyNote(
            hasSavedCopy: has, savedSourceID: saved, selectedSourceID: selected,
            itemID: "item", versions: versions
        )
    }

    func testNamesTheSavedVersionWhenItIsNotTheSelectedOne() {
        XCTAssertEqual(
            note(saved: nil, selected: "src-3d"),
            "The saved copy is 2D. Remove it to save this version instead."
        )
        XCTAssertEqual(
            note(saved: "src-3d", selected: "item"),
            "The saved copy is 3D. Remove it to save this version instead."
        )
    }

    func testSaysNothingWhenTheSavedCopyIsTheSelectedVersionOrThereIsNone() {
        XCTAssertNil(note(saved: nil, selected: "item"))
        XCTAssertNil(note(saved: "src-3d", selected: "src-3d"))
        XCTAssertNil(note(saved: nil, selected: "src-3d", has: false))
    }
}
