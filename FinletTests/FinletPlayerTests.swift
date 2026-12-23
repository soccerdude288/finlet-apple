import XCTest
import UIKit
@testable import Finlet

private final class ArtworkURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var fetches = 0
    static var imageData = Data()

    static func configure(data: Data) {
        lock.withLock {
            fetches = 0
            imageData = data
        }
    }

    static var fetchCount: Int { lock.withLock { fetches } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "artwork-cache.example"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // A custom protocol is handed the session's cached response and has
        // to serve it itself; the built-in HTTP protocol does the same, so a
        // cache hit here is not a fetch.
        if let cachedResponse {
            client?.urlProtocol(self, didReceive: cachedResponse.response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: cachedResponse.data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Self.lock.lock()
        Self.fetches += 1
        let data = Self.imageData
        Self.lock.unlock()
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png", "Cache-Control": "public, max-age=3600"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class FinletArtworkCacheTests: XCTestCase {
    /// The decoded tier is process-wide, so every test uses URLs no other
    /// test (or earlier run) has decoded.
    private func uniqueURLs(_ count: Int) -> [URL] {
        let run = UUID().uuidString
        return (0..<count).map {
            URL(string: "https://artwork-cache.example/\(run)/Items/\($0)/Images/Primary?fillWidth=400&tag=v1")!
        }
    }

    private func artworkSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ArtworkURLProtocol.self]
        config.urlCache = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 0)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }

    private func png(_ color: UIColor, size: CGSize = CGSize(width: 24, height: 36)) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testFortyPostersReenterWithSynchronousHitsAndNoNewFetchOrDecode() async {
        ArtworkURLProtocol.configure(data: png(.red))
        let loader = ImageLoader(session: artworkSession())
        let urls = uniqueURLs(40)
        let frame = CGSize(width: 48, height: 72)

        XCTAssertEqual(urls.compactMap { ImageLoader.cachedImage(for: $0, pixelSize: frame) }.count, 0)
        for url in urls {
            let image = await loader.image(from: url, pixelSize: frame)
            XCTAssertNotNil(image)
        }
        XCTAssertEqual(ArtworkURLProtocol.fetchCount, 40)
        var decodes = await loader.decodeCount
        XCTAssertEqual(decodes, 40)
        // The same synchronous lookup ItemImageView makes while rendering.
        XCTAssertEqual(urls.compactMap { ImageLoader.cachedImage(for: $0, pixelSize: frame) }.count, 40)
        for url in urls {
            let image = await loader.image(from: url, pixelSize: frame)
            XCTAssertNotNil(image)
        }
        XCTAssertEqual(ArtworkURLProtocol.fetchCount, 40)
        decodes = await loader.decodeCount
        XCTAssertEqual(decodes, 40)
    }

    /// Prefetch warms the bytes, not the decoded tier (a
    /// prefetch must never evict what is on screen). The card's own load
    /// then decodes without a second fetch.
    func testPrefetchWarmsBytesWithoutDecoding() async throws {
        ArtworkURLProtocol.configure(data: png(.green))
        let loader = ImageLoader(session: artworkSession())
        let url = uniqueURLs(1)[0]
        let frame = CGSize(width: 48, height: 72)

        await loader.prefetch([url]).value
        XCTAssertEqual(ArtworkURLProtocol.fetchCount, 1)
        XCTAssertNil(ImageLoader.cachedImage(for: url, pixelSize: frame), "prefetch must not decode")
        var decodes = await loader.decodeCount
        XCTAssertEqual(decodes, 0)

        let image = await loader.image(from: url, pixelSize: frame)
        XCTAssertNotNil(image)
        XCTAssertEqual(ArtworkURLProtocol.fetchCount, 1, "the card's load is answered from URLCache")
        decodes = await loader.decodeCount
        XCTAssertEqual(decodes, 1)
    }

    /// A rewritten download re-decodes once DownloadManager announces it,
    /// without a stat per render.
    func testRewrittenDownloadedArtworkReDecodesAfterTheAnnouncement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("poster.png")
        let frame = CGSize(width: 24, height: 36)
        try png(.red).write(to: file)

        let loader = ImageLoader(session: URLSession(configuration: .ephemeral))
        XCTAssertNil(ImageLoader.cachedImage(for: file, pixelSize: frame))
        let first = await loader.image(from: file, pixelSize: frame)
        XCTAssertNotNil(first)
        XCTAssertNotNil(ImageLoader.cachedImage(for: file, pixelSize: frame))

        try png(.blue).write(to: file)
        // Nothing stats the file, so the rewrite is seen only once announced.
        XCTAssertNotNil(ImageLoader.cachedImage(for: file, pixelSize: frame))
        NotificationCenter.default.post(name: .downloadedArtworkDidChange, object: file)
        XCTAssertNil(ImageLoader.cachedImage(for: file, pixelSize: frame))
        let second = await loader.image(from: file, pixelSize: frame)
        XCTAssertNotNil(second)
        let decodes = await loader.decodeCount
        XCTAssertEqual(decodes, 2)
    }
}

// MARK: - The player's overlays
//
// `FinletPlayerScreen` draws, and drawing cannot be asserted from here. What
// CAN be pinned are the two numbers its overlays turn on, because both were
// chosen against something else in the app and a later edit that moved
// either one would break that relationship silently.

final class FinletPlayerOverlayTests: XCTestCase {

    /// The stall HUD waits out a blip instead of flashing over a painted frame. It
    /// must wait SOME time, or the flash is back — and it must be up long
    /// before the watchdog's first rung acts, so a viewer sees "your show
    /// is loading" before the engine starts nudging and re-resolving on
    /// their behalf. `frozenSeconds` is the earliest class the ladder
    /// escalates on.
    func testStallHUDDelayIsABlipNotAnEscalation() {
        let delay = FinletPlayerScreen.stallHUDDelay
        let seconds = Double(delay.components.seconds)
            + Double(delay.components.attoseconds) / 1e18
        XCTAssertGreaterThan(seconds, 0.25, "a delay this short still flashes")
        XCTAssertLessThan(
            seconds,
            PlaybackWatchdog.Config().frozenSeconds / 2,
            "the HUD must be visible well before the watchdog intervenes"
        )
    }

    /// The Up Next card's art is prefetched once the first frame is up, and a prefetch only helps if the card asks `ImageLoader` for
    /// the SAME url — `thumbImageURL` bakes `maxWidth` into it. Both sides
    /// read one constant; this pins that it is a real thumb size and not a
    /// poster-sized fetch competing with the video for the LAN.
    func testUpNextThumbWidthIsThumbSized() {
        let width = FinletPlayerScreen.upNextThumbWidth
        XCTAssertGreaterThanOrEqual(width, 256, "under 2× of a 128pt slot it draws soft")
        XCTAssertLessThanOrEqual(width, 600, "the Home row's own thumb width is the ceiling")
    }

    // MARK: Accessibility type sizes

    func testUpNextButtonsStackOnlyAtAccessibilitySizes() {
        XCTAssertFalse(FinletUpNextLayout.stacks(isAccessibilitySize: false))
        XCTAssertTrue(FinletUpNextLayout.stacks(isAccessibilitySize: true))
    }

    func testUpNextTitleClampLiftsAtAccessibilitySizes() {
        XCTAssertEqual(FinletUpNextLayout.titleLineLimit(isAccessibilitySize: false), 2)
        XCTAssertNil(FinletUpNextLayout.titleLineLimit(isAccessibilitySize: true))
    }
}
