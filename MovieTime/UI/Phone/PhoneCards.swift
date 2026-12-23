import SwiftUI

// MARK: - Phone metrics & shared pieces
// Phone layouts use 16px side padding and 12px row gaps; cards are smaller
// than the iPad's, and grown-up mode moves titles OUT of the art into a
// caption below it.

enum PhoneMetrics {
    /// `--pad` from the prototype: 16px side padding everywhere.
    static let pad: CGFloat = 16
    /// Gap between cards in a row / grid cells.
    static let gap: CGFloat = 12
    /// Extra scroll-bottom room so content clears the floating tab bar.
    static let tabBarClearance: CGFloat = 120
    /// Poster aspect (2:3). Thumb aspect lives in `Metrics.thumbAspect`
    /// (1.72:1) — the single token, no more per-platform duplicate.
    static let posterAspect: CGFloat = Metrics.posterAspect
}

// The scrim, grown-up caption, and download badge are the shared
// Components/Cards.swift pieces now (CardScrim / CardCaption /
// DownloadBadge) — the phone passes its own sizes.

// MARK: - PhonePosterCard (2:3 portrait)

struct PhonePosterCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var item: MediaItem
    /// nil → the mode's token width; `fluid` fills its grid cell instead.
    var width: CGFloat?
    var fluid = false
    /// False when the caller anchors overlays to the card frame (e.g. the
    /// Downloads tile's play chip) — the grown-up caption row would extend
    /// the bounds and the overlay would land on the title text. The in-art
    /// scrim renders instead so the name stays visible.
    var showsCaption = true
    var onTap: () -> Void

    private var record: DownloadRecord? { store.downloadState(for: item) }
    private var dimmed: Bool { store.offline && record?.phase != .done }
    private var watched: Bool { store.isPlayed(item) }

    private var kidSub: String? {
        if item.isSeries, let count = item.recursiveItemCount ?? item.childCount {
            return "\(count) episodes"
        }
        return item.runtimeMinutes.map { "\($0) min" }
    }

    private var grownSub: String? {
        if item.isSeries {
            let bits = [(item.recursiveItemCount ?? item.childCount).map { "\($0) ep" }, item.officialRating]
            let line = bits.compactMap { $0 }.joined(separator: " · ")
            return line.isEmpty ? nil : line
        }
        let bits = [item.productionYear.map(String.init), item.officialRating]
        let line = bits.compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    @State private var unavailableShakes: CGFloat = 0
    @State private var showUnavailableHint = false
    @State private var unavailableHintHideToken = 0

    /// Grown-up mode: title moves OUT of the art into a caption below.
    private var captions: Bool { theme.mode == .grownup && showsCaption }

    var body: some View {
        Button {
            if dimmed {
                signalUnavailable(
                    shakes: $unavailableShakes,
                    hint: $showUnavailableHint,
                    hideToken: $unavailableHintHideToken
                )
            } else {
                onTap()
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    ItemImageView(
                        remoteURL: store.imageURL(for: item),
                        localURL: store.localImageURL(for: item),
                        seedText: item.seriesName ?? item.name,
                        aspect: PhoneMetrics.posterAspect,
                        blurHash: item.primaryBlurHash
                    )
                    .overlay {
                        if !captions {
                            CardScrim(title: item.name, sub: kidSub,
                                      titleSize: 13, subSize: 10.5, hPad: 10, bPad: 9)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let fraction = store.resumeFraction(for: item.id), fraction > 0, !dimmed {
                            KidProgressBar(fraction: fraction, height: 4)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 8)
                        }
                    }
                    .overlay {
                        if dimmed {
                            ZStack {
                                Color(hex: 0x080604, opacity: 0.5)
                                VStack(spacing: 8) {
                                    Image(systemName: "wifi.slash")
                                        .font(.system(size: 22, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.85))
                                    if showUnavailableHint {
                                        UnavailableHintBubble()
                                    }
                                }
                            }
                        }
                    }

                    if let record {
                        DownloadBadge(phase: record.phase, progress: record.progress, size: 23)
                            .padding(7)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if watched, !dimmed {
                        WatchedBadge(size: 23)
                            .padding(7)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.posterRadius, style: .continuous))
                .shadow(color: .black.opacity(0.32), radius: 11, y: 8)

                if captions {
                    CardCaption(title: item.name, sub: grownSub, titleSize: 12.5, subSize: 11)
                }
            }
            .opacity(dimmed ? 0.45 : 1)
        }
        .buttonStyle(CardPressStyle(enabled: !dimmed))
        .modifier(ShakeEffect(travel: 5, animatableData: unavailableShakes))
        .markWatchedContextMenu(
            isWatched: watched,
            // Identity-gated: the profile, never the cosmetic mode.
            enabled: store.profileIsGrownUp && !dimmed,
            copy: theme.copy
        ) { store.setPlayed(item, played: $0) }
        .frame(width: fluid ? nil : (width ?? theme.posterWidth))
        .accessibilityLabel(item.name)
        .accessibilityValue(cardAccessibilityValue(
            // Speak what's shown: caption sub when the caption renders,
            // scrim sub otherwise.
            subText: captions ? grownSub : kidSub,
            resumeFraction: store.resumeFraction(for: item.id),
            downloadPhase: record?.phase,
            downloadProgress: record?.progress ?? 0,
            unavailable: dimmed,
            watched: watched
        ))
        .accessibilityHint(dimmed ? AppCopy.needsInternetHint : "")
        .accessibilityIdentifier("media-card")
    }
}

