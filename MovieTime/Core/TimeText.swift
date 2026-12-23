import Foundation

// MARK: - Shared playback time formatting
// One formatter for every transport bar, chapter list, and cast remote —
// hour-aware ("1:23:45") past the hour, "23:45" under it. Ported from the
// tvOS player so a 2h05m movie never reads as "125:00" on iOS.

public enum TimeText {
    /// "m:ss" under an hour, "h:mm:ss" from an hour up. Negative and
    /// non-finite inputs clamp to "0:00".
    public static func compact(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        if total >= 3600 {
            return "\(total / 3600):" + String(format: "%02d", (total % 3600) / 60)
                + ":" + String(format: "%02d", total % 60)
        }
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}
