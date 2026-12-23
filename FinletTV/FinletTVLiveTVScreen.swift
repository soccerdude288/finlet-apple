import SwiftUI

// MARK: - Live TV tab
//
// A top-level tab, as in the Apple TV app and cable apps: the channels are
// real and playable, and a guide is a destination, not a library. Two views
// of the same data — the time grid (default) and a channel list with what's
// on now, its progress, and what's next. Select on something airing tunes
// the channel; on a later programme it opens that programme's details.
//
// Grown-ups only, by identity (`LiveTVPolicy`). The shell only builds this tab
// for a grown-up; the screen checks again so nothing loads if it is ever
// reached another way.

enum FinletTVLiveTVMode: String, CaseIterable, Identifiable {
    case guide = "Guide"
    case channels = "Channels"
    var id: String { rawValue }
}

struct FinletTVLiveTVScreen: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var guide = FinletLiveTVGuideModel.shared
    @State private var mode: FinletTVLiveTVMode = .guide
    @State private var now = Date()
    @State private var tunedChannel: LiveTVChannel?
    @State private var detail: FinletTVLiveTVProgramDetail.Selection?

    private var allowed: Bool {
        LiveTVPolicy.isAvailable(views: store.views, profileIsGrownUp: store.profileIsGrownUp)
    }

    private var api: LiveTVAPI? { store.api as? LiveTVAPI }

    private var sessionKey: String {
        "\(store.activeServerID ?? "")|\(store.profile?.id ?? "")"
    }

    var body: some View {
        Group {
            if allowed, let api {
                content(api: api)
            } else {
                Color.clear
            }
        }
        .accessibilityIdentifier("live-tv-screen")
    }

    @ViewBuilder
    private func content(api: LiveTVAPI) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Picker("View", selection: $mode) {
                    ForEach(FinletTVLiveTVMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 520)
                .accessibilityIdentifier("live-mode")
                Spacer()
                Text(now, format: .dateTime.weekday(.wide).hour().minute())
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 80)

            switch guide.phase {
            case .failed(let message) where guide.channels.isEmpty:
                failed(message, api: api)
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
                } else if mode == .guide {
                    FinletTVLiveTVGuideGrid(
                        guide: guide,
                        now: now,
                        select: { channel, cell in select(channel: channel, cell: cell) },
                        focusedDate: { guide.extendIfNeeded(api: api, focusDate: $0) }
                    )
                } else {
                    FinletTVLiveTVChannelList(
                        guide: guide,
                        now: now,
                        tune: { tunedChannel = $0 }
                    )
                }
            }
        }
        .padding(.top, 20)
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
        .fullScreenCover(item: $tunedChannel) { channel in
            FinletTVLiveTVPlayerScreen(
                api: api,
                guide: guide,
                channel: channel,
                isAllowed: { [store] in store.profileIsGrownUp },
                close: { tunedChannel = nil }
            )
        }
        .sheet(item: $detail) { selection in
            FinletTVLiveTVProgramDetail(
                selection: selection,
                now: now,
                watch: {
                    detail = nil
                    tunedChannel = selection.channel
                }
            )
        }
    }

    private func failed(_ message: String, api: LiveTVAPI) -> some View {
        VStack(spacing: 24) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 60))
                .foregroundStyle(.secondary)
            Text(message).font(.headline)
            Button("Try Again") {
                Task { await guide.load(api: api, sessionKey: sessionKey, force: true) }
            }
            .accessibilityIdentifier("live-try-again")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func select(channel: LiveTVChannel, cell: LiveTVGuideCell) {
        let current = Date()
        if let program = cell.program, program.start > current {
            detail = .init(channel: channel, program: program)
        } else {
            tunedChannel = channel
        }
    }
}

// MARK: - Channel list

struct FinletTVLiveTVChannelList: View {
    @ObservedObject var guide: FinletLiveTVGuideModel
    let now: Date
    let tune: (LiveTVChannel) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 18) {
                ForEach(guide.channels) { channel in
                    let schedule = guide.nowAndNext(for: channel.id, at: now)
                    Button {
                        tune(channel)
                    } label: {
                        row(channel, now: schedule.now, next: schedule.next)
                    }
                    .buttonStyle(FinletTVLiveTVFlatStyle(cornerRadius: 18))
                    .accessibilityIdentifier("live-channel-\(channel.id)")
                    .accessibilityLabel(accessibility(channel, now: schedule.now))
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 20)
        }
    }

    private func row(_ channel: LiveTVChannel, now current: LiveTVProgram?, next: LiveTVProgram?) -> some View {
        HStack(spacing: 32) {
            FinletLiveTVLogo(channel: channel, size: CGSize(width: 150, height: 96))
            VStack(alignment: .leading, spacing: 4) {
                Text(channel.number ?? "")
                    .font(.headline.monospacedDigit())
                Text(channel.name)
                    .font(.callout)
                    .opacity(0.7)
                    .lineLimit(1)
            }
            .frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                if let current {
                    HStack(spacing: 12) {
                        Text(current.name).font(.headline).lineLimit(1)
                        if let badge = current.badge { FinletLiveTVBadge(text: badge) }
                    }
                    HStack(spacing: 16) {
                        ProgressView(value: current.progress(at: now))
                            .frame(width: 260)
                        Text(FinletLiveTVFormat.remaining(current, now: now))
                            .font(.caption)
                            .opacity(0.7)
                    }
                } else {
                    Text("No listing").font(.headline).opacity(0.6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let next {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Next · \(next.start.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .opacity(0.7)
                    Text(next.name).font(.callout).lineLimit(1)
                }
                .frame(width: 420, alignment: .leading)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private func accessibility(_ channel: LiveTVChannel, now current: LiveTVProgram?) -> String {
        [channel.number, channel.name, current?.name].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - Bits

/// A flat cell that lights up on focus — what a guide grid needs (a lifted
/// card per programme would overlap its neighbours).
struct FinletTVLiveTVFlatStyle: ButtonStyle {
    var cornerRadius: CGFloat = 10
    var highlighted = false
    var onFocus: (() -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        FlatBody(configuration: configuration, cornerRadius: cornerRadius, highlighted: highlighted, onFocus: onFocus)
    }

    private struct FlatBody: View {
        let configuration: ButtonStyle.Configuration
        let cornerRadius: CGFloat
        let highlighted: Bool
        let onFocus: (() -> Void)?
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(isFocused ? Color.white : Color(white: highlighted ? 0.2 : 0.12))
                )
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.12), value: isFocused)
                .onChange(of: isFocused) { _, focused in
                    if focused { onFocus?() }
                }
        }
    }
}

// MARK: - Tab gate

extension FinletTVNavigation {
    /// Live TV is grown-up only by identity. If the tab is not offered (a kid
    /// profile, or a server without Live TV) the selection may never rest
    /// on it — not from a launch hook, a stale selection, or a profile
    /// switch — and its stack is dropped.
    func enforceLiveTVAvailability(_ available: Bool) {
        guard !available else { return }
        if selection == .liveTV { selection = .home }
        if !liveTVPath.isEmpty { liveTVPath = [] }
    }
}
