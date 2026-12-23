import AVFoundation

// MARK: - CaptionStyling
// Maps the in-app caption-size preference onto AVPlayerItem text style
// rules, sizing sidecar/HLS text subtitles that AVPlayer renders natively.
//
// Scope and precedence (per AVPlayerItem.h):
// - `textStyleRules` applies to WebVTT content ONLY — the sidecar/HLS
//   subtitle format Jellyfin delivers for direct-stream and transcode.
// - Styling embedded in the media itself takes precedence over these
//   rules; they only fill in attributes the content doesn't specify.
// - A viewer who customized the SYSTEM caption appearance (Settings →
//   Accessibility → Subtitles & Captioning) still wins — AVFoundation
//   gives the Media Accessibility preferences top precedence.
// - Burned-in subtitles (PGS pixels in the video) and tx3g/embedded MP4
//   tracks are unaffected entirely.
// Settings copy must stay honest about this partial reach — see
// `AppCopy.captionSizeSubtitle`.

public enum CaptionStyling {
    /// Text style rules for the preference — nil for `.medium` (the
    /// player's default rendering; no override to fight the system).
    public static func rules(for size: CaptionSize) -> [AVTextStyleRule]? {
        guard size != .medium else { return nil }
        let attributes: [String: Any] = [
            kCMTextMarkupAttribute_RelativeFontSize as String: size.fontSizePercentage,
        ]
        guard let rule = AVTextStyleRule(textMarkupAttributes: attributes) else { return nil }
        return [rule]
    }

    /// Applies the preference to a player item (no-op for `.medium`).
    public static func apply(_ size: CaptionSize, to item: AVPlayerItem) {
        item.textStyleRules = rules(for: size)
    }
}
