import XCTest
@testable import FinletTV

// MARK: - Grid refresh ownership

@MainActor
final class FinletTVGridRefreshTests: XCTestCase {

    func testOlderSuccessCannotReplaceNewerRefresh() throws {
        var state = FinletTVGridState()
        let older = try XCTUnwrap(state.begin(profileID: "kid"))
        let newer = try XCTUnwrap(state.begin(profileID: "kid"))
        let newItem = finletTVMovie("new")

        state.finish(.success([newItem]), visibleItems: [newItem], profileID: "kid",
                     requestID: newer, currentProfileID: "kid")
        state.finish(.success([finletTVMovie("old")]), visibleItems: [], profileID: "kid",
                     requestID: older, currentProfileID: "kid")

        XCTAssertEqual(state.items(for: "kid").map(\.id), ["new"])
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertFalse(state.refreshFailed)
    }

    func testOlderFailureCannotRaiseWarningAfterNewerRefresh() throws {
        var state = FinletTVGridState()
        let cached = finletTVMovie("cached")
        let initial = try XCTUnwrap(state.begin(profileID: "kid"))
        state.finish(.success([cached]), visibleItems: [cached], profileID: "kid",
                     requestID: initial, currentProfileID: "kid")

        let older = try XCTUnwrap(state.begin(profileID: "kid"))
        let newer = try XCTUnwrap(state.begin(profileID: "kid"))
        state.finish(.failure(QueryError()), visibleItems: [], profileID: "kid",
                     requestID: older, currentProfileID: "kid")
        XCTAssertEqual(state.items(for: "kid").map(\.id), ["cached"])
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertFalse(state.refreshFailed)

        let fresh = finletTVMovie("fresh")
        state.finish(.success([fresh]), visibleItems: [fresh], profileID: "kid",
                     requestID: newer, currentProfileID: "kid")
        XCTAssertEqual(state.items(for: "kid").map(\.id), ["fresh"])
        XCTAssertFalse(state.refreshFailed)
    }

    func testProfileSwitchRejectsOldCompletionAndClearsGrid() throws {
        var state = FinletTVGridState()
        let adult = finletTVMovie("adult")
        let first = try XCTUnwrap(state.begin(profileID: "adult"))
        state.finish(.success([adult]), visibleItems: [adult], profileID: "adult",
                     requestID: first, currentProfileID: "adult")

        XCTAssertTrue(state.items(for: "kid").isEmpty)
        state.activate(profileID: "kid")
        let second = try XCTUnwrap(state.begin(profileID: "kid"))
        state.finish(.failure(QueryError()), visibleItems: [], profileID: "adult",
                     requestID: first, currentProfileID: "kid")
        XCTAssertTrue(state.items(for: "kid").isEmpty)
        XCTAssertEqual(state.phase, .loading)
        XCTAssertFalse(state.refreshFailed)

        let kid = finletTVMovie("kid")
        state.finish(.success([kid]), visibleItems: [kid], profileID: "kid",
                     requestID: second, currentProfileID: "kid")
        XCTAssertEqual(state.items(for: "kid").map(\.id), ["kid"])
        XCTAssertEqual(state.phase, .loaded)
    }
}

// MARK: - Search profile ownership

@MainActor
final class FinletTVSearchProfileTests: XCTestCase {

    func testFailedRefreshRetainsHitsUntilSameTermRetrySucceeds() throws {
        var state = FinletTVSearchState()
        let profileID = "kid"
        let term = "movie"
        let cached = finletTVMovie("cached", name: "First Movie")
        let replacement = finletTVMovie("replacement", name: "Second Movie")

        let initial = try XCTUnwrap(state.begin(term, profileID: profileID))
        state.finish(.success([cached]), visibleResults: [cached], profileID: profileID,
                     requestID: initial, currentProfileID: profileID)
        XCTAssertEqual(state.visibleResults(for: profileID).map(\.id), ["cached"])
        XCTAssertEqual(state.phase, .loaded)

        let refresh = try XCTUnwrap(state.begin(term, profileID: profileID))
        state.finish(.failure(QueryError()), visibleResults: [], profileID: profileID,
                     requestID: refresh, currentProfileID: profileID)
        XCTAssertEqual(state.visibleResults(for: profileID).map(\.id), ["cached"])
        XCTAssertEqual(state.phase, .failed)

        let retry = try XCTUnwrap(state.begin(term, profileID: profileID))
        XCTAssertEqual(state.visibleResults(for: profileID).map(\.id), ["cached"])
        state.finish(.success([replacement]), visibleResults: [replacement], profileID: profileID,
                     requestID: retry, currentProfileID: profileID)
        XCTAssertEqual(state.visibleResults(for: profileID).map(\.id), ["replacement"])
        XCTAssertEqual(state.phase, .loaded)
    }

