import SwiftUI
import UIKit
import ImageIO

// MARK: - Stable hashing (Swift's hashValue is seeded per-launch; art must be
// deterministic across launches so a title always gets the same gradient).

func stableHash(_ text: String) -> UInt64 {
    // FNV-1a
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x100000001b3
    }
    return hash
}

// MARK: - PosterArt (placeholder gradient art, mirrors prototype PosterArt/Motif)

/// Deterministic placeholder artwork for items with no image: a kid-friendly
/// two-color gradient + a translucent SF Symbol motif, derived from `seedText`.
public struct PosterArt: View {
    public var seedText: String
    public var aspect: CGFloat

    public init(seedText: String, aspect: CGFloat) {
        self.seedText = seedText
        self.aspect = aspect
    }

    /// Pleasant kid palette (drawn from the design's chip/avatar colors).
    private static let palette: [Color] = [
        Color(hex: 0x5CC7FF), Color(hex: 0x5C8AFF), Color(hex: 0xFF8A5C),
        Color(hex: 0xFF5E8A), Color(hex: 0x9B8CFF), Color(hex: 0x6C5CFF),
        Color(hex: 0x5DDF8E), Color(hex: 0x2BB673), Color(hex: 0xFFB43D),
        Color(hex: 0xFF7EC7), Color(hex: 0x7B9CFF), Color(hex: 0x7ADFE0),
    ]

    private static let motifs: [String] = [
        "sparkles", "moon.stars.fill", "sun.max.fill", "cloud.fill",
        "star.fill", "leaf.fill", "pawprint.fill", "music.note",
    ]

    public var body: some View {
        let hash = stableHash(seedText)
        let from = Self.palette[Int(hash % UInt64(Self.palette.count))]
        let to = Self.palette[Int((hash >> 8) % UInt64(Self.palette.count))]
        let motif = Self.motifs[Int((hash >> 16) % UInt64(Self.motifs.count))]

        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay(
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    ZStack {
                        LinearGradient(
                            colors: [from, to],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        // Soft background circle, like the prototype's motifs.
                        Circle()
                            .fill(Color.white.opacity(0.10))
                            .frame(width: side * 0.9, height: side * 0.9)
                            .offset(
                                x: geo.size.width * (hash % 2 == 0 ? -0.28 : 0.28),
                                y: geo.size.height * 0.30
                            )
                        Image(systemName: motif)
                            .font(.system(size: side * 0.34, weight: .semibold))
                            .foregroundColor(.white.opacity(0.30))
                            .offset(
                                x: geo.size.width * ((hash >> 4) % 2 == 0 ? 0.16 : -0.16),
                                y: -geo.size.height * 0.18
                            )
                    }
                }
            )
            .clipped()
    }
}

// MARK: - ImageLoader

/// Decoded artwork. Lives outside the actor so a view can read it
/// synchronously while rendering — a returning cell paints its image in the
/// same frame instead of flashing the placeholder.
private final class DecodedImageCache: @unchecked Sendable { // NSCache is thread-safe; `generations` is locked
    static let shared = DecodedImageCache()
    private let cache = NSCache<NSString, UIImage>()
    /// Bumped per downloaded file when DownloadManager rewrites or removes
    /// it, so the next lookup misses instead of serving the old bitmap.
    /// No `stat` per render: the key is the path plus a counter.
    private var generations: [String: Int] = [:]
    private let lock = NSLock()

    private init() {
        #if os(tvOS)
        // TV art is decoded at 1080p/4K frame sizes (hero backdrops are
        // ~8 MiB each), so 32 MiB would hold four. About 4% of RAM, capped
        // at the fork's old 160 MiB.
        cache.totalCostLimit = min(160 * 1024 * 1024,
                                   max(48 * 1024 * 1024, Int(ProcessInfo.processInfo.physicalMemory / 25)))
        #else
        // Measured against the 2 GB kid iPads (d727794): display-size
        // decodes make 32 MiB plenty and leave room for the player.
        cache.totalCostLimit = 32 * 1024 * 1024
        #endif
        NotificationCenter.default.addObserver(
            forName: .downloadedArtworkDidChange, object: nil, queue: nil
        ) { [weak self] note in
            guard let url = note.object as? URL else { return }
            self?.bumpGeneration(for: url)
        }
    }