// MARK: - PhoneThumbCard (1.72:1 landscape with center play circle)

struct PhoneThumbCard: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    var item: MediaItem
    var width: CGFloat?
    var episode = false
    var onTap: () -> Void

    private var record: DownloadRecord? { store.downloadState(for: item) }
    private var dimmed: Bool { store.offline && record?.phase != .done }
    private var watched: Bool { store.isPlayed(item) }

    private var title: String {
        if episode || item.type == .episode, let index = item.indexNumber {
            return "\(index). \(item.name)"
        }
        return item.name
    }

    @State private var unavailableShakes: CGFloat = 0
    @State private var showUnavailableHint = false
    @State private var unavailableHintHideToken = 0

    var body: some View {
        Button {
            if dimmed {
                signalUnavailable(
                    shakes: $unavailableShakes,
                    hint: $showUnavailableHint,
                    hideToken: $unavailableHintHideToken
                )
            } else {
                onTap()
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    ItemImageView(
                        remoteURL: store.thumbImageURL(for: item),
                        localURL: store.localThumbImageURL(for: item),
                        seedText: item.seriesName ?? item.name,
                        aspect: Metrics.thumbAspect,
                        blurHash: item.thumbBlurHash
                    )
                    .overlay {
                        if theme.mode == .kid {
                            CardScrim(title: title, sub: item.runtimeMinutes.map { "\($0) min" },
                                      titleSize: 13, subSize: 10.5, hPad: 10, bPad: 9)
                        }
                    }
                    .overlay {
                        VStack(spacing: 6) {
                            ZStack {
                                Circle().fill(Color.black.opacity(0.42))
                                Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 2)
                                Image(systemName: dimmed ? "wifi.slash" : "play.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            .frame(width: 40, height: 40)
                            if showUnavailableHint {
                                UnavailableHintBubble()
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let fraction = store.resumeFraction(for: item.id), fraction > 0, !dimmed {
                            KidProgressBar(fraction: fraction, height: 4)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 8)
                        }
                    }

                    if let record {
                        DownloadBadge(phase: record.phase, progress: record.progress, size: 23)
                            .padding(7)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if watched, !dimmed {
                        WatchedBadge(size: 23)
                            .padding(7)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 8)

                if theme.mode == .grownup {
                    CardCaption(title: title, sub: item.runtimeMinutes.map { "\($0) min" },
                                titleSize: 12.5, subSize: 11)
                }
            }
            .opacity(dimmed ? 0.45 : 1)
        }
        .buttonStyle(CardPressStyle(enabled: !dimmed))
        .modifier(ShakeEffect(travel: 5, animatableData: unavailableShakes))
        .markWatchedContextMenu(
            isWatched: watched,
            // Identity-gated: the profile, never the cosmetic mode.
            enabled: store.profileIsGrownUp && !dimmed,
            copy: theme.copy
        ) { store.setPlayed(item, played: $0) }
        .frame(width: width ?? theme.thumbWidth)
        .accessibilityLabel(item.name)
        .accessibilityValue(cardAccessibilityValue(
            subText: item.runtimeMinutes.map { "\($0) min" },
            resumeFraction: store.resumeFraction(for: item.id),
            downloadPhase: record?.phase,
            downloadProgress: record?.progress ?? 0,
            unavailable: dimmed,
            watched: watched
        ))
        .accessibilityHint(dimmed ? AppCopy.needsInternetHint : "")
        .accessibilityIdentifier("media-card")
    }
}

// MARK: - Unavailable-card feedback
// `signalUnavailable(shakes:hint:hideToken:)` moved to Components/Cards.swift
// — the iPad cards share the exact same feedback now.

// MARK: - PhoneMediaRow (horizontal row with the mode's title treatment)

struct PhoneMediaRow<Content: View>: View {
    @Environment(\.theme) private var theme

    var title: String
    var items: [MediaItem]
    var accent: Color?
    @ViewBuilder var content: (MediaItem) -> Content

    var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if theme.mode == .kid {
                    HStack(spacing: 8) {
                        if let accent {
                            SectionTick(color: accent, scale: 0.8)
                        }
                        Text(title)
                            .font(theme.display(19, weight: .semibold))
                            .foregroundColor(theme.text)
                    }
                    .padding(.horizontal, PhoneMetrics.pad)
                } else {
                    Text(title.uppercased())
                        .font(theme.body(12.5, weight: .semibold))
                        .tracking(1.1)
                        .foregroundColor(theme.dim)
                        .padding(.horizontal, PhoneMetrics.pad)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: theme.mode == .kid ? 12 : 11) {
                        ForEach(items) { item in
                            content(item)
                        }
                    }
                    .padding(.horizontal, PhoneMetrics.pad)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                }
            }
            .padding(.bottom, theme.mode == .kid ? 12 : 10)
        }
    }
}