    func testProfileSwitchClearsHitsAndRejectsLateOldProfileSearch() throws {
        var state = FinletTVSearchState()
        let adultHit = finletTVMovie("adult-hit", name: "Date Night")
        let kidHit = finletTVMovie("kid-hit", name: "Cartoons")
        let term = "movie"

        let first = try XCTUnwrap(state.begin(term, profileID: "adult"))
        state.finish(.success([adultHit]), visibleResults: [adultHit], profileID: "adult",
                     requestID: first, currentProfileID: "adult")
        XCTAssertEqual(state.visibleResults(for: "adult").map(\.id), ["adult-hit"])

        // Old hits are hidden immediately, before the new search task starts.
        XCTAssertTrue(state.visibleResults(for: "kid").isEmpty)
        state.activate(profileID: "kid")
        let second = try XCTUnwrap(state.begin(term, profileID: "kid"))
        XCTAssertTrue(state.results.isEmpty)
        XCTAssertEqual(state.phase, .loading)

        state.finish(.success([adultHit]), visibleResults: [adultHit], profileID: "adult",
                     requestID: first, currentProfileID: "kid")
        XCTAssertTrue(state.visibleResults(for: "kid").isEmpty)

        state.finish(.success([kidHit]), visibleResults: [kidHit], profileID: "kid",
                     requestID: second, currentProfileID: "kid")
        XCTAssertEqual(state.visibleResults(for: "kid").map(\.id), ["kid-hit"])
        XCTAssertEqual(state.phase, .loaded)
    }
}

// MARK: - Browse playlist ownership

@MainActor
final class FinletTVBrowsePresentationTests: XCTestCase {

    func testBareBrowseAfterFailedRefreshOffersFocusedRetry() {
        let presentation = FinletTVBrowsePresentation.resolve(
            isBare: true, offline: false, serverAnswered: false
        )
        XCTAssertEqual(presentation, .failed)
        XCTAssertEqual(presentation.preferredFocus, .tryAgain)
    }

    func testServerAnsweredEmptyLibraryKeepsHonestEmptyState() {
        let presentation = FinletTVBrowsePresentation.resolve(
            isBare: true, offline: false, serverAnswered: true
        )
        XCTAssertEqual(presentation, .empty)
        XCTAssertNil(presentation.preferredFocus)
    }

    func testCachedBrowseContentSurvivesFailedRefresh() {
        let presentation = FinletTVBrowsePresentation.resolve(
            isBare: false, offline: false, serverAnswered: false
        )
        XCTAssertEqual(presentation, .content)
        XCTAssertEqual(presentation.preferredFocus, .allShows)
    }
}

@MainActor
final class FinletTVBrowsePlaylistTests: XCTestCase {

    func testProfileSwitchHidesOldPlaylistsAndRejectsLateCompletion() throws {
        var state = FinletTVBrowsePlaylistState()
        let grownUp = finletTVMovie("adult-list", name: "Date Night")
        let kid = finletTVMovie("kid-list", name: "Cartoons")

        let first = try XCTUnwrap(state.begin(profileID: "adult"))
        state.finish([grownUp], profileID: "adult", requestID: first, currentProfileID: "adult")
        XCTAssertEqual(state.visiblePlaylists(for: "adult").map(\.name), ["Date Night"])

        // Rendering must hide the prior section even before the new task starts.
        XCTAssertTrue(state.visiblePlaylists(for: "kid").isEmpty)
        state.activate(profileID: "kid")
        let second = try XCTUnwrap(state.begin(profileID: "kid"))
        XCTAssertTrue(state.visiblePlaylists(for: "kid").isEmpty)

        state.finish([grownUp], profileID: "adult", requestID: first, currentProfileID: "kid")
        XCTAssertTrue(state.visiblePlaylists(for: "kid").isEmpty)

        state.finish([kid], profileID: "kid", requestID: second, currentProfileID: "kid")
        XCTAssertEqual(state.visiblePlaylists(for: "kid").map(\.name), ["Cartoons"])
    }

