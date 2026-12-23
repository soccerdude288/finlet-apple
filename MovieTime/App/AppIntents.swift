#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation

// MARK: - Siri / App Intents (iOS 16, in-app)
// Two deliberately small intents: "Continue watching" and "Play <title>".
// Both open the app (foreground — no background playback attempt) and route
// through the store's `finlet://` deep-link path, so every invocation gets
// the same profile-selection stash/replay and rating guards as a Top Shelf
// or widget tap. Siri is a convenience door, never a side door.
//
// KNOWN LIMITATION (cold launch): `FinletMediaQuery` resolves titles
// against the LIVE store (deliberately — never a parallel index that could
// drift from the rating rules). When Siri runs the query in a cold-launched
// process, the store has no session/rows yet, so "Play <title>" matching is
// only as good as a warm app; a cold "Continue watching" stashes the deep
// link and resolves after the session enters. This is accepted:
// fixing it would mean a Siri-owned title index with its own kid-safety
// story.

/// Opens the app and resumes the most recent Keep Watching item (else the
/// first Next Up episode). The pick happens inside the deep-link replay —
/// see `AppStore.continueWatchingTarget` — so a cold Siri launch waits for
/// the session and fresh rows.
struct ContinueWatchingIntent: AppIntent {
    static var title: LocalizedStringResource = "Continue Watching"
    static var description = IntentDescription("Picks up where you left off in Finlet.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await AppComposition.store.openDeepLink(URL(string: "finlet://continue")!)
        return .result()
    }
}

/// A library title Siri can name. Backed by the live store (same visibility
/// filtering as every screen) — never a parallel index.
struct FinletMediaEntity: AppEntity, Identifiable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Title"
    static var defaultQuery = FinletMediaQuery()

    var id: String
    var title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct FinletMediaQuery: EntityStringQuery {
    /// How many matches Siri is offered per lookup.
    static let matchLimit = 12

    @MainActor
    func entities(for identifiers: [String]) async throws -> [FinletMediaEntity] {
        let store = AppComposition.store
        var found: [FinletMediaEntity] = []
        for id in identifiers {
            guard let item = try? await store.api.item(id: id) else { continue }
            await store.resolveSeriesRatings(for: [item])
            guard !store.isBlocked(item) else { continue }
            found.append(FinletMediaEntity(id: item.id, title: item.name))
        }
        return found
    }

    @MainActor
    func entities(matching string: String) async throws -> [FinletMediaEntity] {
        let store = AppComposition.store
        guard case .success(let results) = await store.fetchSearch(string) else { return [] }
        // The same visibility rule as the search screens — a kid's Siri
        // must not offer blocked titles.
        return store.visibleItems(results)
            .prefix(Self.matchLimit)
            .map { FinletMediaEntity(id: $0.id, title: $0.name) }
    }

    @MainActor
    func suggestedEntities() async throws -> [FinletMediaEntity] {
        let store = AppComposition.store
        let items = store.homeRows
            .first { $0.kind == .keepWatching }?
            .items ?? []
        return store.visibleItems(items)
            .prefix(6)
            .map { FinletMediaEntity(id: $0.id, title: $0.name) }
    }
}

/// "Play <title> in Finlet" — opens the app and plays the picked title via
/// the guarded play deep link (group items resolve to the right episode
/// through the normal `play()` path).
struct PlayFinletMediaIntent: AppIntent {
    static var title: LocalizedStringResource = "Play"
    static var description = IntentDescription("Plays a movie or show from your Finlet library.")
    static var openAppWhenRun = true

    @Parameter(title: "Title")
    var media: FinletMediaEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$media)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = URL(string: "finlet://play/\(media.id)") {
            await AppComposition.store.openDeepLink(url)
        }
        return .result()
    }
}

/// App Shortcuts phrases so both intents work by voice with no user setup.
struct FinletShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueWatchingIntent(),
            phrases: [
                "Continue watching in \(.applicationName)",
                "Keep watching in \(.applicationName)",
            ]
        )
        AppShortcut(
            intent: PlayFinletMediaIntent(),
            phrases: [
                "Play \(\.$media) in \(.applicationName)",
                "Watch \(\.$media) in \(.applicationName)",
            ]
        )
    }
}
#endif