// MARK: - PhoneChip (kid: solid colored pill / grown: outlined chip + dot)

struct PhoneChip: View {
    @Environment(\.theme) private var theme

    var label: String
    var color: Color?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if theme.mode == .grownup, let color {
                    Circle().fill(color).frame(width: 8, height: 8)
                }
                Text(label)
                    .font(theme.mode == .kid
                        ? theme.display(13.5, weight: .semibold)
                        : theme.body(12.5, weight: .semibold))
            }
            .foregroundColor(theme.mode == .kid ? Brand.inkOnAccent : theme.text)
            .padding(.horizontal, theme.mode == .kid ? 16 : 13)
            .padding(.vertical, theme.mode == .kid ? 10 : 8)
            .background(
                RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                    .fill(theme.mode == .kid ? (color ?? theme.accent) : theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.mode == .kid ? 999 : 8, style: .continuous)
                    .strokeBorder(theme.mode == .kid ? Color.clear : theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(label)
    }
}

// MARK: - PhoneBackPill

struct PhoneBackPill: View {
    @Environment(\.theme) private var theme
    /// Chevron follows Dynamic Type alongside the label.
    @ScaledMetric(relativeTo: .body) private var chevronSize: CGFloat = 13
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left")
                    .font(.system(size: min(chevronSize, 26), weight: .bold))
                Text("Back")
                    .font(theme.body(13, weight: .bold))
            }
            .foregroundColor(theme.text)
            .padding(.leading, 12)
            .padding(.trailing, 15)
            // Visual pill stays compact; the tap target is ≥44pt.
            .frame(minHeight: 36)
            .background(Capsule().fill(theme.surface))
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Back")
        .accessibilityIdentifier("detail-back")
    }
}

// MARK: - PhoneOfflineBanner

struct PhoneOfflineBanner: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    private var count: Int {
        store.downloadsByID.values.filter { $0.phase == .done }.count
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Palette.alertSoft)
            Text("\(theme.copy.offlineTitle) \(theme.copy.offlineDetail(count: count))")
                .font(theme.body(12.5, weight: .semibold))
                .foregroundColor(theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(Palette.alert.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                        .strokeBorder(Palette.alert.opacity(0.25), lineWidth: 1)
                )
        )
        .padding(.horizontal, PhoneMetrics.pad)
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Storage text

extension AppStore {
    /// "0 GB" instead of ByteCountFormatter's odd "Zero KB" when empty.
    var storageUsedText: String {
        guard storageBytesUsed > 0 else { return "0 GB" }
        return ByteCountFormatter.string(fromByteCount: storageBytesUsed, countStyle: .file)
    }
}

// MARK: - Read-aloud toggle (small round header button, kid mode)

struct PhoneReadAloudButton: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    private var on: Bool { store.settings.readAloud }

    var body: some View {
        Button {
            store.settings.readAloud.toggle()
            ReadAloud.shared.enabled = store.readAloudActive
            if store.readAloudActive {
                ReadAloud.shared.speak("I'll read titles out loud")
            }
        } label: {
            Image(systemName: on ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(on ? theme.accent : theme.dim)
                .frame(width: 34, height: 34)
                .background(Circle().fill(on ? theme.railActive : theme.surface))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(on ? "Read titles aloud: on" : "Read titles aloud: off")
    }
}
