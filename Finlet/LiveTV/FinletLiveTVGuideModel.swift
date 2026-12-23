import Foundation

// MARK: - Live TV guide state (cached per session)
//
// Shared by Finlet (iOS/iPadOS) and FinletTV: the guide is the same data on
// every screen size, only its drawing differs.
//
// One instance for the app's life (`shared`), keyed by server + user, so
// leaving the tab and coming back shows the guide instantly instead of a
// spinner (Agreement 5). Loads channels, then the first guide page for every
// channel in concurrent chunks (first rows publish first), and pages further
// right as the viewer scrolls toward the edge of what is loaded.

@MainActor
final class FinletLiveTVGuideModel: ObservableObject {
    static let shared = FinletLiveTVGuideModel()

    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @Published private(set) var channels: [LiveTVChannel] = []
    @Published private(set) var programsByChannel: [String: [LiveTVProgram]] = [:]
    /// Left edge of the guide (the current half hour when loaded).
    @Published private(set) var windowStart: Date
    /// Right edge of the loaded guide.
    @Published private(set) var loadedThrough: Date
    @Published private(set) var phase: Phase = .idle

    private(set) var sessionKey: String?
    private var channelsLoadedAt: Date?
    private var extending = false
    private var loadTask: Task<Void, Never>?
    private let clock: () -> Date

    /// Channels are refetched after this (they rarely change).
    static let channelsTTL: TimeInterval = 60 * 60
    /// Waits before each channel-list attempt (seconds).
    static var channelRetryDelays: [TimeInterval] = [0, 1, 2]
    /// Page right once focus is this close to the loaded edge.
    static let extendMargin: TimeInterval = 2 * 60 * 60

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        let start = LiveTVSchedule.slotStart(for: clock())
        windowStart = start
        loadedThrough = start
    }

    var now: Date { clock() }

    func programs(for channelID: String) -> [LiveTVProgram] {
        programsByChannel[channelID] ?? []
    }

    func nowAndNext(for channelID: String, at date: Date) -> (now: LiveTVProgram?, next: LiveTVProgram?) {
        LiveTVSchedule.nowAndNext(programs(for: channelID), at: date)
    }

    /// Drops everything (sign-out / profile switch use a new key instead).
    func reset() {
        loadTask?.cancel()
        loadTask = nil
        channels = []
        programsByChannel = [:]
        sessionKey = nil
        channelsLoadedAt = nil
        extending = false
        let start = LiveTVSchedule.slotStart(for: now)
        windowStart = start
        loadedThrough = start
        phase = .idle
    }

    /// Shows what is cached for this session at once; fetches only what is
    /// missing or stale. `force` (Try Again) refetches everything.
    func load(api: LiveTVAPI, sessionKey key: String, force: Bool = false) async {
        if key != sessionKey {
            reset()
            sessionKey = key
        }
        let current = LiveTVSchedule.slotStart(for: now)
        let channelsFresh = channelsLoadedAt.map { now.timeIntervalSince($0) < Self.channelsTTL } ?? false
        if !force, channelsFresh, !channels.isEmpty {
            // Cached. Roll the window forward to the current half hour, drop
            // what has ended, and top up the right edge if it got close.
            if current > windowStart {
                windowStart = current
                programsByChannel = programsByChannel.mapValues {
                    $0.filter { $0.end > current }
                }
            }
            if loadedThrough.timeIntervalSince(now) < Self.extendMargin + LiveTVSchedule.page / 2 {
                await extend(api: api)
            }
            return
        }
        if channels.isEmpty || force { phase = .loading }
        // Retried quietly before failing: on a cold launch the screen can ask
        // a moment before the session's user is set on the client (the
        // request then fails without leaving the device), and a Wi-Fi blip
        // shouldn't put up an error either.
        var fetched: [LiveTVChannel]?
        for (attempt, delay) in Self.channelRetryDelays.enumerated() {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, key == sessionKey else { return }
            do {
                fetched = LiveTVChannel.guideOrder(try await api.liveTVChannels())
                break
            } catch {
                guard key == sessionKey else { return }
                if attempt == Self.channelRetryDelays.count - 1, channels.isEmpty {
                    phase = .failed("Couldn't load channels from the server.")
                }
            }
        }
        guard let fetched, key == sessionKey else { return }
        channels = fetched
        channelsLoadedAt = now
        windowStart = current
        loadedThrough = current
        programsByChannel = [:]
        phase = .loaded
        await fetchPage(api: api, from: current, to: current + LiveTVSchedule.page, key: key)
    }

    /// Pages the guide right when `focusDate` nears the loaded edge.
    func extendIfNeeded(api: LiveTVAPI, focusDate: Date) {
        guard loadedThrough.timeIntervalSince(focusDate) < Self.extendMargin else { return }
        Task { await extend(api: api) }
    }

    func extend(api: LiveTVAPI) async {
        guard !extending, let key = sessionKey, !channels.isEmpty else { return }
        let horizon = windowStart + LiveTVSchedule.horizon
        guard loadedThrough < horizon else { return }
        extending = true
        defer { extending = false }
        let from = loadedThrough
        await fetchPage(api: api, from: from, to: min(from + LiveTVSchedule.page, horizon), key: key)
    }

    /// One time page for every channel, chunked so requests run in parallel
    /// and the top of the guide fills first.
    private func fetchPage(api: LiveTVAPI, from: Date, to: Date, key: String) async {
        let chunks = LiveTVSchedule.chunks(channels.map(\.id))
        var anySucceeded = false
        await withTaskGroup(of: [LiveTVProgram]?.self) { group in
            for chunk in chunks {
                group.addTask {
                    try? await api.liveTVPrograms(channelIDs: chunk, from: from, to: to)
                }
            }
            for await result in group {
                guard let programs = result, key == sessionKey else { continue }
                anySucceeded = true
                absorb(programs)
            }
        }
        guard key == sessionKey else { return }
        if anySucceeded {
            loadedThrough = max(loadedThrough, to)
        } else if programsByChannel.isEmpty {
            // Channels without a guide still tune; say so instead of failing.
            loadedThrough = max(loadedThrough, to)
        }
    }

    private func absorb(_ programs: [LiveTVProgram]) {
        let grouped = Dictionary(grouping: programs, by: \.channelID)
        var next = programsByChannel
        for (channelID, incoming) in grouped {
            next[channelID] = LiveTVSchedule.merge(
                next[channelID] ?? [],
                with: incoming,
                keepAfter: windowStart
            )
        }
        programsByChannel = next
    }
}
