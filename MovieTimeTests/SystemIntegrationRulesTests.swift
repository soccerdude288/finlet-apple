import XCTest
@testable import MovieTime

// MARK: - Pure rules
// Voice-search availability, theme-ambience eligibility, the widget's
// snapshot picks, and the Spotlight description fallback — all pure, no
// stores or frameworks involved.

final class SystemIntegrationRulesTests: XCTestCase {

    // MARK: Voice search availability

    func testVoiceSearchButtonVisibleWhileRecognitionIsPossible() {
        // Undecided permissions keep the button (tapping asks).
        XCTAssertTrue(VoiceSearchAvailability.buttonVisible(
            speech: .notDetermined, microphone: .notDetermined,
            recognizerAvailable: true, supportsOnDeviceRecognition: true
        ))
        XCTAssertTrue(VoiceSearchAvailability.buttonVisible(
            speech: .granted, microphone: .granted,
            recognizerAvailable: true, supportsOnDeviceRecognition: true
        ))
        // Mixed granted/undecided still shows.
        XCTAssertTrue(VoiceSearchAvailability.buttonVisible(
            speech: .granted, microphone: .notDetermined,
            recognizerAvailable: true, supportsOnDeviceRecognition: true
        ))
    }

    func testVoiceSearchButtonHidesOnDenialOrMissingRecognizer() {
        XCTAssertFalse(VoiceSearchAvailability.buttonVisible(
            speech: .denied, microphone: .granted,
            recognizerAvailable: true, supportsOnDeviceRecognition: true
        ))
        XCTAssertFalse(VoiceSearchAvailability.buttonVisible(
            speech: .granted, microphone: .denied,
            recognizerAvailable: true, supportsOnDeviceRecognition: true
        ))
        XCTAssertFalse(VoiceSearchAvailability.buttonVisible(
            speech: .granted, microphone: .granted,
            recognizerAvailable: false, supportsOnDeviceRecognition: false
        ))
    }

    func testVoiceSearchButtonHidesWithoutOnDeviceRecognition() {
        // Kid speech never leaves the device: where the recognizer would
        // have to ship audio to a server, the button hides — no fallback.
        XCTAssertFalse(VoiceSearchAvailability.buttonVisible(
            speech: .granted, microphone: .granted,
            recognizerAvailable: true, supportsOnDeviceRecognition: false
        ))
    }

    func testVoiceCaptureBlockedDuringPlayback() {
        // While the player is live, capture must not start (the session
        // grab would rip the audio away from the show) — the mic dims and
        // explains instead.
        XCTAssertTrue(VoiceSearchAvailability.captureAllowed(playbackActive: false))
        XCTAssertFalse(VoiceSearchAvailability.captureAllowed(playbackActive: true))
    }

    // MARK: Theme-song ambience eligibility

    func testThemeAmbienceEligibility() {
        XCTAssertTrue(ThemeAmbience.eligible(
            settingOn: true, voiceOverRunning: false, readAloudActive: false
        ))
        // Hard-OFF cases: setting off, VoiceOver, read-aloud.
        XCTAssertFalse(ThemeAmbience.eligible(
            settingOn: false, voiceOverRunning: false, readAloudActive: false
        ))
        XCTAssertFalse(ThemeAmbience.eligible(
            settingOn: true, voiceOverRunning: true, readAloudActive: false
        ))
        XCTAssertFalse(ThemeAmbience.eligible(
            settingOn: true, voiceOverRunning: false, readAloudActive: true
        ))
    }

    func testThemeMusicSettingDefaultsOnAndOldBlobsDecode() throws {
        XCTAssertTrue(AppSettings().themeMusic)
        // A settings blob saved before the key existed keeps the default.
        let old = Data("{\"wifiOnly\":false}".utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertTrue(decoded.themeMusic)
        XCTAssertFalse(decoded.wifiOnly)
    }

    func testRentalStoreSettingDefaultsOffAndOldBlobsDecode() throws {
        // Experimental features are opt-IN: off until a human flips them.
        XCTAssertFalse(AppSettings().rentalStoreEnabled)
        // A settings blob saved before the key existed keeps the default
        // (and round-trips once enabled).
        let old = Data("{\"wifiOnly\":false}".utf8)
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: old).rentalStoreEnabled)
        var settings = AppSettings()
        settings.rentalStoreEnabled = true
        let redecoded = try JSONDecoder().decode(
            AppSettings.self, from: JSONEncoder().encode(settings)
        )
        XCTAssertTrue(redecoded.rentalStoreEnabled)
    }

    // MARK: Widget snapshot picks

    private func snapshot(_ sections: [TopShelfSnapshot.Section]) -> TopShelfSnapshot {
        TopShelfSnapshot(sections: sections, updatedAt: Date())
    }

    private func item(_ id: String) -> TopShelfSnapshot.Item {
        TopShelfSnapshot.Item(
            id: id, title: id, imageURL: nil, displayURL: "finlet://item/\(id)"
        )
    }

    func testWidgetItemsUseFirstNonEmptySectionCapped() {
        let snap = snapshot([
            .init(title: "Keep Watching", items: [item("a"), item("b"), item("c"), item("d")]),
            .init(title: "Recently Added", items: [item("z")]),
        ])
        XCTAssertEqual(snap.widgetItems(limit: 3).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(snap.widgetItems(limit: 1).map(\.id), ["a"])
        XCTAssertEqual(snap.widgetItems(limit: 0), [])
    }

    func testWidgetItemsSkipEmptySectionsAndEmptySnapshots() {
        let snap = snapshot([
            .init(title: "Keep Watching", items: []),
            .init(title: "Recently Added", items: [item("z")]),
        ])
        XCTAssertEqual(snap.widgetItems(limit: 3).map(\.id), ["z"],
                       "an empty Keep Watching falls through to the next section")
        XCTAssertEqual(snapshot([]).widgetItems(limit: 3), [])
    }

    // MARK: Spotlight entry description fallback

    func testSpotlightDescriptionPrefersOverviewThenTypeWord() {
        let withOverview = MediaItem(id: "m1", name: "Movie", type: .movie, overview: "A tale.")
        XCTAssertEqual(SpotlightIndexPlan.description(for: withOverview), "A tale.")
        XCTAssertEqual(
            SpotlightIndexPlan.description(for: MediaItem(id: "s", name: "S", type: .series)),
            "Show"
        )
        XCTAssertEqual(
            SpotlightIndexPlan.description(for: MediaItem(id: "m", name: "M", type: .movie)),
            "Movie"
        )
    }
}