    func key(url: URL, width: Int, height: Int) -> NSString {
        guard url.isFileURL else { return "\(url.absoluteString)|\(width)x\(height)" as NSString }
        let path = url.standardizedFileURL.path
        lock.lock(); let generation = generations[path] ?? 0; lock.unlock()
        return "\(url.absoluteString)#\(generation)|\(width)x\(height)" as NSString
    }

    private func bumpGeneration(for url: URL) {
        let path = url.standardizedFileURL.path
        lock.lock(); generations[path, default: 0] += 1; lock.unlock()
    }

    func image(forKey key: NSString) -> UIImage? { cache.object(forKey: key) }

    func insert(_ image: UIImage, forKey key: NSString) {
        cache.setObject(image, forKey: key, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
    }

    func removeAll() { cache.removeAllObjects() }
}

public actor ImageLoader {
    public static let shared = ImageLoader()

    private let session: URLSession
    private struct ImageKey: Hashable {
        let url: URL
        let width: Int
        let height: Int

        init(url: URL, pixelSize: CGSize) {
            self.url = url
            width = max(1, Int(ceil(pixelSize.width)))
            height = max(1, Int(ceil(pixelSize.height)))
        }

        var cacheKey: NSString { DecodedImageCache.shared.key(url: url, width: width, height: height) }
    }
    private struct Request {
        let id: UUID
        var waiters: [UUID: CheckedContinuation<UIImage?, Never>]
        var task: Task<Void, Never>?
        /// Remote loads count against `maximumActive`; local files don't.
        var limited = false
    }
    private var requests: [ImageKey: Request] = [:]
    private var pending: [ImageKey] = []
    private var active = 0
    private let maximumActive = 4
    #if DEBUG
    /// Images decoded by this loader (tests: the decoded tier is reused).
    public private(set) var decodeCount = 0
    #endif

    private init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 20 * 1024 * 1024,
            diskCapacity: 512 * 1024 * 1024
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 4
        // An asleep or unreachable server must free a load slot well before
        // URLSession's 60 s default.
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
        observeMemoryWarnings()
    }

    /// Internal injection point for a URLProtocol-backed test session.
    init(session: URLSession) {
        self.session = session
    }

