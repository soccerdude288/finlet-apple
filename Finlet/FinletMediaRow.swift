import SwiftUI

// MARK: - FinletMediaRow
// One titled carousel of cards. The fork's native-feeling
// version: *drop MediaRow's big paging arrows
// for standard scroll physics + `.scrollTargetBehavior`*.
//
// It is not a rewrite of MediaRow so much as MediaRow minus its chrome.
// The shared one measures content width against row width to decide whether
// to show its own left/right arrows, and drives a `ScrollViewReader` to page
// between them — about 60 lines of state that exists to reimplement what a
// `ScrollView` already does, and that a trackpad, a swipe, or VoiceOver's
// own scrolling all bypass anyway.
//
// `.scrollTargetBehavior(.viewAligned)` gives the good half of paging back:
// a flick settles with a card at the leading edge instead of mid-poster.
// `.contentMargins` keeps the first and last card inset from the screen edge
// while letting the row scroll edge to edge under it, which is what the
// hand-built padding was approximating.
//
// MediaRow itself stays untouched. The 16 app is a frozen artifact that must
// keep building, and changing a component 94 screens deep to suit the fork is
// exactly the rot the one-repo structure exists to prevent.

struct FinletMediaRow<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let items: [MediaItem]
    /// nil → the mode's poster width; pass `theme.thumbWidth` for thumb rows.
    var cardWidth: CGFloat?
    @ViewBuilder let content: (MediaItem) -> Content

    /// A horizontal shelf cannot reflow the way a list can, so at
    /// accessibility type sizes the cards widen instead — the same factor
    /// `PosterCard` / `ThumbCard` apply to their own frame on the opt-in
    /// path (`CardDynamicTypeWidth`), so the slot and the card stay one
    /// width. Every card this row hosts opts in (`usesDynamicTypeCaption:
    /// true`); a card that did not
    /// would sit at its token width inside a wider slot.
    private var resolvedCardWidth: CGFloat {
        CardDynamicTypeWidth.width(token: cardWidth ?? theme.posterWidth, for: dynamicTypeSize)
    }

    /// Because the fork merges the phone and iPad screens into one view, it
    /// has to carry the spacing difference the 16 app got from having two.
    /// `Metrics.contentPadding` (40) / `Metrics.rowGap` (18) are the iPad
    /// baseline; `PhoneMetrics` answers 16 / 12 for compact width. Using the
    /// iPad numbers on an iPhone insets a 208pt card by 40 on each side and
    /// leaves the next one sliced awkwardly at the edge.
    ///
    /// Routed by SIZE CLASS, not idiom, matching `ShellLayout.resolve`: a
    /// compact window on an iPad should get the compact spacing too.
    private var isCompact: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    private var sidePadding: CGFloat { isCompact ? 16 : Metrics.contentPadding }
    private var cardGap: CGFloat { isCompact ? 12 : Metrics.rowGap }

    var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
                // A system text style, not a point size, and the primary
                // label colour rather than a per-row accent. The 16 app
                // tinted each row by kind — gold for Keep Watching, blue for
                // a Movies library, a hashed colour per tag — which is the
                // single loudest thing separating this from a shelf in the
                // TV app. Text styles also mean Dynamic Type works here for
                // free, which a fixed 17/20 never did.
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, sidePadding)
                    // The row title is a heading for VoiceOver's rotor, which
                    // is how a row is skipped rather than swiped through.
                    .accessibilityAddTraits(.isHeader)

                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: cardGap) {
                        ForEach(items) { item in
                            content(item)
                                .frame(width: resolvedCardWidth)
                                .scrollTransition(.interactive, axis: .horizontal) { effect, phase in
                                    effect
                                        .opacity(phase.isIdentity ? 1 : 0.82)
                                        .scaleEffect(phase.isIdentity ? 1 : 0.96)
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, sidePadding, for: .scrollContent)
            }
        }
    }
}

// MARK: - FinletChipRow
// Horizontal chip shelf for Browse genres / topics / playlists. Same size-
// class padding as FinletMediaRow so the shelves line up under Home.

struct FinletChipRow<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let title: String
    let values: [String]
    @ViewBuilder let content: (String) -> Content

    private var isCompact: Bool {
        ShellLayout.resolve(
            isCompactWidth: horizontalSizeClass.map { $0 == .compact },
            idiom: .current
        ) == .phone
    }

    private var chipGap: CGFloat { isCompact ? 8 : 10 }

    var body: some View {
        if values.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: isCompact ? 8 : 12) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: chipGap) {
                        ForEach(values, id: \.self) { value in
                            content(value)
                        }
                    }
                }
            }
        }
    }
}

struct FinletChipLabel: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        Group {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.fill.tertiary, in: Capsule())
    }
}
