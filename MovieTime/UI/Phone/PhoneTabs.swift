import Foundation

// MARK: - PhoneTab (the iPhone bottom tab bar model)
// Home · Browse · Saved ·
// Grown-ups. Each tab is a root route on AppStore's existing stack —
// switching tabs resets the stack (`switchSection`), pushes (`go`) keep the
// bar visible, and the active tab derives from the stack's ROOT route, so a
// detail screen pushed from Home still highlights Home.

public enum PhoneTab: String, CaseIterable, Equatable {
    case home
    case browse
    case saved
    case grownups

    /// The root route this tab resets the stack to.
    public var route: Route {
        switch self {
        case .home: return .home
        case .browse: return .browse
        case .saved: return .downloads
        case .grownups: return .settings
        }
    }

    /// Mode-dependent label (Saved/Downloads, Grown-ups/Settings, …).
    public func label(copy: AppCopy) -> String {
        switch self {
        case .home: return "Home"
        case .browse: return copy.browse
        case .saved: return copy.saved
        case .grownups: return copy.settings
        }
    }

    /// SF Symbol per tab. The grown-ups tab wears a lock in kid mode and a
    /// gear for the parent (copy.settingsIcon resolves that from the mode).
    public func icon(copy: AppCopy) -> String {
        switch self {
        case .home: return "house"
        case .browse: return "square.grid.2x2"
        case .saved: return "arrow.down.to.line"
        case .grownups: return copy.settingsIcon
        }
    }

    /// Which tab a stack ROOT route belongs to. Pushed routes (grid, detail)
    /// never appear at the root via the tab bar, but the UI-test start hooks
    /// can put browse-family roots there, so map everything sensibly.
    public static func tab(forRoot route: Route?) -> PhoneTab {
        switch route {
        case .home, .detail, nil: return .home
        case .browse, .search, .grid: return .browse
        case .downloads: return .saved
        case .settings: return .grownups
        }
    }
}
