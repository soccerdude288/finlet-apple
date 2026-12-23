import Foundation

// MARK: - FinletRoute
// The iOS 26 app's navigation path element.
//
// Deliberately NOT the shared `Route`: SwiftUI's `NavigationStack(path:)`
// requires Hashable, and `Route` carries whole `MediaItem` DTOs. Apple's
// guidance is that path elements stay small and ideally Codable so the path
// can be persisted and restored — so this carries identifiers, and screens
// resolve the item from the store. That also keeps `Hashable` off the shared
// model layer, where it would be conformance added purely for the fork.

public enum FinletRoute: Hashable, Codable {
    /// `rowKey` names which live card the zoom came from (a Home row, a
    /// grid, a Detail extras/similar/collection rail). Nil means no zoom
    /// source — Downloads links, deep links, Go-to-series — so the push
    /// stays the standard transition. Default keeps FinletTV and every
    /// existing `.detail(itemID:)` call site compiling unchanged.
    case detail(itemID: String, rowKey: String? = nil)
    case grid(title: String, kind: GridKindKey)
    case settingsSection(SettingsSection)
    /// The viewing report — a whole screen in the 16 app too. Pushed, not
    /// sheeted: a push stays inside the settings tab, so the gate's relock
    /// boundary (FinletSettingsGate) and the screen's own
    /// `settingsAccessGranted` re-check both keep covering it. A profile id
    /// narrows it to one kid; nil is the 16 app's all-profiles report, which
    /// is the only way a grown-up's own ledger is reachable. (Row curation
    /// is NOT a route: it is a staged editor with Save / Cancel, so it is a
    /// sheet — see FinletRowCurationSheet.)
    case viewingReport(userID: String?)
    /// Server state and the saved connections — Settings > Server.
    case serverConnections
    /// Everything one person is credited on. `name` titles
    /// the page before anything loads. Reached from cast tiles and grown-up
    /// Search, which are grown-up only; the list itself still goes through
    /// `AppStore.fetchPersonItems`, which is kid-filtered.
    case person(id: String, name: String)
    /// Everything from one studio, via `fetchStudioItems`.
    case studio(id: String, name: String)

    /// Source id for `matchedTransitionSource` / `.zoom` — one item in two
    /// overlapping rows must not share an id in the shared namespace.
    public static func zoomSourceID(itemID: String, rowKey: String) -> String {
        "\(rowKey)/\(itemID)"
    }
}

/// Hashable/Codable stand-in for `GridKind`, which carries associated values
/// that are not worth making Hashable on the shared type.
public enum GridKindKey: Hashable, Codable {
    case library(viewID: String, collectionType: String?)
    case tag(String)
    case genre(String)
    case favorites
    case everything
    case playlist(id: String)

    public var gridKind: GridKind {
        switch self {
        case let .library(viewID, collectionType):
            return .library(viewID: viewID, collectionType: collectionType)
        case let .tag(value): return .tag(value)
        case let .genre(value): return .genre(value)
        case .favorites: return .favorites
        case .everything: return .everything
        case let .playlist(id): return .playlist(id: id)
        }
    }
}

public enum SettingsSection: String, Hashable, Codable, CaseIterable {
    case playback
    case downloads
    case parental
    case appearance
    case about

    public var title: String {
        switch self {
        case .playback: return "Playback"
        case .downloads: return "Downloads"
        case .parental: return "Parental Controls"
        case .appearance: return "Appearance"
        case .about: return "About"
        }
    }

    public var symbol: String {
        switch self {
        case .playback: return "play.rectangle"
        case .downloads: return "arrow.down.circle"
        case .parental: return "lock.shield"
        case .appearance: return "paintpalette"
        case .about: return "info.circle"
        }
    }
}
