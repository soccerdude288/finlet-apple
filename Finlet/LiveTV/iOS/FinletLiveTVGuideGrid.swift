import SwiftUI

// MARK: - Guide grid (iOS / iPadOS)
//
// Channels × time in one 2-D ScrollView, with the time header and the
// channel column pinned OUTSIDE it and following its offset — the same shape
// as FinletTV's grid, for touch. The offset lives in its own small object
// that only the header and the column observe, so a scroll redraws those two
// strips, not every programme cell.
//
// Sizes come from the width class: an iPhone gets a narrow channel column
// (logo and number) and about 75 minutes across; an iPad gets the channel's
// name too and two and a half hours across a landscape screen.

struct FinletLiveTVGuideMetrics {
    let rowHeight: CGFloat
    let channelColumnWidth: CGFloat
    let headerHeight: CGFloat
    let pointsPerMinute: CGFloat
    let logoSize: CGSize
    let showsChannelName: Bool

    static let compact = FinletLiveTVGuideMetrics(
        rowHeight: 68,
        channelColumnWidth: 78,
        headerHeight: 34,
        pointsPerMinute: 4,
        logoSize: CGSize(width: 52, height: 30),
        showsChannelName: false
    )

    static let regular = FinletLiveTVGuideMetrics(
        rowHeight: 80,
        channelColumnWidth: 210,
        headerHeight: 38,
        pointsPerMinute: 6.5,
        logoSize: CGSize(width: 72, height: 44),
        showsChannelName: true
    )

    func x(for date: Date, from start: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / 60) * pointsPerMinute
    }

    func date(atX x: CGFloat, from start: Date) -> Date {
        start + TimeInterval(x / pointsPerMinute * 60)
    }
}

@MainActor
private final class FinletLiveTVGuideScroll: ObservableObject {
    @Published var offset: CGPoint = .zero
}

struct FinletLiveTVGuideGrid: View {
    @ObservedObject var guide: FinletLiveTVGuideModel
    /// The channels to show (the guide's, possibly filtered by search).
    let channels: [LiveTVChannel]
    let now: Date
    /// Bumped by the toolbar's Now button.
    let jumpToNow: Int
    let tune: (LiveTVChannel) -> Void
    let select: (LiveTVChannel, LiveTVGuideCell) -> Void
    /// The right edge of what is on screen, so the guide can page right.
    let visibleThrough: (Date) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @StateObject private var scroll = FinletLiveTVGuideScroll()
    @State private var position = ScrollPosition()

    private var metrics: FinletLiveTVGuideMetrics {
        horizontalSizeClass == .regular ? .regular : .compact
    }

    private var from: Date { guide.windowStart }
    private var to: Date {
        max(guide.loadedThrough, guide.windowStart + LiveTVSchedule.slot * 4)
    }

    var body: some View {
        let m = metrics
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                FinletLiveTVGuideDayLabel(scroll: scroll, metrics: m, from: from, now: now)
                    .frame(width: m.channelColumnWidth)
                FinletLiveTVGuideTimeHeader(scroll: scroll, metrics: m, from: from, to: to, now: now)
            }
            .frame(height: m.headerHeight)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }

            HStack(spacing: 0) {
                FinletLiveTVGuideChannelColumn(scroll: scroll, metrics: m, channels: channels, tune: tune)
                    .frame(width: m.channelColumnWidth)
                    .overlay(alignment: .trailing) { Divider() }
                grid(m)
            }
        }
    }

    // MARK: Grid

    private func grid(_ m: FinletLiveTVGuideMetrics) -> some View {
        let width = m.x(for: to, from: from)
        return ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(channels) { channel in
                    FinletLiveTVGuideRow(
                        channel: channel,
                        programs: guide.programs(for: channel.id),
                        from: from,
                        to: to,
                        now: now,
                        metrics: m,
                        select: select
                    )
                    .frame(width: width, height: m.rowHeight, alignment: .leading)
                }
            }
            .overlay(alignment: .topLeading) {
                if now >= from, now < to {
                    Rectangle()
                        .fill(Color.red)
                        .frame(width: 2, height: CGFloat(channels.count) * m.rowHeight)
                        .offset(x: m.x(for: now, from: from) - 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGRect.self) { geometry in
            CGRect(
                x: geometry.contentOffset.x + geometry.contentInsets.leading,
                y: geometry.contentOffset.y + geometry.contentInsets.top,
                width: geometry.containerSize.width,
                height: geometry.containerSize.height
            )
        } action: { _, visible in
            let offset = CGPoint(x: max(0, visible.minX), y: max(0, visible.minY))
            if offset != scroll.offset { scroll.offset = offset }
            visibleThrough(m.date(atX: visible.maxX, from: from))
        }
        .onChange(of: jumpToNow) { _, _ in
            let x = max(0, m.x(for: now, from: from) - 24)
            withAnimation(.snappy) { position.scrollTo(point: CGPoint(x: x, y: 0)) }
        }
        .accessibilityIdentifier("live-guide")
    }
}

// MARK: - Row

private struct FinletLiveTVGuideRow: View {
    let channel: LiveTVChannel
    let programs: [LiveTVProgram]
    let from: Date
    let to: Date
    let now: Date
    let metrics: FinletLiveTVGuideMetrics
    let select: (LiveTVChannel, LiveTVGuideCell) -> Void

