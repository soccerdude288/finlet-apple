import SwiftUI

/// Experimental 3D rental store.
/// Mounts as a full-screen takeover overlay (like the player, below its
/// zIndex) in RootView. Shows the walkable store on iOS 26 and later and a
/// placeholder below that. FinletTV has its own host
/// (`FinletTVStoreWalkScreen`).
struct RentalStoreScreen: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        #if os(iOS)
        // The walkable store needs iOS 26.
        if #available(iOS 26.0, *) {
            StoreWalkScreen()
        } else {
            placeholder
        }
        #else
        placeholder
        #endif
    }

    private var placeholder: some View {
        ZStack {
            // The store owns the whole screen — no shell bleed-through.
            Color.black.ignoresSafeArea()

            // `store-scene` lives on the CONTENT, never the container:
            // an identifier on the outer ZStack propagates to every child
            // and would clobber store-exit.
            VStack(spacing: 14) {
                Image(systemName: "film.stack")
                    .font(.system(size: 56, weight: .medium))
                    .foregroundColor(theme.dim)
                Text("Video Store")
                    .font(theme.display(34, weight: .semibold))
                    .foregroundColor(theme.text)
                Text("The aisles are still being built.")
                    .font(theme.body(17, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("store-scene")

            VStack {
                HStack {
                    Button {
                        store.showRentalStore = false
                    } label: {
                        Label("Leave the store", systemImage: "xmark")
                            .font(theme.body(15, weight: .bold))
                            .foregroundColor(theme.text)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.15)))
                    }
                    .accessibilityIdentifier("store-exit")
                    Spacer()
                }
                Spacer()
            }
            .padding(24)
        }
        // Full-screen overlay: VoiceOver must not reach the shell beneath
        // (the A11y 20 rule every takeover in RootView follows).
        .accessibilityAddTraits(.isModal)
        #if os(tvOS)
        // Overlay convention: the store consumes Menu itself while it owns
        // the screen.
        .onExitCommand { store.showRentalStore = false }
        #endif
    }
}
