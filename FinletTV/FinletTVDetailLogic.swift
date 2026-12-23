import Foundation

// MARK: - Detail decisions, kept off the view so they can be pinned in tests
// (FinletTVDetailLogicTests). Everything here is pure: the screen passes in
// the store's answers.

enum FinletTVDetailLogic {
    /// The item Detail may render: the local match (rows, downloads,
    /// offline series) or the fetched one, and only when the kid gate
    /// passes it. Nil means "show the not-available state".
    static func gated(
        local: MediaItem?,
        fetched: MediaItem?,
        isBlocked: (MediaItem) -> Bool
    ) -> MediaItem? {
        guard let item = local ?? fetched, !isBlocked(item) else { return nil }
        return item
    }

    // MARK: Resume / Start Over

    /// The resume position the player will actually honour: more than 5 s
    /// in and short of 95 % (`PlayerModel.beginPlayback`). Nil means a press
    /// on Play starts at the beginning, so the button must say "Play".
    static func resumeSeconds(_ state: ResumeState?) -> Double? {
        guard let state, state.durationSeconds > 0,
              state.positionSeconds > 5,
              state.positionSeconds < state.durationSeconds * 0.95
        else { return nil }
        return state.positionSeconds
    }

    /// "34:12", or "1:04:12" past an hour.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// "S2 E5", "E5", "Special 3", or nil when the episode carries no index.
    static func episodeCode(_ episode: MediaItem) -> String? {
        guard let index = episode.indexNumber else { return nil }
        guard let season = episode.parentIndexNumber else { return "E\(index)" }
        return season == 0 ? "Special \(index)" : "S\(season) E\(index)"
    }

    /// Play-button title. A movie or episode with a usable position reads
    /// "Resume 34:12"; a series names the episode Play will start
    /// ("Resume S2 E5" / "Play S1 E1").
    static func playLabel(
        for item: MediaItem,
        seriesTarget: MediaItem?,
        resume: (String) -> ResumeState?
    ) -> String {
        if item.isSeries {
            guard let target = seriesTarget else { return "Play" }
            let verb = resumeSeconds(resume(target.id)) != nil ? "Resume" : "Play"
            return episodeCode(target).map { "\(verb) \($0)" } ?? verb
        }
        if item.isCollection { return "Play" }
        if let position = resumeSeconds(resume(item.id)) {
            return "Resume \(clock(position))"
        }
        return "Play"
    }

    /// The item a press on Start Over plays from 0:00, or nil to hide it:
    /// only shown when Play would resume.
    static func startOverTarget(
        for item: MediaItem,
        seriesTarget: MediaItem?,
        resume: (String) -> ResumeState?
    ) -> MediaItem? {
        let target = item.isSeries ? seriesTarget : (item.isCollection ? nil : item)
        guard let target, resumeSeconds(resume(target.id)) != nil else { return nil }
        return target
    }

    /// A copy whose server position is cleared, so `store.play`'s
    /// `mergeServerResume` can't put the old position back after the local
    /// one is cleared.
    static func fromBeginning(_ item: MediaItem) -> MediaItem {
        var copy = item
        copy.userData?.playbackPositionTicks = nil
        return copy
    }

    // MARK: Ends at

    /// When playback would end if Play were pressed `now`: what's left after
    /// the resume point the player will honour. Nil for groups and items
    /// without a runtime.
    static func endsAt(
        for item: MediaItem,
        resume: ResumeState?,
        now: Date
    ) -> Date? {
        guard !item.isGroup, let ticks = item.runTimeTicks, ticks > 0 else { return nil }
        let runtime = JellyfinTicks.seconds(from: ticks)
        let left = runtime - (resumeSeconds(resume) ?? 0)
        guard left > 0 else { return nil }
        return now.addingTimeInterval(left)
    }

    static func endsAtText(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "Ends at \(formatter.string(from: date))"
    }

    // MARK: Scores

    /// Community score, one decimal ("7.4"), nil when absent or zero.
    static func communityScore(_ item: MediaItem) -> String? {
        guard let value = item.communityRating, value > 0 else { return nil }
        return String(format: "%.1f", value)
    }

    /// Critic score as a percentage ("87%"), nil when absent.
    static func criticScore(_ item: MediaItem) -> String? {
        guard let value = item.criticRating, value > 0 else { return nil }
        return "\(Int(value.rounded()))%"
    }

    // MARK: Collection row

    /// "Part of the Aladdin Collection"; a box set not named "… Collection"
    /// reads "Part of Grown-Ups".
    static func collectionRowTitle(_ boxSetName: String) -> String {
        let name = boxSetName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix("collection") { return "Part of the \(name)" }
        return "Part of \(name)"
    }

    // MARK: Series rail

