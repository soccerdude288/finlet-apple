import SwiftUI

// MARK: - Live TV tab (iOS / iPadOS)
//
// The same guide data as FinletTV (`FinletLiveTVGuideModel.shared`), drawn
// for touch. Two views of it:
//
//   Guide     channels × time. The iPad's default: on a landscape iPad about
//             two and a half hours of every channel fit at once.
//   Channels  what's on now, its progress, and what's next, one row per
//             channel. The iPhone's default: a grid three inches wide shows
//             an hour of six channels; the list shows twelve at a glance.
//
// Tapping something airing (or a channel) tunes it; tapping a later
// programme opens its details. Search filters channels in either view.
//
// Grown-ups only, by identity (`LiveTVPolicy`). The shell only builds this
// tab for a grown-up; the screen checks again so nothing loads if it is ever
// reached another way.

enum FinletLiveTVMode: String, CaseIterable, Identifiable {
    case guide = "Guide"
    case channels = "Channels"
    var id: String { rawValue }
}

struct FinletLiveTVScreen: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var guide = FinletLiveTVGuideModel.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Empty until the viewer picks; then their choice sticks.
    @AppStorage("finlet.liveTV.mode") private var storedMode = ""
    @State private var now = Date()
    @State private var detail: FinletLiveTVProgramSheet.Selection?
    @State private var query = ""
    @State private var jumpToNow = 0

    private var allowed: Bool {
        LiveTVPolicy.isAvailable(views: store.views, profileIsGrownUp: store.profileIsGrownUp)
    }

    private var api: LiveTVAPI? { store.api as? LiveTVAPI }

    private var sessionKey: String {
        "\(store.activeServerID ?? "")|\(store.profile?.id ?? "")"
    }

    private var mode: FinletLiveTVMode {
        if let stored = FinletLiveTVMode(rawValue: storedMode) { return stored }
        return horizontalSizeClass == .regular ? .guide : .channels
    }

    private var modeBinding: Binding<FinletLiveTVMode> {
        Binding(get: { mode }, set: { storedMode = $0.rawValue })
    }

    private var channels: [LiveTVChannel] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return guide.channels }
        return guide.channels.filter {
            $0.name.localizedCaseInsensitiveContains(text)
                || ($0.number ?? "").hasPrefix(text)
                || (guide.nowAndNext(for: $0.id, at: now).now?.name.localizedCaseInsensitiveContains(text) ?? false)
        }
    }

    var body: some View {
        Group {
            if allowed, let api {
                content(api: api)
            } else {
                Color.clear
            }
        }
        .navigationTitle("Live TV")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("live-tv-screen")
    }

    @ViewBuilder
    private func content(api: LiveTVAPI) -> some View {
        Group {
            switch guide.phase {
            case .failed(let message) where guide.channels.isEmpty:
                ContentUnavailableView {
                    Label("Live TV Unavailable", systemImage: "antenna.radiowaves.left.and.right.slash")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        Task { await guide.load(api: api, sessionKey: sessionKey, force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("live-try-again")
                }
            case .idle where guide.channels.isEmpty, .loading where guide.channels.isEmpty:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                if guide.channels.isEmpty {
                    ContentUnavailableView(
                        "No Channels",
                        systemImage: "tv",
                        description: Text("The server has Live TV set up, but no channels are mapped yet.")
                    )
                } else if channels.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if mode == .guide {
                    FinletLiveTVGuideGrid(
                        guide: guide,
                        channels: channels,
                        now: now,
                        jumpToNow: jumpToNow,
                        tune: { tune($0) },
                        select: { channel, cell in select(channel: channel, cell: cell) },
                        visibleThrough: { guide.extendIfNeeded(api: api, focusDate: $0) }
                    )
                    .refreshable { await guide.load(api: api, sessionKey: sessionKey, force: true) }
                } else {
                    FinletLiveTVChannelList(
                        guide: guide,
                        channels: channels,
                        now: now,
                        tune: { tune($0) }
                    )
                    .refreshable { await guide.load(api: api, sessionKey: sessionKey, force: true) }
                }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Channels and shows")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: modeBinding) {
                    ForEach(FinletLiveTVMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityIdentifier("live-mode")
            }
            if mode == .guide, !guide.channels.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        now = Date()
                        jumpToNow &+= 1
                    } label: {
                        Label("Now", systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityIdentifier("live-jump-now")
                }
            }
        }
        .task(id: sessionKey) {
            await guide.load(api: api, sessionKey: sessionKey)
        }
        .task {
            // Keep "now" (progress bars, the now line) current while visible.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                now = Date()
            }
        }
        .onAppear { now = Date() }
        .sheet(item: $detail) { selection in
            FinletLiveTVProgramSheet(
                selection: selection,
                now: now,
                watch: {
                    detail = nil
                    tune(selection.channel)
                }
            )
        }
    }

    private func select(channel: LiveTVChannel, cell: LiveTVGuideCell) {
        if let program = cell.program, program.start > Date() {
            detail = .init(channel: channel, program: program)
        } else {
            tune(channel)
        }
    }

    /// The player is hosted at the shell (FinletLiveTVSession), so a
    /// picture in the PiP window survives leaving this tab.
    private func tune(_ channel: LiveTVChannel) {
        guard let api else { return }
        // A show still playing (in the PiP window, say) stops: two videos
        // talking over each other is never what tuning meant.
        if store.playerTarget != nil { store.closePlayer() }
        // Open the landscape gate before the cover is presented, as the VOD
        // player does (FinletOrientation's header has why the timing matters).
        FinletOrientationGate.setPlayerActive(true)
        FinletLiveTVSession.shared.open(
            channel: channel,
            api: api,
            guide: guide,
            isAllowed: { [store] in store.profileIsGrownUp }
        )
    }
}