    private nonisolated func observeMemoryWarnings() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { await ImageLoader.shared.purgeDecodedImages() }
        }
    }

    public func purgeDecodedImages() {
        DecodedImageCache.shared.removeAll()
        BlurHash.purgeCache()
    }

    /// Synchronous decoded-cache lookup for a frame of `pixelSize`.
    public static func cachedImage(for url: URL, pixelSize: CGSize) -> UIImage? {
        DecodedImageCache.shared.image(forKey: ImageKey(url: url, pixelSize: pixelSize).cacheKey)
    }

    /// Longest side a caller without a frame size gets (the player's
    /// metadata artwork, Finlet's logo art): the image's own size, capped.
    public static let unsizedPixelSize = CGSize(width: 2048, height: 2048)

    /// For callers that don't draw into a measured frame.
    public func image(from url: URL) async -> UIImage? {
        await image(from: url, pixelSize: Self.unsizedPixelSize)
    }

    /// Warm the URL cache for artwork that is not on screen yet.
    ///
    /// Bytes only, never the decoded tier: decoded entries are keyed by the
    /// frame size the card measures, which a prefetch doesn't know, and a
    /// prefetch that decoded could evict images that are on screen now. The card's own load then finds the bytes in URLCache
    /// and only pays for the decode. Fire-and-forget, at most
    /// `maxConcurrent` requests, so a screen full of rows doesn't starve
    /// the request the user is waiting on.
    @discardableResult
    public nonisolated func prefetch(_ urls: [URL], maxConcurrent: Int = 4) -> Task<Void, Never> {
        let unique = (Array(NSOrderedSet(array: urls)) as? [URL] ?? urls).filter { !$0.isFileURL }
        let session = self.session
        return Task.detached(priority: .utility) {
            guard !unique.isEmpty else { return }
            await withTaskGroup(of: Void.self) { group in
                var next = 0
                while next < unique.count, next < maxConcurrent {
                    let url = unique[next]
                    group.addTask { _ = try? await session.data(from: url) }
                    next += 1
                }
                while await group.next() != nil {
                    guard next < unique.count else { continue }
                    let url = unique[next]
                    group.addTask { _ = try? await session.data(from: url) }
                    next += 1
                }
            }
        }
    }

    public func image(from url: URL, pixelSize: CGSize) async -> UIImage? {
        let key = ImageKey(url: url, pixelSize: pixelSize)
        if let cached = DecodedImageCache.shared.image(forKey: key.cacheKey) { return cached }
        if Task.isCancelled { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if var request = requests[key] {
                    request.waiters[id] = continuation
                    requests[key] = request
                } else if url.isFileURL {
                    // Local files skip the limiter so downloaded art never
                    // queues behind remote loads stalled on a slow server.
                    requests[key] = Request(id: UUID(), waiters: [id: continuation], task: nil)
                    start(key)
                } else {
                    requests[key] = Request(id: UUID(), waiters: [id: continuation], task: nil, limited: true)
                    pending.append(key)
                    startPending()
                }
            }
        } onCancel: {
            Task { await self.cancel(key: key, waiter: id) }
        }
    }

    private func cancel(key: ImageKey, waiter: UUID) {
        guard var request = requests[key], let continuation = request.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(returning: nil)
        if request.waiters.isEmpty {
            request.task?.cancel()
            requests.removeValue(forKey: key)
            pending.removeAll { $0 == key }
        } else {
            requests[key] = request
        }
    }

    private func startPending() {
        while active < maximumActive, !pending.isEmpty {
            start(pending.removeFirst())
        }
    }

    private func start(_ key: ImageKey) {
        guard var request = requests[key], request.task == nil else { return }
        let url = key.url
        let target = CGSize(width: key.width, height: key.height)
        let requestID = request.id
        let limited = request.limited
        if limited { active += 1 }
        let session = self.session
        request.task = Task.detached(priority: .userInitiated) { [weak self] in
            let image: UIImage?
            if url.isFileURL {
                image = Self.thumbnail(source: CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), filling: target)
            } else if let (data, _) = try? await session.data(from: url), !Task.isCancelled {
                image = Self.thumbnail(source: CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), filling: target)
            } else {
                image = nil
            }
            await self?.finish(key: key, requestID: requestID, limited: limited, image: Task.isCancelled ? nil : image)
        }
        requests[key] = request
    }

    /// Longest-side decode size that lets a `source`-sized image
    /// `scaledToFill` a `target`-sized frame without upsampling: the fill
    /// scale applied to the source, capped at the source itself.
    static func decodeMaxPixelSize(source: CGSize, filling target: CGSize) -> Int {
        guard source.width > 0, source.height > 0 else {
            return max(1, Int(ceil(max(target.width, target.height))))
        }
        let scale = min(1, max(target.width / source.width, target.height / source.height))
        return max(1, Int(ceil(max(source.width, source.height) * scale)))
    }

    private nonisolated static func thumbnail(source: CGImageSource?, filling target: CGSize) -> UIImage? {
        guard let source, !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: decodeMaxPixelSize(source: pixelSize(of: source), filling: target),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// Display-oriented pixel size from the header (no decode); .zero when unknown.
    private nonisolated static func pixelSize(of source: CGImageSource) -> CGSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue
        else { return .zero }
        // EXIF orientations 5–8 rotate 90°; the thumbnail applies the transform.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private func finish(key: ImageKey, requestID: UUID, limited: Bool, image: UIImage?) {
        if limited { active -= 1 }
        if let request = requests[key], request.id == requestID {
            requests.removeValue(forKey: key)
            if let image {
                DecodedImageCache.shared.insert(image, forKey: key.cacheKey)
                #if DEBUG
                decodeCount += 1
                #endif
            }
            for continuation in request.waiters.values { continuation.resume(returning: image) }
        }
        startPending()
    }
}

