import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - AppCopy (mode-dependent strings)
//
// Two voices. Kid voice is warm,
// encouraging, first-person-plural, with exclamation marks; grown-up voice is
// calm, factual, and uses zero exclamation marks. Screens get this from the
// theme (`theme.copy.keepWatching`) so the words always match the mode.

public struct AppCopy: Equatable {
    public let mode: UIMode

    public init(mode: UIMode) {
        self.mode = mode
    }

    private var kid: Bool { mode == .kid }

    /// "iPad" / "iPhone" / "Apple TV" for the kid-mode possessive phrasing.
    public static var deviceWord: String {
        #if os(tvOS)
        return "Apple TV"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    // MARK: Navigation & section names

    public var keepWatching: String { kid ? "Keep Watching" : "Continue Watching" }
    public var saved: String { kid ? "Saved" : "Downloads" }
    public var browse: String { kid ? "Browse" : "Library" }
    /// Tab/rail label for the settings area.
    public var settings: String { kid ? "Grown-ups" : "Settings" }
    /// SF Symbol for the settings tab — lock for kids, gear for grown-ups.
    public var settingsIcon: String { kid ? "lock" : "gearshape" }
    /// The settings screen heading.
    public var settingsTitle: String { kid ? "Grown-up settings" : "Settings" }

    // MARK: Home

    /// Kid mode greets by name; grown-up mode shows the wordmark instead.
    public var showsGreeting: Bool { kid }

    public func greeting(name: String?, hour: Int) -> String {
        let hello: String
        if hour < 12 {
            hello = "Good morning"
        } else if hour < 18 {
            hello = "Good afternoon"
        } else {
            hello = "Good evening"
        }
        guard kid else { return hello }
        if let name, !name.isEmpty {
            return "\(hello), \(name)!"
        }
        return "\(hello)!"
    }

    public var greetingPrompt: String { "What should we watch today?" }

    /// Home-row title for the hearted items.
    public var favoritesRow: String { kid ? "My favorites" : "Favorites" }
    public var readAloudOn: String { "Read titles aloud, on" }
    public var readAloudOff: String { "Read titles aloud, off" }
    public var readAloudSample: String { "I'll read titles out loud" }
    /// Home-row title for fresh next episodes (Shows/NextUp). Distinct from
    /// Keep/Continue Watching, which resumes mid-episode.
    public var nextUpRow: String { "Next up" }
    /// Home-row title for the server's latest additions.
    public var recentlyAddedRow: String { kid ? "Just added" : "Recently added" }

    /// Subtitle under the Browse favorites entry.
    public func favoritesCount(_ count: Int) -> String {
        kid ? "\(count) hearted" : "\(count) favorite\(count == 1 ? "" : "s")"
    }

    /// The kid-mode random-pick button.
    public var surpriseMe: String { kid ? "Surprise me!" : "Surprise me" }
    /// Announcement when the surprise pick starts.
    public func surprisePlaying(_ name: String) -> String {
        kid ? "Playing \(name)!" : "Playing \(name)"
    }

    /// Hero kicker: "Today's pick" accent pill (kid) vs "FEATURED"
    /// letter-spaced label (grown).
    public var heroKicker: String { kid ? "Today's pick" : "FEATURED" }

    /// Grown-up tag rows drop the playful phrasing (Adventures → Adventure).
    private static let grownTagLabels: [String: String] = [
        "Adventures": "Adventure",
        "Make Me Laugh": "Comedy",
        "Animal Friends": "Animals",
        "Wind-Down for Bedtime": "Bedtime",
        "Blast Into Space": "Space",
    ]

    public func tagLabel(_ label: String) -> String {
        kid ? label : (Self.grownTagLabels[label] ?? label)
    }

    // MARK: Downloads

    /// The Downloads screen title.
    public var downloadsTitle: String { kid ? "Saved on this \(Self.deviceWord)" : "Downloads" }

    /// "N saved · works without wifi" (kid) / "N downloaded · X.X GB" (grown-up).
    /// Byte counts are noise for pre-readers, so kid mode drops them.
    public func downloadsSummary(count: Int, bytes: String) -> String {
        if kid {
            return "\(count) saved · works without wifi"
        }
        return "\(count) downloaded · \(bytes)"
    }

    /// Caption under a completed download on the detail screen.
    public var savedCaption: String { kid ? "Saved — works without wifi" : "Downloaded" }

    /// CTA that opens the downloads area — kids "see saved", grown-ups
    /// "see downloads".
    public var seeSaved: String { kid ? "See saved" : "See downloads" }
    /// Offline empty-state CTA that opens the downloads area.
    public var watchSaved: String { kid ? "Watch my saved shows" : "Watch downloads" }
    /// Empty downloads screen.
    public var emptyDownloadsTitle: String { kid ? "Nothing saved yet!" : "No downloads yet" }
    public var emptyDownloadsHint: String {
        #if os(tvOS)
        return kid
            ? "Use the Save button on any movie or show to keep it on this Apple TV."
            : "Use the Download button on any title to store it locally."
        #else
        return kid
            ? "Tap the round arrow button on any movie or show to keep it on this \(Self.deviceWord)."
            : "Use the download button on any title to store it locally."
        #endif
    }
    public var emptyDownloadsOfflineHint: String {
        kid
            ? "Ask a grown-up for wifi to save shows"
            : "Connect to the internet to download titles."
    }
    public var emptyDownloadsCTA: String { kid ? "Find something to save" : "Browse the library" }

    // MARK: Removing a download (confirmation dialog, all platforms)

    public func removeDownloadTitle(name: String) -> String { "Remove \(name)?" }
    /// Removing a collapsed series tile (N saved episodes).
    public func removeSeriesMessage(count: Int) -> String {
        let noun = count == 1 ? "episode" : "episodes"
        return kid
            ? "This removes all \(count) saved \(noun) from this \(Self.deviceWord)."
            : "This removes all \(count) downloaded \(noun) from this \(Self.deviceWord)."
    }
    public var removeDownloadMessage: String {
        kid
            ? "It won't be on this \(Self.deviceWord) anymore."
            : "The downloaded file will be deleted from this \(Self.deviceWord)."
    }
    public var removeConfirm: String { "Remove" }
    public var removeCancel: String { kid ? "Keep it" : "Keep" }

    /// Kid Saved controls: management is opened only after parent proof.
    public var manageDownload: String { "Manage" }
    public var manageDownloadTitle: String { "Manage download" }
    public var manageDownloadsReason: String { "manage downloads" }
    public var cancelDownloadAction: String { "Cancel download" }
    public var downloadInfo: String { "Info" }
    public func downloadInfoFor(_ name: String) -> String { "More about \(name)" }

    /// Download-button verbs: kids "save" things, grown-ups "download" them.
    public var save: String { kid ? "Save" : "Download" }
    public var saveAll: String { kid ? "Save all" : "Download all" }
    public var savedShort: String { kid ? "Saved" : "Downloaded" }
    public var saving: String { kid ? "Saving…" : "Downloading…" }

    // MARK: Offline

    public var offlineTitle: String { kid ? "You're offline — that's okay!" : "Offline" }

    public func offlineDetail(count: Int) -> String {
        if kid {
            return "Showing the \(count) thing\(count == 1 ? "" : "s") saved on this \(Self.deviceWord)."
        }
        return "Showing \(count) downloaded title\(count == 1 ? "" : "s")."
    }

    // MARK: Sign-in

    /// Friendly line when a password sign-in fails (kid) vs the calm
    /// grown-up variant (DS m5 — the kid line used to show in both modes).
    public var passwordFailed: String {
        kid ? "Hmm, that didn't work. Try again!" : "That password wasn't right — try again."
    }

    // MARK: Loading

    /// Full-screen first-load line on Home.
    public var loadingLibrary: String { kid ? "Finding your shows…" : "Loading library…" }

    // MARK: Math gate ("Ask a grown-up")

    /// The one heading both platforms use (the iOS card and the TV panel
    /// used to disagree on casing/wording).
    public var mathGateTitle: String { "Ask a grown-up" }

    // MARK: Parent PIN

    /// Heading on the PIN entry gate. Deliberately distinct from the math
    /// gate's "Ask a grown-up" heading so the two walls never read as the
    /// same thing.
    public var pinTitle: String { kid ? "A grown-up's secret code" : "Parent PIN" }
    /// Prompt under the heading when opening a grown-up profile.
    public func pinEnterPrompt(name: String) -> String {
        kid ? "A grown-up types their secret code to watch as \(name)" : "Enter the PIN to watch as \(name)"
    }
    /// Prompt on the parent-proof gate; `reason` finishes the sentence
    /// ("sign out", "clear all downloads", …).
    public func pinProofPrompt(_ reason: String) -> String {
        kid ? "A grown-up types their secret code to \(reason)" : "Enter the PIN to \(reason)"
    }
    /// Math-gate flavor of the proof prompt (no PIN set yet).
    public func mathProofPrompt(_ reason: String) -> String {
        "Solve this to \(reason)"
    }
    public var pinForgot: String { "Forgot PIN? Use the account password" }
    /// Shown on the password sheet when the server can't be reached.
    public var passwordOfflineHint: String {
        "You're offline, so the password can't be checked right now. A parent PIN (set up in \(settingsTitle)) works without the internet."
    }
    public var pinSetupTitle: String { "Create a parent PIN" }
    public var pinSetupPrompt: String {
        "4 digits — it unlocks grown-up profiles on this \(Self.deviceWord)"
    }
    public var pinConfirmPrompt: String { "Type it once more to confirm" }
    public var pinMismatch: String { "Those didn't match — start again" }
    public var pinNotNow: String { "Not now" }

    // MARK: Gate lockout (shared by the math gate and the PIN pad)

    public var lockoutTitle: String { kid ? "Too many tries!" : "Too many attempts" }
    public func lockoutCountdown(_ seconds: Int) -> String {
        "Try again in \(seconds) seconds"
    }
    /// VoiceOver announcement when the cooldown expires.
    public var lockoutEnded: String { "You can try again now" }
    /// VoiceOver announcement after a wrong math-gate answer; the fresh
    /// question follows in the same announcement.
    public func wrongAnswer(newQuestion: String) -> String {
        "That's not it. New question: \(Self.spokenMath(newQuestion))"
    }
    /// VoiceOver announcement after a wrong PIN entry.
    public var wrongPIN: String { kid ? "That's not the secret code — try again" : "Wrong PIN — try again" }

    /// Math questions use symbol glyphs ("7 × 4") that VoiceOver reads
    /// poorly — spell the operators out for spoken contexts.
    public static func spokenMath(_ question: String) -> String {
        question
            .replacingOccurrences(of: "×", with: "times")
            .replacingOccurrences(of: "−", with: "minus")
            .replacingOccurrences(of: "+", with: "plus")
    }

    // MARK: Download pause / resume (non-destructive — no confirmation)

    public var pauseDownloadAction: String { "Pause" }
    public var resumeDownloadAction: String { kid ? "Keep going" : "Resume" }
    public var pausedCaption: String { "Paused" }
    /// VoiceOver announcements for pause/resume.
    public func downloadPaused(name: String) -> String {
        kid ? "Paused saving \(name)" : "Paused downloading \(name)"
    }
    public func downloadResumed(name: String) -> String {
        kid ? "Saving \(name) again" : "Resumed downloading \(name)"
    }

    // MARK: App icon (iOS Settings; the row is identity-gated to grown-ups)

    /// `setAlternateIconName` failed — the selection reverts and this shows
    /// in the shared error alert.
    public var appIconChangeFailed: String { "Couldn't change the app icon. Try again." }

    // MARK: Stop-saving confirmation (in-flight download cancel)

    public func stopSavingTitle(name: String) -> String {
        kid ? "Stop saving \(name)?" : "Stop downloading \(name)?"
    }
    public func stopSavingMessage(name: String) -> String {
        kid
            ? "\(name) will stop saving to this \(Self.deviceWord)."
            : "The partial download of \(name) will be discarded."
    }
    public var stopSavingConfirm: String { kid ? "Stop saving" : "Stop download" }
    public var keepSavingConfirm: String { kid ? "Keep saving" : "Keep downloading" }

    // MARK: Stopping a series' downloads without losing what is saved

    /// Title of the sheet a series' download button opens while episodes are
    /// still coming down.
    public func groupDownloadingTitle(name: String) -> String {
        kid ? "Saving \(name)" : "Downloading \(name)"
    }
    public func groupDownloadingMessage(saved: Int, remaining: Int) -> String {
        let left = "\(remaining) more \(remaining == 1 ? "episode is" : "episodes are") on the way."
        guard saved > 0 else { return left }
        let kept = "\(saved) saved \(saved == 1 ? "episode stays" : "episodes stay") on this \(Self.deviceWord)."
        return "\(left) \(kept)"
    }
    /// Cancel what has not finished; keep what has.
    public func stopRemainingAction(remaining: Int) -> String {
        kid
            ? (remaining == 1 ? "Stop saving the last one" : "Stop saving the rest")
            : (remaining == 1 ? "Stop remaining download" : "Stop \(remaining) remaining downloads")
    }
    public var pauseAllAction: String { "Pause all" }
    public var resumeAllAction: String { kid ? "Keep going" : "Resume all" }
    public func removeEverythingAction(saved: Int) -> String {
        saved > 0 ? "Remove all, including \(saved) saved" : "Remove everything"
    }

    /// "Stop all" on the Downloads screen.
    public var stopAllAction: String { "Stop all" }
    public func stopAllTitle(count: Int) -> String {
        kid
            ? "Stop saving \(count) \(count == 1 ? "video" : "videos")?"
            : "Stop \(count) \(count == 1 ? "download" : "downloads")?"
    }
    public var stopAllMessage: String {
        kid
            ? "Anything already saved stays on this \(Self.deviceWord)."
            : "Partial downloads are discarded. Anything already downloaded is kept."
    }

    // MARK: Saved episodes list

    public var savedEpisodesTitle: String { kid ? "Saved episodes" : "Downloaded episodes" }
    public func savedEpisodeCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "episode" : "episodes")"
    }
    public var showEpisodes: String { "Episodes" }
    public var showPage: String { kid ? "About this show" : "Show page" }
    public var backToDownloads: String { kid ? "Saved" : "Downloads" }
    public func removeSavedEpisodeLabel(name: String) -> String { "Remove \(name)" }
    public func removeAllEpisodesAction(count: Int) -> String {
        count == 1 ? "Remove episode" : "Remove all \(count)"
    }

    // MARK: Player

    /// Playback couldn't start because the session is no longer valid.
    public var playerAuthError: String {
        kid ? "Ask a grown-up to sign in again" : "Your session expired — sign in again"
    }
    /// Playback couldn't start/continue because the network or server is
    /// unreachable.
    public var playerNetworkError: String {
        kid ? "We couldn't play this one — is the wifi okay?" : "Couldn't reach the server — check the connection"
    }
    /// The server answered but the video itself failed (format, server error).
    public var playerMediaError: String {
        kid ? "This one doesn't want to play right now — try another!" : "This video couldn't be played"
    }
    public var tryAgain: String { "Try again" }
    public var goBack: String { "Go back" }

    // Kid player cards and persistent controls.
    public var kidExit: String { "Exit" }
    public var kidExitQuestion: String { "Leave this show?" }
    public var kidKeepWatching: String { "Keep watching" }
    public var kidFinished: String { "The end!" }
    public var kidReplay: String { "Replay" }
    public var kidBackToShows: String { "Back to shows" }
    public var kidGetGrownUp: String { "Get a grown-up" }
    public var kidGrownUpHelp: String { "This show needs a grown-up to help." }
    public var kidNextEpisode: String { "Next episode" }
    public func kidNextEpisodeSpoken(_ title: String) -> String { "Next episode. \(title)" }

    /// Skip pill label per segment type ("Skip intro", "Skip recap", …).
    public func skipLabel(for type: MediaSegment.SegmentType) -> String {
        switch type {
        case .intro: return "Skip intro"
        case .outro: return "Skip credits"
        case .recap: return "Skip recap"
        case .preview: return "Skip preview"
        case .commercial: return kid ? "Skip this part" : "Skip commercial"
        case .unknown: return "Skip"
        }
    }

    /// Toast after an automatic skip ("Skipped the intro").
    public func skippedToast(for type: MediaSegment.SegmentType) -> String {
        switch type {
        case .intro: return "Skipped the intro"
        case .outro: return "Skipped the credits"
        case .recap: return "Skipped the recap"
        case .preview: return "Skipped the preview"
        case .commercial: return kid ? "Skipped that part" : "Skipped the commercial"
        case .unknown: return "Skipped ahead"
        }
    }

    /// Toast when a server-side track switch fails (stream re-request).
    public var trackSwitchFailed: String {
        kid ? "That didn't work — still playing the same way" : "Couldn't switch tracks"
    }

    /// VoiceOver announcement when the Up Next countdown appears.
    public func upNextAnnouncement(title: String, seconds: Int) -> String {
        "Up next: \(title) — starting in \(seconds) seconds"
    }

    /// VoiceOver announcements for download completion / failure.
    public func downloadFinished(name: String) -> String {
        kid ? "\(name) is saved" : "\(name) finished downloading"
    }
    public func downloadFailed(name: String) -> String {
        kid ? "We couldn't save \(name)" : "\(name) failed to download"
    }
    public func notEnoughStorage(name: String) -> String {
        kid ? "This device is full — ask a grown-up to make room"
            : "Not enough storage to download \(name). Free up space and try again."
    }
    public var notEnoughSpace: String { "Not enough space" }

    // MARK: Captions

    /// Settings row for the in-app caption size preference.
    public var captionSizeTitle: String { kid ? "Caption size" : "Subtitle size" }
    public var captionSizeSubtitle: String {
        // Honest scope: only text subtitles the app draws can resize —
        // subtitles baked into the video can't (see CaptionStyling).
        kid ? "How big the words on screen are"
            : "Size of text subtitles — ones baked into the video can't change"
    }

    /// Dismissing the Up Next countdown after a natural finish closes the
    /// player — the label says so instead of "Cancel".
    public var upNextDone: String { kid ? "All done" : "Done" }
    /// Dismissing the Up Next countdown raised from "Skip credits" returns
    /// to the still-playing credits.
    public var upNextWatchCredits: String { "Watch credits" }
    public var upNextPlayNow: String { "Play now" }

    /// Settings row: per-profile next-episode autoplay (playback only —
    /// auto-saving next episodes is the separate Downloads setting).
    public var autoplayNextTitle: String { "Autoplay next episode" }
    public var autoplayNextSubtitle: String {
        kid
            ? "When an episode ends, the next one starts by itself"
            : "Start the next episode automatically for this profile"
    }
    /// Tri-state segment labels for the per-profile autoplay row.
    public var autoplayFollowGlobal: String { "Follow global" }
    public var autoplayOn: String { "On" }
    public var autoplayOff: String { "Off" }
    /// The tvOS cycling row's value text — shows the effective state when
    /// following the global default.
    public func autoplayChoiceValue(_ choice: AutoplayNextChoice, globalOn: Bool) -> String {
        switch choice {
        case .followGlobal: return "\(autoplayFollowGlobal) (\(globalOn ? autoplayOn : autoplayOff))"
        case .on: return autoplayOn
        case .off: return autoplayOff
        }
    }
    /// Parent-proof reason for changing the autoplay row from a kid session
    /// (finishes the "…to <reason>" prompt sentence).
    public var changeAutoplayReason: String { "change autoplay" }

    // MARK: Watched state

    /// Explicit mark-watched affordance (grown-up surfaces only).
    public var markWatched: String { "Mark watched" }
    public var markUnwatched: String { "Mark unwatched" }
    /// Spoken/announced value on a watched item (badges are visual only).
    /// Static: the shared card-value helper has no theme access, and the
    /// word doesn't vary by mode.
    public static var watched: String { "Watched" }
    /// VoiceOver announcements after a mark succeeds locally.
    public func markedWatched(_ name: String) -> String { "\(name) marked watched" }
    public func markedUnwatched(_ name: String) -> String { "\(name) marked unwatched" }
    /// Follow-up when the best-effort server sync of a mark fails — the
    /// local flip already announced success, so own the miss.
    public var watchedSyncFailed: String {
        kid ? "Couldn't save that. Try again." : "Couldn't sync watched state to the server."
    }
    /// A favorite write the server refused: the heart was put back.
    public func favoriteSyncFailed(_ name: String) -> String {
        kid ? "Couldn't save that. Try again." : "Couldn't update Favorites for \(name). Try again."
    }

    // MARK: Detail rows (extras / similar / cast)

    /// Detail-screen extras row (sing-alongs, behind-the-scenes).
    public var extrasRow: String { "Extras" }
    public var moreLikeThisRow: String { "More like this" }
    /// Grown-up-only cast & crew strip.
    public var castAndCrewRow: String { "Cast & crew" }

    // MARK: Playback speed (grown-up player control)

    public var playbackSpeed: String { "Playback speed" }
    /// Toast/announcement after a speed change ("Speed 1.5×").
    public func speedChanged(_ speed: PlaybackSpeed) -> String {
        "Speed \(speed.displayName)"
    }

    // MARK: Sleep timer (bedtime tool — every profile, not parent-gated)

    public var sleepTimerTitle: String { "Sleep timer" }

    /// Menu row label for an option.
    public func sleepTimerOptionLabel(_ option: SleepTimer.Option) -> String {
        switch option {
        case .off: return "Off"
        case .afterThisEpisode: return "After this episode"
        case .minutes(let minutes): return "\(minutes) minutes"
        }
    }

    /// Announcement after picking a sleep-timer option.
    public func sleepTimerSet(_ option: SleepTimer.Option) -> String {
        switch option {
        case .off:
            return "Sleep timer off"
        case .afterThisEpisode:
            return kid
                ? "Okay! We'll stop after this episode"
                : "Sleep timer set: stops after this episode"
        case .minutes(let minutes):
            return kid
                ? "Okay! We'll stop in \(minutes) minutes"
                : "Sleep timer set: \(minutes) minutes"
        }
    }

    /// The gentle panel when the timer fires.
    public var bedtimeTitle: String { kid ? "Time for bed!" : "Sleep timer finished" }
    public var bedtimeMessage: String {
        kid
            ? "That's all for now — sweet dreams! A grown-up can press play to keep watching."
            : "Playback is paused. Press play to keep watching."
    }
    /// Boundary case ("after this episode", or a deadline that lapsed during
    /// the credits): the episode is OVER, so the panel must not promise that
    /// play resumes anything.
    public var bedtimeEpisodeOverMessage: String {
        kid
            ? "That's the end of this one — sweet dreams!"
            : "That was the last one for tonight. The episode has ended."
    }
    /// Spoken when the timer fires (the panel is visual).
    public var bedtimeAnnouncement: String {
        kid ? "Time for bed! Your show is paused." : "Sleep timer finished. Playback is paused."
    }

    // MARK: Bedtime curfew (per-kid allowed watch window)

    /// The wind-down panel when a play lands outside the allowed window.
    public var curfewTitle: String { kid ? "Time to wind down" : "Outside watch hours" }
    public var curfewMessage: String {
        kid
            ? "The shows are asleep right now — let's watch again tomorrow. Sweet dreams!"
            : "This profile's watch hours are over for now."
    }
    /// Spoken when the panel appears.
    public var curfewAnnouncement: String {
        kid
            ? "Time to wind down — the shows are asleep right now."
            : "Playback is outside this profile's watch hours."
    }
    /// The proof-gated override button (grants a 1-hour exemption).
    public var curfewOverride: String { "Let them watch anyway" }
    /// Friendly dismiss.
    public var curfewOkay: String { kid ? "Okay, goodnight!" : "OK" }
    /// Parent-proof reason for the override (finishes "…to <reason>").
    public var curfewOverrideReason: String { "let them watch past bedtime" }

    // MARK: Playlists (read-only server playlists)

    public var playlistsSection: String { "Playlists" }
    public func playlistCount(_ count: Int) -> String {
        "\(count) item\(count == 1 ? "" : "s")"
    }

    // MARK: Scrubbing

    /// Live hint while fine-scrubbing (finger dragged below the track).
    public var scrubHalfSpeed: String { "Half speed" }
    public var scrubQuarterSpeed: String { "Quarter speed" }

    // MARK: Quick Connect (code sign-in)

    public var quickConnectButton: String { "Sign in with Quick Connect" }
    public var quickConnectTitle: String { "Quick Connect" }
    /// Instruction line above the big code.
    public var quickConnectInstruction: String {
        "On your phone or computer, open Jellyfin, go to Settings → Quick Connect, and enter this code:"
    }
    public var quickConnectWaiting: String { "Waiting for the code to be entered…" }
    public var quickConnectTimedOut: String {
        "That code expired before it was entered. Start again to get a fresh one."
    }
    public var quickConnectFailed: String {
        "Quick Connect didn't work. Check the server and try again."
    }
    public var quickConnectRetry: String { "Get a new code" }
    /// Announcement when a code is ready.
    public func quickConnectCodeReady(_ code: String) -> String {
        "Quick Connect code: \(code.map(String.init).joined(separator: " "))"
    }

    // MARK: Cast handoff ("Continue on this device?")

    public var castLostTitle: String {
        kid ? "The TV stopped playing" : "Cast session ended"
    }
    public var castLostMessage: String {
        kid
            ? "Want to keep watching here instead?"
            : "Continue watching on this device from where it stopped?"
    }
    public var castContinueHere: String { kid ? "Keep watching here" : "Continue here" }
    public var castContinueDecline: String { kid ? "All done" : "Close" }

    /// Cast remote screen's Up Next offer ("Up next: Ep 4: The Cave").
    public func castUpNext(_ title: String) -> String { "Up next: \(title)" }

    /// "Save all" (series download) failed to fetch the episode list.
    public var saveAllFailed: String {
        kid
            ? "We couldn't save those episodes — try again with wifi"
            : "Couldn't fetch the episode list. Check the connection and try again."
    }

    /// Hero "Play" on a series/box set found nothing playable (offline with
    /// no downloads, or the episode list couldn't be fetched).
    public var groupPlayFailed: String {
        kid
            ? "We couldn't find anything to play — try again with wifi"
            : "Nothing playable was found. Check the connection and try again."
    }

    /// Generic alert dismiss button.
    public var ok: String { "OK" }
    /// Generic abandon-this-attempt button (setup flows, gates).
    public var cancel: String { "Cancel" }

    /// "Play <name>" — spoken + accessibility label for explicit play chips.
    public func playItem(_ name: String) -> String { "Play \(name)" }

    /// Why a tap on unavailable (offline-locked / not-ready) content didn't
    /// work — spoken, announced, and shown in the hint bubbles. Static: the
    /// shared card-feedback helpers have no theme access, and the line
    /// doesn't vary by mode.
    public static var needsInternet: String { "Needs the internet" }
    /// The accessibilityHint variant on locked cards/buttons.
    public static var needsInternetHint: String { "Needs the internet to watch" }

    /// Picture in Picture button accessibility labels (iOS custom player).
    public var pipStart: String { "Picture in Picture" }
    public var pipStop: String { "Exit Picture in Picture" }

    /// tvOS skip-pill hint under the pill: how to act on it.
    public var skipPillPressSelect: String { "press Select" }
    public var skipPillSwipeUp: String { "swipe up" }

    // MARK: Search

    public var searchPlaceholder: String { kid ? "Search for something fun…" : "Search titles, tags, genres" }
    /// Inline notice while a query re-runs over still-visible stale results.
    public var searching: String { kid ? "Looking…" : "Searching…" }
    /// Why the mic button won't start while something is playing (voice
    /// capture would take the audio away from the show).
    public var voiceSearchDuringPlayback: String {
        kid
            ? "Pause the show first, then talk to me"
            : "Pause playback to search by voice."
    }
    public var voiceSearchListening: String { "I'm listening!" }
    public var voiceSearchRetryTitle: String { "I couldn't hear you" }
    public var voiceSearchRetryHint: String { "Let's try talking again." }
    public var voiceSearchTryAgain: String { "Try again" }
    public var voiceSearchHelpTitle: String { "Ask a grown-up for help" }
    public var voiceSearchHelpHint: String { "You can still find shows by their pictures!" }
    public var voiceSearchBrowse: String { "Browse pictures" }

    /// A Spotlight/Siri/widget deep link pointed at a title this profile
    /// can't open (rating-blocked, or the server no longer knows it — a
    /// stale index tile). Say why instead of a silent no-op.
    public var deepLinkUnavailable: String {
        kid
            ? "That one isn't for you right now — pick something else"
            : "That title isn't available for this profile."
    }

    // MARK: Empty vs failed states
    // Empty ("the server really has nothing here") and failed ("we couldn't
    // ask the server") must never share copy — only the second one is fixed
    // by trying again.

    public var loadFailedTitle: String { kid ? "Hmm, that didn't load" : "Couldn't load this" }
    public var loadFailedHint: String {
        kid
            ? "Check the wifi with a grown-up, then try again."
            : "Check the connection and try again."
    }
    /// Inline chip over STILL-VISIBLE cached content when a refresh failed —
    /// additive, never the full-bleed failed state (that's reserved for
    /// having nothing to show at all).
    public var refreshFailedNotice: String {
        kid ? "Hmm, that didn't refresh" : "Couldn't refresh"
    }
    public var emptyGridTitle: String { kid ? "Nothing here yet" : "Nothing here" }
    public var emptyGridHint: String {
        kid ? "Try another shelf, or ask a grown-up to add shows." : "This view has no titles."
    }
    public var emptyGridOfflineHint: String {
        kid
            ? "Save something while you're online and it will show up here."
            : "Nothing from this view is downloaded on this \(Self.deviceWord)."
    }
    public var searchEmptyTitle: String { kid ? "Hmm, nothing yet!" : "No results" }
    public var searchEmptyHint: String {
        kid ? "Try a different word, or tap a category." : "Try a different search term."
    }
    /// Single authored line for one-line empty-search surfaces (tvOS) —
    /// never assemble it from title + hint, the fragments don't punctuate
    /// into a sentence.
    public var searchEmptyLine: String {
        kid
            ? "Hmm, nothing yet! Try a different word, or tap a category."
            : "No results. Try a different search term."
    }
    public var collectionEmpty: String {
        kid ? "There's nothing inside this one yet!" : "This collection is empty."
    }
    /// Placeholder while a collection's members load.
    public var collectionLoading: String {
        kid ? "Let's see what's inside…" : "Loading contents…"
    }
    public var episodesLoading: String { kid ? "Getting the episodes…" : "Loading episodes…" }
    public var episodesLoadFailed: String {
        kid ? "We couldn't get the episodes." : "Couldn't load the episodes."
    }

    // MARK: Empty states

    public var emptyHomeTitle: String { kid ? "Nothing to watch yet" : "No titles yet" }
    public var emptyHomeHint: String {
        kid ? "Ask a grown-up to add some shows." : "Add media to the server to get started."
    }
    public var emptyHomeOfflineTitle: String { kid ? "No internet right now" : "Offline" }
    public func emptyHomeOfflineHint(hasDownloads: Bool) -> String {
        if kid {
            return hasDownloads
                ? "Let's watch something saved on this \(Self.deviceWord)!"
                : "Ask a grown-up to help with the internet."
        }
        return hasDownloads
            ? "Downloaded titles are still available."
            : "Nothing is downloaded on this \(Self.deviceWord)."
    }
}

