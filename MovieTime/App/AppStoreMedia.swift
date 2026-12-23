import Foundation
import UIKit

// MARK: - Media facade used by the screens
// Screens never talk to the API or download engine directly for images and
// playback — these helpers pick local-vs-remote and gate on offline state.

extension AppStore {
    /// Quantized display pixels keep repeated card sizes on the same server variant.
    func cardImageWidth(points: CGFloat) -> Int {
        let pixels = max(128, Int(ceil(points * UIScreen.main.scale)))
        return ((pixels + 63) / 64) * 64
    }
    /// Remote artwork URL (nil when offline — callers also pass localImageURL).
    func imageURL(for item: MediaItem, kind: ImageKind = .primary, maxWidth: Int = 400) -> URL? {
        guard !offline else { return nil }
        let tag: String?
        switch kind {
        case .primary: tag = item.imageTags?["Primary"]
        case .backdrop: tag = item.backdropImageTags?.first ?? item.imageTags?["Backdrop"]
        case .thumb: tag = item.imageTags?["Thumb"]
        case .logo: tag = item.imageTags?["Logo"]
        }
        return api.imageURL(itemID: item.id, kind: kind, tag: tag, maxWidth: maxWidth)
    }

    /// Artwork cached on disk next to a download, for offline rendering.
    func localImageURL(for item: MediaItem, kind: ImageKind = .primary) -> URL? {
        downloads.localImageURL(for: item.id, kind: kind)
    }

    /// A cast/crew member's headshot (nil offline or when the server has
    /// none — the strip falls back to an initial).
    func personImageURL(for person: PersonInfo, maxWidth: Int = 200) -> URL? {
        guard !offline, let tag = person.primaryImageTag else { return nil }
        return api.imageURL(itemID: person.id, kind: .primary, tag: tag, maxWidth: maxWidth)
    }

    /// Best artwork kind for a 16:9 thumb card. An episode's Primary is
    /// already a landscape still; for everything else a portrait Primary
    /// would get center-cropped into the frame, so prefer the server's
    /// landscape art (Thumb, then Backdrop) and only fall back to Primary
    /// when nothing landscape exists.
    func thumbImageKind(for item: MediaItem) -> ImageKind {
        guard item.type != .episode else { return .primary }
        if item.imageTags?["Thumb"] != nil { return .thumb }
        if item.backdropImageTags?.first != nil || item.imageTags?["Backdrop"] != nil {
            return .backdrop
        }
        return .primary
    }

    /// Remote landscape art for thumb cards (see `thumbImageKind`).
    func thumbImageURL(for item: MediaItem, maxWidth: Int = 600) -> URL? {
        imageURL(for: item, kind: thumbImageKind(for: item), maxWidth: maxWidth)
    }

    /// Cached landscape art for thumb cards. Downloads only snapshot
    /// Primary + Backdrop, so a Thumb preference resolves to the cached
    /// Backdrop, then Primary.
    func localThumbImageURL(for item: MediaItem) -> URL? {
        if thumbImageKind(for: item) == .primary { return localImageURL(for: item) }
        return localImageURL(for: item, kind: .backdrop) ?? localImageURL(for: item)
    }

    /// Why a playback resolve failed — drives the player's error message
    /// (and the auth failure's re-auth path).
    enum PlaybackFailure: Error, Equatable {
        /// The server rejected our token (401/403) — session is dead.
        case auth
        /// The network/server can't be reached (offline, timeout, transport).
        case network
        /// The server answered but the item can't be played (bad response,
        /// server error, no usable source).
        case media
    }

