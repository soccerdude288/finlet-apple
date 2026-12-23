import SwiftUI

// MARK: - Empty states
// ContentUnavailableView is designed to BE the content area. Dropping it into
// a `List`/`Form` section renders it as an inset card floating under the
// title, which reads as a piece of content rather than as the absence of
// content — and on iPad, with all that width, it reads as a bug. Every empty
// state here therefore replaces the collection rather than sitting inside it.
//
// It stays scrollable so `.refreshable` still has somewhere to attach: the
// empty state is exactly where a pull-to-retry is most useful.

struct FinletEmptyState<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content
                .containerRelativeFrame(.vertical)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

// MARK: - Shared row

struct FinletItemRow: View {
    let item: MediaItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
            if let year = item.productionYear {
                Text(String(year))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
