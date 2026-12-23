import SwiftUI

// MARK: - FinletCardContextMenu
// One long-press menu for every poster / thumb card.
// The 16 app's cards carry a single-verb menu — mark watched — from
// `Cards.swift`'s `markWatchedContextMenu`; the fork wants the whole verb set
// the detail screen offers, reachable without opening the detail screen.
//
// Two halves, on purpose:
//
//  1. `FinletCardVerb.verbs(for:…)` is PURE. It takes the facts a card can
//     read off the store — identity, favourite, watched, download phase,
//     resume, offline — and answers with an ordered verb list. Every rule
//     about who sees what lives here and is pinned by FinletTests, so a wrong
//     answer fails in a test instead of only in a long-press.
//  2. `finletCardContextMenu(item:)` maps each verb onto the AppStore verb
//     the detail screen already calls — `play`, `toggleFavorite`,
//     `setPlayed`, `requestDownload`, `resumeDownload`, `cancelOrDelete` —
//     and asks first before the one destructive verb, through the same
//     `FinletDetailRemoval` copy the detail screen raises.
//
// The identity rule is the detail screen's, verbatim: gated on the PROFILE (`store.profileIsGrownUp`), never on
// the cosmetic look. A kid profile gets play / download / favourite; the
// watched toggle is a grown-up verb only.

enum FinletCardVerb: String, Hashable, CaseIterable {
    case play
    case resume
    case favourite
    case unfavourite
    case markWatched
    case markUnwatched
    case goToSeries
    case download
    case resumeDownload
    /// Deletes a finished download or discards a partial one — the only
    /// verb that asks first.
    case removeDownload

    /// The verb that must be confirmed before it runs, and drawn with the
    /// destructive role so the menu itself says so.
    var isDestructive: Bool { self == .removeDownload }

    /// The menu for one card. Order is the order drawn: the primary verb
    /// first, the destructive verb last.
    ///
    /// - Parameters:
    ///   - isGrownUp: `store.profileIsGrownUp` — identity, not presentation.
    ///   - downloadPhase: `store.downloadState(for:)?.phase` — the aggregate
    ///     for a group, so a half-saved series reads as downloading.
    ///   - hasResume: a resume position is known for the item.
    ///   - offline: `store.offline`. An item that is not saved is locked
    ///     offline, exactly as its card is dimmed.
    static func verbs(
        for item: MediaItem,
        isGrownUp: Bool,
        isFavourite: Bool,
        isWatched: Bool,
        downloadPhase: DownloadPhase?,
        hasResume: Bool,
        offline: Bool
    ) -> [FinletCardVerb] {
        var verbs: [FinletCardVerb] = []
        let saved = downloadPhase == .done
        let locked = offline && !saved

        // A collection has no media of its own — the detail screen hides
        // Play for it too; playing happens from the member cards.
        if !item.isCollection && !locked {
            verbs.append(hasResume ? .resume : .play)
        }

        // `toggleFavorite` flips local state and then fires the server
        // call with `try?` — offline that call is lost and the heart
        // diverges from the server until the next full reload. The old
        // shared menu never offered a dimmed card anything; keep that.
        if !locked {
            verbs.append(isFavourite ? .unfavourite : .favourite)
        }

        if isGrownUp {
            verbs.append(isWatched ? .markUnwatched : .markWatched)
        }

        // An episode card (Continue Watching, Next Up, More like this) is
        // otherwise a dead end short of its own detail screen.
        if item.seriesId != nil && !item.isSeries {
            verbs.append(.goToSeries)
        }

        // The same branches FinletDetailActionRow.downloadTapped takes: a
        // first save or a retry downloads, a paused save continues, anything
        // else removes. Nothing new can be fetched offline, but a saved
        // file can always be removed. Kids and grown-ups both get this;
        // only the watched toggle stays grown-up-only.
        switch downloadPhase {
        case nil, .failed:
            if !offline { verbs.append(.download) }
        case .paused:
            if !offline { verbs.append(.resumeDownload) }
        case .queued, .downloading, .done:
            verbs.append(.removeDownload)
        }
        return verbs
    }

    // MARK: Labels

