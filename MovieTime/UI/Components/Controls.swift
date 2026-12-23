import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - ShakeEffect (the "no" wiggle)

/// A horizontal shake driven by a counter: bump `animatableData` inside a
/// `withAnimation` and the view wobbles once. Used for a wrong PIN, a wrong
/// math answer, a locked profile, and a card whose item cannot play.
///
/// It lived in `MathGate.swift` until 2026-09-02, which read as gate-specific
/// and forced anything wanting a wiggle to import the gate.
struct ShakeEffect: GeometryEffect {
    var travel: CGFloat = 9
    var shakesPerUnit: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(
                translationX: travel * sin(animatableData * .pi * shakesPerUnit * 2),
                y: 0
            )
        )
    }
}

// MARK: - Haptics (gentle, centralized feedback for kid taps)

/// One place for haptics so every card and pill press feels alive without
/// being startling for small hands. Wired into `CardPressStyle`, which all
/// shared buttons use, so screens don't need per-tap calls.
///
/// tvOS does not support UIImpactFeedbackGenerator; those calls become no-ops.
public enum Haptics {
    #if os(iOS)
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    #endif

    /// Subtle tick on press-down of cards and buttons.
    public static func lightTap() {
        #if os(iOS)
        light.impactOccurred(intensity: 0.7)
        #endif
    }

    /// Squishier cue for "that didn't work" moments (e.g. tapping a card
    /// that isn't available offline).
    public static func softNudge() {
        #if os(iOS)
        soft.impactOccurred(intensity: 0.9)
        #endif
    }
}

// MARK: - DownloadButton (state machine: idle / queued / downloading / done / failed)

/// The download control's visual (circle + ring + glyph) without a Button
/// wrapper, so it can also serve as the label of a quality-picker `Menu`.
public struct DownloadGlyph: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How the *idle* (not yet saved) circle is drawn. Saving, saved, paused
    /// and failed always look the same, since their look carries status.
    public enum IdleStyle {
        /// Translucent glass with a hairline ring — reads over artwork and
        /// inside cards (episode rows, Downloads).
        case glass
        /// Flat `theme.card` circle with a dim glyph, exactly like the
        /// Favorite / Watched circles beside it on the Detail action row.
        case flat
    }

    public var phase: DownloadPhase?
    public var progress: Double
    public var size: CGFloat
    public var idleStyle: IdleStyle

    @State private var pulsing = false

    public init(
        phase: DownloadPhase?,
        progress: Double = 0,
        size: CGFloat = 44,
        idleStyle: IdleStyle = .glass
    ) {
        self.phase = phase
        self.progress = progress
        self.size = size
        self.idleStyle = idleStyle
    }

    private var isFlatIdle: Bool { phase == nil && idleStyle == .flat }

    public var body: some View {
        ZStack {
            // Background circle.
            switch phase {
            case .done:
                Circle().fill(theme.accent)
            case .failed:
                Circle().fill(Palette.alert)
            default:
                if isFlatIdle {
                    Circle().fill(theme.card)
                } else {
                    Circle().fill(theme.glass)
                    Circle().strokeBorder(theme.glassStroke, lineWidth: 1.5)
                }
            }

            // Progress ring while queued/downloading.
            if phase == .queued || phase == .downloading {
                Circle()
                    .stroke(Color.white.opacity(0.18), lineWidth: 4)
                    .padding(2)
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, progress)))
                    .stroke(theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(2)
                    .animation(.easeInOut(duration: 0.3), value: progress)
            }

            // Center glyph.
            switch phase {
            case nil:
                if isFlatIdle {
                    // 26 pt on a 60 pt circle / 21 pt on 50 — the Favorite and
                    // Watched glyph proportion.
                    Image(systemName: "arrow.down")
                        .font(.system(size: size * 0.43, weight: .semibold))
                        .foregroundColor(theme.dim)
                } else {
                    Image(systemName: "arrow.down")
                        .font(.system(size: size * 0.38, weight: .bold))
                        .foregroundColor(.white)
                }
            case .queued:
                // Reduce Motion: steady glyph instead of the opacity pulse.
                // Read reactively (Environment, not a one-shot onAppear
                // check) so flipping the setting mid-pulse takes effect.
                Image(systemName: "cloud.fill")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundColor(.white.opacity(pulsing ? 0.35 : 0.85))
                    .onAppear { startPulseIfAllowed() }
                    .onDisappear { pulsing = false }
                    .onChange(of: reduceMotion) { rm in
                        if rm {
                            // Replaces the repeatForever transaction.
                            withAnimation(.easeOut(duration: 0.2)) { pulsing = false }
                        } else {
                            startPulseIfAllowed()
                        }
                    }
            case .downloading:
                Text("\(Int((min(1, max(0, progress))) * 100))")
                    .font(theme.display(size * 0.27, weight: .semibold))
                    .foregroundColor(.white)
            case .paused:
                Image(systemName: "pause.fill")
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundColor(.white)
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.4, weight: .heavy))
                    .foregroundColor(theme.bg)
            case .failed:
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: size * 0.38, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
    }

    private func startPulseIfAllowed() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
            pulsing = true
        }
    }
}

