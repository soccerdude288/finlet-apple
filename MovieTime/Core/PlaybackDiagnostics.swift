import Foundation
import os

// MARK: - Playback diagnostics recorder
// A small in-memory flight recorder for the player: resolution decisions,
// stalls, watchdog interventions, network flaps — anything worth seeing when
// "the movie froze" gets reported after the fact. Lives outside PlayerModel
// on purpose: player models are rebuilt per episode, but the interesting
// history usually spans that boundary (the stall that killed episode 3
// started during the seek at the end of episode 2). `shared` survives those
// rebuilds; beginSession() only drops a marker, never the tail.
//
// Timestamps are ProcessInfo.systemUptime — monotonic, so deltas stay honest
// across wall-clock changes (NTP jumps, midnight DST). beginSession captures
// one wall Date so the report can still print an absolute anchor time.

public enum PlaybackDiagKind: String, Codable {
    case resolve
    case timeControl
    case stallDetected
    case intervention
    case recovered
    case error
    case network
    case addressChange
    case seek
    case lifecycle
    case accessLog
    case display
}

public struct PlaybackDiagEvent: Codable, Equatable {
    /// Monotonic seconds (systemUptime) at record time.
    public var wallClock: Double
    public var kind: PlaybackDiagKind
    public var detail: String

    public init(wallClock: Double, kind: PlaybackDiagKind, detail: String) {
        self.wallClock = wallClock
        self.kind = kind
        self.detail = detail
    }
}

@MainActor
public final class PlaybackDiagnostics {

    /// Process-wide recorder — survives per-episode PlayerModel rebuilds.
    public static let shared = PlaybackDiagnostics()

    /// Oldest events are dropped past this; 400 events at ~1/s of activity
    /// covers several minutes of trouble without unbounded growth.
    static let capacity = 400

    private var events: [PlaybackDiagEvent] = []
    /// Uptime at the most recent beginSession — the report's zero point.
    private var sessionStartUptime: Double?
    /// Wall date captured at the same moment, purely for display.
    private var sessionStartDate: Date?
    private var sessionContext: String = ""

    // Clocks are injected so tests are deterministic; production uses the
    // real monotonic clock via `shared`.
    private let uptime: () -> Double
    private let now: () -> Date

    init(
        uptime: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
        now: @escaping () -> Date = Date.init
    ) {
        self.uptime = uptime
        self.now = now
    }

    /// Records one event, stamping the monotonic clock itself. Also mirrors
    /// to the os.log playback logger with the detail `.public` — this is the
    /// user's own self-hosted diagnostics, not third-party telemetry, so
    /// redaction would only hide the data from its owner.
    public func record(_ kind: PlaybackDiagKind, _ detail: String) {
        append(PlaybackDiagEvent(wallClock: uptime(), kind: kind, detail: detail))
    }

    /// Marks a new playback session (item/method/host in `context`). The
    /// ring is continuous — the previous session's tail is kept so
    /// cross-episode failures stay visible — but the zero point and header
    /// context move here.
    public func beginSession(context: String) {
        let start = uptime()
        sessionStartUptime = start
        sessionStartDate = now()
        sessionContext = context
        append(PlaybackDiagEvent(wallClock: start, kind: .lifecycle, detail: "beginSession: \(context)"))
    }

    /// Human-readable full report — the string shown in the diagnostics
    /// panel and shipped via uploadClientLog. `context` is supplied by the
    /// caller (app build / device / item / method / host) because those live
    /// in UI-layer state this Core file must not import.
    public func report(context: String) -> String {
        // Offsets are relative to session start; without a session yet, the
        // first event anchors so offsets still start near +0.0s.
        let zero = sessionStartUptime ?? events.first?.wallClock ?? 0
        var lines: [String] = []
        lines.append("=== Finlet playback diagnostics ===")
        lines.append(context)
        if let date = sessionStartDate {
            lines.append("Session start: \(Self.dateFormatter.string(from: date)) — \(sessionContext)")
        } else {
            lines.append("Session start: (no session begun)")
        }
        lines.append("Events: \(events.count) (oldest first; +s relative to session start)")
        for event in events {
            let offset = String(format: "%+.1fs", event.wallClock - zero)
            lines.append("\(offset) [\(event.kind.rawValue)] \(event.detail)")
        }
        return lines.joined(separator: "\n")
    }

    /// The most recent `limit` events, oldest first.
    public func recentEvents(limit: Int) -> [PlaybackDiagEvent] {
        guard limit > 0 else { return [] }
        return Array(events.suffix(limit))
    }

    // MARK: Internals

    private func append(_ event: PlaybackDiagEvent) {
        events.append(event)
        if events.count > Self.capacity {
            events.removeFirst(events.count - Self.capacity)
        }
        PlaybackLog.logger.log("[diag] \(event.kind.rawValue, privacy: .public): \(event.detail, privacy: .public)")
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