    func testOlderRefreshCannotReplaceNewerPlaylistsForSameProfile() throws {
        var state = FinletTVBrowsePlaylistState()
        let first = try XCTUnwrap(state.begin(profileID: "kid"))
        let second = try XCTUnwrap(state.begin(profileID: "kid"))

        state.finish([finletTVMovie("old")], profileID: "kid", requestID: first, currentProfileID: "kid")
        XCTAssertTrue(state.visiblePlaylists(for: "kid").isEmpty)
        state.finish([finletTVMovie("new")], profileID: "kid", requestID: second, currentProfileID: "kid")
        XCTAssertEqual(state.visiblePlaylists(for: "kid").map(\.id), ["new"])
    }
}

// MARK: - Home empty / failed presentation (#1, #24)

@MainActor
final class FinletTVHomePresentationTests: XCTestCase {

    func testOlderFailureAfterNewerSuccessCannotRestoreRetryBanner() {
        var state = FinletTVHomeRefreshState()
        let older = state.begin()
        let newer = state.begin()

        state.finish(requestID: newer, serverAnswered: true)
        state.finish(requestID: older, serverAnswered: false)

        XCTAssertTrue(state.initialRefreshDone)
        XCTAssertFalse(state.refreshFailed)
        XCTAssertEqual(
            FinletTVHomePresentation.resolve(
                initialRefreshDone: state.initialRefreshDone,
                rowsEmpty: true,
                refreshFailed: state.refreshFailed
            ),
            .empty
        )
    }

    func testOlderCompletionCannotEndCurrentInitialLoad() {
        var state = FinletTVHomeRefreshState()
        let older = state.begin()
        let newer = state.begin()

        state.finish(requestID: older, serverAnswered: false)
        XCTAssertFalse(state.initialRefreshDone)
        XCTAssertFalse(state.refreshFailed)

        state.finish(requestID: newer, serverAnswered: true)
        XCTAssertTrue(state.initialRefreshDone)
        XCTAssertFalse(state.refreshFailed)
    }

    /// One 150 ms focus claim could land before
    /// the focus engine was ready at launch, leaving focus on the tab pill.
    /// The claim keeps trying for a couple of seconds, starting at once.
    func testFocusClaimRetriesBeyondTheLaunchTransition() {
        let delays = FinletTVHomeFocusClaim.attemptDelays
        XCTAssertGreaterThan(delays.count, 1)
        XCTAssertLessThanOrEqual(delays[0], .milliseconds(150))
        let total = delays.reduce(Duration.zero, +)
        XCTAssertGreaterThanOrEqual(total, .seconds(2))
        XCTAssertLessThanOrEqual(total, .seconds(3))
    }

    func testEmptyOnlineFailureResolvesToFailedNotEmpty() {
        XCTAssertEqual(
            FinletTVHomePresentation.resolve(
                initialRefreshDone: true,
                rowsEmpty: true,
                refreshFailed: true
            ),
            .failed
        )
    }

    func testServerAnsweredEmptyLibraryStaysEmpty() {
        XCTAssertEqual(
            FinletTVHomePresentation.resolve(
                initialRefreshDone: true,
                rowsEmpty: true,
                refreshFailed: false
            ),
            .empty
        )
    }

    func testCachedRowsWithFailedRefreshStillShowContent() {
        XCTAssertEqual(
            FinletTVHomePresentation.resolve(
                initialRefreshDone: true,
                rowsEmpty: false,
                refreshFailed: true
            ),
            .content
        )
    }

    func testPreferredFocusOnEmptyOnlineIsTryAgain() {
        // #24 — not visually verified (no launch hook for empty-failure Home).
        XCTAssertEqual(
            FinletTVHomePresentation.preferredFocus(
                presentation: .empty,
                showsRetry: true,
                hasHero: false
            ),
            .tryAgain
        )
        XCTAssertEqual(
            FinletTVHomePresentation.preferredFocus(
                presentation: .failed,
                showsRetry: true,
                hasHero: false
            ),
            .tryAgain
        )
        XCTAssertNil(
            FinletTVHomePresentation.preferredFocus(
                presentation: .empty,
                showsRetry: false,
                hasHero: false
            )
        )
    }
}

// MARK: - Auth error truthfulness

@MainActor
final class FinletTVAuthErrorCopyTests: XCTestCase {

    func testOfflineReplacesPasswordBlame() {
        XCTAssertEqual(
            FinletTVProfilePicker.displayedAuthError(
                storeError: "Couldn't sign in. Check the name and password.",
                offline: true,
                overlayUp: false
            ),
            "Couldn't reach the server. Check the address and try again."
        )
    }