    /// Menu title. Copy comes from `AppCopy` wherever it already has the
    /// word, so the menu reads like the detail row it stands in for.
    func title(for item: MediaItem, phase: DownloadPhase?, copy: AppCopy) -> String {
        switch self {
        case .play: return "Play"
        case .resume: return "Resume"
        case .favourite: return "Add favorite"
        case .unfavourite: return "Remove favorite"
        case .markWatched: return copy.markWatched
        case .markUnwatched: return copy.markUnwatched
        case .goToSeries: return item.seriesName.map { "More from \($0)" } ?? "View series"
        case .download: return item.isGroup ? copy.saveAll : copy.save
        case .resumeDownload: return "Resume download"
        // The verb names what it does: a finished file is removed, a
        // partial one is stopped — the distinction FinletDetailRemoval
        // then spells out in the confirmation.
        case .removeDownload: return phase == .done ? "Remove download" : "Stop saving"
        }
    }

    var systemImage: String {
        switch self {
        case .play, .resume: return "play.fill"
        case .favourite: return "heart"
        case .unfavourite: return "heart.slash"
        case .markWatched: return "checkmark.circle"
        case .markUnwatched: return "minus.circle"
        case .goToSeries: return "tv"
        case .download: return "arrow.down.circle"
        case .resumeDownload: return "play.circle"
        case .removeDownload: return "trash"
        }
    }
}

// The view half needs FinletNavigation and FinletDetailRemoval, both of
// which the FinletTV target excludes (project.yml keeps a per-file exclude
// list for `Finlet/`, and a new file lands in that target by default). The
// tvOS fork has no long-press menu, so the whole view half is iOS-only —
// the same guard `Cards.swift` puts on its menu.
#if os(iOS)

extension View {
    /// The card context menu. Requires `AppStore` and `FinletNavigation` in
    /// the environment — every card host already injects both.
    ///
    /// The shared cards attach their own single-verb menu whenever
    /// `onToggleWatched` is non-nil; a call site that adopts this modifier
    /// passes `onToggleWatched: nil` so the two menus do not stack.
    ///
    /// - Parameter isDimmed: the same value the card itself was given. The
    ///   shared menu was `enabled: onToggleWatched != nil && !isDimmed`
    ///   (Cards.swift), so a dimmed, offline-unavailable card was inert to a
    ///   long-press; this keeps it that way — a dimmed card gets no menu.
    func finletCardContextMenu(item: MediaItem, isDimmed: Bool) -> some View {
        modifier(FinletCardContextMenu(item: item, isDimmed: isDimmed))
    }

    /// Hosts the ONE remove-download confirmation for every card menu under
    /// this view. Attach at a screen's root, never inside a lazy container:
    /// a `.confirmationDialog` hung on the card that raised it sits in a
    /// `LazyHStack`/`LazyVGrid` cell and is asked to present in the same
    /// runloop that is still dismissing the context menu — the case that
    /// has historically been swallowed. The Downloads screen's shape: one
    /// pending value, one dialog, on a view that is always mounted.
    func finletCardRemovalHost() -> some View {
        modifier(FinletCardRemovalHost())
    }
}

/// The pending confirmation a card menu hands up to its screen.
@MainActor
final class FinletCardRemovals: ObservableObject {
    @Published var pending: FinletDetailRemoval?
}

private struct FinletCardRemovalsKey: EnvironmentKey {
    static let defaultValue: FinletCardRemovals? = nil
}

extension EnvironmentValues {
    /// nil below no host: the card then falls back to its own dialog.
    var finletCardRemovals: FinletCardRemovals? {
        get { self[FinletCardRemovalsKey.self] }
        set { self[FinletCardRemovalsKey.self] = newValue }
    }
}

struct FinletCardRemovalHost: ViewModifier {
    @EnvironmentObject private var store: AppStore
    @StateObject private var removals = FinletCardRemovals()

    func body(content: Content) -> some View {
        content
            .environment(\.finletCardRemovals, removals)
            .finletRemovalDialog(removal: $removals.pending) { store.cancelOrDelete($0) }
    }
}