// MARK: - FinletCopy (fork voice table)
//
// The iOS/tvOS 26 fork ships ONE calm voice. Shipping `AppCopy` keeps its
// kid/grown-up pair unchanged — Finlet screens that still call
// `theme.copy` (grown-up mode via `AppTheme.finlet`) keep working, and any
// string that should match across empty states / rows / identity / search
// goes through this table instead of a third ad-hoc literal.
//
// Consumers outside the allowed Finlet edit set (Downloads empty,
// Viewing Report, ProfilePicker sign-in) should migrate to these accessors
// when those files are next touched; the literals here are the target voice.

public struct FinletCopy: Equatable {
    public init() {}

    // MARK: Identity (matches Settings "Watching as" / "Switch profile")

    public func watchingAs(_ name: String) -> String { "Watching as \(name)" }
    public var switchProfile: String { "Switch profile" }

    // MARK: Home rows — Title Case throughout (no "Next up" / "Continue Watching" mix)

    public var keepWatching: String { "Continue Watching" }
    public var nextUpRow: String { "Next Up" }
    public var favoritesRow: String { "Favorites" }
    public var recentlyAddedRow: String { "Recently Added" }

    private static let tagLabels: [String: String] = [
        "Adventures": "Adventure",
        "Make Me Laugh": "Comedy",
        "Animal Friends": "Animals",
        "Wind-Down for Bedtime": "Bedtime",
        "Blast Into Space": "Space",
    ]