// MARK: - Channel list

struct FinletLiveTVChannelList: View {
    @ObservedObject var guide: FinletLiveTVGuideModel
    let channels: [LiveTVChannel]
    let now: Date
    let tune: (LiveTVChannel) -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var regular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        List(channels) { channel in
            let schedule = guide.nowAndNext(for: channel.id, at: now)
            Button {
                tune(channel)
            } label: {
                row(channel, now: schedule.now, next: schedule.next)
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .accessibilityIdentifier("live-channel-\(channel.id)")
            .accessibilityLabel(accessibility(channel, now: schedule.now, next: schedule.next))
            .accessibilityHint("Plays this channel.")
        }
        .listStyle(.plain)
    }

    private func row(_ channel: LiveTVChannel, now current: LiveTVProgram?, next: LiveTVProgram?) -> some View {
        HStack(alignment: .center, spacing: regular ? 20 : 14) {
            VStack(spacing: 4) {
                FinletLiveTVLogo(
                    channel: channel,
                    size: regular ? CGSize(width: 84, height: 52) : CGSize(width: 64, height: 40)
                )
                Text(channel.number ?? "")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: regular ? 84 : 64)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(channel.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if channel.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityHidden(true)
                    }
                }
                if let current {
                    HStack(spacing: 8) {
                        Text(current.name)
                            .font(.headline)
                            .lineLimit(1)
                        if let badge = current.badge { FinletLiveTVBadge(text: badge) }
                    }
                    HStack(spacing: 10) {
                        ProgressView(value: current.progress(at: now))
                            .tint(.red)
                            .accessibilityHidden(true) // the label already says what is left
                            .frame(maxWidth: regular ? 220 : 120)
                        Text(FinletLiveTVFormat.remaining(current, now: now))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !regular, let next {
                        Text("Next \(next.start.formatted(date: .omitted, time: .shortened)) · \(next.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("No listing")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if regular, let next {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Next · \(next.start.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(next.name)
                        .font(.subheadline)
                        .lineLimit(2)
                }
                .frame(width: 260, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
    }

    private func accessibility(_ channel: LiveTVChannel, now current: LiveTVProgram?, next: LiveTVProgram?) -> String {
        var parts = [channel.number, channel.name].compactMap { $0 }
        if let current {
            parts.append("Now: \(current.name), \(FinletLiveTVFormat.remaining(current, now: now))")
        }
        if let next {
            parts.append("Next at \(next.start.formatted(date: .omitted, time: .shortened)): \(next.name)")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Programme details (a later programme)

struct FinletLiveTVProgramSheet: View {
    struct Selection: Identifiable {
        let channel: LiveTVChannel
        let program: LiveTVProgram
        var id: String { program.id }
    }

    let selection: Selection
    let now: Date
    let watch: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var program: LiveTVProgram { selection.program }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        FinletLiveTVLogo(channel: selection.channel, size: CGSize(width: 160, height: 100))
                        if FinletLiveTVProgramImage.hasImage(program) {
                            FinletLiveTVProgramImage(program: program, maxWidth: 1200)
                        }
                    }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(program.name)
                            .font(.title2.weight(.bold))
                        if let episode = program.episodeTitle, !episode.isEmpty {
                            Text(episode).font(.headline)
                        }
                        Text(FinletLiveTVFormat.whenLine(program, channel: selection.channel, now: now))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    let tags = [program.isRepeat ? "Repeat" : nil].compactMap { $0 } + program.genres.prefix(3)
                    if program.badge != nil || !tags.isEmpty {
                        HStack(spacing: 8) {
                            if let badge = program.badge { FinletLiveTVBadge(text: badge) }
                            ForEach(tags, id: \.self) { tag in
                                Text(tag)
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }

                    if let overview = program.overview, !overview.isEmpty {
                        Text(overview).font(.body)
                    }

                    Button(action: watch) {
                        Label("Watch \(selection.channel.name) Now", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 4)
                    .accessibilityIdentifier("live-detail-watch")
                }
                .padding(20)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
        .accessibilityIdentifier("live-program-detail")
    }
}
