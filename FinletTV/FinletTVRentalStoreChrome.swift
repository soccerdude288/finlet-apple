import SwiftUI

/// Shared accessibility ids and Home-card gating for the 3D rental store.
enum FinletTVRentalStoreChrome {
    static let experimentsRowID = "experiments-rental-store"
    static let homeEntryID = "home-rental-store"

    /// Home "Video Store" card — only when the Experiments toggle is on,
    /// the OS can render RealityKit, and we're online (posters stream).
    static func showHomeEntry(
        enabled: Bool,
        available: Bool,
        offline: Bool
    ) -> Bool {
        enabled && available && !offline
    }
}

/// A focused destination rather than a settings-like row. System card focus
/// supplies the remote lift and parallax; the artwork treatment stays still.
struct FinletTVRentalStoreHomeCard: View {
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 34) {
                Image(systemName: "film.stack.fill")
                    .font(.system(size: 64, weight: .light))
                    .frame(width: 130, height: 130)
                    .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
                VStack(alignment: .leading, spacing: 8) {
                    Text("VIDEO STORE")
                        .font(.caption.weight(.bold))
                        .tracking(3)
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Step inside the collection")
                        .font(.title2.weight(.semibold))
                    Text("Explore movies in a new way")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.82))
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.title2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(28)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .leading)
            .background {
                LinearGradient(
                    colors: [Color(red: 0.20, green: 0.13, blue: 0.34),
                             Color(red: 0.35, green: 0.19, blue: 0.27),
                             Color(red: 0.12, green: 0.20, blue: 0.28)],
                    startPoint: .leading, endPoint: .trailing
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.card)
        .accessibilityLabel("Video Store, explore movies")
        .accessibilityIdentifier(FinletTVRentalStoreChrome.homeEntryID)
        .focusSection()
    }
}

/// Pure hand-off decision the root uses when `homePath` shrinks. Extracted
/// so tests pin the re-raise + gate without mounting `FinletTVRoot`.
@MainActor
enum FinletTVRootHandoff {
    /// True when the parked store detail left the path AND the Home entry
    /// gate still allows the overlay (toggle on, RealityKit available, online).
    static func shouldReraise(
        previous: [FinletRoute],
        current: [FinletRoute],
        returnItemID: String?,
        enabled: Bool,
        available: Bool,
        offline: Bool
    ) -> Bool {
        guard let id = returnItemID else { return false }
        guard FinletTVRentalStoreChrome.showHomeEntry(
            enabled: enabled, available: available, offline: offline
        ) else { return false }
        return FinletTVNavigation.pathContainsDetail(itemID: id, in: previous)
            && !FinletTVNavigation.pathContainsDetail(itemID: id, in: current)
    }
}
