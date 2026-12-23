import UIKit

// MARK: - Announce (VoiceOver announcements)
// One helper for every spoken-notification moment: gate wrong answers and
// lockouts, Up Next, skip toasts, download completion/failure, track-switch
// failures. UIAccessibility.post is a no-op without VoiceOver, so callers
// post unconditionally. `sink` is the test seam — unit tests swap it for a
// recorder; production always goes through UIAccessibility.

public enum Announce {
    /// Where announcements go. Replaced by tests to record calls.
    public static var sink: (String) -> Void = { message in
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    /// Post a VoiceOver announcement. Empty/whitespace strings are dropped.
    public static func post(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sink(trimmed)
    }
}
