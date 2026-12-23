import Foundation

// MARK: - Voice search availability (pure rule)
// The mic button on the iOS search fields is ESSENTIAL for pre-readers (and
// handy for everyone), but it must vanish rather than dead-end: once either
// permission is denied — or the device can't recognize speech ON DEVICE —
// a button that can only fail (or would have to ship a kid's voice to a
// server) helps no one. Platform-neutral so the rule is unit-tested; the iOS
// controller maps the real SFSpeechRecognizer/AVAudioSession states onto
// these.

public enum VoiceSearchAvailability {
    public enum Permission: Equatable {
        /// Never asked — the button shows; tapping it asks.
        case notDetermined
        case granted
        /// Denied or restricted (parental restrictions) — the button hides.
        case denied
    }

    /// Whether the mic button renders: recognition must still be POSSIBLE —
    /// an undecided permission keeps it visible (the tap triggers the ask),
    /// a denial or a missing/unavailable recognizer hides it.
    ///
    /// `supportsOnDeviceRecognition` is a hard gate, not a preference: a
    /// kid's voice never leaves the device, so where the recognizer can only
    /// work by sending audio to Apple's servers the button hides entirely
    /// rather than quietly falling back to server-based recognition.
    public static func buttonVisible(
        speech: Permission,
        microphone: Permission,
        recognizerAvailable: Bool,
        supportsOnDeviceRecognition: Bool
    ) -> Bool {
        recognizerAvailable
            && supportsOnDeviceRecognition
            && speech != .denied
            && microphone != .denied
    }

    /// Whether tapping the (visible) mic may START a capture session. While
    /// real playback is live the answer is no: voice capture reconfigures
    /// the shared audio session, which would rip the audio away from the
    /// show mid-play. Rather than a save/restore category dance around the
    /// player's `.playback` session, the simplest
    /// correct rule is: no capture during playback — the button dims and a
    /// tap explains instead.
    public static func captureAllowed(playbackActive: Bool) -> Bool {
        !playbackActive
    }
}
