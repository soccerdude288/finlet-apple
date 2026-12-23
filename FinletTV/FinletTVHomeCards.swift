import SwiftUI

// Home shelf cards: captions, the long-press menu and Play/Pause, and focus
// that reads from 10 feet. Kept apart from the shared `Cards.swift`.

/// What a card's long-press menu may offer, from the row it sits in and who
/// is watching. Pure, so the rules are tested without a view.
struct FinletTVHomeCardActions: Equatable {
    var goToShow: Bool
    var playFromBeginning: Bool
    var markWatched: Bool
    var markUnwatched: Bool
    var removeFromContinueWatching: Bool

    static let none = FinletTVHomeCardActions(
        goToShow: false, playFromBeginning: false, markWatched: false,
        markUnwatched: false, removeFromContinueWatching: false
    )

    var isEmpty: Bool { self == .none }

    /// - Go to Show: an episode with a series to open, unless the kid gate
    ///   blocks that series (`showBlocked`, review M1): a TV-Y episode can
    ///   sit in a show rated above the kid's cap, or one not rated at all.
    /// - Play from Beginning: anything playable that is partway through.
    /// - Watched / Unwatched and Remove: grown-up profiles only, the same
    ///   identity rule as `AppStore.setPlayed`. Remove only in Continue
    ///   Watching, which is the only row the server lets us take a title out of.
    static func resolve(
        item: MediaItem,
        rowKind: RowKind,
        isPlayed: Bool,
        resumeFraction: Double?,
        canEditWatchState: Bool,
        offline: Bool,
        showBlocked: Bool = false
    ) -> Self {
        let isEpisode = item.type == .episode && !(item.seriesId ?? "").isEmpty
        let started = (resumeFraction ?? 0) > 0.01
        let writable = canEditWatchState && !offline
        return Self(
            goToShow: isEpisode && !showBlocked,
            playFromBeginning: started && !item.isGroup,
            markWatched: writable && !isPlayed,
            markUnwatched: writable && isPlayed,
            removeFromContinueWatching: writable && rowKind == .keepWatching
        )
    }
}

/// Landscape shelf card. The caption sits outside the `.card` button (tvOS
/// `.card` truncates label text to one hard ellipsis): show name, then
/// "S1 · E6 · Title" and what's left. On focus the caption brightens and
/// follows the card's lift so it stays attached to the art.
struct FinletTVThumbShelfCard: View {
    @Environment(\.theme) private var theme

    let item: MediaItem
    let imageURL: URL?
    let localImageURL: URL?
    let resumeFraction: Double?
    let isWatched: Bool
    let isNew: Bool
    let isDimmed: Bool
    let onTap: () -> Void
    var onPlay: (() -> Void)? = nil
    /// The long-press menu. It must sit on the button itself: tvOS offers a
    /// context menu only on the focused view, not on a stack around it.
    var menu: FinletTVHomeCardMenu? = nil

    @State private var isFocused = false

    /// First caption line — the show for an episode.
    static func title(for item: MediaItem) -> String {
        FinletTVShelfCaption.title(for: item)
    }

    /// Runtime as the caption shows it; nil when there is none to show.
    static func runtimeCaption(for item: MediaItem) -> String? {
        item.runtimeMinutes.map { "\($0) min" }
    }

    private var subtitle: String? {
        FinletTVShelfCaption.subtitle(for: item, resumeFraction: resumeFraction)
    }

