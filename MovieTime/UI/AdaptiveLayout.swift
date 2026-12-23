import SwiftUI

// MARK: - Adaptive layout primitives
//
// Pure, unit-tested decisions for layout that must adapt to the environment:
// which shell to show (size class), how episodes group into seasons, and how
// wide grid cells actually are. Views stay thin; the rules live here.

// MARK: - Shell routing (size class → shell)

/// Which app shell to present. iPhone ALWAYS gets the phone tab-bar shell;
/// on iPad the HORIZONTAL SIZE CLASS decides — regular keeps the rail
/// shell, compact gets the phone layout, so the day iPad multitasking/
/// orientation unlock lands, a narrow Split View window routes correctly.
///
/// The phone idiom is deliberately NOT size-class-routed: Plus/Max iPhones
/// report REGULAR width in landscape (which the orientation gate permits
/// during playback) — routing them by size class would swap shells
/// mid-playback and strand the iPad rail on a phone.
///
/// Visual metrics (poster widths, radii — `ShapeTokens`) deliberately stay
/// keyed to `DeviceIdiom`: art sizes are a device-feel decision, not a
/// window-width one, and keeping them device-based means a future compact
/// iPad window gets phone NAVIGATION with iPad-appropriate touch targets.
public enum ShellLayout: Equatable {
    case phone
    case pad

    /// The routing rule. Size class only matters for the `.pad` idiom (the
    /// future-multitasking case this routing exists for); `isCompactWidth`
    /// is nil while SwiftUI hasn't resolved the size class yet (briefly
    /// true at launch) — an unresolved iPad stays on the pad shell so the
    /// first frame never flashes the wrong one.
    public static func resolve(isCompactWidth: Bool?, idiom: DeviceIdiom) -> ShellLayout {
        switch idiom {
        case .phone:
            return .phone
        case .pad:
            return isCompactWidth == true ? .phone : .pad
        case .tv:
            return .pad
        }
    }
}

// MARK: - Season grouping (episodes → seasons)

/// Episodes bucketed by `parentIndexNumber` (Jellyfin's season number).
/// Detail screens show a season picker when more than one group exists;
/// flat libraries (one group, or no season data at all) render exactly as
/// before.
public struct SeasonGroup: Equatable, Identifiable {
    /// The season number; nil when the server sent no `parentIndexNumber`.
    public var season: Int?
    public var episodes: [MediaItem]

    /// Stable ID for selection state ("s3", "s0", "none").
    public var id: String { season.map { "s\($0)" } ?? "none" }

    /// Display label. Season 0 is Jellyfin's specials bucket.
    public var label: String {
        guard let season else { return "Other" }
        return season == 0 ? "Specials" : "Season \(season)"
    }

    /// Bucket episodes by season, preserving the server's episode order
    /// within each season. Ordering: numbered seasons ascending, then
    /// Specials (season 0), then episodes with no season data — the
    /// convention every streaming app uses.
    public static func group(_ episodes: [MediaItem]) -> [SeasonGroup] {
        var order: [Int?] = []
        var buckets: [Int?: [MediaItem]] = [:]
        for episode in episodes {
            let key = episode.parentIndexNumber
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(episode)
        }
        let sorted = order.sorted { rank($0) < rank($1) }
        return sorted.map { SeasonGroup(season: $0, episodes: buckets[$0] ?? []) }
    }

    /// Sort rank: 1, 2, 3, …, Specials(0), unknown.
    private static func rank(_ season: Int?) -> Int {
        guard let season else { return Int.max }
        return season == 0 ? Int.max - 1 : season
    }

    /// The group a picker selection resolves to: the matching group, else
    /// the first (covers nil selection and a selection whose season vanished
    /// on refresh).
    public static func selected(in groups: [SeasonGroup], id: String?) -> SeasonGroup? {
        groups.first { $0.id == id } ?? groups.first
    }
}

// MARK: - Season picker row (iPad + phone; tvOS builds its own focusable row)

/// Horizontal row of season chips filtering the episode list. Only rendered
/// when >1 group exists (the caller checks).
struct SeasonPickerRow: View {
    @Environment(\.theme) private var theme