    public func tagLabel(_ label: String) -> String {
        Self.tagLabels[label] ?? label
    }

    // MARK: Browse / Search

    public var librariesSection: String { "Libraries" }
    public var genresSection: String { "Genres" }
    public var topicsSection: String { "Topics" }
    public var playlistsSection: String { "Playlists" }
    public var searchTitle: String { "Search" }
    public var searchPlaceholder: String { "Search titles, tags, genres" }

    public var emptyBrowseTitle: String { "Nothing to browse yet" }
    public var emptyBrowseHint: String {
        "Libraries and categories appear here once the server answers."
    }
    public var emptyBrowseOfflineHint: String {
        "Reconnect to see your libraries and categories."
    }

    // MARK: Empty / loading / failed

    public var emptyHomeTitle: String { "Nothing to watch yet" }
    public var emptyHomeHint: String { "Connect a server to see your library here." }
    public var loadingHomeTitle: String { "Loading Home" }
    public var loadingHomeHint: String { "Fetching this profile's rows from the server." }

    public var emptyDownloadsTitle: String { "No downloads yet" }
    public var emptyDownloadsHint: String {
        "Downloaded titles play without a connection."
    }
    public var downloadsScreenEmptyTitle: String { "No Downloads" }
    public var downloadsActiveSection: String { "Saving Now" }
    public var downloadsDoneSection: String { "On This \(AppCopy.deviceWord)" }
    public var stopSavingAction: String { "Stop Saving" }
    public var deleteDownloadAction: String { "Delete Download" }
    public var deleteAction: String { "Delete" }
    public var stopSavingPartialMessage: String {
        "The part that has been saved so far is discarded."
    }
    public var downloadAgainOfflineMessage: String {
        "It will need to be downloaded again to watch offline."
    }
    public var removeAction: String { "Remove" }
    public var stopAction: String { "Stop" }
    public var tryAgainTitleCase: String { "Try Again" }
    public var pause: String { "Pause" }
    public var resume: String { "Resume" }
    public var storageUsed: String { "Storage Used" }
    public var wifiOnly: String { "Wi-Fi Only" }
    public var on: String { "On" }
    public var off: String { "Off" }
    public var downloadsWifiOnlyOnFooter: String {
        "Downloads started from now on wait for Wi-Fi. Change this in Settings › Downloads."
    }
    public var downloadsWifiOnlyOffFooter: String {
        "Downloads started from now on may use cellular data. Change this in Settings › Downloads."
    }
    public func stopSavingTitle(name: String) -> String { "Stop saving \(name)?" }
    public func deleteDownloadTitle(name: String) -> String { "Delete \(name)?" }
    public var downloadWaiting: String { "Waiting" }
    public var downloadSaving: String { "Saving…" }
    public var downloadPaused: String { "Paused" }
    public func downloadPercent(_ percent: Int) -> String { "\(percent)%" }
    public func downloadPausedPercent(_ percent: Int) -> String { "Paused · \(percent)%" }
    public var downloadCouldntSave: String { "Couldn't save" }
    public func episodeDownloadTitle(series: String, episode: String) -> String {
        "\(series) · \(episode)"
    }

