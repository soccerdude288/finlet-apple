import XCTest
import AVFoundation
import SwiftUI
@testable import MovieTime

// MARK: - Accessibility and design system unit coverage:
// the Announce seam, Dynamic Type role caps, the blurhash decoder, the
// shared DownloadBadge glyph mapping, kid/grown copy variants, and the
// caption-size plumbing.

final class AccessibilityDesignTests: XCTestCase {

    // MARK: Announce (call-recording seam)

    func testAnnouncePostGoesThroughSink() {
        let original = Announce.sink
        defer { Announce.sink = original }
        var recorded: [String] = []
        Announce.sink = { recorded.append($0) }

        Announce.post("Up next: The Coral Castle")
        XCTAssertEqual(recorded, ["Up next: The Coral Castle"])
    }

    func testAnnounceDropsEmptyAndTrimsWhitespace() {
        let original = Announce.sink
        defer { Announce.sink = original }
        var recorded: [String] = []
        Announce.sink = { recorded.append($0) }

        Announce.post("")
        Announce.post("   \n ")
        Announce.post("  padded  ")
        XCTAssertEqual(recorded, ["padded"])
    }

    // MARK: Dynamic Type role caps

    func testRoleCapsOrdering() {
        // Body/settings/detail text must reach at least 2.0×; display stays
        // tighter; card text keeps the original 1.35× clamp.
        XCTAssertGreaterThanOrEqual(AppFont.bodyMaxScale, 2.0)
        XCTAssertLessThan(AppFont.displayMaxScale, AppFont.bodyMaxScale)
        XCTAssertEqual(AppFont.cardMaxScale, 1.35)
        XCTAssertEqual(AppFont.minScale, 0.9)
    }

    func testClampCapsAndFloorsRawScaledValues() {
        // Expectations derive from the AppFont tokens so a deliberate
        // token change doesn't break the clamp-rule test.
        // A 3× system scale on a 20pt body font clamps to the body cap…
        XCTAssertEqual(
            AppFont.clamped(rawScaled: 60, size: 20, cap: AppFont.bodyMaxScale),
            20 * AppFont.bodyMaxScale
        )
        // …to the card cap for card text…
        XCTAssertEqual(
            AppFont.clamped(rawScaled: 60, size: 20, cap: AppFont.cardMaxScale),
            20 * AppFont.cardMaxScale
        )
        // …and never below the floor.
        XCTAssertEqual(
            AppFont.clamped(rawScaled: 10, size: 20, cap: AppFont.bodyMaxScale),
            20 * AppFont.minScale
        )
        // In-range values pass through untouched.
        XCTAssertEqual(AppFont.clamped(rawScaled: 26, size: 20, cap: AppFont.bodyMaxScale), 26)
    }

    // MARK: Card width under Dynamic Type (shared Cards.swift, fork opt-in)

    /// `CardDynamicTypeWidth` only ever applies on the fork's opt-in caption
    /// path, which no shipping-app card takes — but the helper itself must
    /// also be a no-op below the accessibility boundary, so a card that DID
    /// opt in would keep its token width at every standard size.
    func testCardDynamicTypeWidthIsIdentityBelowAccessibilitySizes() {
        for size in DynamicTypeSize.allCases where !size.isAccessibilitySize {
            XCTAssertEqual(CardDynamicTypeWidth.scale(for: size), 1, "\(size)")
            XCTAssertEqual(CardDynamicTypeWidth.width(token: 102, for: size), 102, "\(size)")
        }
        XCTAssertGreaterThan(CardDynamicTypeWidth.scale(for: .accessibility1), 1)
    }

    // MARK: Blurhash decoder

    /// The blurha.sh reference hash (4×3 components).
    private let referenceHash = "LEHV6nWB2yk8pyo0adR*.7kCMdnj"

    func testDecodeReferenceHashProducesImageOfRequestedSize() throws {
        let image = try XCTUnwrap(BlurHash.decode(referenceHash, width: 32, height: 32))
        XCTAssertEqual(image.cgImage?.width, 32)
        XCTAssertEqual(image.cgImage?.height, 32)
    }

