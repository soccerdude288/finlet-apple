import SwiftUI
import UIKit

// MARK: - Design tokens ("Brand" + "Grown-up mode")
//
// Every consumer resolves tokens through the active `UIMode` (kid / grownup)
// plus, in kid mode, the chosen kid theme (cozy / playful / dark). RootView
// computes `AppTheme.resolve(mode:kidThemeName:)` and injects it via the
// `\.theme` environment; views read colors, fonts, shapes, and copy off it:
//
//     theme.bg / theme.accent / …           colors
//     theme.display(22) / theme.body(15)    mode-aware fonts
//     theme.posterRadius / theme.buttonRadius / theme.shape  mode+idiom shapes
//     theme.copy.keepWatching               mode-dependent copy (Copy.swift)

// MARK: - Brand color (fixed, mode-independent)

public enum Brand {
    public static let sun = Color(hex: 0xFFCF3D)
    public static let coral = Color(hex: 0xFF7EC7)
    public static let lagoon = Color(hex: 0x5CC7FF)
    public static let deep = Color(hex: 0x1B1640)
    /// Saved / online / success.
    public static let kelp = Color(hex: 0x2BD07A)
    /// Offline / alerts.
    public static let buoy = Color(hex: 0xFF7A5C)

    // Grown-up neutrals.
    public static let inkDeep = Color(hex: 0x131210)
    public static let ink = Color(hex: 0x232019)
    public static let brass = Color(hex: 0xCFA572)
    public static let slate = Color(hex: 0x8FB3C7)
    public static let terracotta = Color(hex: 0xB9806B)
    public static let bone = Color(hex: 0xECE8E0)

    /// Near-black ink for text/glyphs sitting ON an accent fill (the
    /// prototype's `#1a1410`). One token — replaces the 0x1A1410 / 0x141210 /
    /// 0x0A1208 / 0x16130F variants that had drifted apart per platform.
    public static let inkOnAccent = Color(hex: 0x1A1410)