    /// The episode a series' Play starts: the in-progress episode played
    /// most recently, else the shared rule (`AppStore.seriesPlayTarget`:
    /// first unplayed in season order). The shared rule alone picks the
    /// FIRST in-progress episode, so a long series offered S1 E2
    /// (abandoned in May) over S1 E38 (August).
    @MainActor
    static func seriesTarget(
        in episodes: [MediaItem],
        resume: (String) -> ResumeState?
    ) -> MediaItem? {
        let inProgress = episodes.compactMap { episode -> (MediaItem, Date)? in
            guard let state = resume(episode.id), state.fraction > 0.01,
                  state.fraction < AppStore.seriesResumeIgnoreFraction else { return nil }
            return (episode, state.updatedAt)
        }
        if let latest = inProgress.max(by: { $0.1 < $1.1 }) { return latest.0 }
        return AppStore.seriesPlayTarget(in: episodes) { resume($0)?.fraction }
    }

    /// The episode the rail should open on: the series play target when it
    /// is in the season on screen, else the season's first episode.
    static func railAnchor(displayed: [MediaItem], seriesTarget: MediaItem?) -> MediaItem? {
        if let target = seriesTarget, displayed.contains(where: { $0.id == target.id }) {
            return target
        }
        return displayed.first
    }

    /// Episode card caption that leads with the episode, not the show:
    /// "6. Stumpfest".
    static func episodeCardTitle(_ episode: MediaItem) -> String {
        episode.indexNumber.map { "\($0). \(episode.name)" } ?? episode.name
    }

    // MARK: Download all

    /// Confirmation copy before a whole series / box set is queued.
    static func saveAllConfirmation(for item: MediaItem, count: Int?) -> (title: String, message: String) {
        let noun = item.isSeries ? "episode" : "title"
        let title: String
        if let count, count > 0 {
            title = "Save all \(count) \(noun)\(count == 1 ? "" : "s")?"
        } else {
            title = "Save every \(noun) of \(item.name)?"
        }
        return (title, "They'll download to this Apple TV in the background and use its storage.")
    }
}

// MARK: - Trailers

/// How the Trailer button plays, decided once per Detail.
enum FinletTVTrailerRoute: Equatable {
    /// A server-side trailer, played in the app's own player. Already gated
    /// like extras (`store.localTrailers(for:)`), so kids may have it.
    case local(MediaItem)
    /// Hand off to the YouTube app. Grown-ups only: it leaves the app for an
    /// unfiltered service.
    case youTube(URL)

    /// Local beats YouTube. A kid profile never gets `.youTube`, whatever
    /// the item carries and whether or not the app is installed.
    static func resolve(
        localTrailers: [MediaItem],
        remoteTrailers: [RemoteTrailer]?,
        isGrownUp: Bool,
        canOpen: (URL) -> Bool
    ) -> FinletTVTrailerRoute? {
        if let local = localTrailers.first { return .local(local) }
        guard isGrownUp else { return nil }
        for trailer in remoteTrailers ?? [] where trailer.isYouTube {
            guard let url = trailer.parsedURL,
                  let id = FinletTVYouTube.videoID(from: url),
                  let appURL = FinletTVYouTube.appURL(videoID: id),
                  canOpen(appURL)
            else { continue }
            return .youTube(appURL)
        }
        return nil
    }
}

/// The YouTube tvOS app hand-off.
///
/// Scheme: `youtube://watch/<videoID>`. YouTube documents no URL scheme for
/// its tvOS app; this is the form developers report opening the app at the
/// video on Apple TV (the iOS forms `youtube://www.youtube.com/watch?v=` and
/// `youtube://<id>` are not reported to work there). Needs a check on a real
/// Apple TV with the app installed — the simulator has no YouTube app. The
/// scheme is listed in `LSApplicationQueriesSchemes` (project.yml), and the
/// button only shows when `canOpenURL` says the app is there.
enum FinletTVYouTube {
    static let scheme = "youtube"

    /// The video id from a watch, short, embed, live or youtu.be link.
    static func videoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        var candidate: String?
        if host == "youtu.be" {
            candidate = path.first
        } else if host.hasSuffix("youtube.com") || host.hasSuffix("youtube-nocookie.com") {
            if path.first == "watch" || path.isEmpty {
                candidate = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "v" }?.value
            } else if ["shorts", "embed", "live", "v"].contains(path.first ?? ""), path.count > 1 {
                candidate = path[1]
            }
        }
        guard let id = candidate, isPlausibleID(id) else { return nil }
        return id
    }

    static func appURL(videoID: String) -> URL? {
        guard isPlausibleID(videoID) else { return nil }
        return URL(string: "\(scheme)://watch/\(videoID)")
    }

    /// YouTube ids are URL-safe base64 (letters, digits, - and _). Anything
    /// else is refused rather than escaped into a URL we hand to another app.
    private static func isPlausibleID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }
}
