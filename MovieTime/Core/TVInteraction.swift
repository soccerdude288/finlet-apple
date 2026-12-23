import Foundation

// MARK: - TV interaction logic (focus-free, shared so MovieTimeTests cover it)
//
// The Apple TV app's Menu/Back cascade and "select cycles the value" settings
// rows are pure decisions; the tvOS views call into these so the ordering is
// unit-testable from the iOS test bundle (the tvOS target has no test host).

/// What pressing Menu/Back should do, in priority order:
/// "Back (Menu): closes gate → closes player → pops nav stack → returns to
/// Home → profile picker". `.none` means let the system handle it — i.e.
/// suspend the app, which should only ever happen at the profile picker.
public enum TVBackAction: Equatable {
    case closeGate
    case closePlayer
    case popRoute
    case goHome
    case showProfiles
    case none
}

public enum TVBackCascade {
    public static func action(
        gateOpen: Bool,
        playerOpen: Bool,
        routeDepth: Int,
        atHome: Bool,
        hasProfile: Bool
    ) -> TVBackAction {
        if gateOpen { return .closeGate }
        if playerOpen { return .closePlayer }
        if routeDepth > 1 { return .popRoute }
        if !atHome { return .goHome }
        if hasProfile { return .showProfiles }
        return .none
    }
}

/// SELECT on a TV settings choice row advances to the next value, wrapping
/// around (Standard → High → Standard; TV-Y → TV-Y7 → PG → TV-Y).
/// An unknown current value lands on the first option.
public func tvCycledValue<T: Equatable>(in options: [T], after current: T) -> T {
    guard !options.isEmpty else { return current }
    guard let index = options.firstIndex(of: current) else { return options[0] }
    return options[(index + 1) % options.count]
}

/// Owns the shipping TV setup screen's progress state across cancelled attempts.
/// A cancelled task can finish after a newer connection has started.
public struct TVServerConnectAttempt {
    private var generation = 0
    public private(set) var isConnecting = false

    public init() {}

    public mutating func begin() -> Int {
        generation += 1
        isConnecting = true
        return generation
    }

    public mutating func cancel() {
        generation += 1
        isConnecting = false
    }

    public func owns(_ attempt: Int) -> Bool {
        isConnecting && attempt == generation
    }

    @discardableResult
    public mutating func finish(_ attempt: Int) -> Bool {
        guard owns(attempt) else { return false }
        isConnecting = false
        return true
    }
}