    func testOnlineKeepsAuthError() {
        let msg = "Couldn't sign in. Check the name and password."
        XCTAssertEqual(
            FinletTVProfilePicker.displayedAuthError(
                storeError: msg,
                offline: false,
                overlayUp: false
            ),
            msg
        )
    }

    func testOverlayHidesBannerError() {
        XCTAssertNil(
            FinletTVProfilePicker.displayedAuthError(
                storeError: "x",
                offline: true,
                overlayUp: true
            )
        )
    }
}

// MARK: - Series first viewport + settings focus target

@MainActor
final class FinletTVDetailAndSettingsFocusTests: XCTestCase {

    func testEmptyCollectionSuccessShowsEmptyState() {
        let cached = finletTVMovie("cached")
        let update = FinletTVDetailScreen.collectionUpdate(from: .success([]), retaining: [cached])

        XCTAssertTrue(update.members.isEmpty)
        XCTAssertEqual(update.state, .empty)
    }

    func testEmptyCollectionFailureShowsRetryableFailure() {
        let update = FinletTVDetailScreen.collectionUpdate(from: .failure(QueryError()), retaining: [])

        XCTAssertTrue(update.members.isEmpty)
        XCTAssertEqual(update.state, .failed)
    }

    func testFailedCollectionRefreshKeepsCachedMembersVisible() {
        let cached = finletTVMovie("cached")
        let update = FinletTVDetailScreen.collectionUpdate(from: .failure(QueryError()), retaining: [cached])

        XCTAssertEqual(update.members.map(\.id), ["cached"])
        XCTAssertEqual(update.state, .loaded)
    }

    func testSeriesHeroIsShorterThanMovieHero() {
        XCTAssertLessThan(
            FinletTVDetailScreen.heroHeightFraction(isSeries: true),
            FinletTVDetailScreen.heroHeightFraction(isSeries: false)
        )
        XCTAssertEqual(FinletTVDetailScreen.heroHeightFraction(isSeries: true), 0.30, accuracy: 0.001)
    }

    func testSettingsPreferredFocusIsFirstRow() {
        XCTAssertEqual(FinletTVSettingsFocus.firstRow, .firstRow)
    }

    func testContentHomePreferredFocusIsHeroPlay() {
        // #38 — Down from the tab pill must prefer Play over shelves.
        XCTAssertEqual(
            FinletTVHomePresentation.preferredFocus(
                presentation: .content,
                showsRetry: false,
                hasHero: true
            ),
            .heroPlay
        )
    }
}

// MARK: - Poster grid focus policy (#40, #41)

@MainActor
final class FinletTVPosterGridFocusTests: XCTestCase {

    func testBrowseGridClaimsDefaultFocus() {
        XCTAssertTrue(FinletTVPosterGridFocusPolicy.claimsDefaultFocus(for: .grid))
    }

    func testSearchGridDoesNotClaimDefaultFocus() {
        // #41 — results must not yank focus off the searchable keyboard.
        XCTAssertFalse(FinletTVPosterGridFocusPolicy.claimsDefaultFocus(for: .search))
    }

    func testRestorePrefersRememberedID() {
        XCTAssertEqual(
            FinletTVPosterGridFocusPolicy.defaultFocusID(
                restoreID: "sharkboy",
                rememberedID: "other",
                itemIDs: ["aristocats", "sharkboy", "bambi"]
            ),
            "sharkboy"
        )
    }

    func testRestoreFallsBackToRememberedThenFirst() {
        XCTAssertEqual(
            FinletTVPosterGridFocusPolicy.defaultFocusID(
                restoreID: nil,
                rememberedID: "sharkboy",
                itemIDs: ["aristocats", "sharkboy"]
            ),
            "sharkboy"
        )
        XCTAssertEqual(
            FinletTVPosterGridFocusPolicy.defaultFocusID(
                restoreID: "missing",
                rememberedID: nil,
                itemIDs: ["aristocats", "sharkboy"]
            ),
            "aristocats"
        )
    }

