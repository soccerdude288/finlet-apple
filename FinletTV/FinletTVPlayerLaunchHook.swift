import Foundation

// MARK: - FinletTVPlayerLaunchHook
// `--mt-start=player[:<itemID>]` / `player-episode[:<itemID>]` for the TV
// fork — the same names, ids and meaning as `Finlet/FinletPlayerLaunchHook`
// (excluded from this target because it opens the iOS host), so one mock
// serves both apps' screenshot runs. Its own file rather than an edit to
// `FinletTVLaunchHooks` so the two can be worked on independently.
//
// Two playback-time hooks ride along, because the player's overlays are
// playhead-driven and `simctl` cannot press a remote:
//   `--mt-player-seek=<seconds>`        seek once the item has loaded
//   `--mt-player-seek-delay=<seconds>`  ...after this long (lets AVKit's
//                                       launch-time bar fade first)
//   `--mt-player-skip-after=<seconds>`  call `skipActiveSegment()` after
//                                       that delay — the SAME call the
//                                       system's "Skip credits" control
//                                       makes, so it raises Up Next the way
//                                       a press would
//   `--mt-player-state`                 expose a test-only state readout
//   `--mt-player-exit-after=<seconds>`  run the screen's Menu handler after
//                                       that delay, so the close path (final
//                                       progress report, root switches back)
//                                       can be watched without a remote
//
// DEBUG-only in full : a build a tester installs
// carries no test hooks at all.

@MainActor
enum FinletTVPlayerLaunchHook {
    static let movieID = "movie-001"
    static let episodeID = "ep-101"

    /// Fetches the named item and hands it to `store.play` — the SAME choke
    /// point every button uses, so the hook cannot bypass rating filtering
    /// or the curfew.
    static func applyStartPlayer(store: AppStore) {
        #if DEBUG
        guard let value = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-start=") })?
            .dropFirst("--mt-start=".count)
        else { return }

        let parts = value.split(separator: ":", maxSplits: 1)
        let argument = parts.count > 1 ? String(parts[1]) : nil

        let id: String
        switch String(parts[0]) {
        case "player": id = argument ?? movieID
        case "player-episode": id = argument ?? episodeID
        default: return
        }

        Task { [weak store] in
            guard let store, let item = try? await store.api.item(id: id) else { return }
            await store.resolveSeriesRatings(for: [item])
            store.play(item)
        }
        #endif
    }

    /// Runs once `PlayerModel.start` has returned for the screen's item.
    static func applyPlaybackHooks(model: PlayerModel, exit: @escaping @MainActor () -> Void) {
        #if DEBUG
        if let delay = argument("--mt-player-exit-after=").flatMap(Double.init) {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                exit()
            }
        }
        if let seconds = argument("--mt-player-seek=").flatMap(Double.init) {
            let delay = argument("--mt-player-seek-delay=").flatMap(Double.init) ?? 0
            Task { @MainActor [weak model] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                // The player exists once `start` returns, but its duration
                // lands with the first status tick; a seek before that is
                // clamped to nothing.
                for _ in 0..<50 {
                    if let model, model.duration > 0 { model.seek(to: seconds); break }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        }
        if let delay = argument("--mt-player-skip-after=").flatMap(Double.init) {
            Task { @MainActor [weak model] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                model?.skipActiveSegment()
            }
        }
        #endif
    }

    /// `--mt-player-state`: draws a near-invisible readout of the player's
    /// state (`player-debug-state`) so XCUIRemote tests can tell "the bar
    /// hid" from "the player left" without reading AVKit's private views.
    static var exposesPlayerState: Bool {
        #if DEBUG
        CommandLine.arguments.contains("--mt-player-state")
        #else
        false
        #endif
    }

    private static func argument(_ prefix: String) -> String? {
        CommandLine.arguments
            .first { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
    }
}

#if DEBUG
import SwiftUI

/// The `--mt-player-state` readout. Tiny and nearly transparent so it never
/// shows in a capture, but present in the accessibility tree for XCUITest.
struct FinletTVPlayerDebugState: View {
    let barVisible: Bool
    let playing: Bool
    let upNext: Bool
    let time: Double
    let itemID: String

    var body: some View {
        let text = "bar=\(barVisible ? 1 : 0) playing=\(playing ? 1 : 0) upnext=\(upNext ? 1 : 0) item=\(itemID) t=\(Int(time))"
        Color.clear
            .frame(width: 4, height: 4)
            .accessibilityElement()
            .accessibilityLabel(text)
            .accessibilityIdentifier("player-debug-state")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
    }
}
#endif
