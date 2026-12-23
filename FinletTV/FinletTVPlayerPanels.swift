import SwiftUI
import AVKit

// MARK: - FinletTVPlayer panels
// The takeovers the system tvOS player has no shape for, drawn as SwiftUI
// over `FinletTVPlayerScreen`'s player while its transport is hidden. Each
// binds its primary button to `FinletTVPlayerPanelFocus` so the screen can
// land the remote on it the frame it appears — the player's view held focus
// until then, and the engine's own heuristic would otherwise pick by
// geometry. The countdown, the chaining, the retry rules and the bedtime
// state are all `PlayerModel`'s; these only draw them.
//
// No `glassEffect` here: the tvOS 26 SDK does not ship the SwiftUI Liquid
// Glass modifiers, so the panels sit on a system material instead — the
// same surface AVKit's own info panel uses on this platform.

/// The modal overlays whose primary button must take focus on appear.
enum FinletTVPlayerPanelFocus: Hashable {
    case recovery, upNext, bedtime
}

// MARK: Shared chrome text

/// The one place the tvOS player turns an episode's numbers into words —
/// AVKit's subtitle (`FinletTVPlayerHost.externalMetadata`) and the Up Next
/// panel both read from here, so the two can never disagree again.
///
/// Season 0 is Jellyfin's Specials bucket, and `S0E1` once leaked
/// into both: the detail screen had already learned to say
/// "Specials · Episode 1" (`FinletTVDetailScreen.metaLine`), and the player
/// says the same. Numbered seasons keep the compact `S1E2` the player's
/// chrome has always used — a subtitle line is not a detail page.
enum FinletTVPlayerChrome {
    /// "Peppa Pig · S1E2", "Peppa Pig · Specials · Episode 1", "Peppa Pig ·
    /// Ep 3", or "" when there is nothing to say.
    static func episodeLine(series: String?, season: Int?, episode: Int?) -> String {
        var parts: [String] = []
        if let series, !series.isEmpty { parts.append(series) }
        if let season, let episode {
            parts.append(season == 0 ? "Specials · Episode \(episode)" : "S\(season)E\(episode)")
        } else if let episode {
            parts.append("Ep \(episode)")
        }
        return parts.joined(separator: " · ")
    }

    static func episodeLine(for item: MediaItem) -> String {
        episodeLine(series: item.seriesName, season: item.parentIndexNumber, episode: item.indexNumber)
    }

    /// The width the Up Next panel asks `thumbImageURL` for. One constant,
    /// because the player's prefetch and the panel must ask for the SAME
    /// url or the cache the prefetch warmed is never consulted.
    static let upNextThumbWidth = 480
}

// MARK: Up next