    /// Resolve what the player should actually open: the downloaded file when
    /// we have one, otherwise the best server path (direct play → direct
    /// stream/remux → transcode) per `PlaybackSelector.classify`. Capped at
    /// 10 s so a dying connection can't leave the player spinning for the
    /// full URLSession timeout.
    ///
    /// Pass `audioStreamIndex` to re-request a server-driven stream with a
    /// different audio track (skips the local file — switching tracks only
    /// applies to streaming). Pass `subtitleStreamIndex` to have the server
    /// deliver/burn a subtitle stream (forces the HLS path). Pass `profile`
    /// to resolve for a different consumer (Chromecast) — that also skips
    /// the local file, since the remote device can't read this disk.
    /// Pass `applyStoredPreferences: false` when the resolve carries an
    /// EXPLICIT user intent (the in-player track switches): nil indexes
    /// then mean "the plain default stream", never "re-apply the stored
    /// preferences" — without this, turning subtitles off on a single-audio
    /// stream resolved with both indexes nil and the remembered subtitle
    /// language immediately re-applied itself.
    func resolvePlayback(
        for item: MediaItem,
        audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil,
        profile: DeviceProfile? = nil,
        applyStoredPreferences: Bool = true,
        serverStreamOnly: Bool = false,
        maxBitrate: Int? = nil
    ) async -> ResolvedPlayback? {
        try? await resolvePlaybackDetailed(
            for: item,
            audioStreamIndex: audioStreamIndex,
            subtitleStreamIndex: subtitleStreamIndex,
            profile: profile,
            applyStoredPreferences: applyStoredPreferences,
            serverStreamOnly: serverStreamOnly,
            maxBitrate: maxBitrate
        )
    }

