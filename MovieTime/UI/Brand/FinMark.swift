import SwiftUI

// MARK: - "Playfin" logo mark
// One curved shape that reads as both a play button and a little fin.
// Exact geometry from the brand handoff (viewBox 0 0 120 120):
//
//   M40 24
//   C 68 38, 84 48, 96 58
//   C 98 59.5, 98 60.5, 96 62
//   C 84 72, 68 82, 40 96
//   C 37 97.5, 35 96, 36 93
//   C 46 68, 46 52, 36 27
//   C 35 24, 37 22.5, 40 24 Z

public struct FinMarkShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        // Fit the 120×120 design box into `rect`, centered.
        let scale = min(rect.width, rect.height) / 120
        let dx = rect.midX - 60 * scale
        let dy = rect.midY - 60 * scale
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: dx + x * scale, y: dy + y * scale)
        }

        var path = Path()
        path.move(to: pt(40, 24))
        path.addCurve(to: pt(96, 58), control1: pt(68, 38), control2: pt(84, 48))
        path.addCurve(to: pt(96, 62), control1: pt(98, 59.5), control2: pt(98, 60.5))
        path.addCurve(to: pt(40, 96), control1: pt(84, 72), control2: pt(68, 82))
        path.addCurve(to: pt(36, 93), control1: pt(37, 97.5), control2: pt(35, 96))
        path.addCurve(to: pt(36, 27), control1: pt(46, 68), control2: pt(46, 52))
        path.addCurve(to: pt(40, 24), control1: pt(35, 24), control2: pt(37, 22.5))
        path.closeSubpath()
        return path
    }
}

// MARK: - FinMarkTile (the squircle logo tile)

public struct FinMarkTile: View {
    public enum Variant: Equatable {
        /// White mark on the Sunset gradient (135deg, sun → coral). Primary.
        case sunset
        /// White mark on the Ocean gradient (135deg, lagoon → #5c8aff).
        case ocean
        /// Brass mark on ink — no gradient, quiet by design.
        case grownUp
        /// Solid mark, no tile background; works down to 18px.
        case mono(Color)
    }

    public var variant: Variant
    public var size: CGFloat
    /// Defaults to the ≈27% squircle radius from the icon spec.
    public var cornerRadius: CGFloat?

    public init(variant: Variant = .sunset, size: CGFloat, cornerRadius: CGFloat? = nil) {
        self.variant = variant
        self.size = size
        self.cornerRadius = cornerRadius
    }

    private var radius: CGFloat { cornerRadius ?? size * 0.27 }

    private var markColor: Color {
        switch variant {
        case .sunset, .ocean: return .white
        case .grownUp: return Brand.brass
        case .mono(let color): return color
        }
    }

    public var body: some View {
        ZStack {
            switch variant {
            case .sunset:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Brand.sunset)
            case .ocean:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Brand.ocean)
            case .grownUp:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Brand.ink)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
            case .mono:
                Color.clear
            }

            // ~65% of the tile, matching the icon spec (the 120-box already
            // carries the mark's optical padding).
            FinMarkShape()
                .fill(markColor)
                .frame(width: size * 0.64, height: size * 0.64)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Wordmark + lockup

/// "finlet", always lowercase. Kid: rounded semibold, tracking 0.8;
/// grown-up: sans medium, tracking 0.5.
public struct FinletWordmark: View {
    public var mode: UIMode
    public var size: CGFloat
    public var color: Color

    public init(mode: UIMode = .kid, size: CGFloat = 24, color: Color = .white) {
        self.mode = mode
        self.size = size
        self.color = color
    }

    public var body: some View {
        Text(verbatim: "finlet")
            .font(AppFont.display(size, weight: .semibold, mode: mode))
            .tracking(mode == .kid ? 0.8 : 0.5)
            .foregroundColor(color)
            .accessibilityLabel("Finlet")
    }
}

/// Horizontal brand lockup: logo tile + wordmark.
public struct BrandLockup: View {
    @Environment(\.theme) private var theme

    public var tileSize: CGFloat
    public var wordmarkSize: CGFloat

    public init(tileSize: CGFloat = 44, wordmarkSize: CGFloat = 26) {
        self.tileSize = tileSize
        self.wordmarkSize = wordmarkSize
    }

    public var body: some View {
        HStack(spacing: tileSize * 0.28) {
            FinMarkTile(
                variant: theme.mode == .grownup ? .grownUp : .sunset,
                size: tileSize
            )
            FinletWordmark(mode: theme.mode, size: wordmarkSize, color: theme.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Finlet")
    }
}

#if DEBUG
struct FinMark_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: 24) {
            FinMarkTile(variant: .sunset, size: 96)
            FinMarkTile(variant: .ocean, size: 96)
            FinMarkTile(variant: .grownUp, size: 96)
            FinMarkTile(variant: .mono(.white), size: 96)
        }
        .padding(40)
        .background(Color(hex: 0x131210))
        .previewLayout(.sizeThatFits)
    }
}
#endif