    func testDecodeDifferentHashesProduceDifferentPixels() throws {
        func firstPixel(_ image: UIImage) throws -> [UInt8] {
            let cg = try XCTUnwrap(image.cgImage)
            let data = try XCTUnwrap(cg.dataProvider?.data) as Data
            return Array(data.prefix(3))
        }
        let a = try firstPixel(XCTUnwrap(BlurHash.decode(referenceHash, width: 8, height: 8)))
        let b = try firstPixel(XCTUnwrap(BlurHash.decode("L6PZfSi_.AyE_3t7t7R**0o#DgR4", width: 8, height: 8)))
        XCTAssertNotEqual(a, b)
    }

    func testDecodeRejectsMalformedHashes() {
        XCTAssertNil(BlurHash.decode("", width: 8, height: 8))
        XCTAssertNil(BlurHash.decode("LEHV", width: 8, height: 8))
        // Length not matching the declared component count.
        XCTAssertNil(BlurHash.decode(String(referenceHash.dropLast()), width: 8, height: 8))
        // Bad character in the DC-color block (chars 2–5) — the string is
        // still the declared 28 chars, so this exercises the invalid-char
        // guard, not the length guard.
        XCTAssertNil(BlurHash.decode("LE\u{00E9}V6nWB2yk8pyo0adR*.7kCMdnj", width: 8, height: 8))
        // Bad character inside an AC-component pair (chars 6+), same length.
        XCTAssertNil(BlurHash.decode("LEHV6nWB2y\u{00E9}8pyo0adR*.7kCMdnj", width: 8, height: 8))
        // Degenerate target size.
        XCTAssertNil(BlurHash.decode(referenceHash, width: 0, height: 8))
    }

    func testDecodeReferenceHashTopLeftApproximatesAverageColor() throws {
        // The DC term (chars 2–5, "HV6n") IS the hash's average color —
        // sRGB (151, 150, 149) for the reference hash. AC terms are small
        // low-frequency ripples, so the top-left pixel must land near it.
        let dc = try XCTUnwrap(BlurHash.decode83(Substring("HV6n")))
        let expected = [dc >> 16, (dc >> 8) & 255, dc & 255]
        XCTAssertEqual(expected, [151, 150, 149])

        let image = try XCTUnwrap(BlurHash.decode(referenceHash, width: 32, height: 32))
        let cg = try XCTUnwrap(image.cgImage)
        let data = try XCTUnwrap(cg.dataProvider?.data) as Data
        let pixel = Array(data.prefix(3)).map(Int.init)
        for channel in 0..<3 {
            XCTAssertLessThanOrEqual(
                abs(pixel[channel] - expected[channel]), 40,
                "channel \(channel): top-left \(pixel[channel]) vs average \(expected[channel])"
            )
        }
    }

    func testCachedImageReturnsSameInstance() throws {
        let first = try XCTUnwrap(BlurHash.cachedImage(for: referenceHash))
        let second = try XCTUnwrap(BlurHash.cachedImage(for: referenceHash))
        XCTAssertTrue(first === second)
    }