public struct DownloadButton: View {
    public var phase: DownloadPhase?
    public var progress: Double
    public var size: CGFloat
    public var action: () -> Void

    public init(
        phase: DownloadPhase?,
        progress: Double = 0,
        size: CGFloat = 44,
        action: @escaping () -> Void
    ) {
        self.phase = phase
        self.progress = progress
        self.size = size
        self.action = action
    }

    private var label: String {
        switch phase {
        case .done: return "Saved"
        case .downloading: return "Downloading"
        case .queued: return "Waiting"
        case .paused: return "Paused"
        case .failed: return "Try again"
        case nil: return "Download"
        }
    }

    /// Live percentage while downloading (the TVDetail save pill's
    /// "Saving 45%" pattern, as an accessibilityValue — A11y 16).
    private var accessibilityValueText: String {
        guard phase == .downloading else { return "" }
        return "\(min(100, max(0, Int(progress * 100))))%"
    }

    public var body: some View {
        Button(action: action) {
            DownloadGlyph(phase: phase, progress: progress, size: size)
                // ≥44pt hit target even at the 38pt episode-row size.
                .frame(minWidth: max(size, 44), minHeight: max(size, 44))
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValueText)
        .accessibilityIdentifier("download-button")
    }
}

// MARK: - DownloadQualityMenu
// Tapping the download control opens this menu of quality tiers, each labelled
// with an estimated size; picking one starts that download. iOS only — tvOS 16
// has no SwiftUI Menu, so the tvOS detail screen uses an inline pill reveal.

#if os(iOS)
public struct DownloadQualityMenu<Label: View>: View {
    public var qualities: [DownloadQuality]
    /// Formatted size for a tier (e.g. "2.3 GB" / "~412 MB"), or nil to omit.
    public var sizeFor: (DownloadQuality) -> String?
    public var onSelect: (DownloadQuality) -> Void
    @ViewBuilder public var label: () -> Label

    public init(
        qualities: [DownloadQuality] = DownloadQuality.allCases,
        sizeFor: @escaping (DownloadQuality) -> String?,
        onSelect: @escaping (DownloadQuality) -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.qualities = qualities
        self.sizeFor = sizeFor
        self.onSelect = onSelect
        self.label = label
    }

    public var body: some View {
        Menu {
            ForEach(qualities, id: \.self) { quality in
                Button { onSelect(quality) } label: {
                    if let size = sizeFor(quality) {
                        Text("\(quality.displayName) — \(size)")
                    } else {
                        Text(quality.displayName)
                    }
                }
            }
        } label: {
            label()
        }
        .accessibilityIdentifier("download-quality-menu")
    }
}
#endif

// MARK: - KidProgressBar

public struct KidProgressBar: View {
    @Environment(\.theme) private var theme

    public var fraction: Double
    public var height: CGFloat

    public init(fraction: Double, height: CGFloat = 6) {
        self.fraction = fraction
        self.height = height
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(theme.accent)
                    .frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}

// MARK: - PillButton

public struct PillButton: View {
    public enum Style {
        case primary
        case secondary
    }

    @Environment(\.theme) private var theme

    public var label: String
    public var icon: String?
    public var style: Style
    /// False when the action itself speaks — `ReadAloud.speak` cancels the
    /// in-flight utterance, so a button that speaks its label AND whose
    /// action speaks clips the label mid-syllable. Exactly one speech
    /// should fire per tap.
    public var speaksLabel: Bool
    public var action: () -> Void

