import Foundation

// MARK: - UpNextTrigger
// When Up Next should rise BEFORE the file ends, so the viewer
// sees the next episode over the credits instead of on a black screen
// after them. Pure: `PlayerModel` asks once it knows the duration, the
// media segments and the chapters, and the answer is the playhead second
// to raise the panel at.
//
// The order of evidence, strongest first:
//   1. An Outro media segment — the server (an intro-skipper plugin) says
//      exactly where the credits start.
//   2. A chapter whose name says credits ("End Credits", "Credits",
//      "Outro"). Generic names ("Chapter 12") say nothing and are ignored.
//   3. A time rule: 30 seconds before the end, growing to 2% of the
//      runtime for long items and capped at 90 seconds — late enough not
//      to talk over a scene, early enough that the countdown finishes
//      while the credits still roll.
//
// A marker in the first half of the item is not the credits (a cold-open
// "Outro" tag or a mislabelled chapter), so it falls through to the next
// rule rather than raising Up Next mid-episode.

enum UpNextTrigger {
    /// Items shorter than this have no meaningful "before the end".
    static let minimumDuration: Double = 60
    static let fallbackLeadSeconds: Double = 30
    static let fallbackLeadFraction: Double = 0.02
    static let maximumLeadSeconds: Double = 90
    /// A credits marker must fall in the back half of the item.
    static let earliestFraction: Double = 0.5

    enum Source: Equatable {
        case outroSegment
        case creditsChapter
        case timeBeforeEnd
    }

    struct Trigger: Equatable {
        var seconds: Double
        var source: Source
    }

    static func trigger(
        duration: Double,
        segments: [MediaSegment],
        chapters: [ChapterMarker]
    ) -> Trigger? {
        guard duration.isFinite, duration >= minimumDuration else { return nil }
        let earliest = duration * earliestFraction
        // Leave time for at least a beat of the panel before the file ends.
        let latest = duration - 5

        func inRange(_ seconds: Double) -> Bool { seconds >= earliest && seconds <= latest }

        let outroStarts: [Double] = segments.compactMap { segment in
            guard segment.type == .outro else { return nil }
            let length = segment.endSeconds - segment.startSeconds
            guard length >= MediaSegments.minimumSkippableSeconds else { return nil }
            return inRange(segment.startSeconds) ? segment.startSeconds : nil
        }
        if let outro = outroStarts.min() {
            return Trigger(seconds: outro, source: .outroSegment)
        }

        let creditStarts: [Double] = chapters.compactMap { chapter in
            guard isCreditsChapter(chapter.name), inRange(chapter.startSeconds) else { return nil }
            return chapter.startSeconds
        }
        if let credits = creditStarts.min() {
            return Trigger(seconds: credits, source: .creditsChapter)
        }

        let lead = min(maximumLeadSeconds, max(fallbackLeadSeconds, duration * fallbackLeadFraction))
        return Trigger(seconds: duration - lead, source: .timeBeforeEnd)
    }

    /// "Credits", "End Credits", "Closing credits", "Outro", "End titles".
    static func isCreditsChapter(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.contains("credit")
            || lowered.contains("outro")
            || lowered.contains("end title")
    }
}