private actor BlurHashLoader {
    static let shared = BlurHashLoader()
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    func image(for hash: String) async -> UIImage? {
        if let task = tasks[hash] { return await task.value }
        let task = Task.detached(priority: .utility) { BlurHash.cachedImage(for: hash) }
        tasks[hash] = task
        let image = await task.value
        tasks.removeValue(forKey: hash)
        return image
    }
}

// MARK: - ItemImageView (local file > remote > placeholder, with fade-in)

/// Artwork for one item: prefers an offline local file, then the remote URL,
/// and falls back to deterministic `PosterArt`. Purely presentational —
/// callers resolve and pass the URLs. When the item carries a blurhash
/// (`ImageBlurHashes`), the real image's blur renders instantly under the
/// loading JPEG instead of the abstract gradient art.
public struct ItemImageView: View {
    public var remoteURL: URL?
    public var localURL: URL?
    public var seedText: String
    public var aspect: CGFloat
    /// Blurhash of the image being loaded (see `MediaItem.primaryBlurHash`).
    public var blurHash: String?

    @State private var image: UIImage?
    /// `artID` that `image` was loaded for.
    @State private var imageArtID: String?
    /// Last measured frame in pixels. Survives disappear so a returning cell
    /// reads the decoded cache while rendering, before its load task runs.
    @State private var pixelSize: CGSize = .zero
    @State private var placeholder: UIImage?
    @State private var placeholderHash: String?
    @State private var placeholderTask: Task<Void, Never>?
    @Environment(\.displayScale) private var displayScale

    public init(
        remoteURL: URL?,
        localURL: URL?,
        seedText: String,
        aspect: CGFloat,
        blurHash: String? = nil
    ) {
        self.remoteURL = remoteURL
        self.localURL = localURL
        self.seedText = seedText
        self.aspect = aspect
        self.blurHash = blurHash
    }

    private var loadID: String {
        (localURL?.absoluteString ?? "") + "|" + (remoteURL?.absoluteString ?? "") + "|" + (blurHash ?? "")
    }

    /// Which artwork this is, ignoring the query (server width, quality,
    /// tag): a new size variant swaps in over the current image instead of
    /// clearing it first.
    private var artID: String {
        Self.withoutQuery(localURL) + "|" + Self.withoutQuery(remoteURL)
    }

    private static func withoutQuery(_ url: URL?) -> String {
        guard let string = url?.absoluteString else { return "" }
        return String(string.prefix { $0 != "?" })
    }

    private var shownImage: UIImage? {
        if imageArtID == artID, let image { return image }
        return cachedImage(at: pixelSize)
    }

    private func cachedImage(at pixels: CGSize) -> UIImage? {
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        if let localURL, let hit = ImageLoader.cachedImage(for: localURL, pixelSize: pixels) { return hit }
        if let remoteURL { return ImageLoader.cachedImage(for: remoteURL, pixelSize: pixels) }
        return nil
    }