    var groups: [SeasonGroup]
    @Binding var selectedID: String?
    /// Phone sizes when true.
    var compact = false
    /// Called with the newly selected group (read-aloud hooks).
    var onSelect: ((SeasonGroup) -> Void)?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: compact ? 8 : 10) {
                ForEach(groups) { group in
                    chip(group, isSelected: SeasonGroup.selected(in: groups, id: selectedID)?.id == group.id)
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("season-picker")
    }

    private func chip(_ group: SeasonGroup, isSelected: Bool) -> some View {
        Button {
            selectedID = group.id
            onSelect?(group)
        } label: {
            Text(group.label)
                .font(theme.display(compact ? 13 : 16, weight: .semibold))
                .foregroundColor(isSelected ? Brand.inkOnAccent : theme.text)
                .padding(.horizontal, compact ? 14 : 18)
                .frame(minHeight: compact ? 34 : 40)
                .background(
                    // Pill for kids, rounded rect for grown-ups — the
                    // PillButton shape rule.
                    RoundedRectangle(cornerRadius: theme.buttonRadius, style: .continuous)
                        .fill(isSelected ? theme.accent : theme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.buttonRadius, style: .continuous)
                        .strokeBorder(isSelected ? Color.clear : theme.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel(group.label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("season-\(group.id)")
    }
}

// MARK: - Expandable synopsis toggle (iPad + phone detail)

/// Whether a synopsis is long enough to earn a More/Less toggle. A cheap
/// character heuristic (measuring true truncation needs a second laid-out
/// Text) — the threshold sits under 3 rendered lines at the detail type
/// sizes, so a clamped synopsis always has its toggle; a rare short-text
/// "More" that reveals nothing new is harmless.
public func synopsisWantsToggle(_ text: String, threshold: Int = 140) -> Bool {
    text.count > threshold
}

/// The line limit a detail synopsis renders with. The character heuristic
/// above assumes 1.0× type — at accessibility Dynamic Type sizes a
/// "short" synopsis can still exceed 3 rendered lines, which would clamp
/// it with NO toggle to expand (unreachable text). Rule: clamped-without-
/// toggle must be impossible — at AX sizes a toggle-less synopsis renders
/// unclamped instead.
public func synopsisLineLimit(
    expanded: Bool,
    wantsToggle: Bool,
    isAccessibilitySize: Bool,
    clamp: Int = 3
) -> Int? {
    if expanded { return nil }
    if !wantsToggle && isAccessibilitySize { return nil }
    return clamp
}

struct SynopsisToggle: View {
    @Environment(\.theme) private var theme
    @Binding var expanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
        } label: {
            Text(expanded ? "Less" : "More")
                .font(theme.body(15, weight: .bold))
                .foregroundColor(theme.accent)
                // ≥44pt hit target without visually inflating the link.
                .frame(minWidth: 44, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel(expanded ? "Show less of the description" : "Show the full description")
        .accessibilityIdentifier("synopsis-toggle")
    }
}

// MARK: - Poster grid column math (kill the ragged gutters — iPad 12)

/// `.adaptive` grid cells stretch to fill the row, but a fixed-width
/// `PosterCard` inside a stretched cell leaves a ragged gutter on every
/// row's right edge. Instead: compute how many columns fit, size the cells
/// exactly, and hand the REAL cell width to the poster so art fills the
/// grid edge-to-edge at any window width.
public enum PosterGridLayout {
    public static func columns(
        availableWidth: CGFloat,
        minCardWidth: CGFloat,
        gap: CGFloat
    ) -> (count: Int, cellWidth: CGFloat) {
        guard availableWidth > 0, minCardWidth > 0 else { return (1, minCardWidth) }
        let count = max(1, Int(((availableWidth + gap) / (minCardWidth + gap)).rounded(.down)))
        let cellWidth = ((availableWidth - gap * CGFloat(count - 1)) / CGFloat(count)).rounded(.down)
        return (count, max(cellWidth, 1))
    }
}

/// Session cache of the last measured grid width per screen kind. A fresh
/// mount seeds its `@State` width from here, so returning to a screen skips
/// the one-frame `.adaptive` fallback pop before the probe reports; the
/// live measurement still wins the moment layout runs (rotation, resize).
public enum GridWidthCache {
    public enum ScreenKind: String {
        case grid, search, downloads
    }

    private static var widths: [ScreenKind: CGFloat] = [:]

    /// The last measured width for this screen kind; 0 when never measured
    /// (callers treat 0 as "fall back to `.adaptive`", same as before).
    public static func width(for kind: ScreenKind) -> CGFloat {
        widths[kind] ?? 0
    }

    public static func note(_ width: CGFloat, for kind: ScreenKind) {
        guard width > 0 else { return }
        widths[kind] = width
    }
}

/// Reports the width this view is laid out at (via a background
/// GeometryReader, so it never changes the view's own sizing).
public extension View {
    func measureWidth(_ width: Binding<CGFloat>) -> some View {
        background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { width.wrappedValue = geo.size.width }
                    .onChange(of: geo.size.width) { width.wrappedValue = $0 }
            }
        )
    }
}

// MARK: - Pointer hover (iPad trackpad/mouse — no-ops on tvOS)

public extension View {
    /// `.hoverEffect(.lift)` for cards: the pointer morphs and the card
    /// gently lifts. iOS-only — this file compiles into tvOS too.
    @ViewBuilder func hoverLift() -> some View {
        #if os(iOS)
        self.hoverEffect(.lift)
        #else
        self
        #endif
    }

    /// `.hoverEffect(.highlight)` for pills, chips, and rail items.
    @ViewBuilder func hoverHighlight() -> some View {
        #if os(iOS)
        self.hoverEffect(.highlight)
        #else
        self
        #endif
    }

    /// Hardware Escape triggers this button (iOS keyboards; no-op on tvOS).
    @ViewBuilder func escapeCancels() -> some View {
        #if os(iOS)
        self.keyboardShortcut(.cancelAction)
        #else
        self
        #endif
    }
}