    /// `resolvePlayback` that reports WHY it failed (`PlaybackFailure`) so
    /// the player can tell an expired session from a dead network from a
    /// broken file. When the caller passes no explicit stream indexes, the
    /// profile's remembered track languages are applied here — which is what
    /// carries a chosen audio/subtitle language across episodes, sessions,
    /// and Up Next autoplay.
    ///
    /// `serverStreamOnly` asks for this device's profile minus direct play,
    /// for the player's fallback after AVPlayer rejected a direct-played file.
    /// `maxBitrate` caps the stream below the quality setting (the player's
    /// step-down after repeated stalls, `BitrateLadder`); it never raises it.
    func resolvePlaybackDetailed(
        for item: MediaItem,
        audioStreamIndex: Int? = nil,
        subtitleStreamIndex: Int? = nil,
        profile: DeviceProfile? = nil,
        applyStoredPreferences: Bool = true,
        serverStreamOnly: Bool = false,
        maxBitrate: Int? = nil
    ) async throws -> ResolvedPlayback {
        // Own-device override; `profile` stays the caller's (cast) profile so
        // the stored-preference logic below still treats this as own-device.
        let settingBitrate = settings.streamQuality.maxBitrate
        let ownBitrate = min(maxBitrate ?? settingBitrate, settingBitrate)
        let ownProfile: DeviceProfile?
        if profile == nil, serverStreamOnly || ownBitrate < settingBitrate {
            let capped = DeviceProfile.movieTime(maxStreamingBitrate: ownBitrate)
            ownProfile = serverStreamOnly ? capped.withoutDirectPlay() : capped
        } else {
            ownProfile = nil
        }
        if applyStoredPreferences, profile == nil, !serverStreamOnly,
           audioStreamIndex == nil, subtitleStreamIndex == nil,
           let local = playableLocalURL(for: item) {
            PlaybackLog.logger.info("playback \(item.id, privacy: .public): local file")
            return ResolvedPlayback(url: local, method: .localFile)
        }
        guard !offline else { throw PlaybackFailure.network }
        do {
            let itemID = item.id
            // The version this profile chose (2D / 3D …), asked for here
            // rather than by each caller so every path — the player, its
            // stream fallbacks and track switches, Cast — agrees on it.
            var sourceID = preferredMediaSourceID(for: item)
            var info = try await fetchPlaybackInfo(
                itemID: itemID,
                audioStreamIndex: audioStreamIndex,
                subtitleStreamIndex: subtitleStreamIndex,
                profile: profile ?? ownProfile,
                mediaSourceID: sourceID
            )
            // A version id is the server's, and it changes: updating Jellyfin
            // (10.11 → 12.4 re-issued the 3D id of a title here) or rescanning
            // gives the file a new one. Asked for an id it no longer has, the
            // server answers with NO sources rather than the default, so a
            // stored choice from before would fail every Play. Forget it and
            // ask again for the default version.
            if let requested = sourceID,
               !info.mediaSources.contains(where: { $0.id == requested }) {
                PlaybackLog.logger.warning(
                    "playback \(itemID, privacy: .public): version \(requested, privacy: .public) is gone — using the default"
                )
                setPreferredVersion(nil, for: item)
                sourceID = nil
                info = try await fetchPlaybackInfo(
                    itemID: itemID,
                    audioStreamIndex: audioStreamIndex,
                    subtitleStreamIndex: subtitleStreamIndex,
                    profile: profile ?? ownProfile,
                    mediaSourceID: nil
                )
            }
            guard var source = MediaSourceInfo.select(info.mediaSources, id: sourceID)
            else { throw PlaybackFailure.media }

            // Apply the profile's remembered track languages (own-device
            // default resolves only — explicit indexes, explicit-intent
            // switches, and cast profiles already know what they want).
            var effectiveAudioIndex = audioStreamIndex
            var effectiveSubtitleIndex = subtitleStreamIndex
            if applyStoredPreferences, profile == nil,
               audioStreamIndex == nil, subtitleStreamIndex == nil {
                let preferred = PlaybackSelector.preferredTrackIndexes(
                    source: source,
                    preferences: trackPreferences
                )
                if preferred.audio != nil || preferred.subtitle != nil {
                    PlaybackLog.logger.info(
                        "playback \(itemID, privacy: .public): applying track prefs audio=\(preferred.audio.map(String.init) ?? "-", privacy: .public) subtitle=\(preferred.subtitle.map(String.init) ?? "-", privacy: .public)"
                    )
                    // Best-effort: a failed preference re-request must never
                    // abort playback the first resolve already secured.
                    if let rerequested = try? await fetchPlaybackInfo(
                        itemID: itemID,
                        audioStreamIndex: preferred.audio,
                        subtitleStreamIndex: preferred.subtitle,
                        profile: ownProfile,
                        mediaSourceID: sourceID
                    ), let preferredSource = MediaSourceInfo.select(rerequested.mediaSources, id: sourceID) {
                        // The first PlaybackInfo may have opened a session
                        // we're abandoning — report it stopped so the server
                        // can clean it up instead of orphaning it.
                        if let abandoned = info.playSessionId,
                           abandoned != rerequested.playSessionId {
                            let api = self.api
                            Task.detached {
                                await api.reportPlaybackStopped(
                                    itemID: itemID,
                                    positionSeconds: 0,
                                    context: PlaybackReportContext(playSessionID: abandoned)
                                )
                            }
                        }
                        info = rerequested
                        source = preferredSource
                        effectiveAudioIndex = preferred.audio
                        effectiveSubtitleIndex = preferred.subtitle
                    } else {
                        PlaybackLog.logger.warning(
                            "playback \(itemID, privacy: .public): track-pref re-request failed — falling back to the default stream"
                        )
                    }
                }
            }

            let method = PlaybackSelector.classify(source)
            let url: URL?
            switch method {
            case .directPlay:
                url = api.streamURL(itemID: itemID, mediaSourceID: source.id, container: source.container)
            case .directStream, .transcode:
                if let transcoding = source.transcodingUrl, let base = api.baseURL {
                    url = Self.resolve(serverPath: transcoding, against: base)
                } else {
                    // SupportsDirectStream without a URL (or a degenerate
                    // response): the static stream endpoint still works — but
                    // it serves the ORIGINAL container untouched, so if the
                    // server really wanted a remux this hands AVPlayer a file
                    // it may not open. Log loudly so it's diagnosable.
                    PlaybackLog.logger.warning(
                        "playback \(itemID, privacy: .public): \(method.rawValue, privacy: .public) had no transcodingUrl — falling back to static stream (container=\(source.container ?? "?", privacy: .public))"
                    )
                    url = api.streamURL(itemID: itemID, mediaSourceID: source.id, container: source.container)
                }
            case .localFile:
                url = nil // unreachable — local files never come from PlaybackInfo
            }
            guard let url else { throw PlaybackFailure.media }

            let container = source.container ?? "?"
            let reasons = (source.transcodeReasons ?? []).joined(separator: ",")
            PlaybackLog.logger.info(
                "playback \(itemID, privacy: .public): \(method.rawValue, privacy: .public) container=\(container, privacy: .public) reasons=\(reasons.isEmpty ? "none" : reasons, privacy: .public) source=\(source.id ?? "?", privacy: .public)"
            )
            return ResolvedPlayback(
                url: url,
                method: method,
                mediaSourceID: source.id,
                playSessionID: info.playSessionId,
                audioTracks: PlaybackAudioTrack.tracks(from: source),
                selectedAudioStreamIndex: effectiveAudioIndex,
                subtitleTracks: PlaybackSubtitleTrack.tracks(from: source),
                selectedSubtitleStreamIndex: effectiveSubtitleIndex
            )
        } catch let failure as PlaybackFailure {
            throw failure
        } catch {
            throw Self.classifyResolveError(error)
        }
    }