    func testMissingRestoreTargetUsesVisiblePosterAndReleasesRestriction() throws {
        var state = FinletTVPosterGridRestoreState()
        let attempt = try XCTUnwrap(state.begin(
            requestedID: "removed",
            rememberedID: "sharkboy",
            itemIDs: ["aristocats", "sharkboy"]
        ))
        XCTAssertEqual(state.targetID, "sharkboy")
        state.finish(attempt)
        XCTAssertNil(state.targetID)

        let firstAttempt = try XCTUnwrap(state.begin(
            requestedID: "removed",
            rememberedID: "also-removed",
            itemIDs: ["aristocats", "sharkboy"]
        ))
        XCTAssertEqual(state.targetID, "aristocats")
        state.finish(firstAttempt)
        XCTAssertNil(state.targetID)
    }

    func testOlderRestoreAttemptCannotClearOrRetryNewerAttempt() throws {
        var state = FinletTVPosterGridRestoreState()
        let older = try XCTUnwrap(state.begin(
            requestedID: "aristocats",
            rememberedID: nil,
            itemIDs: ["aristocats", "sharkboy"]
        ))
        let newer = try XCTUnwrap(state.begin(
            requestedID: "sharkboy",
            rememberedID: nil,
            itemIDs: ["aristocats", "sharkboy"]
        ))
        XCTAssertFalse(state.isCurrent(older))
        state.finish(older)
        XCTAssertEqual(state.targetID, "sharkboy")
        XCTAssertTrue(state.isCurrent(newer))
        state.finish(newer)
        XCTAssertNil(state.targetID)
    }
}

// MARK: - Accessibility (spoken strings)
// The views are private or SwiftUI-only; what can be pinned is every string
// VoiceOver hears, built by the static helpers the views read from.

@MainActor
final class FinletTVAccessibilityAuditTests: XCTestCase {

    // Home thumb shelf: the spoken label is the caption as drawn.

    // The first line names the show; "S1 · E3 · Title" and
    // the spoken label are covered in FinletTVHomeShelfTests.
    func testThumbCardLabelLeadsWithTheShowForEpisodes() {
        var episode = MediaItem(id: "ep", name: "Muddy Puddles", type: .episode)
        episode.indexNumber = 3
        episode.seriesName = "Peppa Pig"
        XCTAssertEqual(FinletTVThumbShelfCard.title(for: episode), "Peppa Pig")
    }

    func testThumbCardLabelIsThePlainNameWithoutANumber() {
        XCTAssertEqual(FinletTVThumbShelfCard.title(for: finletTVMovie("m", name: "Cars")), "Cars")
        let unnumbered = MediaItem(id: "ep", name: "Pilot", type: .episode)
        XCTAssertEqual(FinletTVThumbShelfCard.title(for: unnumbered), "Pilot")
    }

    func testThumbCardValueCarriesRuntimeWatchedResumeAndOffline() {
        var movie = finletTVMovie("m", name: "Cars")
        movie.runTimeTicks = 95 * 60 * 10_000_000
        XCTAssertEqual(FinletTVThumbShelfCard.runtimeCaption(for: movie), "95 min")
        XCTAssertNil(FinletTVThumbShelfCard.runtimeCaption(for: finletTVMovie("n")))
        // The value string itself is the shared card helper's, so a thumb
        // and a poster speak the same words for the same state.
        XCTAssertEqual(
            cardAccessibilityValue(
                subText: FinletTVThumbShelfCard.runtimeCaption(for: movie),
                resumeFraction: 0.5,
                downloadPhase: nil,
                unavailable: true,
                watched: true
            ),
            "95 min, \(AppCopy.watched), 50% watched, Not available right now"
        )
    }

    // Up Next panel: one label for the panel, the countdown as its value.

    func testUpNextPanelLabelLeadsWithUpNextThenEpisodeThenTitle() {
        XCTAssertEqual(
            FinletTVPlayerUpNextPanel.accessibilityLabel(episodeLine: "Peppa Pig · S1E2", name: "Muddy Puddles"),
            "Up Next, Peppa Pig · S1E2, Muddy Puddles"
        )
        XCTAssertEqual(
            FinletTVPlayerUpNextPanel.accessibilityLabel(episodeLine: "", name: "Cars"),
            "Up Next, Cars"
        )
    }

    func testUpNextPanelValueIsTheCountdownAndNeverSaysZero() {
        XCTAssertEqual(FinletTVPlayerUpNextPanel.accessibilityValue(secondsLeft: 15), "Starting in 15 seconds")
        XCTAssertEqual(FinletTVPlayerUpNextPanel.accessibilityValue(secondsLeft: 1), "Starting in 1 second")
        XCTAssertEqual(FinletTVPlayerUpNextPanel.accessibilityValue(secondsLeft: 0), "Starting in 1 second")
    }