    public var emptyViewingReportTitle: String { "Nothing recorded yet" }
    public func emptyViewingReportHint(name: String) -> String {
        "Watch time shows up here after \(name) watches on this \(AppCopy.deviceWord)."
    }

    public var signInTitle: String { "Sign in" }
    public var signInConfirm: String { "Sign in" }
    public var signingIn: String { "Signing in…" }
    public var noProfilesTitle: String { "No profiles to show" }
    public var cannotReachServerTitle: String { "Can't reach the server" }
    public var cannotReachServerHint: String {
        "Check the address under Change server, then try again."
    }
    public var noServer: String { "No server" }
    public var serverUnreachableError: String {
        "Couldn't reach the server. Check the address and try again."
    }

    public var loadFailedTitle: String { "Couldn't load this" }
    public var loadFailedHint: String { "Check the connection and try again." }
    public var tryAgain: String { "Try again" }

    // MARK: Shared actions

    public var cancel: String { "Cancel" }
    public var done: String { "Done" }
    public var unlock: String { "Unlock" }

    // MARK: Profile picker (FinletProfilePicker)

    public var whosWatchingTitle: String { "Who's watching?" }
    public var noProfilesHint: String {
        "This server hides its accounts, so there is nothing to tap. Sign in with a name and password instead."
    }
    public var tvNoProfilesHint: String {
        "This server hides its accounts. Sign in with a name and password instead."
    }
    public var changeServer: String { "Change server" }
    public var signInWithUsername: String { "Sign in with username" }
    public var signInWithName: String { "Sign in with a name" }
    /// Reasons handed to the proof sheet, which completes "Solve this to …" /
    /// "Enter the PIN to …" — so they are verb phrases, lowercase.
    public func proofReasonWatchAs(_ name: String) -> String { "watch as \(name)" }
    public var proofReasonChangeServers: String { "change servers" }
    /// VoiceOver labels for a profile tile.
    public func profileWatchingNow(_ name: String) -> String { "\(name), watching now" }
    public func profileLocked(_ name: String) -> String { "\(name), locked" }

