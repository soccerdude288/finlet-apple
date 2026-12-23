import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Avatar art
// The one place an avatar pick is drawn, shared by every app: an image
// icon from `Avatars.xcassets` when its art is bundled, otherwise the
// emoji. Callers keep their own background shape and fallbacks (server
// picture, initial) for profiles with no pick.

public enum AvatarImages {
    private static var cache: [String: Bool] = [:]

    /// Whether `Avatars.xcassets` has an image set with this name (the icon
    /// id). Memoized: asked for every visible tile on every render.
    public static func isAvailable(_ name: String) -> Bool {
        if let known = cache[name] { return known }
        #if canImport(UIKit)
        let found = UIImage(named: name) != nil
        #else
        let found = false
        #endif
        cache[name] = found
        return found
    }
}

public extension AppStore {
    /// `avatarArt(for:imageAvailable:)` against the bundled art.
    func avatarArt(for userID: String?) -> AvatarArt? {
        avatarArt(for: userID, imageAvailable: AvatarImages.isAvailable)
    }
}

public struct AvatarArtView: View {
    public let art: AvatarArt
    /// Width and height an image fills. Image art keeps its subject inside
    /// the middle 80% circle, so it survives circle and square crops.
    public let side: CGFloat
    /// Emoji point size.
    public let glyphSize: CGFloat

    public init(art: AvatarArt, side: CGFloat, glyphSize: CGFloat) {
        self.art = art
        self.side = side
        self.glyphSize = glyphSize
    }

    public var body: some View {
        switch art {
        case .image(let assetName, let name):
            Image(assetName)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: side, height: side)
                .accessibilityLabel(name)
        case .emoji(let emoji):
            Text(emoji).font(.system(size: glyphSize))
        }
    }
}