    var body: some View {
        let cells = LiveTVGuideLayout.cells(channelID: channel.id, programs: programs, from: from, to: to)
        HStack(spacing: 0) {
            ForEach(cells) { cell in
                let airing = cell.start <= now && now < cell.end
                Button {
                    select(channel, cell)
                } label: {
                    FinletLiveTVGuideCellLabel(cell: cell, now: now, airing: airing, compact: !metrics.showsChannelName)
                }
                .buttonStyle(FinletLiveTVGuideCellStyle(airing: airing))
                .frame(width: max(1, CGFloat(cell.duration / 60) * metrics.pointsPerMinute), height: metrics.rowHeight)
                .accessibilityIdentifier(airing ? "live-cell-now-\(channel.id)" : "live-cell-\(cell.id)")
                .accessibilityLabel(accessibilityLabel(cell: cell, airing: airing))
                .accessibilityHint(airing || cell.program == nil ? "Plays this channel." : "Shows details.")
            }
        }
    }

    private func accessibilityLabel(cell: LiveTVGuideCell, airing: Bool) -> String {
        let title = cell.program?.name ?? "No listing"
        let when = cell.program.map(FinletLiveTVFormat.timeRange) ?? ""
        return [channel.name, title, airing ? "On now" : when].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

private struct FinletLiveTVGuideCellStyle: ButtonStyle {
    let airing: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(airing ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.fill.tertiary))
            )
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.12))
                }
            }
            .padding(2)
            .contentShape(Rectangle())
    }
}

private struct FinletLiveTVGuideCellLabel: View {
    let cell: LiveTVGuideCell
    let now: Date
    let airing: Bool
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(spacing: 4) {
                if let program = cell.program, program.start < cell.start {
                    // Started before the guide's left edge.
                    Image(systemName: "chevron.left")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                Text(cell.program?.name ?? "No listing")
                    .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
                    .foregroundStyle(cell.program == nil ? .secondary : .primary)
                    .lineLimit(1)
                if !compact, let badge = cell.program?.badge {
                    FinletLiveTVBadge(text: badge)
                }
            }
            if let program = cell.program {
                Text(airing ? FinletLiveTVFormat.remaining(program, now: now) : program.start.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if airing {
                    ProgressView(value: program.progress(at: now))
                        .tint(.red)
                        .accessibilityHidden(true) // the label already says what is left
                        .frame(maxWidth: 160)
                }
            }
        }
        .padding(.horizontal, compact ? 8 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Pinned strips

private struct FinletLiveTVGuideDayLabel: View {
    @ObservedObject var scroll: FinletLiveTVGuideScroll
    let metrics: FinletLiveTVGuideMetrics
    let from: Date
    let now: Date

    var body: some View {
        Text(FinletLiveTVFormat.day(metrics.date(atX: scroll.offset.x, from: from), now: now))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FinletLiveTVGuideTimeHeader: View {
    @ObservedObject var scroll: FinletLiveTVGuideScroll
    let metrics: FinletLiveTVGuideMetrics
    let from: Date
    let to: Date
    let now: Date

    var body: some View {
        GeometryReader { geometry in
            let offset = scroll.offset.x
            let visibleFrom = metrics.date(atX: offset - 120, from: from)
            let visibleTo = metrics.date(atX: offset + geometry.size.width + 120, from: from)
            ZStack(alignment: .topLeading) {
                ForEach(LiveTVGuideLayout.ticks(from: max(from, visibleFrom), to: min(to, visibleTo)), id: \.self) { tick in
                    Text(tick.formatted(date: .omitted, time: .shortened))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .offset(x: metrics.x(for: tick, from: from) - offset + 6,
                                y: (geometry.size.height - 16) / 2)
                }
                if now >= from, now < to {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                        .offset(x: metrics.x(for: now, from: from) - offset - 4, y: geometry.size.height - 8)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

private struct FinletLiveTVGuideChannelColumn: View {
    @ObservedObject var scroll: FinletLiveTVGuideScroll
    let metrics: FinletLiveTVGuideMetrics
    let channels: [LiveTVChannel]
    let tune: (LiveTVChannel) -> Void

    var body: some View {
        GeometryReader { geometry in
            let count = channels.count
            let first = max(0, min(count, Int(scroll.offset.y / metrics.rowHeight)))
            let last = min(count, first + Int(geometry.size.height / metrics.rowHeight) + 2)
            ZStack(alignment: .topLeading) {
                ForEach(first..<last, id: \.self) { index in
                    let channel = channels[index]
                    Button {
                        tune(channel)
                    } label: {
                        FinletLiveTVGuideChannelCell(channel: channel, metrics: metrics)
                    }
                    .buttonStyle(.plain)
                    .frame(width: metrics.channelColumnWidth, height: metrics.rowHeight)
                    .offset(y: CGFloat(index) * metrics.rowHeight - scroll.offset.y)
                    .accessibilityLabel("Watch \(FinletLiveTVFormat.channelLine(channel))")
                    .accessibilityIdentifier("live-guide-channel-\(channel.id)")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
        .background(.background)
    }
}

private struct FinletLiveTVGuideChannelCell: View {
    let channel: LiveTVChannel
    let metrics: FinletLiveTVGuideMetrics

    var body: some View {
        if metrics.showsChannelName {
            HStack(spacing: 10) {
                FinletLiveTVLogo(channel: channel, size: metrics.logoSize)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(channel.number ?? "")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        if channel.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                        }
                    }
                    Text(channel.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        } else {
            VStack(spacing: 3) {
                FinletLiveTVLogo(channel: channel, size: metrics.logoSize)
                Text(channel.number ?? "")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
    }
}