    private var height: CGFloat { theme.thumbWidth * 9.0 / 16.0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onTap) {
                ZStack(alignment: .bottom) {
                    ItemImageView(
                        remoteURL: imageURL,
                        localURL: localImageURL,
                        seedText: item.seriesName ?? item.name,
                        aspect: 16.0 / 9.0,
                        blurHash: item.thumbBlurHash
                    )
                    .scaledToFill()
                    .frame(width: theme.thumbWidth, height: height)
                    .clipped()

                    if let resumeFraction, resumeFraction > 0, !isDimmed {
                        FinletTVShelfProgress(fraction: resumeFraction)
                    }
                }
                .frame(width: theme.thumbWidth, height: height)
                .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if isWatched, !isDimmed {
                        WatchedBadge(size: 30, usesGlassChrome: true)
                            .padding(9)
                    } else if isNew, !isDimmed {
                        NewBadge()
                            .padding(9)
                    }
                }
                .opacity(isDimmed ? 0.55 : 1)
                .background(FinletTVFocusReporter(isFocused: $isFocused))
            }
            .buttonStyle(.card)
            .modifier(OptionalModifier(modifier: menu))
            .onPlayPauseCommand { (onPlay ?? onTap)() }
            // The button is what VoiceOver lands on, so it carries the whole
            // card: the caption, spelled out, then runtime / watched /
            // resume / offline as the value.
            .accessibilityLabel(FinletTVShelfCaption.spokenLabel(for: item))
            .accessibilityValue(cardAccessibilityValue(
                subText: Self.runtimeCaption(for: item),
                resumeFraction: resumeFraction,
                downloadPhase: nil,
                unavailable: isDimmed,
                watched: isWatched,
                isNew: isNew
            ))
            .accessibilityHint(isDimmed ? AppCopy.needsInternetHint : "")

            FinletTVShelfCaptionView(title: Self.title(for: item), subtitle: subtitle, isFocused: isFocused)
                .frame(width: theme.thumbWidth, alignment: .leading)
        }
        .frame(width: theme.thumbWidth, alignment: .topLeading)
    }
}

/// Caption under a shelf card: brighter and nudged down with the focus lift.
struct FinletTVShelfCaptionView: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let subtitle: String?
    let isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text.opacity(isFocused ? 1 : 0.78))
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.dim.opacity(isFocused ? 1 : 0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .truncationMode(.tail)
        // `.card` grows the art about 10% about its centre; follow it down
        // so the caption doesn't sit under the lifted edge.
        .offset(y: isFocused && !reduceMotion ? 30 : 0)
        .animation(.easeOut(duration: 0.18), value: isFocused)
        // Art-locked caption: bound like the shared card path rather than
        // letting a 16:9 frame's width ellipsize everything.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        // The button above already speaks every word of it.
        .accessibilityHidden(true)
    }
}

/// A 10-foot progress bar: thicker than the shared 5 pt one, on a dark
/// scrim so it reads over a bright still.
struct FinletTVShelfProgress: View {
    @Environment(\.theme) private var theme
    let fraction: Double

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                .frame(height: 44)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.28))
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(8, geo.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 8)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .accessibilityHidden(true)
    }
}

/// Reports the enclosing button's focus out of its label, where
/// `\.isFocused` is the only reliable signal under `.card`.
struct FinletTVFocusReporter: View {
    @Environment(\.isFocused) private var focused
    @Binding var isFocused: Bool

    var body: some View {
        Color.clear
            .onAppear { isFocused = focused }
            .onChange(of: focused) { _, now in isFocused = now }
    }
}

/// The long-press menu for a Home card.
struct FinletTVHomeCardMenu: ViewModifier {
    let item: MediaItem
    let actions: FinletTVHomeCardActions
    let onGoToShow: () -> Void
    let onPlayFromBeginning: () -> Void
    let onSetWatched: (Bool) -> Void
    let onRemove: () -> Void

    func body(content: Content) -> some View {
        if actions.isEmpty {
            content
        } else {
            content.contextMenu {
                if actions.goToShow {
                    Button("Go to Show", systemImage: "tv") { onGoToShow() }
                }
                if actions.playFromBeginning {
                    Button("Play from Beginning", systemImage: "backward.end.fill") { onPlayFromBeginning() }
                }
                if actions.markWatched {
                    Button("Mark as Watched", systemImage: "checkmark.circle") { onSetWatched(true) }
                }
                if actions.markUnwatched {
                    Button("Mark as Unwatched", systemImage: "circle") { onSetWatched(false) }
                }
                if actions.removeFromContinueWatching {
                    Button("Remove from Continue Watching", systemImage: "minus.circle", role: .destructive) {
                        onRemove()
                    }
                }
            }
        }
    }
}

/// Applies `modifier` when there is one.
struct OptionalModifier<M: ViewModifier>: ViewModifier {
    let modifier: M?

    func body(content: Content) -> some View {
        if let modifier {
            content.modifier(modifier)
        } else {
            content
        }
    }
}
