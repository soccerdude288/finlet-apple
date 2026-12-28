import SwiftUI
import XCTest
@testable import Finlet

// MARK: - Card context-menu verbs
//
// The pure half of FinletCardContextMenu. Who sees which verb is the
// identity rule the detail screen enforces, pinned here so a
// kid profile can never grow a watched toggle through the long-press path
// (kids do get download).

final class FinletCardContextMenuTests: XCTestCase {

    private let movie = MediaItem(id: "m", name: "Paddington", type: .movie)
    private let series = MediaItem(id: "s", name: "Bluey", type: .series)
    private let episode = MediaItem(
        id: "e", name: "Magic Xylophone", type: .episode,
        seriesId: "s", seriesName: "Bluey"
    )
    private let collection = MediaItem(id: "c", name: "Pixar", type: .boxSet)

    /// The plain case, with every knob at its default.
    private func verbs(
        _ item: MediaItem,
        isGrownUp: Bool,
        isFavourite: Bool = false,
        isWatched: Bool = false,
        downloadPhase: DownloadPhase? = nil,
        hasResume: Bool = false,
        offline: Bool = false
    ) -> [FinletCardVerb] {
        FinletCardVerb.verbs(
            for: item,
            isGrownUp: isGrownUp,
            isFavourite: isFavourite,
            isWatched: isWatched,
            downloadPhase: downloadPhase,
            hasResume: hasResume,
            offline: offline
        )
    }

    // MARK: Identity

    func testKidGetsPlayDownloadAndFavourite() {
        XCTAssertEqual(verbs(movie, isGrownUp: false), [.play, .favourite, .download])
    }

    func testGrownUpGetsWatchedAndDownloadToo() {
        XCTAssertEqual(
            verbs(movie, isGrownUp: true),
            [.play, .favourite, .markWatched, .download]
        )
    }

    /// No combination of state grows a kid a watched toggle — the detail
    /// screen hides it, and the menu must not offer what the screen hides.
    /// Download verbs follow the same phase rules as a grown-up.
    func testKidNeverGetsWatchedVerbsButGetsDownload() {
        let phases: [DownloadPhase?] = [nil, .queued, .downloading, .paused, .done, .failed]
        let downloadVerbs: Set<FinletCardVerb> = [.download, .resumeDownload, .removeDownload]
        for phase in phases {
            for watched in [false, true] {
                let list = verbs(movie, isGrownUp: false, isWatched: watched, downloadPhase: phase)
                XCTAssertFalse(list.contains(.markWatched), "phase \(String(describing: phase))")
                XCTAssertFalse(list.contains(.markUnwatched), "phase \(String(describing: phase))")
                XCTAssertEqual(list.filter(downloadVerbs.contains).count, 1, "\(String(describing: phase))")
            }
        }
    }

    // MARK: Watched / favourite flips

    func testWatchedOffersUnwatched() {
        let list = verbs(movie, isGrownUp: true, isWatched: true)
        XCTAssertTrue(list.contains(.markUnwatched))
        XCTAssertFalse(list.contains(.markWatched))
    }

    func testFavouriteOffersUnfavouriteForEveryone() {
        for grownUp in [false, true] {
            let list = verbs(movie, isGrownUp: grownUp, isFavourite: true)
            XCTAssertTrue(list.contains(.unfavourite))
            XCTAssertFalse(list.contains(.favourite))
        }
    }

    // MARK: Play / resume

    func testResumeReplacesPlay() {
        let list = verbs(movie, isGrownUp: false, hasResume: true)
        XCTAssertEqual(list.first, .resume)
        XCTAssertFalse(list.contains(.play))
    }

    func testCollectionHasNoPlayVerb() {
        let list = verbs(collection, isGrownUp: true)
        XCTAssertFalse(list.contains(.play))
        XCTAssertFalse(list.contains(.resume))
        XCTAssertEqual(list, [.favourite, .markWatched, .download])
    }