    // Digit pad: progress is spoken while focus stays on the key.

    func testMaskedProgressSpeaksCountNotDigits() {
        XCTAssertEqual(
            FinletTVDigitPad.progressAnnouncement(entry: "12", maxLength: 4, masked: true),
            "2 of 4 digits"
        )
    }

    func testMathProgressReadsTheEntryBack() {
        XCTAssertEqual(FinletTVDigitPad.progressAnnouncement(entry: "72", maxLength: 3, masked: false), "72")
    }

    /// Every host clears the entry on a miss or a step change and announces
    /// that instead; a "0 of 4" on top would talk over it.
    func testEmptyEntryIsSilent() {
        XCTAssertNil(FinletTVDigitPad.progressAnnouncement(entry: "", maxLength: 4, masked: true))
        XCTAssertNil(FinletTVDigitPad.progressAnnouncement(entry: "", maxLength: 3, masked: false))
    }

    // PIN dots: the step is in the label, since the dots look the same.

    func testPINSetupDotsNameTheStep() {
        XCTAssertEqual(FinletTVPINSetup.dotsLabel(confirming: false, count: 1, length: 4), "New PIN, 1 of 4 digits")
        XCTAssertEqual(FinletTVPINSetup.dotsLabel(confirming: true, count: 3, length: 4), "Confirm PIN, 3 of 4 digits")
        XCTAssertEqual(FinletTVEntryDots.accessibilityLabel(step: "PIN", count: 0, length: 4), "PIN, 0 of 4 digits")
    }

    // Profile picker avatar: circle + glyph scale with text; never clip.
    // `@ScaledMetric` is not reachable in a unit test — pin the fractions.

    func testProfileAvatarGlyphAndInitialStayInsideTheCircle() {
        XCTAssertEqual(FinletTVProfilePicker.avatarGlyphSize(side: 100) / 100, 0.5, accuracy: 0.0001)
        XCTAssertEqual(FinletTVProfilePicker.avatarInitialSize(side: 220), 80, accuracy: 0.001)
        XCTAssertEqual(
            FinletTVProfilePicker.tileWidth(forAvatarSide: 220) - FinletTVProfilePicker.baseAvatarSide,
            20,
            accuracy: 0.001
        )
        XCTAssertEqual(FinletTVProfilePicker.avatarImageMaxWidth, 440)
    }
}

// MARK: - Grid arrangement persistence

final class FinletTVGridArrangementStoreTests: XCTestCase {
    private var suite: String!
    private var store: FinletTVGridArrangementStore!

    override func setUp() {
        suite = "FinletTVGridArrangementStoreTests.\(UUID().uuidString)"
        store = FinletTVGridArrangementStore(defaults: UserDefaults(suiteName: suite)!)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testRoundTripsSortAndGenre() {
        let chosen = FinletTVGridArrangement(sort: .recentlyAdded, genre: "Family")
        store.save(chosen, profileID: "nina", gridKey: "lib")
        XCTAssertEqual(store.load(profileID: "nina", gridKey: "lib"), chosen)
    }

    func testKidNeverInheritsGrownUpsChoice() {
        store.save(FinletTVGridArrangement(sort: .releaseYear, genre: "Horror"),
                   profileID: "grownup", gridKey: "lib")
        XCTAssertEqual(store.load(profileID: "kid", gridKey: "lib"), FinletTVGridArrangement())
        XCTAssertEqual(store.load(profileID: nil, gridKey: "lib"), FinletTVGridArrangement())
    }

    func testChoicesAreSeparatePerLibraryAndClearRemovesEntry() {
        store.save(FinletTVGridArrangement(genre: "Family"), profileID: "p", gridKey: "movies")
        XCTAssertEqual(store.load(profileID: "p", gridKey: "shows"), FinletTVGridArrangement())
        store.save(FinletTVGridArrangement(), profileID: "p", gridKey: "movies")
        XCTAssertNil(store.defaults.data(forKey: FinletTVGridArrangementStore.key(profileID: "p", gridKey: "movies")))
    }

    func testUnknownStoredSortFallsBackToDefault() {
        store.defaults.set(Data(#"{"sort":"kidUseful","genre":"X"}"#.utf8),
                           forKey: FinletTVGridArrangementStore.key(profileID: "p", gridKey: "lib"))
        XCTAssertEqual(store.load(profileID: "p", gridKey: "lib"), FinletTVGridArrangement())
    }
}