struct FinletTVPlayerUpNextPanel: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var typeSize

    let next: MediaItem
    @ObservedObject var model: PlayerModel
    var focus: FocusState<FinletTVPlayerPanelFocus?>.Binding

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    private var episodeLine: String { FinletTVPlayerChrome.episodeLine(for: next) }

    /// What VoiceOver reads for the panel as a whole: "Up Next, Peppa Pig ·
    /// S1E2, Muddy Puddles". The countdown is the value so it can tick
    /// without re-reading the title.
    static func accessibilityLabel(episodeLine: String, name: String) -> String {
        var parts = ["Up Next"]
        if !episodeLine.isEmpty { parts.append(episodeLine) }
        parts.append(name)
        return parts.joined(separator: ", ")
    }

    static func accessibilityValue(secondsLeft: Int) -> String {
        let seconds = max(1, secondsLeft)
        return "Starting in \(seconds) \(seconds == 1 ? "second" : "seconds")"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            ItemImageView(
                remoteURL: store.thumbImageURL(for: next, maxWidth: FinletTVPlayerChrome.upNextThumbWidth),
                localURL: store.localThumbImageURL(for: next),
                seedText: next.seriesName ?? next.name,
                aspect: 16.0 / 9.0,
                blurHash: next.thumbBlurHash
            )
            .frame(width: 280, height: 158)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 10) {
                // Caption beside fixed art: more lines and a type bound
                // instead of a one-line ellipsis. The bound
                // stops here — the buttons below keep the full range.
                VStack(alignment: .leading, spacing: 10) {
                    Text("Up Next")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if !episodeLine.isEmpty {
                        Text(episodeLine)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Text(next.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(3)

                    Text("Starting in \(max(1, model.upNextSecondsLeft))…")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)

                // Side by side at reading sizes, stacked at accessibility
                // sizes. An explicit branch, not `ViewThatFits`: Play now
                // carries the `.upNext` focus binding the screen lands on,
                // and only one copy of it may ever be in the tree.
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 12) { actions }
                    } else {
                        HStack(spacing: 16) { actions }
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 560, alignment: .leading)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .focusSection()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(60)
        .transition(.opacity)
        // The panel's own summary for VoiceOver. `PlayerModel.
        // beginUpNextCountdown` already posts "Up next: … starting in N
        // seconds" the moment the countdown starts, so nothing is announced
        // here — a second post would only interrupt the first.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.accessibilityLabel(episodeLine: episodeLine, name: next.name))
        .accessibilityValue(Self.accessibilityValue(secondsLeft: model.upNextSecondsLeft))
        .accessibilityIdentifier("player-upnext")
    }

    @ViewBuilder private var actions: some View {
        Button {
            model.playUpNextNow()
        } label: {
            Label(copy.upNextPlayNow, systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .focused(focus, equals: .upNext)
        .accessibilityIdentifier("player-upnext-play")

        Button(model.upNextReturnsToCredits ? copy.upNextWatchCredits : copy.upNextDone) {
            model.cancelUpNext()
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("player-upnext-cancel")
    }
}

// MARK: Bedtime (sleep timer fired)

/// Gentle wind-down. OK dismisses WITHOUT resuming — hardware play/pause is
/// the explicit way back in (`resumeFromBedtime`, handled by the screen).
struct FinletTVPlayerBedtimePanel: View {
    @ObservedObject var model: PlayerModel
    var focus: FocusState<FinletTVPlayerPanelFocus?>.Binding

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    var body: some View {
        ContentUnavailableView {
            Label(copy.bedtimeTitle, systemImage: "moon.stars.fill")
        } description: {
            Text(model.bedtimeAtEpisodeEnd ? copy.bedtimeEpisodeOverMessage : copy.bedtimeMessage)
        } actions: {
            Button(copy.ok) { model.dismissBedtime() }
                .buttonStyle(.borderedProminent)
                .focused(focus, equals: .bedtime)
                .accessibilityIdentifier("player-bedtime-ok")
        }
        .focusSection()
        .background(.regularMaterial)
        .transition(.opacity)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("player-bedtime")
    }
}

// MARK: Stall / error recovery

/// A long stall the watchdog gave up on, or a resolve/pipeline failure.
/// `canRetry` is false for an auth failure — retrying with a dead token can
/// only fail again, and "Go back" (via `finishAndClose()`) routes that case
/// to the profile picker so a real token can be fetched. When there is
/// nothing to retry, "Go back" IS the primary action.
struct FinletTVPlayerRecoveryPanel: View {
    let message: String
    let canRetry: Bool
    let retry: () -> Void
    let goBack: () -> Void
    var focus: FocusState<FinletTVPlayerPanelFocus?>.Binding

    private var copy: AppCopy { AppCopy(mode: .grownup) }

    var body: some View {
        ContentUnavailableView {
            Label(message, systemImage: canRetry ? "wifi.exclamationmark" : "exclamationmark.triangle")
        } actions: {
            if canRetry {
                Button(copy.tryAgain, action: retry)
                    .buttonStyle(.borderedProminent)
                    .focused(focus, equals: .recovery)
                    .accessibilityIdentifier("player-retry")
                Button(copy.goBack, action: goBack)
                    .accessibilityIdentifier("player-back")
            } else {
                Button(copy.goBack, action: goBack)
                    .buttonStyle(.borderedProminent)
                    .focused(focus, equals: .recovery)
                    .accessibilityIdentifier("player-back")
            }
        }
        .focusSection()
        .background(.regularMaterial)
        .transition(.opacity)
        .accessibilityAddTraits(.isModal)
    }
}

// MARK: Passive HUD

struct FinletTVPlayerBufferingIndicator: View {
    let stalled: Bool

    var body: some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            if stalled {
                Text(PlayerModel.bufferingMessage)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }
}

/// "Skipped the intro" / "Speed 1.5×" — the model's transient toast.
/// Visual only on purpose: `PlayerModel.showSkipToast` posts the same text
/// through `Announce` when it sets `skipToast`, so VoiceOver hears it once.
struct FinletTVPlayerToast: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .background(.regularMaterial, in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 60)
            .transition(.opacity)
            .allowsHitTesting(false)
    }
}

