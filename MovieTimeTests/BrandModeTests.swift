import XCTest
import SwiftUI
@testable import MovieTime

// MARK: - UI mode resolution, token resolution, and copy selection

final class BrandModeTests: XCTestCase {

    // MARK: Mode resolution

    func testAutoFollowsProfileKind() {
        XCTAssertEqual(UIMode.resolve(override: .auto, profileIsGrownUp: false), .kid)
        XCTAssertEqual(UIMode.resolve(override: .auto, profileIsGrownUp: true), .grownup)
    }

    func testExplicitOverrideWinsOverProfile() {
        // A forced kid look on a grown-up profile…
        XCTAssertEqual(UIMode.resolve(override: .kid, profileIsGrownUp: true), .kid)
        // …and a forced grown-up look on a kid profile.
        XCTAssertEqual(UIMode.resolve(override: .grownup, profileIsGrownUp: false), .grownup)
    }

    func testProfileGrownUpDerivation() {
        // hasPassword OR administrator marks a profile as grown-up.
        XCTAssertFalse(JellyfinUser(id: "k", name: "Maya").isGrownUp)
        XCTAssertTrue(JellyfinUser(id: "p", name: "Dad", hasPassword: true).isGrownUp)
        XCTAssertTrue(JellyfinUser(
            id: "a", name: "Admin",
            policy: .init(isAdministrator: true)
        ).isGrownUp)
    }

    // MARK: Theme (token) resolution

    func testGrownupModeReturnsGrownUpPaletteRegardlessOfKidTheme() {
        for kidTheme in ["playful", "cozy", "dark", "nonsense"] {
            let theme = AppTheme.resolve(mode: .grownup, kidThemeName: kidTheme)
            XCTAssertEqual(theme.name, "grownup")
            XCTAssertEqual(theme.mode, .grownup)
            XCTAssertEqual(theme.accent, Brand.brass)
            XCTAssertEqual(theme.bg, Brand.inkDeep)
            XCTAssertEqual(theme.text, Brand.bone)
        }
    }

    func testKidModeHonorsKidThemeChoice() {
        XCTAssertEqual(AppTheme.resolve(mode: .kid, kidThemeName: "cozy"), .cozy)
        XCTAssertEqual(AppTheme.resolve(mode: .kid, kidThemeName: "dark"), .dark)
        // Unknown names fall back to the playful default.
        XCTAssertEqual(AppTheme.resolve(mode: .kid, kidThemeName: "??"), .playful)
        XCTAssertEqual(AppTheme.resolve(mode: .kid, kidThemeName: "cozy").mode, .kid)
    }

    func testGrownUpThemeIsNotAKidChoice() {
        XCTAssertFalse(AppTheme.all.contains { $0.name == "grownup" })
        // …but stays reachable by name-fallback-proofing: named() never
        // returns it.
        XCTAssertEqual(AppTheme.named("grownup"), .playful)
    }

    // MARK: Shape tokens

