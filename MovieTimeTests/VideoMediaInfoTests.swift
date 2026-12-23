import XCTest
@testable import MovieTime

final class VideoMediaInfoTests: XCTestCase {
    func testPrimaryContainerCollapsesFFmpegProbeList() {
        // Jellyfin PlaybackInfo reports the demuxer list, not a clean container.
        XCTAssertEqual(VideoMediaInfo.primaryContainer("mov,mp4,m4a,3gp,3g2,mj2"), "mp4")
        XCTAssertEqual(VideoMediaInfo.primaryContainer("matroska,webm"), "webm")
        XCTAssertEqual(VideoMediaInfo.primaryContainer("mkv"), "mkv")
        XCTAssertEqual(VideoMediaInfo.primaryContainer("avi"), "avi")
        XCTAssertNil(VideoMediaInfo.primaryContainer(nil))
        XCTAssertNil(VideoMediaInfo.primaryContainer(""))
    }

    func testFileTypeAndChipsFormatting() {
        let info = VideoMediaInfo(
            container: "mov,mp4,m4a,3gp,3g2,mj2",
            sizeBytes: 1_306_837_993,
            width: 1920,
            height: 1080,
            videoCodec: "h264",
            audioCodec: "aac",
            audioChannels: 6
        )
        XCTAssertEqual(info.fileTypeText, "MP4")
        XCTAssertEqual(info.resolutionText, "1080p")
        XCTAssertEqual(info.videoCodecText, "H.264")
        XCTAssertEqual(info.audioText, "AAC 5.1")
        XCTAssertEqual(info.chips.first, "MP4")
        XCTAssertTrue(info.chips.contains("1080p"))
        XCTAssertTrue(info.chips.contains("AAC 5.1"))
    }

    func testResolutionBuckets() {
        XCTAssertEqual(VideoMediaInfo(height: 2160).resolutionText, "4K")
        XCTAssertEqual(VideoMediaInfo(height: 1080).resolutionText, "1080p")
        XCTAssertEqual(VideoMediaInfo(height: 720).resolutionText, "720p")
        XCTAssertNil(VideoMediaInfo(height: nil).resolutionText)
    }

    /// Scope encodes are stored with the bars cropped, so height alone
    /// undercounts them (issue #1: 95 of 279 movies mislabeled).
    func testLetterboxedFilmsAreClassifiedByWidth() {
        XCTAssertEqual(VideoMediaInfo(width: 1920, height: 800).resolutionText, "1080p")
        XCTAssertEqual(VideoMediaInfo(width: 1912, height: 788).resolutionText, "1080p")
        XCTAssertEqual(VideoMediaInfo(width: 1280, height: 534).resolutionText, "720p")
        XCTAssertEqual(VideoMediaInfo(width: 1280, height: 530).resolutionText, "720p")
        XCTAssertEqual(VideoMediaInfo(width: 720, height: 480).resolutionText, "480p")
        XCTAssertEqual(VideoMediaInfo(width: 720, height: 576).resolutionText, "576p")
        XCTAssertEqual(VideoMediaInfo(width: 3840, height: 1600).resolutionText, "4K")
        XCTAssertNil(VideoMediaInfo(width: nil, height: nil).resolutionText)
    }

    func testAudioLayouts() {
        XCTAssertEqual(VideoMediaInfo(audioCodec: "eac3", audioChannels: 8).audioText, "Dolby+ 7.1")
        XCTAssertEqual(VideoMediaInfo(audioCodec: "aac", audioChannels: 2).audioText, "AAC Stereo")
        XCTAssertEqual(VideoMediaInfo(audioCodec: "aac", audioChannels: nil).audioText, "AAC")
    }

    func testEmptyInfoHasNoChips() {
        XCTAssertTrue(VideoMediaInfo().chips.isEmpty)
    }
}
