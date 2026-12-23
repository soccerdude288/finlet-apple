import WidgetKit
import SwiftUI

// MARK: - Keep Watching widget (iOS Home Screen)
// Renders the shared App Group snapshot the app writes (TopShelfStore —
// the SAME snapshot, and the same fail-closed kid-safe filtering, as the
// Apple TV Top Shelf). This process owns no network session or credentials;
// it only reads the snapshot and fetches its (unauthenticated) poster
// thumbnails. Tapping routes back through finlet:// deep links, where the
// app's profile-selection and rating guards always re-run.

struct KeepWatchingItem: Identifiable {
    let id: String
    let title: String
    let deepLink: URL?
    let poster: UIImage?
}

struct KeepWatchingEntry: TimelineEntry {
    let date: Date
    let items: [KeepWatchingItem]
}

struct KeepWatchingProvider: TimelineProvider {
    /// Medium shows up to three tiles; small shows one.
    static func itemLimit(for family: WidgetFamily) -> Int {
        family == .systemSmall ? 1 : 3
    }

    func placeholder(in context: Context) -> KeepWatchingEntry {
        KeepWatchingEntry(date: Date(), items: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (KeepWatchingEntry) -> Void) {
        completion(loadEntry(limit: Self.itemLimit(for: context.family), posters: [:]))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<KeepWatchingEntry>) -> Void) {
        let limit = Self.itemLimit(for: context.family)
        Task {
            let raw = TopShelfStore.read()?.widgetItems(limit: limit) ?? []
            var posters: [String: UIImage] = [:]
            for item in raw {
                guard let urlString = item.imageURL, let url = URL(string: urlString),
                      let (data, _) = try? await URLSession.shared.data(from: url),
                      let image = UIImage(data: data)
                else { continue }
                posters[item.id] = image
            }
            let entry = loadEntry(limit: limit, posters: posters)
            completion(Timeline(
                entries: [entry],
                policy: .after(Date().addingTimeInterval(30 * 60))
            ))
        }
    }

    private func loadEntry(limit: Int, posters: [String: UIImage]) -> KeepWatchingEntry {
        let items = (TopShelfStore.read()?.widgetItems(limit: limit) ?? []).map { item in
            KeepWatchingItem(
                id: item.id,
                title: item.title,
                deepLink: URL(string: item.displayURL),
                poster: posters[item.id]
            )
        }
        return KeepWatchingEntry(date: Date(), items: items)
    }
}

// MARK: - Views

struct FinletWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: KeepWatchingEntry

    private let ink = Color(red: 0.07, green: 0.08, blue: 0.10)
    private let brass = Color(red: 0.85, green: 0.69, blue: 0.38)

    var body: some View {
        ZStack {
            ink
            if entry.items.isEmpty {
                emptyState
            } else if family == .systemSmall, let first = entry.items.first {
                singleTile(first)
                    .widgetURL(first.deepLink)
            } else {
                mediumRow
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles.tv.fill")
                .font(.system(size: 26, weight: .medium))
                .foregroundColor(brass)
            Text("Open Finlet to start watching")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .padding(12)
    }

    private func poster(_ item: KeepWatchingItem) -> some View {
        GeometryReader { geo in
            ZStack {
                if let image = item.poster {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [brass.opacity(0.45), ink],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                }
            }
        }
    }

    private func singleTile(_ item: KeepWatchingItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            poster(item)
            LinearGradient(
                colors: [.clear, .black.opacity(0.85)],
                startPoint: .center,
                endPoint: .bottom
            )
            Text(item.title)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)
                .padding(10)
        }
    }

    private var mediumRow: some View {
        HStack(spacing: 8) {
            ForEach(entry.items) { item in
                // Each tile deep-links to its own title. A tile whose URL
                // failed to parse renders as a plain (non-link) tile —
                // never a fabricated link to nowhere.
                if let deepLink = item.deepLink {
                    Link(destination: deepLink) {
                        tile(item)
                    }
                } else {
                    tile(item)
                }
            }
        }
        .padding(10)
    }

    private func tile(_ item: KeepWatchingItem) -> some View {
        singleTile(item)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Widget definition

struct KeepWatchingWidget: Widget {
    let kind = "FinletKeepWatching"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: KeepWatchingProvider()) { entry in
            FinletWidgetView(entry: entry)
        }
        .configurationDisplayName("Keep Watching")
        .description("Jump back into what you were watching.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct FinletWidgetBundle: WidgetBundle {
    var body: some Widget {
        KeepWatchingWidget()
    }
}