    public init(
        label: String,
        icon: String? = nil,
        style: Style = .primary,
        speaksLabel: Bool = true,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.icon = icon
        self.style = style
        self.speaksLabel = speaksLabel
        self.action = action
    }

    public var body: some View {
        Button {
            // Read-aloud coverage for pill labels — ReadAloud
            // itself gates on the setting and yields to VoiceOver.
            if speaksLabel {
                ReadAloud.shared.speak(label)
            }
            action()
        } label: {
            HStack(spacing: 9) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .bold))
                }
                Text(label)
                    .font(theme.display(18, weight: style == .primary ? .bold : .semibold))
            }
            .foregroundColor(style == .primary ? theme.bg : theme.text)
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .frame(minHeight: theme.mode == .kid ? 60 : nil)
            .background(
                // Pill for kids, rounded rect for grown-ups (oversized radii
                // clamp to a capsule).
                RoundedRectangle(cornerRadius: theme.buttonRadius, style: .continuous)
                    .fill(style == .primary ? theme.accent : theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.buttonRadius, style: .continuous)
                    .strokeBorder(style == .primary ? Color.clear : theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
    }
}

// MARK: - OnlinePill

public struct OnlinePill: View {
    @Environment(\.theme) private var theme

    public var isOnline: Bool
    /// Phone headers use the smaller pill from the iPhone design (7px dot,
    /// 11.5 text, tighter padding); the iPad keeps the original size.
    public var compact: Bool

    public init(isOnline: Bool, compact: Bool = false) {
        self.isOnline = isOnline
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            Circle()
                .fill(isOnline ? Palette.good : Palette.alert)
                .frame(width: compact ? 7 : 8, height: compact ? 7 : 8)
            if !compact {
                // Filled for STATE indicators (outline is for navigation) —
                // the SF Symbol weight rule (DS m7).
                Image(systemName: isOnline ? "icloud.fill" : "wifi.slash")
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(isOnline ? "Online" : "Offline")
                .font(theme.body(compact ? 11.5 : 14, weight: .bold))
        }
        .foregroundColor(isOnline ? theme.dim : Palette.alert)
        .padding(.horizontal, compact ? 11 : 14)
        .padding(.vertical, compact ? 7 : 8)
        .background(Capsule().fill(compact && !isOnline ? Palette.alert.opacity(0.16) : theme.surface))
        .overlay(Capsule().strokeBorder(compact && !isOnline ? Color.clear : theme.hairline, lineWidth: 1))
    }
}

// MARK: - OnlineStatusButton (OnlinePill + command-center popover)

