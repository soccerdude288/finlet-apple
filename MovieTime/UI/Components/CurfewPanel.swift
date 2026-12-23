import SwiftUI

// MARK: - CurfewPanel (bedtime curfew wind-down screen)
// Full-screen overlay raised when `play()` lands outside a kid profile's
// allowed watch window. Hosted once by RootView (like the
// parent-proof modal). Friendly kid voice, one proof-gated override that
// grants a 1-hour session exemption and starts the blocked item.

struct CurfewPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            // Scrim: the panel owns the screen — nothing behind it invites
            // a tap.
            Palette.scrim(0.85).ignoresSafeArea()

            VStack(spacing: 22) {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundColor(theme.accent)
                    .accessibilityHidden(true)

                Text(theme.copy.curfewTitle)
                    .font(theme.display(34, weight: .semibold))
                    .foregroundColor(theme.text)
                    .multilineTextAlignment(.center)

                Text(theme.copy.curfewMessage)
                    .font(theme.body(18, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 12) {
                    PillButton(label: theme.copy.curfewOkay, icon: "moon.zzz.fill") {
                        store.dismissCurfewPanel()
                    }

                    // Proof-gated: the override is a parental decision. The
                    // proof modal renders ABOVE this panel in both roots.
                    Button {
                        store.requestParentProof(reason: theme.copy.curfewOverrideReason) {
                            store.grantCurfewException()
                        }
                    } label: {
                        Text(theme.copy.curfewOverride)
                            .font(theme.body(15, weight: .bold))
                            .foregroundColor(theme.dim)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("curfew-override")
                }
                .padding(.top, 8)
            }
            .padding(44)
            .frame(maxWidth: 560)
            .background(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .fill(theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                    .strokeBorder(theme.hairline, lineWidth: 1)
            )
            .padding(30)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("curfew-panel")
    }
}

// MARK: - CurfewTimeStepper (shared start/end control)
// −/+ 30-minute steppers around a time label — plain buttons so the one
// control works on iPhone, iPad, and tvOS (no DatePicker on tvOS).

struct CurfewTimeStepper: View {
    @Environment(\.theme) private var theme

    var label: String
    @Binding var minute: Int

    /// Step size in minutes.
    static let step = 30

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(theme.body(13, weight: .bold))
                .foregroundColor(theme.dim)
            stepButton(icon: "minus", by: -Self.step)
            Text(CurfewWindow.timeLabel(minute: minute))
                .font(theme.body(14, weight: .bold))
                .foregroundColor(theme.text)
                .frame(minWidth: 76)
                .accessibilityLabel("\(label) \(CurfewWindow.timeLabel(minute: minute))")
            stepButton(icon: "plus", by: Self.step)
        }
    }

    private func stepButton(icon: String, by step: Int) -> some View {
        Button {
            minute = CurfewWindow.stepped(minute: minute, by: step)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(theme.text)
                .frame(width: 34, height: 34)
                .background(Circle().fill(theme.card))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("\(label): \(icon == "plus" ? "later" : "earlier")")
    }
}
