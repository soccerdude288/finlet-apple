import SwiftUI

// MARK: - Guide grid (channels × time)
//
// One 2-D ScrollView holds every programme cell; tvOS's focus engine moves
// between cells geometrically (Up/Down lands on whatever overlaps in time,
// as on a cable guide) and scrolls the grid to keep focus in view. The
// channel column and the time header sit OUTSIDE the scroll view and follow
// its offset, so they stay pinned without being focusable themselves. Rows
// are lazy; the guide pages right as focus nears the loaded edge.

enum FinletTVLiveTVGuideMetrics {
    static let rowHeight: CGFloat = 112
    static let channelColumnWidth: CGFloat = 300
    static let headerHeight: CGFloat = 52
    /// 30 minutes = 360 pt, so about two hours fit across the screen.
    static let pointsPerMinute: CGFloat = 12

    static func x(for date: Date, from start: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / 60) * pointsPerMinute
    }

    static func date(atX x: CGFloat, from start: Date) -> Date {
        start + TimeInterval(x / pointsPerMinute * 60)
    }
}

struct FinletTVLiveTVGuideGrid: View {
    @ObservedObject var guide: FinletLiveTVGuideModel
    let now: Date
    let select: (LiveTVChannel, LiveTVGuideCell) -> Void
    let focusedDate: (Date) -> Void

    @State private var offset: CGPoint = .zero
    @FocusState private var focusedCellID: String?

    private typealias M = FinletTVLiveTVGuideMetrics

    private var from: Date { guide.windowStart }
    private var to: Date {
        max(guide.loadedThrough, guide.windowStart + LiveTVSchedule.slot * 4)
    }
    private var contentWidth: CGFloat { M.x(for: to, from: from) }

    /// The airing cell of the first channel: where focus starts.
    private var firstCellID: String? {
        guard let channel = guide.channels.first else { return nil }
        return LiveTVGuideLayout.cells(
            channelID: channel.id, programs: guide.programs(for: channel.id), from: from, to: to
        ).first?.id
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(FinletLiveTVFormat.day(M.date(atX: offset.x, from: from), now: now))
                    .font(.headline)
                    .padding(.leading, 80)
                    .frame(width: M.channelColumnWidth, alignment: .leading)
                timeHeader
            }
            .frame(height: M.headerHeight)

