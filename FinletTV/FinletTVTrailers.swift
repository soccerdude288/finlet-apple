import SwiftUI

/// Detail's Trailer button. The route is decided once per Detail by
/// `FinletTVTrailerRoute.resolve`:
///
/// - `.local`: a trailer stored on the server plays in the app's own player
///   through `store.play`, like any extra. Kids may have it.
/// - `.youTube`: opens the YouTube app at the video. Grown-ups only, checked
///   when the route is built and again here on press, because it leaves the
///   app for a service the kid filter cannot reach.
struct FinletTVTrailerButton: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openURL) private var openURL

    let route: FinletTVTrailerRoute
    let parent: MediaItem
    let onPlay: (MediaItem) -> Void

    var body: some View {
        Button(action: pressed) {
            Label("Trailer", systemImage: "film")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityLabel(isYouTube ? "Trailer, opens YouTube" : "Trailer")
        .accessibilityIdentifier(isYouTube ? "detail-trailer-youtube" : "detail-trailer")
    }

    private var isYouTube: Bool {
        if case .youTube = route { return true }
        return false
    }

    private func pressed() {
        switch route {
        case let .local(trailer):
            onPlay(Self.playable(trailer, parent: parent, seriesRating: store.seriesRating(for: parent)))
        case let .youTube(url):
            guard store.profileIsGrownUp else { return }
            openURL(url)
        }
    }

    /// A trailer rarely carries its own rating, and `store.play` refuses an
    /// unrated item for a kid. `localTrailers(for:)` already admitted
    /// it on its title's rating, the same rule as extras
    /// (`isExtraBlocked`), so it plays under that rating. A trailer with a
    /// rating of its own keeps it and is judged on it.
    static func playable(_ trailer: MediaItem, parent: MediaItem, seriesRating: String?) -> MediaItem {
        guard ParentalRating.normalized(trailer.officialRating) == nil else { return trailer }
        var copy = trailer
        copy.officialRating = ParentalRating.effectiveRating(of: parent, seriesRating: seriesRating)
        return copy
    }
}

/// One "Part of the X Collection" row.
struct FinletTVCollectionRow: Identifiable {
    var boxSet: MediaItem
    var members: [MediaItem]
    var id: String { boxSet.id }
}

/// The title as logo art when the server has a Logo, else text.
/// While the logo loads the slot keeps its height, so the block doesn't jump
/// from text to art; a failed load falls back to the text.
struct FinletTVLogoTitle: View {
    @Environment(\.theme) private var theme

    let url: URL?
    let title: String
    let maxHeight: CGFloat
    let fallbackFont: Font
    let fallbackStyle: HierarchicalShapeStyle

    @State private var image: UIImage?
    @State private var loadedURL: URL?
    @State private var failed = false

    var body: some View {
        Group {
            if let image, loadedURL == url {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 640, maxHeight: maxHeight, alignment: .leading)
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("detail-logo")
            } else if url == nil || failed {
                Text(title)
                    .font(fallbackFont)
                    .foregroundStyle(fallbackStyle)
                    .lineLimit(2)
            } else {
                Color.clear
                    .frame(width: 1, height: maxHeight * 0.6)
                    .accessibilityLabel(title)
            }
        }
        .task(id: url) {
            failed = false
            guard let url else { return }
            let loaded = await ImageLoader.shared.image(from: url)
            guard !Task.isCancelled else { return }
            image = loaded
            loadedURL = url
            failed = loaded == nil
        }
    }
}
