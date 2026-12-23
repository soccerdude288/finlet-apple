import Foundation

// MARK: - FinletPlayerLaunchHook
// `--mt-start=player` / `--mt-start=player-episode`, the two names the 16
// app's contract already reserves (RootView implements both). They were the
// entries FinletLaunchHooks left out with "until those screens are real" —
// the player is real now, so the hook comes with it rather than later.
//
// This exists because the player CANNOT otherwise be looked at. `simctl` can
// launch and screenshot but cannot tap, the fork declares no `finlet://` URL
// scheme, and reaching playback by hand costs a card tap plus a Play tap. A
// screen nobody can put on screen is a screen nobody has verified, which is
// the exact failure FinletLaunchHooks was written to end.
//
// It lives in its own file rather than inside FinletLaunchHooks so the two
// can be worked on independently; the argument name and its meaning are
// deliberately identical to the 16 app's.

@MainActor
enum FinletPlayerLaunchHook {
    /// The mock server's seeded ids (`scripts/mock_jellyfin.py`): a movie,
    /// and the in-progress episode that carries an intro segment, chapters
    /// and trickplay. Matching the 16 app's choices means one mock serves
    /// both apps' screenshot runs.
    static let movieID = "movie-001"
    static let episodeID = "ep-101"
    /// The episode's parent, for `--mt-start=detail-series`. Not a play
    /// target itself — `seriesPlayTarget` resolves one — but it lives here so
    /// every mock id the hooks know sits in one place.
    static let seriesID = "series-1"

    /// Fetches the named item and hands it to `store.play` — the SAME choke
    /// point every button uses, so the hook cannot bypass rating filtering or
    /// the curfew. A hook that reached `playerTarget` directly would be a
    /// test that proves the player renders for content the app would have
    /// refused to play.
    ///
    /// DEBUG-only in full, like both hooks in FinletLaunchHooks. This one
    /// opens no gate and writes no token, so it is the mildest of the three
    /// — but it is still a launch argument that drives the app, and the
    /// reason given for the other two was that a build a tester installs
    /// should not carry test hooks at all. One rule, not a judgement call
    /// per hook.
    static func applyStartPlayer(store: AppStore) {
        #if DEBUG
        guard let value = CommandLine.arguments
            .first(where: { $0.hasPrefix("--mt-start=") })?
            .dropFirst("--mt-start=".count)
        else { return }

        // `player:<itemID>`, the same shape FinletLaunchHooks parses — see
        // the note there. Against a real library the seeded ids do not exist.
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
}
