import SwiftUI

// MARK: - CastBarButton
// Custom themed cast button (deliberately not GCKUICastButton — it can't be
// styled to match the player chrome). Callers gate it on
// `cast.devicesAvailable`; tapping presents the SDK's device picker, which
// handles connect when idle and disconnect when a session is active.

struct CastBarButton: View {
    @ObservedObject var cast: CastManager
    var diameter: CGFloat
    var iconSize: CGFloat
    /// Extra tap work (e.g. the player's auto-hide poke).
    var onTap: () -> Void = {}

    var body: some View {
        Button {
            onTap()
            cast.presentDeviceDialog()
        } label: {
            Image(systemName: cast.session != nil ? "tv.fill" : "tv")
                .font(.system(size: iconSize, weight: .bold))
                .foregroundColor(.white)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(Color.white.opacity(0.16)))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(cast.session != nil ? "Casting — tap to manage" : "Cast to TV")
        .accessibilityIdentifier("player-cast")
    }
}