    /// PlaybackInfo with the 10 s cap (see `resolvePlaybackDetailed` doc).
    private func fetchPlaybackInfo(
        itemID: String,
        audioStreamIndex: Int?,
        subtitleStreamIndex: Int?,
        profile: DeviceProfile?,
        mediaSourceID: String? = nil
    ) async throws -> PlaybackInfoResponse {
        let api = self.api
        return try await withThrowingTaskGroup(of: PlaybackInfoResponse.self) { group -> PlaybackInfoResponse in
            group.addTask {
                try await api.playbackInfo(
                    itemID: itemID,
                    audioStreamIndex: audioStreamIndex,
                    subtitleStreamIndex: subtitleStreamIndex,
                    profile: profile,
                    mediaSourceID: mediaSourceID
                )
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                throw JellyfinError.notConnected
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw JellyfinError.notConnected }
            return first
        }
    }

    /// Sorts a thrown resolve error into a `PlaybackFailure` kind.
    static func classifyResolveError(_ error: Error) -> PlaybackFailure {
        switch error {
        case JellyfinError.http(401), JellyfinError.http(403):
            return .auth
        case JellyfinError.notConnected, JellyfinError.invalidURL:
            return .network
        case JellyfinError.http, JellyfinError.decoding:
            return .media
        case is URLError:
            return .network
        default:
            return .network
        }
    }

    // MARK: Track language memory (per profile)

    /// Records the language of a chosen audio track so later resolves keep it.
    func rememberAudioLanguage(_ languageCode: String?) {
        guard let languageCode, !languageCode.isEmpty else { return }
        guard trackPreferences.audioLanguage != languageCode else { return }
        trackPreferences.audioLanguage = languageCode
    }

    /// Records a chosen subtitle language — or the explicit "off" choice
    /// (`explicitOff`), so autoplay chains don't resurrect subtitles a kid
    /// turned off.
    func rememberSubtitleLanguage(_ languageCode: String?, explicitOff: Bool = false) {
        let value = explicitOff ? TrackPreferences.subtitlesOff : languageCode
        guard let value, !value.isEmpty else { return }
        guard trackPreferences.subtitleLanguage != value else { return }
        trackPreferences.subtitleLanguage = value
    }

    // MARK: Playback extras (chapters, trickplay, media segments)

    /// Everything beyond the stream URL that enriches the player, fetched
    /// best-effort after playback starts. Any piece the server doesn't have
    /// (old server, no plugin data, offline) degrades to empty/nil silently.
    struct PlaybackExtras {
        var chapters: [ChapterMarker] = []
        var segments: [MediaSegment] = []
        var trickplay: TrickplayInfo? = nil
    }