    func testMediaItemBlurHashAccessorsDecodeFromJellyfinShape() throws {
        let json = """
        {
            "Id": "i1", "Name": "The Sleepy Dragon", "Type": "Movie",
            "ImageTags": {"Primary": "tagP", "Thumb": "tagT"},
            "BackdropImageTags": ["tagB"],
            "ImageBlurHashes": {
                "Primary": {"tagP": "hashP"},
                "Thumb": {"tagT": "hashT"},
                "Backdrop": {"tagB": "hashB"}
            }
        }
        """
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.primaryBlurHash, "hashP")
        XCTAssertEqual(item.thumbBlurHash, "hashT")
        XCTAssertEqual(item.backdropBlurHash, "hashB")
    }

    func testThumbBlurHashFallsBackThumbToBackdropToPrimary() {
        let backdropOnly = MediaItem(
            id: "b", name: "B", type: .movie,
            imageBlurHashes: ["Backdrop": ["t": "hashB"]]
        )
        XCTAssertEqual(backdropOnly.thumbBlurHash, "hashB")
        let primaryOnly = MediaItem(
            id: "p", name: "P", type: .movie,
            imageBlurHashes: ["Primary": ["t": "hashP"]]
        )
        XCTAssertEqual(primaryOnly.thumbBlurHash, "hashP")
        XCTAssertNil(MediaItem(id: "n", name: "N", type: .movie).thumbBlurHash)
    }

    // MARK: DownloadBadge glyph mapping

    func testBadgeGlyphMapping() {
        XCTAssertEqual(DownloadBadge.glyphName(for: .done), "checkmark")
        XCTAssertEqual(DownloadBadge.glyphName(for: .failed), "exclamationmark")
        // Queued is the CLOUD — arrow.down is the idle download button's
        // glyph, and sharing it made "waiting" and "not downloaded" read
        // identically (DS M1).
        XCTAssertEqual(DownloadBadge.glyphName(for: .queued), "cloud.fill")
        XCTAssertNotEqual(DownloadBadge.glyphName(for: .queued), "arrow.down")
        // Downloading renders the progress ring, no glyph.
        XCTAssertNil(DownloadBadge.glyphName(for: .downloading))
        // Paused gets its own glyph — never the cloud (that's "waiting").
        XCTAssertEqual(DownloadBadge.glyphName(for: .paused), "pause.fill")
    }

    // MARK: Card accessibility value

    func testCardAccessibilityValueFoldsSubtextResumeAndPhase() {
        let value = cardAccessibilityValue(
            subText: "8 episodes",
            resumeFraction: 0.45,
            downloadPhase: .downloading,
            downloadProgress: 0.62
        )
        XCTAssertEqual(value, "8 episodes, 45% watched, Saving, 62%")
    }

    func testCardAccessibilityValueSpeaksNewOnlyForUnwatchedTitles() {
        XCTAssertEqual(
            cardAccessibilityValue(subText: "2026 · PG", resumeFraction: nil, downloadPhase: nil, isNew: true),
            "2026 · PG, New"
        )
        XCTAssertEqual(
            cardAccessibilityValue(subText: nil, resumeFraction: nil, downloadPhase: nil, watched: true, isNew: true),
            AppCopy.watched,
            "watched wins; a watched title is not new to the viewer"
        )
    }

    func testCardAccessibilityValueUnavailableAndEmpty() {
        XCTAssertEqual(
            cardAccessibilityValue(subText: nil, resumeFraction: nil, downloadPhase: nil, unavailable: true),
            "Not available right now"
        )
        XCTAssertEqual(
            cardAccessibilityValue(subText: nil, resumeFraction: 0, downloadPhase: nil),
            ""
        )
        XCTAssertEqual(
            cardAccessibilityValue(subText: "42 min", resumeFraction: nil, downloadPhase: .done),
            "42 min, Saved for offline"
        )
        XCTAssertEqual(
            cardAccessibilityValue(subText: nil, resumeFraction: nil, downloadPhase: .queued),
            "Waiting to save"
        )
    }

    func testEpisodeCardCaptionKeepsSeriesContext() {
        let episode = MediaItem(
            id: "e1",
            name: "Muddy Puddles",
            type: .episode,
            runTimeTicks: 5 * 60 * JellyfinTicks.perSecond,
            seriesName: "Peppa Pig",
            indexNumber: 1
        )

        XCTAssertEqual(cardEpisodeTitle(for: episode), "Peppa Pig")
        XCTAssertEqual(cardEpisodeSubText(for: episode), "1. Muddy Puddles · 5 min")
    }

    // MARK: Copy variants (kid vs grown)

    func testDownloadsTerminologyVariants() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)
        XCTAssertEqual(kid.seeSaved, "See saved")
        XCTAssertEqual(grown.seeSaved, "See downloads")
        XCTAssertTrue(kid.watchSaved.lowercased().contains("saved"))
        XCTAssertTrue(grown.watchSaved.lowercased().contains("download"))
        XCTAssertEqual(kid.emptyDownloadsTitle, "Nothing saved yet!")
        XCTAssertEqual(grown.emptyDownloadsTitle, "No downloads yet")
        // Grown-up voice: zero exclamation marks.
        XCTAssertFalse(grown.emptyDownloadsTitle.contains("!"))
        XCTAssertFalse(grown.passwordFailed.contains("!"))
        XCTAssertTrue(kid.passwordFailed.contains("!"))
    }

    func testLoadingAndRemovalVariants() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)
        XCTAssertEqual(kid.loadingLibrary, "Finding your shows…")
        XCTAssertEqual(grown.loadingLibrary, "Loading library…")
        XCTAssertEqual(kid.removeDownloadTitle(name: "Robot Pals"), "Remove Robot Pals?")
        XCTAssertTrue(kid.removeSeriesMessage(count: 3).contains("3 saved episodes"))
        XCTAssertTrue(grown.removeSeriesMessage(count: 1).contains("1 downloaded episode"))
        XCTAssertEqual(kid.removeCancel, "Keep it")
        XCTAssertEqual(grown.removeCancel, "Keep")
    }

    func testAnnouncementCopy() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)
        XCTAssertEqual(
            kid.upNextAnnouncement(title: "Episode 4, The Coral Castle", seconds: 15),
            "Up next: Episode 4, The Coral Castle — starting in 15 seconds"
        )
        XCTAssertEqual(kid.downloadFinished(name: "Robot Pals"), "Robot Pals is saved")
        XCTAssertEqual(grown.downloadFinished(name: "Robot Pals"), "Robot Pals finished downloading")
        XCTAssertEqual(kid.downloadFailed(name: "Robot Pals"), "We couldn't save Robot Pals")
        XCTAssertEqual(grown.downloadFailed(name: "Robot Pals"), "Robot Pals failed to download")
    }

    func testSpokenMathAndGateElementLabel() {
        XCTAssertEqual(AppCopy.spokenMath("3 × 4"), "3 times 4")
        XCTAssertEqual(AppCopy.spokenMath("9 − 5"), "9 minus 5")
        XCTAssertEqual(AppCopy.spokenMath("2 + 7"), "2 plus 7")
        // Label carries the question; the ENTRY lives in the value so
        // VoiceOver announces each typed digit (values announce on change).
        XCTAssertEqual(
            gateQuestionAccessibilityLabel(question: "3 × 4"),
            "3 times 4 equals"
        )
        XCTAssertEqual(gateQuestionAccessibilityValue(entry: "12"), "your answer: 12")
        XCTAssertEqual(gateQuestionAccessibilityValue(entry: ""), "no answer typed yet")
        XCTAssertEqual(
            AppCopy(mode: .kid).wrongAnswer(newQuestion: "5 + 2"),
            "That's not it. New question: 5 plus 2"
        )
    }

    // MARK: Caption-size preference

    func testCaptionSizePercentages() {
        XCTAssertEqual(CaptionSize.small.fontSizePercentage, 80)
        XCTAssertEqual(CaptionSize.medium.fontSizePercentage, 100)
        XCTAssertEqual(CaptionSize.large.fontSizePercentage, 160)
    }

    func testCaptionStylingRulesOnlyOverrideNonDefaultSizes() {
        // Medium = the player's default rendering: no override rule at all.
        XCTAssertNil(CaptionStyling.rules(for: .medium))
        XCTAssertEqual(CaptionStyling.rules(for: .small)?.count, 1)
        XCTAssertEqual(CaptionStyling.rules(for: .large)?.count, 1)
    }

    func testCaptionStylingAppliesToPlayerItem() {
        let item = AVPlayerItem(url: URL(fileURLWithPath: "/dev/null"))
        CaptionStyling.apply(.large, to: item)
        XCTAssertEqual(item.textStyleRules?.count, 1)
        CaptionStyling.apply(.medium, to: item)
        XCTAssertNil(item.textStyleRules)
    }

    func testCaptionSizePersistsAndDefaultsInSettings() throws {
        // New setting round-trips…
        var settings = AppSettings()
        XCTAssertEqual(settings.captionSize, .medium)
        settings.captionSize = .large
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.captionSize, .large)

        // …and an OLD settings blob (no key) decodes to the medium default
        // instead of failing.
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.captionSize, .medium)
    }

    // MARK: Palette tokens

    func testLibraryAccentMapping() {
        XCTAssertNotNil(Palette.libraryAccent(collectionType: "movies"))
        XCTAssertNotNil(Palette.libraryAccent(collectionType: "tvshows"))
        XCTAssertNotNil(Palette.libraryAccent(collectionType: "homevideos"))
        XCTAssertNil(Palette.libraryAccent(collectionType: "music"))
    }

    func testThumbAspectIsTheSingleDesignToken() {
        XCTAssertEqual(Metrics.thumbAspect, 1.72, accuracy: 0.0001)
    }
}
