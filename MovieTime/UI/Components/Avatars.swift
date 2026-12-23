import SwiftUI

// MARK: - ProfileAvatar (kid pass: friendly character, not an initial)

/// Rounded-square gradient avatar with a friendly character emoji, used on the
/// "Who's watching?" picker. Locked profiles get a small lock badge.
/// The name label below is in the caller's hands.
public struct ProfileAvatar: View {
    @Environment(\.theme) private var theme

    public var name: String
    public var index: Int
    /// Whether to show the lock badge (the profile requires the grown-up check
    /// to enter). Opt-in — not every grown-up account is locked.
    public var locked: Bool
    public var size: CGFloat
    public var character: String?
    /// The resolved pick (`store.avatarArt(for:)`). An image icon replaces
    /// the character; emoji art is the same as passing `character`.
    public var art: AvatarArt?
    /// Server profile picture (`/Users/{id}/Images/Primary`) — rendered
    /// when the profile has no chosen local character; the gradient +
    /// character stays the placeholder/fallback. Cached by the shared
    /// URLSession's URLCache (plain AsyncImage).
    public var imageURL: URL?

    public init(
        name: String,
        index: Int,
        locked: Bool = false,
        size: CGFloat = 150,
        character: String? = nil,
        art: AvatarArt? = nil,
        imageURL: URL? = nil
    ) {
        self.name = name
        self.index = index
        self.locked = locked
        self.size = size
        self.character = character
        self.art = art
        self.imageURL = imageURL
    }

    private var gradient: (Color, Color) {
        let pairs = Palette.avatarGradients
        return pairs[abs(index) % pairs.count]
    }

    private var displayCharacter: String {
        if let character, !character.isEmpty { return character }
        let characters = Palette.avatarCharacters
        return characters[abs(index) % characters.count]
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [gradient.0, gradient.1],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    // Soft decorative motif, like the prototype's avatar shapes.
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: size * 0.8, height: size * 0.8)
                            .offset(x: -size * 0.32, y: size * 0.36)
                        Circle()
                            .fill(Color.white.opacity(0.10))
                            .frame(width: size * 0.5, height: size * 0.5)
                            .offset(x: size * 0.34, y: -size * 0.3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
                )
                .overlay(
                    Group {
                        if let imageURL {
                            // Server profile picture; the character stays
                            // the placeholder while it loads / on failure.
                            AsyncImage(url: imageURL) { phase in
                                if let image = phase.image {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    characterOverlay
                                }
                            }
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
                        } else {
                            characterOverlay
                        }
                    }
                )
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.35), radius: 17, y: 14)

            if locked {
                ZStack {
                    Circle().fill(theme.surface)
                    Image(systemName: "lock.fill")
                        .font(.system(size: size * 0.1, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
                .frame(width: size * 0.23, height: size * 0.23)
                .shadow(color: .black.opacity(0.4), radius: 5, y: 3)
                .offset(x: size * 0.02, y: -size * 0.02)
            }
        }
        .accessibilityLabel(locked ? "\(name), locked profile" : name)
    }

    @ViewBuilder private var characterOverlay: some View {
        if case .image? = art, let art {
            // Image art sits on the gradient like the emoji does; its
            // subject stays inside the middle 80%, clear of the corners.
            AvatarArtView(art: art, side: size, glyphSize: size * 0.42)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 3)
        } else {
            Text(displayCharacter)
                .font(.system(size: size * 0.42))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 3)
        }
    }
}

// MARK: - Previews

struct Avatars_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: 56) {
            VStack(spacing: 14) {
                ProfileAvatar(name: "Maya", index: 0)
                Text("Maya")
                    .font(AppFont.display(27, weight: .semibold))
                    .foregroundColor(AppTheme.playful.text)
            }
            VStack(spacing: 14) {
                ProfileAvatar(name: "Ivy", index: 1, character: "🐙")
                Text("Ivy")
                    .font(AppFont.display(27, weight: .semibold))
                    .foregroundColor(AppTheme.playful.text)
            }
            VStack(spacing: 14) {
                ProfileAvatar(name: "Grown-up", index: 2, locked: true, character: "🦉")
                Text("Grown-up")
                    .font(AppFont.display(27, weight: .semibold))
                    .foregroundColor(AppTheme.playful.text)
            }
        }
        .padding(60)
        .background(AppTheme.playful.bg)
        .environment(\.theme, .playful)
        .previewInterfaceOrientation(.landscapeLeft)
    }
}