    func playbackExtras(for item: MediaItem, mediaSourceID: String?) async -> PlaybackExtras {
        guard !offline else { return PlaybackExtras() }
        let api = self.api
        let itemID = item.id
        async let fullItemTask = try? api.item(id: itemID)
        async let segmentsTask = try? api.mediaSegments(itemID: itemID)
        let resolvedItem = await fullItemTask
        let segments = (await segmentsTask) ?? []
        let extras = PlaybackExtras(
            chapters: Chapters.markers(from: resolvedItem?.chapters),
            segments: segments,
            trickplay: Trickplay.manifest(from: resolvedItem?.trickplay, mediaSourceID: mediaSourceID)
        )
        PlaybackLog.logger.info(
            "playback extras \(itemID, privacy: .public): chapters=\(extras.chapters.count) segments=\(extras.segments.count) trickplay=\(extras.trickplay != nil)"
        )
        return extras
    }

    /// URL of one trickplay tile sheet for the playing item.
    func trickplaySheetURL(itemID: String, info: TrickplayInfo, sheetIndex: Int, mediaSourceID: String?) -> URL? {
        api.trickplayURL(itemID: itemID, width: info.width, index: sheetIndex, mediaSourceID: mediaSourceID)
    }

    /// One trickplay tile sheet's bytes, fetched through the authenticated
    /// client path (Authorization header + the client's session) so
    /// header-auth servers work — never raw URLSession.shared.
    func trickplaySheetData(at url: URL) async -> Data? {
        try? await api.imageData(at: url)
    }

    /// Joins a server-relative path (e.g. `/videos/…/master.m3u8?…`) onto the
    /// base URL WITHOUT dropping a reverse-proxy base path the way
    /// `URL(string:relativeTo:)` does for absolute paths.
    static func resolve(serverPath: String, against base: URL) -> URL? {
        if serverPath.lowercased().hasPrefix("http") {
            return URL(string: serverPath)
        }
        var prefix = base.absoluteString
        if prefix.hasSuffix("/") { prefix.removeLast() }
        let path = serverPath.hasPrefix("/") ? serverPath : "/" + serverPath
        return URL(string: prefix + path)
    }

    // MARK: Progress reporting (always saves resume locally; server is best-effort)

    func reportPlaybackStart(_ item: MediaItem, positionSeconds: Double, context: PlaybackReportContext? = nil) {
        guard !offline else { return }
        let api = self.api
        let itemID = item.id
        Task.detached { await api.reportPlaybackStart(itemID: itemID, positionSeconds: positionSeconds, context: context) }
    }

    func reportPlaybackProgress(
        _ item: MediaItem,
        positionSeconds: Double,
        durationSeconds: Double,
        isPaused: Bool,
        context: PlaybackReportContext? = nil
    ) {
        setResume(itemID: item.id, positionSeconds: positionSeconds, durationSeconds: durationSeconds)
        // Viewing report: the tick's position delta is the watch-time
        // increment (local ledger, all platforms, offline included).
        recordWatchTick(item: item, positionSeconds: positionSeconds, isPaused: isPaused)
        guard !offline else {
            // Watched in the car: queue it so the server learns the position
            // next time we're connected instead of dropping it.
            pendingProgressSync[item.id] = ResumeState(
                positionSeconds: positionSeconds,
                durationSeconds: durationSeconds
            )
            return
        }
        let api = self.api
        let itemID = item.id
        Task.detached { await api.reportPlaybackProgress(itemID: itemID, positionSeconds: positionSeconds, isPaused: isPaused, context: context) }
    }

    func reportPlaybackStopped(
        _ item: MediaItem,
        positionSeconds: Double,
        durationSeconds: Double,
        context: PlaybackReportContext? = nil
    ) {
        let finished = durationSeconds > 0 && positionSeconds / durationSeconds >= 0.95
        if finished {
            clearResume(itemID: item.id)
        } else {
            setResume(itemID: item.id, positionSeconds: positionSeconds, durationSeconds: durationSeconds)
        }
        guard !offline else {
            pendingProgressSync[item.id] = ResumeState(
                positionSeconds: positionSeconds,
                durationSeconds: durationSeconds
            )
            return
        }
        let api = self.api
        let itemID = item.id
        Task.detached {
            await api.reportPlaybackStopped(itemID: itemID, positionSeconds: positionSeconds, context: context)
            if finished { try? await api.markPlayed(itemID: itemID, played: true) }
        }
    }
}