    func testSeriesKeepsPlay() {
        XCTAssertEqual(verbs(series, isGrownUp: false).first, .play)
    }

    // MARK: Go to series

    func testEpisodeOffersItsSeries() {
        XCTAssertTrue(verbs(episode, isGrownUp: false).contains(.goToSeries))
        XCTAssertTrue(verbs(episode, isGrownUp: true).contains(.goToSeries))
    }

    func testMoviesAndSeriesDoNotOfferGoToSeries() {
        XCTAssertFalse(verbs(movie, isGrownUp: true).contains(.goToSeries))
        XCTAssertFalse(verbs(series, isGrownUp: true).contains(.goToSeries))
    }

    // MARK: Download phases (every profile)

    func testDownloadPhaseChoosesTheDownloadVerb() {
        for grownUp in [false, true] {
            XCTAssertTrue(verbs(movie, isGrownUp: grownUp, downloadPhase: nil).contains(.download))
            XCTAssertTrue(verbs(movie, isGrownUp: grownUp, downloadPhase: .failed).contains(.download))
            XCTAssertTrue(verbs(movie, isGrownUp: grownUp, downloadPhase: .paused).contains(.resumeDownload))
            for phase in [DownloadPhase.queued, .downloading, .done] {
                let list = verbs(movie, isGrownUp: grownUp, downloadPhase: phase)
                XCTAssertTrue(list.contains(.removeDownload), "\(grownUp) \(phase)")
                XCTAssertFalse(list.contains(.download), "\(grownUp) \(phase)")
                XCTAssertFalse(list.contains(.resumeDownload), "\(grownUp) \(phase)")
            }
        }
    }

    func testExactlyOneDownloadVerbAtATime() {
        let downloadVerbs: Set<FinletCardVerb> = [.download, .resumeDownload, .removeDownload]
        let phases: [DownloadPhase?] = [nil, .queued, .downloading, .paused, .done, .failed]
        for grownUp in [false, true] {
            for phase in phases {
                let list = verbs(movie, isGrownUp: grownUp, downloadPhase: phase)
                XCTAssertEqual(
                    list.filter(downloadVerbs.contains).count, 1,
                    "\(grownUp) \(String(describing: phase))"
                )
            }
        }
    }

    func testDestructiveVerbComesLast() {
        let list = verbs(movie, isGrownUp: true, downloadPhase: .done)
        XCTAssertEqual(list.last, .removeDownload)
        XCTAssertEqual(list.filter(\.isDestructive), [.removeDownload])
        XCTAssertEqual(
            FinletCardVerb.allCases.filter(\.isDestructive),
            [.removeDownload]
        )
    }

    // MARK: Offline

    /// A locked card (offline, not saved) is the dimmed card: the old
    /// shared menu offered it nothing, and `toggleFavorite`'s server call
    /// is `try?` — fired offline it is lost and the heart lies until the
    /// next reload. So favourite goes with play and download.
    func testOfflineUnsavedItemCannotPlayFavouriteOrDownload() {
        let list = verbs(movie, isGrownUp: true, offline: true)
        XCTAssertFalse(list.contains(.play))
        XCTAssertFalse(list.contains(.favourite))
        XCTAssertFalse(list.contains(.download))
        XCTAssertEqual(list, [.markWatched])
    }

    /// With play and favourite locked, a kid profile is left nothing —
    /// and the modifier attaches no menu at all for an empty list, so the
    /// card stays inert exactly as its dimmed look says.
    func testOfflineUnsavedItemOffersKidNothing() {
        XCTAssertEqual(verbs(movie, isGrownUp: false, offline: true), [])
        XCTAssertEqual(verbs(episode, isGrownUp: false, offline: true), [.goToSeries])
    }