private extension View {
    /// The removal dialog, in one place so the host and the per-card
    /// fallback cannot drift from each other. Same buttons and copy as
    /// FinletDetailScreen's own dialog.
    func finletRemovalDialog(
        removal: Binding<FinletDetailRemoval?>,
        confirm: @escaping (MediaItem) -> Void
    ) -> some View {
        confirmationDialog(
            removal.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { removal.wrappedValue != nil },
                set: { if !$0 { removal.wrappedValue = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let value = removal.wrappedValue {
                Button(value.confirmLabel, role: .destructive) { confirm(value.target) }
                Button(value.cancelLabel, role: .cancel) {}
            }
        } message: {
            if let value = removal.wrappedValue { Text(value.message) }
        }
    }
}

struct FinletCardContextMenu: ViewModifier {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var nav: FinletNavigation
    @Environment(\.theme) private var theme
    @Environment(\.finletCardRemovals) private var removals

    let item: MediaItem
    let isDimmed: Bool

    /// Fallback only, for a card drawn under no `finletCardRemovalHost`.
    /// The three card screens all host one, so in the app this stays nil.
    @State private var localRemoval: FinletDetailRemoval?

    private var phase: DownloadPhase? { store.downloadState(for: item)?.phase }

    private var verbs: [FinletCardVerb] {
        FinletCardVerb.verbs(
            for: item,
            isGrownUp: store.profileIsGrownUp,
            isFavourite: store.isFavorite(item),
            isWatched: store.isPlayed(item),
            downloadPhase: phase,
            hasResume: (store.resumeFraction(for: item.id) ?? 0) > 0,
            offline: store.offline
        )
    }

    func body(content: Content) -> some View {
        // Read once per render: the store can change under a menu that is
        // already on screen, and a list that shifts while the finger is
        // down is worse than one a beat stale.
        let verbs = self.verbs
        let phase = self.phase
        // No menu at all for a dimmed card, or when the rules leave nothing
        // to offer — an empty `.contextMenu {}` still answers a long-press
        // with a lift and an empty sheet, which reads as broken.
        if isDimmed || verbs.isEmpty {
            content
        } else {
            content
                .contextMenu {
                    ForEach(verbs, id: \.self) { verb in
                        if verb.isDestructive && verbs.first != verb {
                            Divider()
                        }
                        Button(role: verb.isDestructive ? .destructive : nil) {
                            perform(verb)
                        } label: {
                            Label(
                                verb.title(for: item, phase: phase, copy: theme.copy),
                                systemImage: verb.systemImage
                            )
                        }
                        .accessibilityIdentifier("card-verb-\(verb.rawValue)")
                    }
                }
                .finletRemovalDialog(removal: $localRemoval) { store.cancelOrDelete($0) }
        }
    }

    // MARK: Verbs → store

    private func perform(_ verb: FinletCardVerb) {
        switch verb {
        case .play, .resume:
            // `AppStore.play` merges the resume position itself; Resume is
            // a label, not a second entry point.
            speak(item.name)
            store.play(item)
        case .favourite, .unfavourite:
            store.toggleFavorite(item)
        case .markWatched:
            store.setPlayed(item, played: true)
        case .markUnwatched:
            store.setPlayed(item, played: false)
        case .goToSeries:
            guard let seriesID = item.seriesId else { return }
            speak(item.seriesName ?? "Series")
            nav.push(.detail(itemID: seriesID))
        case .download:
            Task { await store.requestDownload(item) }
        case .resumeDownload:
            Task { await store.resumeDownload(item) }
        case .removeDownload:
            requestRemoval()
        }
    }

    /// Same arithmetic as FinletDetailScreen.requestRemoval, so the card
    /// and the detail screen ask the same question about the same item.
    private func requestRemoval() {
        let saved = store.downloadsByID.values
            .filter { $0.seriesID == item.id && $0.phase == .done }
            .count
        let value = FinletDetailRemoval.make(
            target: item,
            savedChildren: saved,
            isSaved: store.downloadsByID[item.id]?.phase == .done
        )
        speak(value.title)
        // The menu is still dismissing when this button fires. Set the
        // pending value on the next turn of the main queue so the host's
        // dialog presents after the menu has gone, not underneath it.
        let removals = self.removals
        Task { @MainActor in
            if let removals {
                removals.pending = value
            } else {
                localRemoval = value
            }
        }
    }

    private func speak(_ text: String) {
        guard store.readAloudActive else { return }
        ReadAloud.shared.speak(text)
    }
}

#endif
