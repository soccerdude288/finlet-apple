import XCTest
@testable import MovieTime

// MARK: - Playback-correctness logic
// Pure rules: server/local resume merging, group-play target selection,
// track-language preference application, report PlayMethod mapping, resolve
// error classification, the shared time formatter, and segment-type labels.

@MainActor
final class PlaybackCorrectnessTests: XCTestCase {

    // MARK: Resume merge (server UserData vs local continueStates)

    private let older = Date(timeIntervalSince1970: 1_000)
    private let newer = Date(timeIntervalSince1970: 2_000)

    func testMergeNewerServerWins() {
        let local = ResumeState(positionSeconds: 100, durationSeconds: 1_000, updatedAt: older)
        let merged = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 400,
            serverDurationSeconds: 1_000,
            serverLastPlayed: newer
        )
        XCTAssertEqual(merged?.positionSeconds, 400)
        XCTAssertEqual(merged?.updatedAt, newer)
    }

    func testMergeNewerLocalWins() {
        let local = ResumeState(positionSeconds: 700, durationSeconds: 1_000, updatedAt: newer)
        let merged = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 400,
            serverDurationSeconds: 1_000,
            serverLastPlayed: older
        )
        XCTAssertEqual(merged?.positionSeconds, 700)
    }

    func testMergeMissingLocalTakesServer() {
        let merged = AppStore.mergedResume(
            local: nil,
            serverPositionSeconds: 250,
            serverDurationSeconds: 900,
            serverLastPlayed: newer
        )
        XCTAssertEqual(merged?.positionSeconds, 250)
        XCTAssertEqual(merged?.durationSeconds, 900)
    }

    func testMergeMissingServerKeepsLocal() {
        let local = ResumeState(positionSeconds: 300, durationSeconds: 1_000, updatedAt: older)
        let merged = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: nil,
            serverDurationSeconds: nil,
            serverLastPlayed: nil
        )
        XCTAssertEqual(merged?.positionSeconds, 300)
    }

    func testMergeServerWithoutDateCannotBeatLocal() {
        // A server side with no LastPlayedDate can't prove it's newer.
        let local = ResumeState(positionSeconds: 300, durationSeconds: 1_000, updatedAt: older)
        let merged = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 900,
            serverDurationSeconds: 1_000,
            serverLastPlayed: nil
        )
        XCTAssertEqual(merged?.positionSeconds, 300)
    }

    func testMergeNewerServerWithNoPositionClearsLocal() {
        // Finished elsewhere (position reset to 0, newer date) → resume gone.
        let local = ResumeState(positionSeconds: 300, durationSeconds: 1_000, updatedAt: older)
        let merged = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 0,
            serverDurationSeconds: 1_000,
            serverLastPlayed: newer
        )
        XCTAssertNil(merged)
    }

    func testMergeNothingOnEitherSideIsNil() {
        XCTAssertNil(AppStore.mergedResume(
            local: nil,
            serverPositionSeconds: nil,
            serverDurationSeconds: nil,
            serverLastPlayed: nil
        ))
    }

    func testMergeSkipsServerEntryWithUnknownDuration() {
        // A duration-less entry can't compute a fraction — never written.
        XCTAssertNil(AppStore.mergedResume(
            local: nil,
            serverPositionSeconds: 250,
            serverDurationSeconds: nil,
            serverLastPlayed: newer
        ))
        // With local state, a newer-but-duration-less server position keeps
        // local instead of clobbering (or deleting) it.
        let local = ResumeState(positionSeconds: 300, durationSeconds: 1_000, updatedAt: older)
        // Local's own duration backfills the server side — that still writes.
        let backfilled = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 400,
            serverDurationSeconds: nil,
            serverLastPlayed: newer
        )
        XCTAssertEqual(backfilled?.positionSeconds, 400)
        XCTAssertEqual(backfilled?.durationSeconds, 1_000)
        // No duration anywhere → keep local.
        let durationless = ResumeState(positionSeconds: 300, durationSeconds: 0, updatedAt: older)
        let kept = AppStore.mergedResume(
            local: durationless,
            serverPositionSeconds: 400,
            serverDurationSeconds: nil,
            serverLastPlayed: newer
        )
        XCTAssertEqual(kept?.positionSeconds, 300, "an unusable server entry must not delete local")
    }

    func testMergeToleratesSmallClockSkew() {
        let base = Date(timeIntervalSince1970: 10_000)
        let local = ResumeState(positionSeconds: 300, durationSeconds: 1_000, updatedAt: base)
        // Barely "newer" within the skew tolerance → local wins.
        let withinSkew = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 700,
            serverDurationSeconds: 1_000,
            serverLastPlayed: base.addingTimeInterval(1)
        )
        XCTAssertEqual(withinSkew?.positionSeconds, 300)
        // Clearly newer (past the tolerance) → server wins.
        let pastSkew = AppStore.mergedResume(
            local: local,
            serverPositionSeconds: 700,
            serverDurationSeconds: 1_000,
            serverLastPlayed: base.addingTimeInterval(3)
        )
        XCTAssertEqual(pastSkew?.positionSeconds, 700)
    }

    // MARK: LastPlayedDate parsing (7-digit .NET fractions)

    func testLastPlayedParsesDotNetFractionalSeconds() {
        let data = UserItemData(lastPlayedDate: "2026-05-01T20:11:04.1234567Z")
        XCTAssertNotNil(data.lastPlayed)
        let plain = UserItemData(lastPlayedDate: "2026-05-01T20:11:04Z")
        XCTAssertNotNil(plain.lastPlayed)
        XCTAssertEqual(
            data.lastPlayed!.timeIntervalSince(plain.lastPlayed!),
            0.123,
            accuracy: 0.01
        )
        XCTAssertNil(UserItemData(lastPlayedDate: "not a date").lastPlayed)
        XCTAssertNil(UserItemData().lastPlayed)
    }

    // MARK: Group play-target selection

    private func episode(
        _ id: String,
        index: Int,
        played: Bool = false
    ) -> MediaItem {
        MediaItem(
            id: id, name: "Ep \(index)", type: .episode,
            userData: UserItemData(played: played),
            seriesId: "s1", indexNumber: index
        )
    }

    func testSeriesTargetPrefersResumedEpisode() {
        let episodes = [episode("e3", index: 3), episode("e1", index: 1, played: true), episode("e2", index: 2)]
        let target = AppStore.seriesPlayTarget(in: episodes) { id in
            id == "e3" ? 0.4 : nil
        }
        XCTAssertEqual(target?.id, "e3")
    }

    func testSeriesTargetIgnoresCreditsParkedResume() {
        // A resume fraction ≥ 0.9 is "parked in the credits" — it must not
        // beat the next unplayed episode (parity with the player's 95%
        // stop-report finish gate).
        let episodes = [
            episode("e1", index: 1, played: true),
            episode("e2", index: 2),
            episode("e3", index: 3),
        ]
        let target = AppStore.seriesPlayTarget(in: episodes) { id in
            id == "e2" ? 0.95 : nil
        }
        XCTAssertEqual(target?.id, "e2", "credits-parked episode still wins as first unplayed")

        // With a genuinely-resumed later episode, the credits position loses.
        let target2 = AppStore.seriesPlayTarget(in: episodes) { id in
            if id == "e2" { return 0.95 }
            if id == "e3" { return 0.4 }
            return nil
        }
        XCTAssertEqual(target2?.id, "e3", "a real mid-episode resume beats a credits position")
    }

    func testSeriesTargetFallsBackToFirstUnplayed() {
        let episodes = [episode("e2", index: 2), episode("e1", index: 1, played: true), episode("e3", index: 3)]
        let target = AppStore.seriesPlayTarget(in: episodes) { _ in nil }
        XCTAssertEqual(target?.id, "e2")
    }

    func testSeriesTargetAllPlayedFallsBackToFirst() {
        let episodes = [episode("e2", index: 2, played: true), episode("e1", index: 1, played: true)]
        let target = AppStore.seriesPlayTarget(in: episodes) { _ in nil }
        XCTAssertEqual(target?.id, "e1")
        XCTAssertNil(AppStore.seriesPlayTarget(in: []) { _ in nil })
    }

    func testCollectionTargetPicksFirstUnwatchedMember() {
        let watched = MediaItem(id: "m1", name: "One", type: .movie, userData: UserItemData(played: true))
        let unwatched = MediaItem(id: "m2", name: "Two", type: .movie, userData: UserItemData(played: false))
        XCTAssertEqual(AppStore.collectionPlayTarget(in: [watched, unwatched])?.id, "m2")
        // All watched → start over at the first.
        let watched2 = MediaItem(id: "m2", name: "Two", type: .movie, userData: UserItemData(played: true))
        XCTAssertEqual(AppStore.collectionPlayTarget(in: [watched, watched2])?.id, "m1")
        XCTAssertNil(AppStore.collectionPlayTarget(in: []))
    }

    // MARK: Shared time formatter (hour-aware)

    func testTimeTextUnderAnHour() {
        XCTAssertEqual(TimeText.compact(0), "0:00")
        XCTAssertEqual(TimeText.compact(65), "1:05")
        XCTAssertEqual(TimeText.compact(3_599), "59:59")
        XCTAssertEqual(TimeText.compact(-5), "0:00")
        XCTAssertEqual(TimeText.compact(.nan), "0:00")
    }

    func testTimeTextHourAware() {
        XCTAssertEqual(TimeText.compact(3_600), "1:00:00")
        // The 2h05m case: 2 * 3600 + 5 * 60 = 7500.
        XCTAssertEqual(TimeText.compact(7_500), "2:05:00")
        XCTAssertEqual(TimeText.compact(7_512), "2:05:12")
    }

    // MARK: Track-language preference → stream indexes

    private func source(
        audio: [(index: Int, lang: String?, isDefault: Bool)],
        subs: [(index: Int, lang: String?)] = []
    ) -> MediaSourceInfo {
        var streams: [MediaSourceInfo.MediaStream] = audio.map {
            MediaSourceInfo.MediaStream(
                type: "Audio", index: $0.index, language: $0.lang, isDefault: $0.isDefault
            )
        }
        streams += subs.map {
            MediaSourceInfo.MediaStream(
                type: "Subtitle", codec: "subrip", index: $0.index, language: $0.lang
            )
        }
        return MediaSourceInfo(id: "src", mediaStreams: streams)
    }

    func testPreferredAudioIndexPicksMatchingNonDefaultTrack() {
        let src = source(audio: [(1, "eng", true), (2, "fra", false)])
        let picked = PlaybackSelector.preferredTrackIndexes(
            source: src,
            preferences: TrackPreferences(audioLanguage: "fra")
        )
        XCTAssertEqual(picked.audio, 2)
        XCTAssertNil(picked.subtitle)
    }

    func testPreferredAudioMatchingDefaultNeedsNoIndex() {
        // Requesting the default's own index would force a pointless
        // stream re-request.
        let src = source(audio: [(1, "eng", true), (2, "fra", false)])
        let picked = PlaybackSelector.preferredTrackIndexes(
            source: src,
            preferences: TrackPreferences(audioLanguage: "eng")
        )
        XCTAssertNil(picked.audio)
    }

    func testPreferredAudioIgnoredForSingleTrackAndNoMatch() {
        let single = source(audio: [(1, "eng", true)])
        XCTAssertNil(PlaybackSelector.preferredTrackIndexes(
            source: single, preferences: TrackPreferences(audioLanguage: "fra")
        ).audio)
        let noMatch = source(audio: [(1, "eng", true), (2, "deu", false)])
        XCTAssertNil(PlaybackSelector.preferredTrackIndexes(
            source: noMatch, preferences: TrackPreferences(audioLanguage: "fra")
        ).audio)
    }

    func testPreferredSubtitleIndexMatchesLanguage() {
        let src = source(audio: [(1, "eng", true)], subs: [(3, "eng"), (4, "spa")])
        let picked = PlaybackSelector.preferredTrackIndexes(
            source: src,
            preferences: TrackPreferences(subtitleLanguage: "spa")
        )
        XCTAssertEqual(picked.subtitle, 4)
    }

    func testExplicitSubtitleOffRequestsOffSentinel() {
        // OFF is an enforced choice, not an absence: the resolve must send
        // Jellyfin's -1 sentinel so the server can't re-enable a default
        // subtitle track.
        let src = source(audio: [(1, "eng", true)], subs: [(3, "eng")])
        let picked = PlaybackSelector.preferredTrackIndexes(
            source: src,
            preferences: TrackPreferences(subtitleLanguage: TrackPreferences.subtitlesOff)
        )
        XCTAssertEqual(picked.subtitle, PlaybackSelector.subtitleStreamOff)

        // A source with no subtitle streams has nothing to turn off — no
        // pointless re-request.
        let noSubs = source(audio: [(1, "eng", true)])
        XCTAssertNil(PlaybackSelector.preferredTrackIndexes(
            source: noSubs,
            preferences: TrackPreferences(subtitleLanguage: TrackPreferences.subtitlesOff)
        ).subtitle)
    }

    func testLanguageNormalizationBridgesBCP47AndISO639() {
        // A native-track choice remembers "en"/"en-US"; Jellyfin streams
        // report "eng" — they must match.
        XCTAssertEqual(LanguageCodes.alpha3("en"), "eng")
        XCTAssertEqual(LanguageCodes.alpha3("en-US"), "eng")
        XCTAssertEqual(LanguageCodes.alpha3("eng"), "eng")
        XCTAssertNil(LanguageCodes.alpha3(nil))
        XCTAssertNil(LanguageCodes.alpha3(""))

        let src = source(audio: [(1, "spa", true), (2, "eng", false)])
        let picked = PlaybackSelector.preferredTrackIndexes(
            source: src,
            preferences: TrackPreferences(audioLanguage: "en-US")
        )
        XCTAssertEqual(picked.audio, 2)
    }

    func testLanguageNormalizationBridgesISO6392BAndT() {
        // Files tagged with 639-2/B codes must match preferences recorded
        // as BCP-47 or /T codes — Locale only speaks /T.
        XCTAssertEqual(LanguageCodes.alpha3("ger"), LanguageCodes.alpha3("de"))
        XCTAssertEqual(LanguageCodes.alpha3("fre"), LanguageCodes.alpha3("fr"))
        XCTAssertEqual(LanguageCodes.alpha3("chi"), LanguageCodes.alpha3("zh"))
        XCTAssertEqual(LanguageCodes.alpha3("ger"), "deu")
        XCTAssertEqual(LanguageCodes.alpha3("dut"), "nld")

        let src = source(audio: [(1, "eng", true), (2, "ger", false)])
        let picked = PlaybackSelector.preferredTrackIndexes(
            source: src,
            preferences: TrackPreferences(audioLanguage: "de")
        )
        XCTAssertEqual(picked.audio, 2)
    }

    // MARK: PlayMethod mapping for reports

    func testReportPlayMethodMapping() {
        XCTAssertEqual(PlaybackMethod.localFile.reportPlayMethod, "DirectPlay")
        XCTAssertEqual(PlaybackMethod.directPlay.reportPlayMethod, "DirectPlay")
        XCTAssertEqual(PlaybackMethod.directStream.reportPlayMethod, "DirectStream")
        XCTAssertEqual(PlaybackMethod.transcode.reportPlayMethod, "Transcode")
    }

    func testResolvedPlaybackBuildsReportContext() {
        let resolved = ResolvedPlayback(
            url: URL(string: "http://example/stream")!,
            method: .directStream,
            mediaSourceID: "src-1",
            playSessionID: "sess-1"
        )
        let context = resolved.reportContext
        XCTAssertEqual(context.playSessionID, "sess-1")
        XCTAssertEqual(context.mediaSourceID, "src-1")
        XCTAssertEqual(context.playMethod, "DirectStream")
    }

    // MARK: Resolve error classification

    func testClassifyResolveErrors() {
        XCTAssertEqual(AppStore.classifyResolveError(JellyfinError.http(401)), .auth)
        XCTAssertEqual(AppStore.classifyResolveError(JellyfinError.http(403)), .auth)
        XCTAssertEqual(AppStore.classifyResolveError(JellyfinError.http(500)), .media)
        XCTAssertEqual(AppStore.classifyResolveError(JellyfinError.decoding("bad")), .media)
        XCTAssertEqual(AppStore.classifyResolveError(JellyfinError.notConnected), .network)
        XCTAssertEqual(AppStore.classifyResolveError(URLError(.timedOut)), .network)
    }

    // MARK: Segment-type skip labels (kid + grown-up voices)

    func testSkipLabelsFollowSegmentType() {
        let copy = AppCopy(mode: .kid)
        XCTAssertEqual(copy.skipLabel(for: .intro), "Skip intro")
        XCTAssertEqual(copy.skipLabel(for: .recap), "Skip recap")
        XCTAssertEqual(copy.skipLabel(for: .preview), "Skip preview")
        XCTAssertEqual(copy.skipLabel(for: .outro), "Skip credits")
        XCTAssertEqual(copy.skippedToast(for: .recap), "Skipped the recap")
        // The behavior collapse (recap/preview → intro-style seek) is
        // unchanged — only the words follow the type.
        XCTAssertEqual(MediaSegments.skipKind(for: .recap), .intro)
        XCTAssertEqual(MediaSegments.skipKind(for: .preview), .intro)
    }

    func testUpNextDismissLabelsAreHonest() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)
        XCTAssertEqual(kid.upNextDone, "All done")
        XCTAssertEqual(grown.upNextDone, "Done")
        XCTAssertEqual(kid.upNextWatchCredits, "Watch credits")
    }

}
