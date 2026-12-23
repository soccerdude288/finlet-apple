import SwiftUI

/// Home's full-bleed billboard.
///
/// - The backdrop is the whole screen tall and wider than the safe area: it
///   runs under the floating tab bar and keeps going behind the first shelf,
///   fading into the page, the way the Apple TV app and Disney+ do it.
/// - The title is the logo art (an episode uses its series' logo), with the
///   text title as the fallback; then a tagline and a meta line.
/// - Several featured titles crossfade every `rotationInterval`, but only
///   while a hero button has focus, so nothing moves under someone reading
///   a shelf and no art is fetched for a hero nobody is looking at.
struct FinletTVHeroView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var navigation: FinletTVNavigation
    @Environment(\.theme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The featured titles, already through the profile's content filter.
    let items: [MediaItem]
    var showSurpriseMe: Bool = false
    /// Home owns this so `.defaultFocus` can land on Play before the tab bar,
    /// and so Home knows when the hero has focus.
    var focus: FocusState<FinletTVHomeFocus?>.Binding

    @State private var index = 0

    /// The visible part of the billboard: the copy block sits on its lower
    /// edge, and the first shelf's title starts just below it.
    static var copyAreaHeight: CGFloat { screenHeight * 0.66 }
    /// The backdrop itself: a full screen tall, so it reaches behind the
    /// first shelf before it has fully faded.
    static var artHeight: CGFloat { screenHeight }

    private static var screenHeight: CGFloat { UIScreen.main.bounds.height }

    /// The backdrop at the TV's real pixel width (3840 on an Apple TV 4K), as
    /// Detail does (`FinletTVDetailScreen.heroPixelWidth`); 1920 was half of
    /// it and the billboard was upscaled 2x.
    static var heroPixelWidth: Int {
        Int(max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height))
    }

    private var item: MediaItem { items[min(index, items.count - 1)] }

    private var heroHasFocus: Bool {
        switch focus.wrappedValue {
        case .heroPlay?, .heroMoreInfo?, .heroSurprise?: return true
        default: return false
        }
    }

    private var resumeFraction: Double? { store.resumeFraction(for: item.id) }
    private var isResuming: Bool { (resumeFraction ?? 0) > 0.01 }
    private var canPlay: Bool {
        Self.canPlay(offline: store.offline, hasOfflineContent: store.hasOfflineContent(item))
    }

    /// Offline, a series has no download record of its own; it is playable
    /// when any episode is (`store.play` resolves one), the same test
    /// `visibleItems` used to keep it on Home. Play is `.defaultFocus`, so it
    /// must not be disabled for an item Home is showing.
    static func canPlay(offline: Bool, hasOfflineContent: Bool) -> Bool {
        !offline || hasOfflineContent
    }

    enum DefaultFocusButton: Equatable { case play, moreInfo }

    /// Home's `.defaultFocus(.heroPlay)` lands on whichever button carries the
    /// binding. A disabled Play cannot take focus, so More Info carries it then.
    static func defaultFocusButton(canPlay: Bool) -> DefaultFocusButton {
        canPlay ? .play : .moreInfo
    }

    var body: some View {
        heroCopy
            .frame(maxWidth: .infinity, minHeight: Self.copyAreaHeight, alignment: .bottomLeading)
            .background(alignment: .top) {
                artLayer
                    .frame(height: Self.artHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // Keep Play / More Info / Surprise as their own focus cohort
            // above the shelves.
            .focusSection()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(FinletTVHeroCopy.displayTitle(for: item))
            .accessibilityValue(FinletTVHeroCopy.metaLine(for: item))
            .accessibilityIdentifier("home-hero")
            .task(id: rotationKey) { await rotate() }
            .task(id: item.id) { prefetchNeighbours() }
            .onChange(of: items.map(\.id)) { _, _ in
                if index >= items.count { index = 0 }
            }
    }

    /// Copy hands over in turn, never overlapping: the old logo and lines
    /// fade out, then the new ones fade in. Only the backdrop dissolves.
    private static let copyTransition: AnyTransition = .asymmetric(
        insertion: .opacity.animation(.easeIn(duration: 0.45).delay(0.45)),
        removal: .opacity.animation(.easeOut(duration: 0.35))
    )

    // MARK: Art

    private var artLayer: some View {
        ZStack {
            FinletTVHeroArt(item: item)
                .id(item.id)
                .transition(.opacity)

            // Under the tab bar: just enough shade for the pill to read.
            LinearGradient(
                colors: [Color.black.opacity(0.55), .clear],
                startPoint: .top,
                endPoint: .center
            )
            .frame(height: Self.artHeight * 0.30)
            .frame(maxHeight: .infinity, alignment: .top)

            // Left field under the logo, meta and buttons.
            LinearGradient(
                stops: [
                    .init(color: theme.bg.opacity(0.85), location: 0),
                    .init(color: theme.bg.opacity(0.55), location: 0.30),
                    .init(color: .clear, location: 0.62),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

            // Bottom: dissolve into the page behind the first shelf.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.42),
                    .init(color: theme.bg.opacity(0.70), location: 0.68),
                    .init(color: theme.bg.opacity(0.94), location: 0.84),
                    .init(color: theme.bg, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    // MARK: Copy

    private var heroCopy: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack(alignment: .bottomLeading) {
                FinletTVHeroTitle(item: item)
                    .id(item.id)
                    .transition(Self.copyTransition)
            }
            .frame(maxWidth: 820, alignment: .leading)

            // A ZStack, so the outgoing and incoming lines share one slot
            // during the hand-over instead of stacking.
            ZStack(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 8) {
                let meta = FinletTVHeroCopy.metaLine(for: item)
                if !meta.isEmpty {
                    Text(meta)
                        .font(.headline)
                        .foregroundStyle(theme.text.opacity(0.9))
                        .lineLimit(2)
                }
                if let blurb = FinletTVHeroCopy.blurb(for: item) {
                    Text(blurb)
                        .font(.callout)
                        .foregroundStyle(theme.text.opacity(0.8))
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .id("copy-\(item.id)")
            .transition(Self.copyTransition)
            }

            // Side by side at reading sizes; stacked at accessibility sizes,
            // where three buttons would fight for one row. An explicit
            // branch, not `ViewThatFits`: Play carries the `.heroPlay` focus
            // binding, and only one copy of it may ever be in the tree.
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 14) { actions }
                } else {
                    HStack(spacing: 18) { actions }
                }
            }
            .padding(.top, 6)

            if items.count > 1 {
                pageDots
            }
        }
        .padding(.top, 120)
        .padding(.leading, 80)
        .padding(.bottom, 28)
        .padding(.trailing, 80)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        let playCarriesDefault = Self.defaultFocusButton(canPlay: canPlay) == .play
        Button {
            store.play(item)
        } label: {
            Label(isResuming ? "Resume" : "Play", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canPlay)
        .focused(focus, equals: .heroPlay)
        .accessibilityLabel("\(isResuming ? "Resume" : "Play") \(FinletTVHeroCopy.displayTitle(for: item))")
        .accessibilityIdentifier("home-hero-play")

        Button {
            navigation.openDetail(itemID: item.id, rememberingFocus: false)
        } label: {
            Label("More Info", systemImage: "info.circle")
        }
        .buttonStyle(.bordered)
        // A disabled Play can't take focus; More Info carries the default then.
        .focused(focus, equals: playCarriesDefault ? .heroMoreInfo : .heroPlay)
        .accessibilityLabel("More info about \(FinletTVHeroCopy.displayTitle(for: item))")
        .accessibilityIdentifier("home-hero-more")

        if showSurpriseMe {
            Button {
                Task { await store.surpriseMe() }
            } label: {
                Label(theme.copy.surpriseMe, systemImage: "die.face.5.fill")
            }
            .buttonStyle(.bordered)
            .focused(focus, equals: .heroSurprise)
        }
    }

    private var pageDots: some View {
        HStack(spacing: 10) {
            ForEach(items.indices, id: \.self) { dot in
                Capsule()
                    .fill(theme.text.opacity(dot == index ? 0.95 : 0.35))
                    .frame(width: dot == index ? 26 : 10, height: 10)
            }
        }
        .padding(.top, 8)
        .animation(.easeInOut(duration: 0.3), value: index)
        .accessibilityHidden(true)
    }

    // MARK: Rotation

    private var rotationKey: String {
        "\(heroHasFocus)|\(items.map(\.id).joined(separator: ","))"
    }

    /// Advances while a hero button keeps focus; the task is cancelled (and
    /// restarted) when focus leaves or the featured list changes.
    private func rotate() async {
        guard heroHasFocus, items.count > 1 else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(FinletTVHomeFeatured.rotationInterval))
            guard !Task.isCancelled, heroHasFocus else { return }
            let next = FinletTVHomeFeatured.next(after: index, count: items.count)
            if reduceMotion {
                index = next
            } else {
                withAnimation(.easeInOut(duration: 1.1)) { index = next }
            }
        }
    }

    /// Warms the next title's backdrop and logo so the crossfade never shows
    /// a blur.
    private func prefetchNeighbours() {
        guard !store.offline, items.count > 1 else { return }
        let next = items[FinletTVHomeFeatured.next(after: index, count: items.count)]
        ImageLoader.shared.prefetch(Self.prefetchURLs(for: next, store: store))
    }

    // MARK: Artwork URLs

    /// Backdrop and logo for `item`, for prefetch.
    static func prefetchURLs(for item: MediaItem, store: AppStore) -> [URL] {
        var urls: [URL] = []
        if heroLocalURL(for: item, store: store) == nil,
           let url = heroRemoteURL(for: item, store: store, maxWidth: heroPixelWidth) {
            urls.append(url)
        }
        if let logo = logoURL(for: item, store: store) { urls.append(logo) }
        return urls
    }

    static func logoURL(for item: MediaItem, store: AppStore) -> URL? {
        guard let source = item.logoImageSource else { return nil }
        return store.api.imageURL(itemID: source.itemID, kind: .logo, tag: source.tag, maxWidth: 1200)
    }

    /// The backdrop: the item's own, else (episodes) its series' via
    /// `backdropImageSource`; with no backdrop at all, the old ladder
    /// (an episode's series Primary, then the item's Primary).
    static func heroRemoteURL(for item: MediaItem, store: AppStore, maxWidth: Int) -> URL? {
        if let source = item.backdropImageSource {
            return store.api.imageURL(itemID: source.itemID, kind: .backdrop, tag: source.tag, maxWidth: maxWidth)
        }
        if item.type == .episode, let seriesID = item.seriesId,
           let url = store.api.imageURL(itemID: seriesID, kind: .primary, tag: nil, maxWidth: maxWidth) {
            return url
        }
        return store.imageURL(for: item, kind: .primary, maxWidth: maxWidth)
    }

    static func heroLocalURL(for item: MediaItem, store: AppStore) -> URL? {
        if hasOwnBackdrop(item) {
            return store.localImageURL(for: item, kind: .backdrop)
                ?? store.localImageURL(for: item, kind: .primary)
        }
        if item.type == .episode {
            return store.localImageURL(for: item, kind: .backdrop)
        }
        return store.localImageURL(for: item, kind: .primary)
            ?? store.localImageURL(for: item, kind: .backdrop)
    }

    static func heroBlurHash(for item: MediaItem) -> String? {
        if let source = item.backdropImageSource,
           let hash = item.blurHash(kind: "Backdrop", tag: source.tag) {
            return hash
        }
        if item.type == .episode { return nil }
        return item.primaryBlurHash
    }

    private static func hasOwnBackdrop(_ item: MediaItem) -> Bool {
        if let tags = item.backdropImageTags, !tags.isEmpty { return true }
        if let tag = item.imageTags?["Backdrop"], !tag.isEmpty { return true }
        return false
    }
}

/// The backdrop for one featured title, sized to the full art frame.
private struct FinletTVHeroArt: View {
    @EnvironmentObject private var store: AppStore
    let item: MediaItem

    var body: some View {
        GeometryReader { geo in
            ItemImageView(
                remoteURL: FinletTVHeroView.heroRemoteURL(
                    for: item, store: store, maxWidth: FinletTVHeroView.heroPixelWidth
                ),
                localURL: FinletTVHeroView.heroLocalURL(for: item, store: store),
                seedText: item.seriesName ?? item.name,
                aspect: geo.size.width / max(geo.size.height, 1),
                blurHash: FinletTVHeroView.heroBlurHash(for: item)
            )
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }
}

/// The title logo, or the text title while there is none (no logo art,
/// offline, or the load failed). The logo is laid out at a fixed box so a
/// wide logo and a tall one carry the same visual weight.
private struct FinletTVHeroTitle: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    let item: MediaItem

    @State private var logo: UIImage?
    @State private var logoFailed = false

    private var logoURL: URL? {
        store.offline ? nil : FinletTVHeroView.logoURL(for: item, store: store)
    }

    var body: some View {
        Group {
            if let logo {
                Image(uiImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 680, maxHeight: 220, alignment: .bottomLeading)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 4)
                    .accessibilityLabel(FinletTVHeroCopy.displayTitle(for: item))
            } else if logoURL == nil || logoFailed {
                textTitle
            } else {
                // Loading: hold the logo's space so the meta line and the
                // buttons don't jump when it arrives (prefetched, so short).
                Color.clear.frame(width: 1, height: 160)
            }
        }
        .frame(minHeight: 120, alignment: .bottomLeading)
        .task(id: logoURL) { await loadLogo() }
    }

    private var textTitle: some View {
        Text(FinletTVHeroCopy.displayTitle(for: item))
            .font(.system(size: 76, weight: .bold))
            .foregroundStyle(theme.text)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .shadow(color: .black.opacity(0.4), radius: 12, y: 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func loadLogo() async {
        logo = nil
        logoFailed = false
        guard let url = logoURL else { return }
        if let image = await ImageLoader.shared.image(from: url) {
            guard !Task.isCancelled else { return }
            logo = image
            FinletTVPerf.mark("home.heroLogo")
        } else if !Task.isCancelled {
            logoFailed = true
        }
    }
}