// MARK: Episodes tab

/// The order the player's Episodes tab lists a series in: season, then
/// episode number, Specials (season 0) last the way the detail screen puts
/// them. Episodes without a number cannot be placed and are left out. The
/// caller filters through `store.visibleItems` BEFORE this — ordering never
/// decides who sees what.
enum FinletTVPlayerEpisodes {
    static func ordered(_ items: [MediaItem]) -> [MediaItem] {
        items
            .filter { $0.type == .episode && $0.indexNumber != nil }
            .sorted { key($0) < key($1) }
    }

    private static func key(_ item: MediaItem) -> (Int, Int) {
        let season = item.parentIndexNumber ?? 1
        return (season == 0 ? Int.max : season, item.indexNumber ?? 0)
    }

    /// "S1 · E2" on a card, "Specials · E1" for season 0.
    static func cardLine(for item: MediaItem) -> String {
        let episode = item.indexNumber.map { "E\($0)" } ?? ""
        guard let season = item.parentIndexNumber else { return episode }
        return (season == 0 ? "Specials" : "S\(season)") + " · " + episode
    }
}

/// The Episodes tab AVKit shows beside Info in the swipe-down panel
/// (`customInfoViewControllers`). One row of the series, scrolled to the
/// episode playing; Select plays another without leaving the player.
struct FinletTVPlayerEpisodesTab: View {
    let episodes: [MediaItem]
    let currentID: String
    let store: AppStore
    let play: (MediaItem) -> Void