    public var body: some View {
        let shown = shownImage
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay(
                ZStack {
                    if shown == nil, let blurHash, placeholderHash == blurHash, let placeholder {
                        GeometryReader { geo in
                            Image(uiImage: placeholder)
                                .resizable()
                                .frame(width: geo.size.width, height: geo.size.height)
                        }
                        // Decorative blur stand-in — nothing for VoiceOver.
                        .accessibilityHidden(true)
                    } else {
                        PosterArt(seedText: seedText, aspect: aspect)
                    }
                    if let shown {
                        GeometryReader { geo in
                            Image(uiImage: shown)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width, height: geo.size.height)
                        }
                        .transition(.opacity)
                    }
                }
                // Clipping hides the part of a wide picture that overflows
                // the frame but leaves it tappable, so it took taps meant
                // for the card beside it. The frame below takes them instead.
                .allowsHitTesting(false)
            )
            .clipped()
            .contentShape(Rectangle())
            .overlay {
                GeometryReader { geo in
                    Color.clear.task(id: "\(loadID)|\(Int(geo.size.width * displayScale))|\(Int(geo.size.height * displayScale))") {
                        await load(size: geo.size)
                    }
                }
            }
            .onDisappear {
                placeholderTask?.cancel()
                placeholderTask = nil
                // Offscreen cells don't pin bitmaps past the cache's bound;
                // `shownImage` re-reads the cache when the cell returns.
                image = nil
                imageArtID = nil
                placeholder = nil
                placeholderHash = nil
            }
    }

    private func load(size: CGSize) async {
        guard size.width > 0, size.height > 0 else { return }
        let id = artID
        let pixels = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        pixelSize = pixels
        if imageArtID != id {
            image = nil
            imageArtID = nil
        }
        if let hit = cachedImage(at: pixels) {
            show(hit, for: id, animated: false)
            return
        }
        // Fade in only over the placeholder, never over the previous variant.
        let fade = shownImage == nil
        placeholderTask?.cancel()
        if fade, let blurHash, placeholderHash != blurHash {
            placeholderTask = Task {
                let decoded = await BlurHashLoader.shared.image(for: blurHash)
                guard !Task.isCancelled else { return }
                placeholder = decoded
                placeholderHash = blurHash
            }
        }
        if let localURL {
            let local = await ImageLoader.shared.image(from: localURL, pixelSize: pixels)
            guard !Task.isCancelled else { return }
            if let local {
                show(local, for: id, animated: fade)
                return
            }
        }
        if let remoteURL {
            #if DEBUG
            let started = Self.measuringGrid ? ProcessInfo.processInfo.systemUptime : 0
            #endif
            let remote = await ImageLoader.shared.image(from: remoteURL, pixelSize: pixels)
            #if DEBUG
            if Self.measuringGrid {
                NSLog("[GridPerf] visible_image duration_ms=%.1f result=%@",
                      (ProcessInfo.processInfo.systemUptime - started) * 1_000,
                      remote == nil ? "failure" : "success")
            }
            #endif
            if let remote, !Task.isCancelled {
                show(remote, for: id, animated: fade)
            }
        }
    }

    #if DEBUG
    private static let measuringGrid = CommandLine.arguments.contains("--mt-grid-perf")
    #endif

    private func show(_ newImage: UIImage, for id: String, animated: Bool) {
        var transaction = animated ? Transaction(animation: .easeIn(duration: 0.25)) : Transaction()
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            image = newImage
            imageArtID = id
        }
    }
}

// MARK: - Previews

struct Artwork_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: 18) {
            PosterArt(seedText: "The Sleepy Dragon", aspect: Metrics.posterAspect)
                .frame(width: Metrics.posterWidth)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.posterRadius, style: .continuous))
            PosterArt(seedText: "Ocean Explorers", aspect: Metrics.posterAspect)
                .frame(width: Metrics.posterWidth)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.posterRadius, style: .continuous))
            ItemImageView(
                remoteURL: nil,
                localURL: nil,
                seedText: "Beach Day 2024",
                aspect: Metrics.thumbAspect
            )
            .frame(width: 300)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.thumbRadius, style: .continuous))
        }
        .padding(40)
        .background(AppTheme.playful.bg)
        .environment(\.theme, .playful)
        .previewInterfaceOrientation(.landscapeLeft)
    }
}