    /// Primary mark gradient (135deg, sun → coral).
    public static let sunset = LinearGradient(
        colors: [sun, coral], startPoint: .topLeading, endPoint: .bottomTrailing
    )
    /// Ocean alternate (135deg, lagoon → #5c8aff).
    public static let ocean = LinearGradient(
        colors: [lagoon, Color(hex: 0x5C8AFF)], startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

// MARK: - AppTheme

public struct AppTheme: Equatable {
    public var name: String
    /// Which presentation mode this theme belongs to — fonts, shapes, and
    /// copy all key off it.
    public var mode: UIMode
    public var bg: Color
    public var surface: Color
    public var card: Color
    public var rail: Color
    public var railActive: Color
    public var accent: Color
    public var accent2: Color
    public var dim: Color
    public var text: Color
    public var hairline: Color

    public static let playful = AppTheme(
        name: "playful",
        mode: .kid,
        bg: Color(hex: 0x1B1640),
        surface: Color(hex: 0x262056),
        card: Color(hex: 0x2F2966),
        rail: Color(hex: 0x15102F),
        railActive: Color(hex: 0x3A3480),
        accent: Color(hex: 0xFFCF3D),
        accent2: Color(hex: 0xFF7EC7),
        dim: Color(hex: 0xB4AEE0),
        text: Color(hex: 0xF3F0FF),
        hairline: Color.white.opacity(0.08)
    )

    public static let cozy = AppTheme(
        name: "cozy",
        mode: .kid,
        bg: Color(hex: 0x1A1410),
        surface: Color(hex: 0x241C16),
        card: Color(hex: 0x2C231B),
        rail: Color(hex: 0x160F0B),
        railActive: Color(hex: 0x3A2C20),
        accent: Color(hex: 0xFF8A5C),
        accent2: Color(hex: 0xFF5E8A),
        dim: Color(hex: 0xB8A892),
        text: Color(hex: 0xF5EFE9),
        hairline: Color.white.opacity(0.06)
    )

    public static let dark = AppTheme(
        name: "dark",
        mode: .kid,
        bg: Color(hex: 0x0E0F12),
        surface: Color(hex: 0x16181D),
        card: Color(hex: 0x1C1F26),
        rail: Color(hex: 0x0A0B0E),
        railActive: Color(hex: 0x262A33),
        accent: Color(hex: 0x5CC7FF),
        accent2: Color(hex: 0x5C8AFF),
        dim: Color(hex: 0x9AA3B2),
        text: Color(hex: 0xEEF1F6),
        hairline: Color.white.opacity(0.06)
    )

    /// The fixed grown-up palette — refined, low-chroma, quiet by design.
    /// Only the accent is tweakable (Brass default / Slate / Terracotta).
    public static let grownUp = AppTheme.grownUp(accent: .brass)

    /// Grown-up palette with the chosen accent alternate applied.
    public static func grownUp(accent: GrownUpAccent) -> AppTheme {
        let accentColor: Color
        switch accent {
        case .brass: accentColor = Brand.brass
        case .slate: accentColor = Brand.slate
        case .terracotta: accentColor = Brand.terracotta
        }
        return AppTheme(
            name: "grownup",
            mode: .grownup,
            bg: Brand.inkDeep,
            surface: Color(hex: 0x1B1916),
            card: Brand.ink,
            rail: Color(hex: 0x0E0D0B),
            railActive: Color(hex: 0x2E2A23),
            accent: accentColor,
            accent2: Color(hex: 0x9DB4C0),
            dim: Color(hex: 0xA59D8F),
            text: Brand.bone,
            hairline: Color.white.opacity(0.07)
        )
    }

    /// The kid themes a profile can pick between.
    public static let all: [AppTheme] = [.playful, .cozy, .dark]

    public static func named(_ name: String) -> AppTheme {
        all.first { $0.name == name } ?? .playful
    }

    /// THE theme entry point: kid mode honors the chosen kid theme; grown-up
    /// mode is the fixed grown-up palette with the chosen accent alternate.
    public static func resolve(
        mode: UIMode,
        kidThemeName: String,
        grownUpAccent: GrownUpAccent = .brass
    ) -> AppTheme {
        switch mode {
        case .kid: return .named(kidThemeName)
        case .grownup: return .grownUp(accent: grownUpAccent)
        }
    }
}

// MARK: - Mode-aware fonts (resolved through the theme)

public extension AppTheme {
    /// Display: SF Rounded (≈Fredoka) for kids, SF Pro at calmer weights
    /// for grown-ups. Big titles, row titles, buttons. `cap` overrides the
    /// role's Dynamic Type ceiling — card components pass
    /// `AppFont.cardMaxScale` so art-locked layouts keep their clamp.
    func display(_ size: CGFloat, weight: Font.Weight = .semibold, cap: CGFloat? = nil) -> Font {
        AppFont.display(size, weight: weight, mode: mode, cap: cap)
    }

    /// Body/UI text: SF Rounded (≈Nunito) for kids, SF Pro
    /// (≈Instrument Sans) for grown-ups.
    func body(_ size: CGFloat, weight: Font.Weight = .semibold, cap: CGFloat? = nil) -> Font {
        AppFont.body(size, weight: weight, mode: mode, cap: cap)
    }

    /// Semantic conveniences so screens don't invent sizes.
    func title(_ size: CGFloat = 22, weight: Font.Weight = .semibold) -> Font {
        display(size, weight: weight)
    }

    func caption(_ size: CGFloat = 13, weight: Font.Weight = .semibold) -> Font {
        body(size, weight: weight)
    }

    /// Mode-dependent copy (Keep Watching vs Continue Watching, …).
    var copy: AppCopy { AppCopy(mode: mode) }
}

// MARK: - Glass tokens (translucent controls over video/art)

public extension AppTheme {
    /// Fill for translucent "glass" circle buttons and chips drawn over
    /// video or artwork (the white-opacity family the player screens used).
    var glass: Color { Color.white.opacity(0.16) }
    /// Hairline stroke that pairs with `glass`.
    var glassStroke: Color { Color.white.opacity(0.22) }
}

// MARK: - Shape tokens (radii / widths per mode + idiom)

/// Which device family the tokens are sized for. The README tokens table
/// gives iPhone and TV values; the iPad values are the original iPad-handoff
/// metrics (kid) and a step between phone and TV (grown).
public enum DeviceIdiom {
    case phone
    case pad
    case tv

    public static var current: DeviceIdiom {
        #if os(tvOS)
        return .tv
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
        #endif
    }
}

public struct ShapeTokens: Equatable {
    public var posterRadius: CGFloat
    public var thumbRadius: CGFloat
    public var panelRadius: CGFloat
    public var cardRadius: CGFloat
    /// Buttons: pill (an effectively-infinite radius renders as a capsule)
    /// for kids, rounded rect for grown-ups.
    public var buttonRadius: CGFloat
    public var posterWidth: CGFloat
    public var thumbWidth: CGFloat

    /// "radius 999" from the design tokens — clamps to a capsule.
    public static let pill: CGFloat = 999

    public static func resolve(mode: UIMode, idiom: DeviceIdiom) -> ShapeTokens {
        switch (mode, idiom) {
        case (.kid, .phone):
            return ShapeTokens(posterRadius: 16, thumbRadius: 14, panelRadius: 22, cardRadius: 18,
                               buttonRadius: pill, posterWidth: 122, thumbWidth: 236)
        case (.grownup, .phone):
            return ShapeTokens(posterRadius: 8, thumbRadius: 8, panelRadius: 14, cardRadius: 12,
                               buttonRadius: 10, posterWidth: 102, thumbWidth: 208)
        case (.kid, .pad):
            return ShapeTokens(posterRadius: 22, thumbRadius: 18, panelRadius: 30, cardRadius: 20,
                               buttonRadius: pill, posterWidth: 172, thumbWidth: 300)
        case (.grownup, .pad):
            return ShapeTokens(posterRadius: 10, thumbRadius: 10, panelRadius: 16, cardRadius: 14,
                               buttonRadius: 12, posterWidth: 150, thumbWidth: 270)
        case (.kid, .tv):
            return ShapeTokens(posterRadius: 24, thumbRadius: 20, panelRadius: 28, cardRadius: 22,
                               buttonRadius: pill, posterWidth: 238, thumbWidth: 420)
        case (.grownup, .tv):
            return ShapeTokens(posterRadius: 10, thumbRadius: 10, panelRadius: 16, cardRadius: 14,
                               buttonRadius: 14, posterWidth: 206, thumbWidth: 380)
        }
    }
}

public extension AppTheme {
    /// All shape tokens for this mode on the current device.
    var shape: ShapeTokens { ShapeTokens.resolve(mode: mode, idiom: .current) }

    // Flat conveniences for the most common reads.
    var posterRadius: CGFloat { shape.posterRadius }
    var thumbRadius: CGFloat { shape.thumbRadius }
    var panelRadius: CGFloat { shape.panelRadius }
    var cardRadius: CGFloat { shape.cardRadius }
    var buttonRadius: CGFloat { shape.buttonRadius }
    var posterWidth: CGFloat { shape.posterWidth }
    var thumbWidth: CGFloat { shape.thumbWidth }
}

// MARK: - Shared scalars (iPad-handoff layout baseline)

public enum Metrics {
    public static let contentPadding: CGFloat = 40
    public static let posterRadius: CGFloat = 22
    public static let thumbRadius: CGFloat = 18
    public static let cardRadius: CGFloat = 20
    public static let panelRadius: CGFloat = 30
    public static let posterWidth: CGFloat = 172
    public static let posterWidthLarge: CGFloat = 200
    public static let rowGap: CGFloat = 18
    public static let gridGap: CGFloat = 22
    /// Poster aspect ratio (width : height).
    public static let posterAspect: CGFloat = 2.0 / 3.0
    /// Thumb aspect per the design tokens (1.72:1) — the single source;
    /// PhoneMetrics used to carry a duplicate while iPad/TV drifted to 16:9.
    public static let thumbAspect: CGFloat = 1.72
}

public enum Palette {
    /// Status colors.
    public static let good = Brand.kelp
    public static let alert = Brand.buoy
    /// Softer alert tint for icons/text on dark surfaces (offline banner
    /// glyphs, danger pill text) — the 0xFF9A7C the platforms each inlined.
    public static let alertSoft = Color(hex: 0xFF9A7C)

    /// The near-black card/scrim overlay family (0x0A0806 / 0x080604 had
    /// drifted apart) — one warm near-black at the caller's opacity.
    public static func scrim(_ opacity: Double) -> Color {
        Color(hex: 0x0A0806, opacity: opacity)
    }

    /// Accent color per library collection type (Movies / TV / Home Videos
    /// section ticks) — was copy-pasted into all three Home screens.
    public static func libraryAccent(collectionType: String) -> Color? {
        switch collectionType {
        case "movies": return Color(hex: 0x5CC7FF)
        case "tvshows": return Color(hex: 0x5DDF8E)
        case "homevideos": return Color(hex: 0xFFB43D)
        default: return nil
        }
    }

    /// Category chip colors keyed by tag/genre name (lowercased).
    public static let chips: [String: Color] = [
        "adventure": Color(hex: 0x5CC7FF),
        "adventures": Color(hex: 0x5CC7FF),
        "funny": Color(hex: 0xFFB43D),
        "comedy": Color(hex: 0xFFB43D),
        "animals": Color(hex: 0x5DDF8E),
        "animal friends": Color(hex: 0x5DDF8E),
        "bedtime": Color(hex: 0x9B8CFF),
        "space": Color(hex: 0x7B9CFF),
        "dinosaurs": Color(hex: 0xFF9A5C),
        "music": Color(hex: 0xFF7EC7),
        "food": Color(hex: 0xFFD45C),
        "family": Color(hex: 0xFF8A5C),
        "robots": Color(hex: 0x7ADFE0),
    ]

    public static func chipColor(for name: String) -> Color {
        if let exact = chips[name.lowercased()] { return exact }
        // Stable fallback so every tag keeps the same color between launches.
        let fallbacks: [Color] = [
            Color(hex: 0x5CC7FF), Color(hex: 0xFFB43D), Color(hex: 0x5DDF8E),
            Color(hex: 0x9B8CFF), Color(hex: 0xFF7EC7), Color(hex: 0xFFD45C),
        ]
        let idx = abs(name.lowercased().hashValue) % fallbacks.count
        return fallbacks[idx]
    }

    /// Avatar gradients cycle through these kid-friendly pairs.
    public static let avatarGradients: [(Color, Color)] = [
        (Color(hex: 0xFF8A5C), Color(hex: 0xFF5E8A)),
        (Color(hex: 0x5CC7FF), Color(hex: 0x5C8AFF)),
        (Color(hex: 0x9B8CFF), Color(hex: 0x6C5CFF)),
        (Color(hex: 0x5DDF8E), Color(hex: 0x2BB673)),
        (Color(hex: 0xFFB43D), Color(hex: 0xFF8A5C)),
    ]

    /// Friendly character per profile, in picker order (kid pass: avatars are
    /// recognizable characters, not initials).
    public static let avatarCharacters = ["🦊", "🐙", "🦉", "🐸", "🐼", "🦁", "🐰", "🐢"]
}

// MARK: - Typography roles
// Kid: SF Rounded (≈Fredoka display / Nunito body).
// Grown-up: SF Pro (≈Instrument Sans) throughout — display weights soften a
// step so titles read calm rather than chunky. (The original New York serif
// display read as default-browser Times at control sizes and was dropped.)
// Prefer the `theme.display/body` accessors; the raw functions exist for the
// rare non-themed context (and previews).

public enum AppFont {
    // MARK: Dynamic Type role caps
    // Body/settings/detail text follows the user's Dynamic Type up to 2.0×
    // the design size; display text (big titles, hero type) is tighter so
    // headline layouts survive; card-internal text passes `cardMaxScale`
    // explicitly, keeping fixed-metric art layouts on the original clamp.
    public static let minScale: CGFloat = 0.9
    public static let displayMaxScale: CGFloat = 1.5
    public static let bodyMaxScale: CGFloat = 2.0
    /// The clamp for text baked into fixed-size card art (scrims, captions,
    /// badges) — the original 1.35× ceiling.
    public static let cardMaxScale: CGFloat = 1.35

    public static func display(
        _ size: CGFloat,
        weight: Font.Weight = .semibold,
        mode: UIMode = .kid,
        cap: CGFloat? = nil
    ) -> Font {
        // .largeTitle is unavailable on tvOS; use .title1 as the closest equivalent.
        #if os(tvOS)
        let style: UIFont.TextStyle = .title1
        #else
        let style: UIFont.TextStyle = .largeTitle
        #endif
        let resolved = scaled(size, relativeTo: style, cap: cap ?? displayMaxScale)
        switch mode {
        case .kid:
            return .system(size: resolved, weight: weight, design: .rounded)
        case .grownup:
            return .system(size: resolved, weight: grownupWeight(weight), design: .default)
        }
    }

    public static func body(
        _ size: CGFloat,
        weight: Font.Weight = .semibold,
        mode: UIMode = .kid,
        cap: CGFloat? = nil
    ) -> Font {
        let resolved = scaled(size, relativeTo: .body, cap: cap ?? bodyMaxScale)
        switch mode {
        case .kid:
            return .system(size: resolved, weight: weight, design: .rounded)
        case .grownup:
            return .system(size: resolved, weight: weight, design: .default)
        }
    }

    /// Softens the chunky kid display weights for grown-up mode. Only the
    /// bold-and-up tiers step down: .semibold stays put so display text
    /// never renders lighter than body text (which defaults to .semibold).
    private static func grownupWeight(_ weight: Font.Weight) -> Font.Weight {
        switch weight {
        case .heavy, .black, .bold: return .semibold
        default: return weight
        }
    }

    /// Scales a design point size with the user's Dynamic Type setting via
    /// UIFontMetrics, clamped per role (see the caps above) so fixed-metric
    /// layouts don't explode while readable text keeps growing.
    private static func scaled(
        _ size: CGFloat,
        relativeTo style: UIFont.TextStyle,
        cap: CGFloat
    ) -> CGFloat {
        clamped(rawScaled: UIFontMetrics(forTextStyle: style).scaledValue(for: size), size: size, cap: cap)
    }

    /// The pure clamp rule (exposed for tests): never below `minScale`×,
    /// never above `cap`× the design size.
    public static func clamped(rawScaled: CGFloat, size: CGFloat, cap: CGFloat) -> CGFloat {
        min(max(rawScaled, size * minScale), size * cap)
    }
}

// MARK: - Helpers

public extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue: AppTheme = .playful
}

public extension EnvironmentValues {
    var theme: AppTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}