    static let cardWidth: CGFloat = 320

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(episodes) { episode in
                        card(episode)
                            .id(episode.id)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
            .onAppear { proxy.scrollTo(currentID, anchor: .center) }
        }
        .accessibilityIdentifier("player-episodes")
    }

    private func card(_ episode: MediaItem) -> some View {
        let isCurrent = episode.id == currentID
        return Button {
            if !isCurrent { play(episode) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ItemImageView(
                    remoteURL: store.thumbImageURL(for: episode, maxWidth: FinletTVPlayerChrome.upNextThumbWidth),
                    localURL: store.localThumbImageURL(for: episode),
                    seedText: episode.seriesName ?? episode.name,
                    aspect: 16.0 / 9.0,
                    blurHash: episode.thumbBlurHash
                )
                .frame(width: Self.cardWidth, height: Self.cardWidth * 9 / 16)
                .overlay(alignment: .bottomLeading) {
                    if isCurrent {
                        Label("Now Playing", systemImage: "play.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThickMaterial, in: Capsule())
                            .padding(10)
                    }
                }
                Text(FinletTVPlayerEpisodes.cardLine(for: episode))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(episode.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                    .frame(width: Self.cardWidth, alignment: .leading)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("player-episode-\(episode.id)")
    }
}

// MARK: Up Next beside the shrunken video

/// AVKit's content-proposal presenter for Up Next over the credits. AVKit
/// animates the live video into `preferredPlayerViewFrame` (top right) and
/// shows this controller's view around it; the content is SwiftUI, the
/// countdown and the chaining are `PlayerModel`'s.
final class FinletTVUpNextProposalController: AVContentProposalViewController {
    private var hosting: UIHostingController<AnyView>?

    /// The video's frame while Up Next is up: half the screen, top right,
    /// inside the TV-safe margins.
    static let videoFrame = CGRect(x: 880, y: 80, width: 960, height: 540)

    override var preferredPlayerViewFrame: CGRect { Self.videoFrame }

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        hosting.map { [$0] } ?? super.preferredFocusEnvironments
    }

    private weak var model: PlayerModel?

    /// Menu while Up Next is up means "back to the credits", never "out of
    /// the player". Focus sits inside this controller, so the press is
    /// answered HERE and consumed: passed on, it would climb to the player
    /// screen, which by then sees no Up Next and leaves.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }) else {
            return super.pressesBegan(presses, with: event)
        }
        if let model, model.upNext != nil { model.cancelUpNext() }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }) else {
            return super.pressesEnded(presses, with: event)
        }
    }

    func configure(next: MediaItem, model: PlayerModel, store: AppStore) {
        self.model = model
        let root = AnyView(
            FinletTVPlayerUpNextBeside(next: next, model: model)
                .environmentObject(store)
                .environment(\.colorScheme, .dark)
        )
        if let hosting {
            hosting.rootView = root
            return
        }
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        hosting = host
    }

    /// Takes the presentation down when the model ended Up Next itself.
    /// `.defer` is AVKit's "back to the video" — it also resumes playback,
    /// so a model that paused (a sleep timer firing at the boundary) is
    /// paused again once AVKit is done.
    func dismissIfPresented(keepPaused: Bool, player: AVPlayer?) {
        guard playerViewController != nil, view.window != nil else { return }
        dismissContentProposal(for: .defer, animated: true) { [weak player] in
            if keepPaused { player?.pause() }
        }
    }
}

/// Up Next's content beside the shrunken video: the next episode's still,
/// its name, the countdown, Play now and Watch credits.
struct FinletTVPlayerUpNextBeside: View {
    @EnvironmentObject private var store: AppStore
    let next: MediaItem
    @ObservedObject var model: PlayerModel
    @FocusState private var playFocused: Bool

    private var copy: AppCopy { AppCopy(mode: .grownup) }
    private var episodeLine: String { FinletTVPlayerChrome.episodeLine(for: next) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ItemImageView(
                remoteURL: store.thumbImageURL(for: next, maxWidth: FinletTVPlayerChrome.upNextThumbWidth),
                localURL: store.localThumbImageURL(for: next),
                seedText: next.seriesName ?? next.name,
                aspect: 16.0 / 9.0,
                blurHash: next.thumbBlurHash
            )
            .frame(width: 480, height: 270)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.bottom, 8)

            Text("Up Next")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if !episodeLine.isEmpty {
                Text(episodeLine)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Text(next.name)
                .font(.title2.weight(.semibold))
                .lineLimit(2)
            Text("Starting in \(max(1, model.upNextSecondsLeft))…")
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            HStack(spacing: 20) {
                Button {
                    model.playUpNextNow()
                } label: {
                    Label(copy.upNextPlayNow, systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .focused($playFocused)
                .accessibilityIdentifier("player-upnext-play")

                Button(copy.upNextWatchCredits) {
                    model.cancelUpNext()
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("player-upnext-cancel")
            }
            .padding(.top, 10)
        }
        .frame(width: 720, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.leading, 80)
        .focusSection()
        .defaultFocus($playFocused, true)

        .onAppear {
            // The same backoff the SwiftUI panels use: the write is dropped
            // until the view is attached.
            for delay in [0.05, 0.25, 0.6] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if !playFocused { playFocused = true }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(FinletTVPlayerUpNextPanel.accessibilityLabel(episodeLine: episodeLine, name: next.name))
        .accessibilityValue(FinletTVPlayerUpNextPanel.accessibilityValue(secondsLeft: model.upNextSecondsLeft))
        .accessibilityIdentifier("player-upnext")
    }
}