    // MARK: Sign-in fields (PIN, password, and manual sign-in sheets)

    public var pinField: String { "PIN" }
    public var passwordField: String { "Password" }
    public var usernameField: String { "Username" }
    public func passwordFor(_ name: String) -> String { "\(name)'s password" }
    public var wrongPIN: String { "That code isn't right." }
    public func pinLockoutReopens(_ title: String) -> String {
        "\(title). The gate reopens on its own."
    }
    public func passwordGateTitle(name: String?) -> String {
        guard let name else { return signInTitle }
        return "Hi, \(name)"
    }
    public var manualSignInPrompt: String {
        "Type the account name and password for your server."
    }
    public var firstTimePasswordPrompt: String {
        "First time on this Apple TV — type your password once."
    }

    // MARK: Viewing report (FinletViewingReportScreen)

    public var viewingTitle: String { "Viewing" }
    /// Subject of the empty-state hint when the report spans every profile,
    /// or when the named profile is no longer on the server.
    public var viewingSubjectAnyone: String { "anyone" }
    public var viewingSubjectFallback: String { "this profile" }
    public var thisWeekSection: String { "This Week" }
    public var mostWatchedSection: String { "Most Watched" }
    /// "Nina · This Week" — the all-profiles report names each block.
    public func namedSection(_ name: String, _ section: String) -> String { "\(name) · \(section)" }
    public func weekTotalFooter(_ duration: String) -> String {
        "\(duration) on this \(AppCopy.deviceWord) in the last 7 days."
    }
    public var nothingWatched: String { "Nothing watched" }
    public var chartDayValue: String { "Day" }
    public var chartMinutesValue: String { "Minutes" }
    public var minutesAxisLabel: String { "min" }
}