/// The tappable form of `OnlinePill` used in screen headers: tapping it opens
/// a small command center — connection status with per-address reachability
/// and a "Check again" re-probe, plus quick actions (read-aloud toggle,
/// change-my-picture) that would otherwise hide behind the grown-up gate.
public struct OnlineStatusButton: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @State private var showDetails = false

    public var compact: Bool

    public init(compact: Bool = false) {
        self.compact = compact
    }

    public var body: some View {
        Button { showDetails = true } label: {
            OnlinePill(isOnline: !store.offline, compact: compact)
                // ≥44pt hit target — the compact pill renders ~28pt tall.
                .frame(minWidth: theme.mode == .kid ? 60 : 0,
                       minHeight: theme.mode == .kid ? 60 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(store.offline ? "Offline — connection details" : "Online — connection details")
        .accessibilityIdentifier("online-status")
        // popover(arrowEdge:) is iOS-only; tvOS falls back to a sheet.
        #if os(iOS)
        .popover(isPresented: $showDetails, arrowEdge: .top) {
            ConnectionDetailsPanel()
                .environmentObject(store)
                // On compact width (iPhone) the popover adapts to a sheet —
                // a half-height detent beats the awkward full-screen takeover
                // (iPhone m11). Real popovers (iPad) ignore detents.
                .presentationDetents([.medium])
        }
        #else
        .sheet(isPresented: $showDetails) {
            ConnectionDetailsPanel()
                .environmentObject(store)
        }
        #endif
    }
}

private struct ConnectionDetailsPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var checking = false

    /// Fixed 360pt inside a real popover (iPad); flexible when the popover
    /// has adapted to a compact-width sheet (iPhone m11).
    private var isCompactSheet: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let server = store.activeServer {
                HStack(spacing: 10) {
                    ConnectionDot(reachable: !store.offline)
                    Text(server.name)
                        .font(theme.display(19, weight: .semibold))
                        .foregroundColor(theme.text)
                    Spacer()
                }

                Text(statusLine)
                    .font(theme.body(14, weight: .semibold))
                    .foregroundColor(theme.dim)

                // Raw server addresses are grown-up material: the popover is
                // kid-reachable, so the per-address list (with URLs) only
                // renders for a grown-up profile. Kids keep the friendly
                // status line and the "Check again" button.
                if store.profile?.isGrownUp == true {
                    VStack(spacing: 8) {
                        ForEach(server.addresses) { address in
                            HStack(spacing: 10) {
                                ConnectionDot(reachable: store.connectionStates[address.id] ?? false)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(address.label)
                                            .font(theme.display(15, weight: .semibold))
                                            .foregroundColor(theme.text)
                                        if store.effectiveAddress?.id == address.id {
                                            Text("· in use")
                                                .font(theme.body(12, weight: .bold))
                                                .foregroundColor(theme.accent)
                                        }
                                    }
                                    Text(address.url.absoluteString)
                                        .font(theme.body(12, weight: .semibold))
                                        .foregroundColor(theme.dim)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(theme.card)
                            )
                        }
                    }
                }

                Button {
                    guard !checking else { return }
                    checking = true
                    Task {
                        await store.resolveConnection()
                        if !store.offline {
                            await store.refreshContent()
                        }
                        checking = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if checking {
                            ProgressView().tint(theme.bg).scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .bold))
                        }
                        Text(checking ? "Checking…" : "Check again")
                            .font(theme.display(15, weight: .semibold))
                    }
                    .foregroundColor(theme.bg)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Capsule().fill(theme.accent))
                }
                .buttonStyle(CardPressStyle())
            } else {
                Text("No server connected.")
                    .font(theme.body(15, weight: .semibold))
                    .foregroundColor(theme.dim)
            }

            quickActions
        }
        .padding(20)
        .frame(width: isCompactSheet ? nil : 360)
        // In the sheet form the panel fills the width and pins to the top;
        // the surface color must also fill the whole detent, not just the
        // content's bounds.
        .frame(
            maxWidth: isCompactSheet ? .infinity : nil,
            maxHeight: isCompactSheet ? .infinity : nil,
            alignment: .top
        )
        .background(theme.surface.ignoresSafeArea())
    }

    @Environment(\.dismiss) private var dismiss

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle()
                .fill(theme.hairline)
                .frame(height: 1)
                .padding(.vertical, 2)

            HStack(spacing: 12) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(theme.accent)
                    .frame(width: 24)
                Text("Read titles aloud")
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(theme.text)
                Spacer(minLength: 8)
                Toggle("", isOn: $store.settings.readAloud)
                    .labelsHidden()
                    .tint(theme.accent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)

            if let profile = store.profile {
                Button {
                    dismiss()
                    store.avatarPickerUser = profile
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "face.smiling.inverse")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .frame(width: 24)
                        Text("Change my picture")
                            .font(theme.body(15, weight: .bold))
                            .foregroundColor(theme.text)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(theme.dim)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("command-change-picture")
            }
        }
    }

    private var statusLine: String {
        if !store.networkAvailable {
            return "This \(AppCopy.deviceWord) isn't connected to the internet — downloads still work."
        }
        if store.effectiveAddress == nil {
            return "Your server isn't answering right now — downloads still work."
        }
        return "Connected and ready to stream."
    }
}

// MARK: - TagChip

public struct TagChip: View {
    @Environment(\.theme) private var theme

    public var name: String
    public var action: () -> Void

    public init(name: String, action: @escaping () -> Void) {
        self.name = name
        self.action = action
    }

    public var body: some View {
        let color = Palette.chipColor(for: name)
        Button(action: action) {
            Text(name)
                .font(theme.display(16, weight: .semibold))
                .foregroundColor(color)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Capsule().fill(color.opacity(0.22)))
                .frame(minWidth: theme.mode == .kid ? 60 : nil,
                       minHeight: theme.mode == .kid ? 60 : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
    }
}

// MARK: - ConnectionDot

public struct ConnectionDot: View {
    public var reachable: Bool

