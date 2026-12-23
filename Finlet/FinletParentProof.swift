import SwiftUI

// MARK: - FinletParentProofSheet
// The fork's host for `AppStore.parentProofRequest` — the thing whose absence
// forced FinletParentalGate to freeze the parental rows.
//
// All of the gate's behavior now lives in `FinletProofSheet`, which the
// profile picker presents too (for the kid-profile wall and for changing
// servers). What stays here is the binding to `parentProofRequest`: this is
// the ONE gate that answers a request published on the store, so proving it
// must go through `completeParentProof()` and cancelling through
// `cancelParentProof()` — both of which do more than close a sheet.

struct FinletParentProofSheet: View {
    @EnvironmentObject private var store: AppStore

    /// Captured at presentation. Reading it from the store during teardown
    /// would blank the prompt for a frame as the request clears.
    let reason: String

    var body: some View {
        FinletProofSheet(
            // The PIN when one is set, the math challenge when not — the same
            // rule `requestParentProof` applies on its own fast path.
            method: .pinOrMath,
            reason: reason,
            onProved: { store.completeParentProof() },
            // Routed through the store, never through a bare nil:
            // cancelParentProof also replays a deep link this overlay was
            // deferring.
            chrome: .sheet(onCancel: { store.cancelParentProof() })
        )
    }

    /// Kept as the tested entry point for the countdown text; the
    /// implementation moved with the rest of the sheet.
    static func lockoutText(remaining: TimeInterval) -> String {
        FinletProofSheet.lockoutText(remaining: remaining)
    }
}