            HStack(spacing: 0) {
                channelColumn
                    .frame(width: M.channelColumnWidth)
                grid
            }
        }
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(guide.channels) { channel in
                    row(channel)
                        .frame(width: contentWidth, height: M.rowHeight, alignment: .leading)
                }
            }
            .overlay(alignment: .topLeading) { nowLine }
            .padding(.trailing, 80)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled(false)
        .clipped()
        .defaultFocus($focusedCellID, firstCellID)
        .onScrollGeometryChange(for: CGPoint.self) { geometry in
            CGPoint(
                x: geometry.contentOffset.x + geometry.contentInsets.leading,
                y: geometry.contentOffset.y + geometry.contentInsets.top
            )
        } action: { _, new in
            offset = new
        }
        .accessibilityIdentifier("live-guide")
    }

    private func row(_ channel: LiveTVChannel) -> some View {
        let cells = LiveTVGuideLayout.cells(
            channelID: channel.id,
            programs: guide.programs(for: channel.id),
            from: from,
            to: to
        )
        return HStack(spacing: 0) {
            ForEach(cells) { cell in
                cellButton(channel: channel, cell: cell)
                    .frame(width: max(1, CGFloat(cell.duration / 60) * M.pointsPerMinute), height: M.rowHeight)
            }
        }
    }

    private func cellButton(channel: LiveTVChannel, cell: LiveTVGuideCell) -> some View {
        let airing = cell.start <= now && now < cell.end
        return Button {
            select(channel, cell)
        } label: {
            FinletTVLiveTVGuideCellLabel(cell: cell, now: now, airing: airing)
        }
        .buttonStyle(FinletTVLiveTVFlatStyle(
            cornerRadius: 10,
            highlighted: airing,
            onFocus: { focusedDate(cell.end) }
        ))
        .padding(3)
        .focused($focusedCellID, equals: cell.id)
        .accessibilityIdentifier(airing ? "live-cell-now-\(channel.id)" : "live-cell-\(cell.id)")
        .accessibilityLabel(accessibilityLabel(channel: channel, cell: cell, airing: airing))
    }

    private func accessibilityLabel(channel: LiveTVChannel, cell: LiveTVGuideCell, airing: Bool) -> String {
        let title = cell.program?.name ?? "No listing"
        let when = cell.program.map(FinletLiveTVFormat.timeRange) ?? ""
        return [channel.name, title, airing ? "On now" : when].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    @ViewBuilder
    private var nowLine: some View {
        if now >= from, now < to {
            Rectangle()
                .fill(Color.red)
                .frame(width: 3, height: CGFloat(guide.channels.count) * M.rowHeight)
                .offset(x: M.x(for: now, from: from) - 1.5)
                .allowsHitTesting(false)
        }
    }

    // MARK: Pinned header and column

    private var timeHeader: some View {
        GeometryReader { geometry in
            let visibleFrom = M.date(atX: offset.x - 200, from: from)
            let visibleTo = M.date(atX: offset.x + geometry.size.width + 200, from: from)
            ZStack(alignment: .topLeading) {
                ForEach(LiveTVGuideLayout.ticks(from: max(from, visibleFrom), to: min(to, visibleTo)), id: \.self) { tick in
                    Text(tick.formatted(date: .omitted, time: .shortened))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .offset(x: M.x(for: tick, from: from) - offset.x + 10, y: 12)
                }
                if now >= from, now < to {
                    Capsule()
                        .fill(Color.red)
                        .frame(width: 14, height: 14)
                        .offset(x: M.x(for: now, from: from) - offset.x - 7, y: M.headerHeight - 14)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
    }

    private var channelColumn: some View {
        GeometryReader { geometry in
            let count = guide.channels.count
            let first = max(0, min(count, Int(offset.y / M.rowHeight)))
            let last = min(count, first + Int(geometry.size.height / M.rowHeight) + 2)
            ZStack(alignment: .topLeading) {
                ForEach(first..<last, id: \.self) { index in
                    FinletTVLiveTVChannelCell(channel: guide.channels[index])
                        .frame(width: M.channelColumnWidth, height: M.rowHeight)
                        .offset(y: CGFloat(index) * M.rowHeight - offset.y)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
    }
}

private struct FinletTVLiveTVChannelCell: View {
    let channel: LiveTVChannel

    var body: some View {
        HStack(spacing: 14) {
            FinletLiveTVLogo(channel: channel, size: CGSize(width: 96, height: 64))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(channel.number ?? "")
                        .font(.callout.weight(.semibold).monospacedDigit())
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
        .padding(.leading, 60)
        .padding(.trailing, 10)
    }
}

private struct FinletTVLiveTVGuideCellLabel: View {
    let cell: LiveTVGuideCell
    let now: Date
    let airing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let program = cell.program, program.start < cell.start {
                    // Started before the guide's left edge.
                    Image(systemName: "chevron.left").font(.caption2)
                }
                Text(cell.program?.name ?? "No listing")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                if let badge = cell.program?.badge {
                    FinletLiveTVBadge(text: badge)
                }
            }
            if let program = cell.program {
                Text(airing ? FinletLiveTVFormat.remaining(program, now: now) : FinletLiveTVFormat.timeRange(program))
                    .font(.caption)
                    .opacity(0.7)
                    .lineLimit(1)
                if airing {
                    ProgressView(value: program.progress(at: now))
                        .tint(.red)
                        .frame(maxWidth: 220)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Programme detail (a later programme)

struct FinletTVLiveTVProgramDetail: View {
    struct Selection: Identifiable {
        let channel: LiveTVChannel
        let program: LiveTVProgram
        var id: String { program.id }
    }

    let selection: Selection
    let now: Date
    let watch: () -> Void
    @State private var image: UIImage?

    private var program: LiveTVProgram { selection.program }

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(white: 0.15))
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    FinletLiveTVLogo(channel: selection.channel, size: CGSize(width: 260, height: 170))
                }
            }
            .frame(width: 640, height: 360)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(alignment: .leading, spacing: 18) {
                Text(program.name)
                    .font(.title2.weight(.bold))
                if let episode = program.episodeTitle, !episode.isEmpty {
                    Text(episode).font(.headline)
                }
                Text(whenLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if let badge = program.badge { FinletLiveTVBadge(text: badge) }
                    if program.isRepeat { FinletTVLiveTVTag(text: "Repeat") }
                    ForEach(program.genres.prefix(3), id: \.self) { FinletTVLiveTVTag(text: $0) }
                }
                if let overview = program.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.body)
                        .lineLimit(6)
                }
                Button(action: watch) {
                    Label("Watch \(selection.channel.name) Now", systemImage: "play.fill")
                }
                .padding(.top, 12)
                .accessibilityIdentifier("live-detail-watch")
            }
            .frame(maxWidth: 900, alignment: .leading)
        }
        .padding(80)
        .accessibilityIdentifier("live-program-detail")
        .task {
            guard let url = (FinletTVComposition.api as LiveTVAPI)
                .liveTVImageURL(itemID: program.id, tag: program.imageTag, maxWidth: 1280)
            else { return }
            image = await ImageLoader.shared.image(from: url)
        }
    }

    private var whenLine: String {
        let channel = [selection.channel.number, selection.channel.name].compactMap { $0 }.joined(separator: " ")
        let day = FinletLiveTVFormat.day(program.start, now: now)
        let minutes = Int(program.duration / 60)
        return "\(day) \(FinletLiveTVFormat.timeRange(program)) · \(minutes) min · \(channel)"
    }
}

private struct FinletTVLiveTVTag: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color(white: 0.2), in: Capsule())
    }
}
