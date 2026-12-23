import Foundation

// MARK: - LoadState
// Lightweight fetch lifecycle for grid/search/episode/collection queries, so
// screens can tell "the server has nothing here" (empty) apart from "the
// query never made it" (failed) — and offer a retry only where retrying can
// help. Offline fallbacks (cached rows, completed downloads) are successes,
// never failures: downloads-only mode is a working state, not an error.

/// A content query failed to reach the server while online — distinct from a
/// genuinely empty result.
public struct QueryError: Error, Equatable {
    public init() {}
}

public enum LoadState: Equatable {
    case loading
    case loaded
    case empty
    case failed

    /// Resolve from a fetch result; an empty success loads as `.empty`.
    public init<T>(result: Result<[T], QueryError>) {
        switch result {
        case .failure:
            self = .failed
        case .success(let items):
            self = items.isEmpty ? .empty : .loaded
        }
    }
}
