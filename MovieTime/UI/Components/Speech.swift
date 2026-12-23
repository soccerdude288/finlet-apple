// MARK: - ReadAloud ("Read to me" — speaks titles for pre-readers)
//
// AVSpeechSynthesizer ships on iOS AND tvOS (AVFAudio), so the Apple TV app
// shares the exact same implementation — on TV it speaks the focused/selected
// item's name in kid mode.

import AVFoundation
import UIKit

/// Lightweight AVSpeechSynthesizer wrapper. Callers flip `enabled` from the
/// "Read titles aloud" parental setting and call `speak(_:)` when a poster,
/// nav item, or profile is tapped (or, on tvOS, focused).
public final class ReadAloud {
    public static let shared = ReadAloud()

    /// Gate driven by the "Read titles aloud" setting (off by default — it's
    /// an opt-in for pre-readers, not something every user should hear).
    public var enabled = false

    /// Test seam for the VoiceOver-coordination guard below.
    var isVoiceOverRunning: () -> Bool = { UIAccessibility.isVoiceOverRunning }

    private let synthesizer = AVSpeechSynthesizer()

    private init() {}

    /// Speaks `text`, cancelling anything already in flight. Slightly slow
    /// rate so young kids can follow along.
    public func speak(_ text: String) {
        guard enabled else { return }
        // VoiceOver coordination: two synthetic voices talking over
        // each other is chaos — VoiceOver already reads the UI, so read-aloud
        // yields whenever it runs.
        guard !isVoiceOverRunning() else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: trimmed)
        // Speak in the device's language so non-English titles and profile
        // names aren't mangled; fall back to en-US if no voice exists for it.
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
            ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        utterance.pitchMultiplier = 1.05
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}
