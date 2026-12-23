import SwiftUI

// MARK: - EmptyStateView
// The shared empty/failed surface for grids, search, and detail sections —
// one icon tile, a title, an optional hint, and an optional CTA (retry on
// failure, a nudge elsewhere). Radii and type come from `\.theme`; copy comes
// from the caller (kid/grown variants via theme.copy).
// `compact` is the phone-sized rendering; the default fits iPad.

struct EmptyStateView: View {
    @Environment(\.theme) private var theme

    var icon: String
    var title: String
    var hint: String? = nil
    var ctaLabel: String? = nil
    var compact = false
    var ctaAction: (() -> Void)? = nil

    /// Icon glyph + tile follow Dynamic Type — @ScaledMetric on the
    /// base sizes; the frame scales with the glyph so it never clips.
    @ScaledMetric(relativeTo: .body) private var iconScale: CGFloat = 1

    var body: some View {
        let clampedScale = min(iconScale, 2)
        VStack(spacing: compact ? 12 : 22) {
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(theme.card)
                .frame(
                    width: (compact ? 72 : 110) * clampedScale,
                    height: (compact ? 72 : 110) * clampedScale
                )
                .overlay(
                    Image(systemName: icon)
                        .font(.system(size: (compact ? 28 : 44) * clampedScale, weight: .semibold))
                        .foregroundColor(theme.dim)
                )
                // Decorative — the title and hint carry the meaning; VoiceOver
                // reading "wifi slash, image" first is noise.
                .accessibilityHidden(true)

            Text(title)
                .font(theme.display(compact ? 17 : 24, weight: .semibold))
                .foregroundColor(theme.text)
                .multilineTextAlignment(.center)

            if let hint {
                Text(hint)
                    .font(theme.body(compact ? 12.5 : 16, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: compact ? 280 : 360)
            }

            if let ctaLabel, let ctaAction {
                Button(action: ctaAction) {
                    Text(ctaLabel)
                        .font(theme.display(compact ? 14 : 17, weight: .semibold))
                        .foregroundColor(Brand.inkOnAccent)
                        .padding(.horizontal, compact ? 22 : 30)
                        .frame(minWidth: theme.mode == .kid ? 60 : nil,
                               minHeight: theme.mode == .kid ? 60 : (compact ? 44 : 54))
                        .contentShape(Rectangle())
                        .background(Capsule().fill(theme.accent))
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("empty-state-cta")
                .padding(.top, compact ? 2 : 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 40 : 70)
        .padding(.horizontal, 30)
    }
}

// MARK: - RefreshFailedChip
// Additive "couldn't refresh — try again" notice shown OVER still-visible
// cached content when a refresh fails. The full-bleed failed state
// (EmptyStateView) is reserved for having nothing cached to render at all —
// a failed refresh must never blank content that's already on screen.

struct RefreshFailedChip: View {
    @Environment(\.theme) private var theme

    var compact = false
    var retry: () -> Void

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: compact ? 13 : 15, weight: .semibold))
                .foregroundColor(theme.dim)
                .accessibilityHidden(true)
            Text(theme.copy.refreshFailedNotice)
                .font(theme.body(compact ? 12 : 14, weight: .semibold))
                .foregroundColor(theme.dim)
            Button(action: retry) {
                Text(theme.copy.tryAgain)
                    .font(theme.display(compact ? 12 : 14, weight: .semibold))
                    .foregroundColor(theme.accent)
                    // Kid-sized target without growing the chip visually.
                    .frame(minWidth: theme.mode == .kid ? 60 : nil,
                           minHeight: theme.mode == .kid ? 60 : (compact ? 32 : 36))
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityIdentifier("refresh-failed-retry")
        }
        .padding(.horizontal, compact ? 12 : 16)
        .padding(.vertical, compact ? 4 : 6)
        .background(Capsule().fill(theme.surface))
        .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
    }
}
