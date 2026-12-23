import SwiftUI

/// Horizontal shelf for Home. Shared `MediaRow` carries iOS scroll-arrow
/// buttons that steal focus on the Siri Remote — this is the TV-safe wrap:
/// section header, LazyHStack of cards, `.focusSection()` so vertical moves
/// land on the nearest card.
struct FinletTVRow<Content: View>: View {
    @Environment(\.theme) private var theme

    let title: String
    let items: [MediaItem]
    var cardWidth: CGFloat?
    @ViewBuilder var content: (MediaItem) -> Content

    private var resolvedWidth: CGFloat { cardWidth ?? theme.posterWidth }

    var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 80)
                    .accessibilityAddTraits(.isHeader)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 36) {
                        ForEach(items) { item in
                            content(item)
                                .frame(width: resolvedWidth, alignment: .top)
                                .id(item.id)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.horizontal, 80)
                    // Room for two-line captions + focus lift without clipping.
                    .padding(.vertical, 20)
                }
            }
            .focusSection()
            .padding(.bottom, 20)
        }
    }
}
