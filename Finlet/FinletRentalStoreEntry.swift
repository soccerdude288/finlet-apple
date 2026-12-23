import SwiftUI

/// Home can place this card without duplicating the experiment and session gate.
struct FinletRentalStoreEntry: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        if Self.isVisible(
            hasProfile: store.profile != nil,
            enabled: store.settings.rentalStoreEnabled,
            available: store.rentalStoreAvailable,
            offline: store.offline
        ) {
            Button {
                store.showRentalStore = true
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "film.stack")
                        .font(.title2)
                        .frame(width: 48, height: 48)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Video Store")
                            .font(.headline)
                        Text("Walk the aisles and pick a movie")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home-rental-store")
        }
    }

    static func isVisible(
        hasProfile: Bool, enabled: Bool, available: Bool, offline: Bool
    ) -> Bool {
        hasProfile && enabled && available && !offline
    }
}
