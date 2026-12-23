import SwiftUI

// MARK: - SavedEpisodesList
// The individual downloaded episodes of ONE series, as a list you can read:
// each row leads with the episode's own title, with its season/episode code,
// runtime and size underneath. Series tiles on the Downloads screens used to
// collapse everything into a single poster with no way in, so you could not
// see (or remove) one episode without going to the series page and hunting
// through every episode the server has.
//
// Shared by the iPad and iPhone Downloads screens; `compact` picks the phone
// metrics. The caller owns what removing means (confirmation, the kid
// parent-proof gate) — rows only report the tap.

struct SavedEpisodesList: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let seriesName: String
    /// This series' finished downloads, already filtered for the profile.
    let records: [DownloadRecord]
    let compact: Bool
    /// True for grown-ups or while a parent has unlocked Manage mode on the
    /// kid Saved screen. False hides destructive remove controls so kids don't
    /// stumble into parent PIN walls while picking an episode.
    var canManage: Bool = true
    var onBack: () -> Void
    var onShowPage: () -> Void
    var onRemoveEpisode: (DownloadRecord) -> Void
    var onRemoveAll: () -> Void

    private var sorted: [DownloadRecord] { records.sorted(by: DownloadDisplay.episodeOrder) }

    /// (season number, episodes) in order. A season header only renders when
    /// there is more than one to tell apart.
    private var seasons: [(season: Int?, records: [DownloadRecord])] {
        var order: [Int?] = []
        var buckets: [Int?: [DownloadRecord]] = [:]
        for record in sorted {
            let season = record.item.parentIndexNumber
            if buckets[season] == nil { order.append(season) }
            buckets[season, default: []].append(record)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    private var totalBytes: Int64 {
        records.reduce(0) { $0 + ($1.totalBytes ?? 0) }
    }

    private var summary: String {
        let count = theme.copy.savedEpisodeCount(records.count)
        guard theme.mode == .grownup, totalBytes > 0 else { return count }
        return "\(count) · \(ByteFormat.string(totalBytes))"
    }

    private var pad: CGFloat { compact ? PhoneMetrics.pad : Metrics.contentPadding }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                header
                let groups = seasons
                LazyVStack(alignment: .leading, spacing: compact ? 12 : 16) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        if groups.count > 1 {
                            Text(seasonLabel(group.season))
                                .font(theme.display(compact ? 15 : 20, weight: .semibold))
                                .foregroundColor(theme.dim)
                                .padding(.top, 6)
                        }
                        ForEach(group.records) { record in
                            row(record)
                        }
                    }
                }
                if compact { Spacer(minLength: PhoneMetrics.tabBarClearance) }
            }
            .padding(.horizontal, pad)
            .padding(.top, compact ? 10 : 30)
            .padding(.bottom, compact ? 0 : 50)
        }
        .background(theme.bg)
        .accessibilityIdentifier("saved-episodes-list")
    }

    private func seasonLabel(_ season: Int?) -> String {
        guard let season else { return "Episodes" }
        return season == 0 ? "Specials" : "Season \(season)"
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            if compact {
                Button(action: {
                    if store.readAloudActive { ReadAloud.shared.speak("Back") }
                    onBack()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .bold))
                        Text(theme.copy.backToDownloads)
                            .font(theme.body(13, weight: .bold))
                    }
                    .foregroundColor(theme.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("saved-episodes-back")
            } else {
                BackPill {
                    if store.readAloudActive { ReadAloud.shared.speak("Back") }
                    onBack()
                }
                .accessibilityIdentifier("saved-episodes-back")
            }

            Text(seriesName)
                .font(theme.display(compact ? 24 : 40, weight: theme.mode == .kid ? .semibold : .medium))
                .foregroundColor(theme.text)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(summary)
                .font(theme.body(compact ? 12 : 16, weight: .bold))
                .foregroundColor(theme.dim)

            if store.profileIsGrownUp || canManage {
                HStack(spacing: 10) {
                    if store.profileIsGrownUp {
                        chip(theme.copy.showPage, icon: "info.circle", tint: theme.accent, action: onShowPage)
                            .accessibilityIdentifier("saved-episodes-show-page")
                    }
                    if canManage {
                        chip(theme.copy.removeAllEpisodesAction(count: records.count),
                             icon: "trash", tint: theme.dim, action: onRemoveAll)
                            .accessibilityIdentifier("saved-episodes-remove-all")
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: compact ? 14 : 22)
        }
    }

    private func chip(_ label: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 12 : 14, weight: .bold))
                Text(label)
                    .font(theme.display(compact ? 13 : 16, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(tint)
            .padding(.horizontal, compact ? 14 : 18)
            .frame(minHeight: 44)
            .background(Capsule().fill(theme.card))
            .contentShape(Capsule())
        }
        .buttonStyle(CardPressStyle())
    }

    // MARK: Row

    private func row(_ record: DownloadRecord) -> some View {
        let item = record.item
        let title = DownloadDisplay.title(for: item)
        let thumbWidth: CGFloat = compact ? 118 : 190
        return HStack(alignment: .center, spacing: compact ? 12 : 18) {
            Button {
                if store.readAloudActive { ReadAloud.shared.speak(theme.copy.playItem(title)) }
                store.play(item)
            } label: {
                HStack(alignment: .center, spacing: compact ? 12 : 18) {
                    ItemImageView(
                        remoteURL: store.imageURL(for: item),
                        localURL: store.localImageURL(for: item),
                        seedText: item.seriesName ?? item.name,
                        aspect: Metrics.thumbAspect
                    )
                    .frame(width: thumbWidth)
                    .overlay {
                        ZStack {
                            Circle().fill(Color.black.opacity(0.42))
                            Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 2)
                            Image(systemName: "play.fill")
                                .font(.system(size: compact ? 13 : 18, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        .frame(width: compact ? 34 : 46, height: compact ? 34 : 46)
                    }
                    .overlay(alignment: .bottom) {
                        if let fraction = store.resumeFraction(for: item.id), fraction > 0 {
                            KidProgressBar(fraction: fraction, height: 4)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: theme.thumbRadius, style: .continuous))

                    VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(title)
                                .font(theme.display(compact ? 15 : 21, weight: .semibold))
                                .foregroundColor(theme.text)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            if store.isPlayed(item) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: compact ? 12 : 15, weight: .bold))
                                    .foregroundColor(Palette.good)
                                    .accessibilityLabel(AppCopy.watched)
                            }
                        }
                        let detail = DownloadDisplay.detailLine(
                            for: item,
                            bytes: theme.mode == .kid ? nil : record.totalBytes
                        )
                        if !detail.isEmpty {
                            Text(detail)
                                .font(theme.body(compact ? 11.5 : 15, weight: .bold))
                                .foregroundColor(theme.dim)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(theme.copy.playItem(title))
            .accessibilityIdentifier("saved-episode-play-\(item.id)")

            if canManage {
                Button {
                    onRemoveEpisode(record)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: compact ? 14 : 17, weight: .semibold))
                        .foregroundColor(theme.dim)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel(theme.copy.removeSavedEpisodeLabel(name: title))
                .accessibilityIdentifier("saved-episode-remove-\(item.id)")
            }
        }
        .padding(compact ? 10 : 14)
        .background(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(theme.card)
        )
    }
}