    func testShapeTokensPerModeAndIdiom() {
        // Kid buttons are pills; grown-up buttons are rounded rects (10–14).
        XCTAssertEqual(ShapeTokens.resolve(mode: .kid, idiom: .phone).buttonRadius, ShapeTokens.pill)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .phone).buttonRadius, 10)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .tv).buttonRadius, 14)

        // Poster/panel radii from the README tokens table.
        XCTAssertEqual(ShapeTokens.resolve(mode: .kid, idiom: .phone).posterRadius, 16)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .phone).posterRadius, 8)
        XCTAssertEqual(ShapeTokens.resolve(mode: .kid, idiom: .tv).posterRadius, 24)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .tv).posterRadius, 10)
        XCTAssertEqual(ShapeTokens.resolve(mode: .kid, idiom: .phone).panelRadius, 22)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .phone).panelRadius, 14)

        // Poster widths shrink in grown-up mode (iPhone 122 → 102, TV 238 → 206).
        XCTAssertEqual(ShapeTokens.resolve(mode: .kid, idiom: .phone).posterWidth, 122)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .phone).posterWidth, 102)
        XCTAssertEqual(ShapeTokens.resolve(mode: .kid, idiom: .tv).posterWidth, 238)
        XCTAssertEqual(ShapeTokens.resolve(mode: .grownup, idiom: .tv).posterWidth, 206)

        // iPad kid values match the original iPad metrics.
        let padKid = ShapeTokens.resolve(mode: .kid, idiom: .pad)
        XCTAssertEqual(padKid.posterRadius, Metrics.posterRadius)
        XCTAssertEqual(padKid.posterWidth, Metrics.posterWidth)
    }

    // MARK: Copy selection

    func testCopyTableKidVsGrown() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)

        XCTAssertEqual(kid.keepWatching, "Keep Watching")
        XCTAssertEqual(grown.keepWatching, "Continue Watching")
        XCTAssertEqual(kid.saved, "Saved")
        XCTAssertEqual(grown.saved, "Downloads")
        XCTAssertEqual(kid.settings, "Grown-ups")
        XCTAssertEqual(grown.settings, "Settings")
        XCTAssertEqual(grown.downloadsTitle, "Downloads")
        XCTAssertTrue(kid.downloadsTitle.hasPrefix("Saved on this "))
        XCTAssertTrue(kid.showsGreeting)
        XCTAssertFalse(grown.showsGreeting)
        XCTAssertEqual(kid.heroKicker, "Today's pick")
        XCTAssertEqual(grown.heroKicker, "FEATURED")
        XCTAssertEqual(grown.tagLabel("Make Me Laugh"), "Comedy")
        XCTAssertEqual(kid.tagLabel("Make Me Laugh"), "Make Me Laugh")
        XCTAssertEqual(grown.tagLabel("Documentary"), "Documentary")
    }

    func testKidGreetsByNameGrownDoesNot() {
        let kid = AppCopy(mode: .kid)
        XCTAssertEqual(kid.greeting(name: "Maya", hour: 9), "Good morning, Maya!")
        XCTAssertEqual(kid.greeting(name: nil, hour: 14), "Good afternoon!")
        XCTAssertEqual(kid.greeting(name: "", hour: 20), "Good evening!")
        let grown = AppCopy(mode: .grownup)
        XCTAssertEqual(grown.greeting(name: "Sam", hour: 9), "Good morning")
    }

    func testGrownUpVoiceHasNoExclamationMarks() {
        let grown = AppCopy(mode: .grownup)
        let lines = [
            grown.keepWatching, grown.saved, grown.settings, grown.settingsTitle,
            grown.downloadsTitle, grown.browse, grown.heroKicker,
            grown.greeting(name: "Sam", hour: 9), grown.greetingPrompt,
            grown.offlineTitle, grown.offlineDetail(count: 3),
            grown.downloadsSummary(count: 2, bytes: "1.2 GB"),
            grown.savedCaption, grown.searchPlaceholder,
            grown.emptyHomeTitle, grown.emptyHomeHint, grown.emptyHomeOfflineTitle,
            grown.emptyHomeOfflineHint(hasDownloads: true),
            grown.emptyHomeOfflineHint(hasDownloads: false),
        ]
        for line in lines {
            XCTAssertFalse(line.contains("!"), "grown-up copy must be calm: \(line)")
        }
    }

    func testOfflineCopyMatchesVoice() {
        XCTAssertEqual(AppCopy(mode: .kid).offlineTitle, "You're offline — that's okay!")
        XCTAssertEqual(AppCopy(mode: .grownup).offlineDetail(count: 1), "Showing 1 downloaded title.")
        XCTAssertEqual(AppCopy(mode: .grownup).offlineDetail(count: 3), "Showing 3 downloaded titles.")
    }

    // MARK: Finlet fork voice (additive — shipping tables unchanged)

    func testFinletCopyIsOneCalmVoice() {
        let copy = FinletCopy()
        XCTAssertEqual(copy.watchingAs("nina"), "Watching as nina")
        XCTAssertEqual(copy.switchProfile, "Switch profile")
        XCTAssertEqual(copy.keepWatching, "Continue Watching")
        XCTAssertEqual(copy.nextUpRow, "Next Up")
        XCTAssertEqual(copy.favoritesRow, "Favorites")
        XCTAssertEqual(copy.recentlyAddedRow, "Recently Added")
        XCTAssertEqual(copy.emptyDownloadsTitle, "No downloads yet")
        XCTAssertEqual(copy.emptyBrowseTitle, "Nothing to browse yet")
        XCTAssertEqual(copy.emptyHomeTitle, "Nothing to watch yet")
        XCTAssertEqual(copy.emptyViewingReportTitle, "Nothing recorded yet")
        XCTAssertEqual(copy.searchPlaceholder, "Search titles, tags, genres")
        let lines = [
            copy.keepWatching, copy.nextUpRow, copy.emptyDownloadsTitle,
            copy.emptyBrowseTitle, copy.emptyHomeTitle, copy.signInTitle,
            copy.searchPlaceholder, copy.loadFailedTitle,
        ]
        for line in lines {
            XCTAssertFalse(line.contains("!"), "Finlet copy must be calm: \(line)")
        }
    }

    func testShippingAppCopyTablesUnchangedByFinletVoice() {
        let kid = AppCopy(mode: .kid)
        let grown = AppCopy(mode: .grownup)
        XCTAssertEqual(kid.emptyDownloadsTitle, "Nothing saved yet!")
        XCTAssertEqual(grown.emptyDownloadsTitle, "No downloads yet")
        XCTAssertEqual(kid.keepWatching, "Keep Watching")
        XCTAssertEqual(grown.keepWatching, "Continue Watching")
        XCTAssertEqual(grown.nextUpRow, "Next up")
        XCTAssertEqual(kid.searchPlaceholder, "Search for something fun…")
    }

    // MARK: Settings persistence

    func testSettingsDecodeWithoutOverrideDefaultsToAuto() throws {
        // A settings blob saved by an older build has no uiModeOverride key.
        let old = try JSONSerialization.data(withJSONObject: ["wifiOnly": false])
        let decoded = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertEqual(decoded.uiModeOverride, .auto)
        XCTAssertFalse(decoded.wifiOnly)
    }

    func testSettingsRoundTripsOverride() throws {
        var settings = AppSettings()
        settings.uiModeOverride = .grownup
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.uiModeOverride, .grownup)
    }

    // MARK: Grown-up accent

    func testGrownUpAccentResolvesAlternates() {
        XCTAssertEqual(
            AppTheme.resolve(mode: .grownup, kidThemeName: "playful", grownUpAccent: .slate).accent,
            Brand.slate
        )
        XCTAssertEqual(
            AppTheme.resolve(mode: .grownup, kidThemeName: "playful", grownUpAccent: .terracotta).accent,
            Brand.terracotta
        )
        // Default stays brass; kid mode ignores the accent entirely.
        XCTAssertEqual(AppTheme.resolve(mode: .grownup, kidThemeName: "playful").accent, Brand.brass)
        XCTAssertEqual(
            AppTheme.resolve(mode: .kid, kidThemeName: "playful", grownUpAccent: .slate),
            .playful
        )
    }

    func testSettingsDecodeToleratesMissingOrUnknownAccent() throws {
        // Older blob: no key at all → brass.
        let old = try JSONSerialization.data(withJSONObject: ["wifiOnly": true])
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: old).grownUpAccent, .brass)
        // Future blob: unknown accent string → brass, without losing siblings.
        let future = try JSONSerialization.data(
            withJSONObject: ["grownUpAccent": "chartreuse", "wifiOnly": false]
        )
        let decoded = try JSONDecoder().decode(AppSettings.self, from: future)
        XCTAssertEqual(decoded.grownUpAccent, .brass)
        XCTAssertFalse(decoded.wifiOnly)
    }

    func testSettingsRoundTripsAccent() throws {
        var settings = AppSettings()
        settings.grownUpAccent = .terracotta
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(
            try JSONDecoder().decode(AppSettings.self, from: data).grownUpAccent,
            .terracotta
        )
    }
}
