import Foundation

// MARK: - Theme-song ambience rule (tvOS detail)
// A series/movie theme playing quietly while its detail page is open. The
// pure eligibility rule lives here (unit-tested; the tvOS screen applies
// it). The app that played them was retired, so nothing uses this today.

public enum ThemeAmbience {
    /// Quiet — ambience, never the show.
    public static let volume: Float = 0.35
    /// Fade-out on navigate-away.
    public static let fadeSeconds: TimeInterval = 1.0
    /// Faster fade when real playback is about to own the audio.
    public static let handoffFadeSeconds: TimeInterval = 0.5

    /// Hard-OFF whenever it would talk over someone: VoiceOver, the
    /// read-aloud voice, or the "Theme music" setting being off.
    public static func eligible(
        settingOn: Bool,
        voiceOverRunning: Bool,
        readAloudActive: Bool
    ) -> Bool {
        settingOn && !voiceOverRunning && !readAloudActive
    }
}