    public init(reachable: Bool) {
        self.reachable = reachable
    }

    public var body: some View {
        ZStack {
            Circle()
                .fill(reachable ? Palette.good : Palette.alert)
            // Shape cue on top of the color cue: a small slash when down.
            if !reachable {
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 11, height: 1.5)
                    .rotationEffect(.degrees(-45))
            }
        }
        .frame(width: 9, height: 9)
        .accessibilityElement()
        .accessibilityLabel(reachable ? "Connected" : "Not connected")
    }
}

// MARK: - SettingToggleRow

public struct SettingToggleRow: View {
    @Environment(\.theme) private var theme

    public var title: String
    public var subtitle: String?
    @Binding public var isOn: Bool

    public init(title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    public var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(theme.body(17, weight: .bold))
                    .foregroundColor(theme.text)
                if let subtitle {
                    Text(subtitle)
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(theme.accent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
        // One VoiceOver element so the switch is announced with its title
        // (and subtitle) instead of as an unnamed switch.
        .accessibilityElement(children: .combine)
    }
}

// MARK: - BackPill

public struct BackPill: View {
    @Environment(\.theme) private var theme
    /// Chevron follows Dynamic Type alongside the label.
    @ScaledMetric(relativeTo: .body) private var chevronSize: CGFloat = 15

    public var action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left")
                    .font(.system(size: min(chevronSize, 30), weight: .bold))
                Text("Back")
                    .font(theme.display(16, weight: .semibold))
            }
            .foregroundColor(theme.text)
            .padding(.horizontal, 18)
            .frame(minWidth: theme.mode == .kid ? 60 : nil,
                   minHeight: theme.mode == .kid ? 60 : 44)
            .contentShape(Rectangle())
            .background(Capsule().fill(theme.surface))
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
        }
        .buttonStyle(CardPressStyle())
        .hoverHighlight()
        .accessibilityLabel("Back")
    }
}

// MARK: - SectionTick (the little accent tick before row titles)

/// Parameterized by `scale`: 1.0 is the iPad's 10×26; the phone passes 0.8
/// (8×20), the TV 1.2 (12×32) — one component, three sizes (DS M4).
public struct SectionTick: View {
    public var color: Color
    public var scale: CGFloat

    public init(color: Color, scale: CGFloat = 1) {
        self.color = color
        self.scale = scale
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: 6 * scale, style: .continuous)
            .fill(color)
            .frame(width: 10 * scale, height: 26 * scale)
    }
}

// MARK: - Previews

struct Controls_Previews: PreviewProvider {
    struct ToggleHost: View {
        @State private var on = true
        var body: some View {
            SettingToggleRow(
                title: "Only download on Wi-Fi",
                subtitle: "Pause saving when on cellular",
                isOn: $on
            )
        }
    }

    static var previews: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 18) {
                DownloadButton(phase: nil, action: {})
                DownloadButton(phase: .queued, action: {})
                DownloadButton(phase: .downloading, progress: 0.62, size: 56, action: {})
                DownloadButton(phase: .done, action: {})
                DownloadButton(phase: .failed, action: {})
            }
            HStack(spacing: 14) {
                PillButton(label: "Play", icon: "play.fill", style: .primary, action: {})
                PillButton(label: "More", style: .secondary, action: {})
                BackPill(action: {})
            }
            HStack(spacing: 14) {
                OnlinePill(isOnline: true)
                OnlinePill(isOnline: false)
                ConnectionDot(reachable: true)
                ConnectionDot(reachable: false)
                SectionTick(color: AppTheme.playful.accent)
            }
            HStack(spacing: 12) {
                TagChip(name: "Adventure", action: {})
                TagChip(name: "Bedtime", action: {})
                TagChip(name: "Dinosaurs", action: {})
            }
            KidProgressBar(fraction: 0.45)
                .frame(width: 280)
            ToggleHost()
                .frame(width: 420)
        }
        .padding(40)
        .background(AppTheme.playful.bg)
        .environment(\.theme, .playful)
        .previewInterfaceOrientation(.landscapeLeft)
    }
}