    func testOfflinePausedDownloadCannotResume() {
        let list = verbs(movie, isGrownUp: true, downloadPhase: .paused, offline: true)
        XCTAssertFalse(list.contains(.resumeDownload))
        XCTAssertFalse(list.contains(.play))
    }

    func testOfflineSavedItemPlaysAndCanBeRemoved() {
        let list = verbs(movie, isGrownUp: true, downloadPhase: .done, offline: true)
        XCTAssertEqual(list, [.play, .favourite, .markWatched, .removeDownload])
    }

    // MARK: Labels

    func testTitlesFollowCopyAndState() {
        let copy = AppCopy(mode: .grownup)
        XCTAssertEqual(FinletCardVerb.markWatched.title(for: movie, phase: nil, copy: copy), copy.markWatched)
        XCTAssertEqual(FinletCardVerb.markUnwatched.title(for: movie, phase: nil, copy: copy), copy.markUnwatched)
        XCTAssertEqual(FinletCardVerb.download.title(for: movie, phase: nil, copy: copy), copy.save)
        XCTAssertEqual(FinletCardVerb.download.title(for: series, phase: nil, copy: copy), copy.saveAll)
        XCTAssertEqual(FinletCardVerb.goToSeries.title(for: episode, phase: nil, copy: copy), "More from Bluey")
        XCTAssertEqual(FinletCardVerb.removeDownload.title(for: movie, phase: .done, copy: copy), "Remove download")
        XCTAssertEqual(FinletCardVerb.removeDownload.title(for: movie, phase: .downloading, copy: copy), "Stop saving")
    }

    func testGoToSeriesFallsBackWithoutASeriesName() {
        let orphan = MediaItem(id: "o", name: "Pilot", type: .episode, seriesId: "s")
        XCTAssertEqual(
            FinletCardVerb.goToSeries.title(for: orphan, phase: nil, copy: AppCopy(mode: .kid)),
            "View series"
        )
    }
}

// MARK: - Card tap area

/// A plain view standing in for the neighbouring card.
private struct NeighbourView: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Home videos have wide thumbnails. Filling a tall poster, the picture is
/// far wider than the card, and clipping hides the excess without stopping
/// it from taking taps: tapping one poster opened the one after it.
@MainActor
final class FinletCardTapAreaTests: XCTestCase {

    func testWideArtworkDoesNotTakeTapsOutsideItsCard() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("wide-\(UUID().uuidString).png")
        try UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 900)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        }.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let neighbour = UIView()
        let card = PosterCard(
            item: MediaItem(id: "wide", name: "Wide", type: .movie),
            localImageURL: file,
            width: 100,
            onTap: {}
        )
        let root = ZStack(alignment: .topLeading) {
            NeighbourView(view: neighbour)
            card.padding(.leading, 150)
        }
        .frame(width: 400, height: 300, alignment: .topLeading)
        .environment(\.theme, .finlet)

        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        defer { window.isHidden = true }

        let scale = window.traitCollection.displayScale
        let pixels = CGSize(width: 100 * scale, height: 100 / Metrics.posterAspect * scale)
        let deadline = Date().addingTimeInterval(10)
        while ImageLoader.cachedImage(for: file, pixelSize: pixels) == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(ImageLoader.cachedImage(for: file, pixelSize: pixels), "the artwork never loaded")
        // The picture fades in after it is cached.
        try await Task.sleep(for: .milliseconds(500))

        func hit(_ x: CGFloat) -> UIView? {
            window.hitTest(neighbour.convert(CGPoint(x: x, y: 75), to: window), with: nil)
        }
        XCTAssertIdentical(hit(20), neighbour, "well clear of the picture")
        XCTAssertIdentical(hit(100), neighbour, "left of the card, under the hidden part of the picture")
        XCTAssertIdentical(hit(300), neighbour, "right of the card, under the hidden part of the picture")
        XCTAssertNotNil(hit(200))
        XCTAssertNotIdentical(hit(200), neighbour, "the card itself still takes taps")
    }
}
