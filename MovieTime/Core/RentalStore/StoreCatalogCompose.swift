import Foundation

// MediaItem → CatalogEntry digestion. Pure and total: the caller (AppStore)
// is responsible for running visibleItems FIRST — by the time items reach
// this composer they are already access-filtered (gate on identity), and the
// ratingRank here only feeds the STRICTER kids-placement curation rule.

extension CatalogEntry {
    public static func make(from item: MediaItem, isFavorite: Bool) -> CatalogEntry {
        CatalogEntry(
            id: item.id,
            title: item.name,
            sortTitle: sortTitle(for: item.name),
            genres: item.genres ?? [],
            ratingRank: item.officialRating.flatMap { ParentalRating.rank(for: $0) },
            premiereYear: item.productionYear,
            isFavorite: isFavorite,
            blurHash: item.primaryBlurHash,
            primaryImageTag: item.imageTags?["Primary"],
            kind: kind(for: item.type),
            addedAt: item.created?.timeIntervalSince1970,
            lastPlayedAt: item.userData?.lastPlayed?.timeIntervalSince1970
        )
    }

    private static func kind(for type: JellyfinItemType) -> CatalogKind {
        switch type {
        case .movie: return .movie
        case .series: return .series
        default: return .other
        }
    }

    /// Rental-store shelf order ignores leading articles, like every video
    /// store's hand-written dividers did.
    public static func sortTitle(for title: String) -> String {
        let upper = title.uppercased()
        for article in ["THE ", "AN ", "A "] where upper.hasPrefix(article) {
            return String(upper.dropFirst(article.count))
        }
        return upper
    }
}
