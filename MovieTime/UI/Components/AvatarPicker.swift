import SwiftUI

// MARK: - AvatarPickerModal ("Pick your character")
// Full-screen overlay where a profile chooses its avatar emoji. Deliberately
// kid-safe: no text input, no destructive options, one tap picks and closes.
// Opened from the profile picker's pencil badge and from the command-center
// popover ("Change my picture"); presentation state lives on AppStore
// (`avatarPickerUser`) so any screen can raise it.

public struct AvatarPickerModal: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    public let user: JellyfinUser

    public init(user: JellyfinUser) {
        self.user = user
    }

    /// The catalog's collections. Image
    /// icons appear only once their art is bundled.
    private var collections: [AvatarCollection] {
        store.avatarCatalog.pickerCollections(imageAvailable: AvatarImages.isAvailable)
    }

    private var avatarIndex: Int {
        store.users.firstIndex(where: { $0.id == user.id }) ?? 0
    }

    private var currentCharacter: String? {
        store.avatarCharacter(for: user.id)
    }

    private var currentIconID: String? {
        store.avatarSelection(for: user.id)?.iconID
    }

    private let columns = [GridItem(.adaptive(minimum: 88), spacing: 14)]

    public var body: some View {
        ZStack {
            Color.black.opacity(0.7)
                .ignoresSafeArea()
                .onTapGesture { close() }
                // Decorative dim layer — the card is the modal content.
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                ProfileAvatar(
                    name: user.name,
                    index: avatarIndex,
                    size: 96,
                    character: currentCharacter,
                    art: store.avatarArt(for: user.id)
                )
                .padding(.bottom, 14)

                Text("Pick a picture for \(user.name)")
                    .font(theme.display(26, weight: .semibold))
                    .foregroundColor(theme.text)
                    .padding(.bottom, 22)

                // Scrollable: the cast is longer than a phone modal is tall,
                // so the grid must scroll inside the bounded card.
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(collections) { collection in
                            Section {
                                ForEach(collection.icons) { icon in
                                    iconTile(icon, art: collection.art)
                                }
                            } header: {
                                // A title only once there's more than one
                                // set to tell apart.
                                if collections.count > 1 {
                                    Text(collection.name)
                                        .font(theme.display(17, weight: .semibold))
                                        .foregroundColor(theme.dim)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 6)
                                        .accessibilityAddTraits(.isHeader)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .padding(.bottom, 24)

                Button(action: close) {
                    Text("Done")
                        .font(theme.display(18, weight: .semibold))
                        .foregroundColor(theme.bg)
                        .frame(maxWidth: 220, minHeight: 54)
                        .background(Capsule().fill(theme.accent))
                }
                .buttonStyle(CardPressStyle())
                .accessibilityIdentifier("avatar-picker-done")
            }
            .padding(.vertical, 34)
            .padding(.horizontal, 38)
            // Cap the height so the inner ScrollView gets a finite region —
            // without this the grid runs off a phone screen with nothing to
            // scroll. 560 fits the shortest phone (SE, 667pt − 80 padding)
            // and stays a tidy centered card on iPad.
            .frame(maxWidth: 640, maxHeight: 560)
            .background(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(theme.surface)
                    .shadow(color: .black.opacity(0.5), radius: 35, y: 30)
            )
            .padding(40)
        }
        // VoiceOver treats the picker as modal: elements beneath the
        // overlay are ignored while it's up.
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("avatar-picker")
    }

    private func iconTile(_ icon: AvatarIcon, art: AvatarCollection.Art) -> some View {
        let isSelected = icon.id == currentIconID
        let tileArt: AvatarArt = art == .image
            ? .image(assetName: icon.id, name: icon.name)
            : .emoji(icon.emoji)
        return Button {
            store.setAvatar(icon, for: user.id)
            Haptics.softNudge()
            if store.readAloudActive {
                ReadAloud.shared.speak("That's you now!")
            }
        } label: {
            AvatarArtView(art: tileArt, side: 76, glyphSize: 44)
                .frame(width: 88, height: 88)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(isSelected ? theme.railActive : theme.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            isSelected ? theme.accent : theme.hairline,
                            lineWidth: isSelected ? 3 : 1
                        )
                )
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("Choose \(icon.name)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("avatar-\(icon.id)")
    }

    private func close() {
        store.avatarPickerUser = nil
    }
}
