import SwiftUI

// MARK: - Avatar picker
//
// The TV's "choose a picture" sheet: the iOS fork's `FinletAvatarPicker` in a
// focus-engine shape. Square tiles, as on the "Who's watching?" grid, with the
// system `.card` lift; focus starts on the current pick so the remote lands
// where you are. Select picks at once and the sheet stays up; Menu or Done
// closes it.
//
// Same rule as everywhere else: your own picture is free (Settings → Profile),
// another profile's goes through `requestParentProof` first (its section).

struct FinletTVAvatarPicker: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: String?

    let user: JellyfinUser

    private static let side: CGFloat = 170
    private static let columns = 4

    static func rows(of icons: [AvatarIcon]) -> [[AvatarIcon]] {
        stride(from: 0, to: icons.count, by: columns).map {
            Array(icons[$0..<min($0 + columns, icons.count)])
        }
    }

    private var collections: [AvatarCollection] {
        store.avatarCatalog.pickerCollections(imageAvailable: AvatarImages.isAvailable)
    }

    private var currentIconID: String? {
        store.avatarSelection(for: user.id)?.iconID
    }

    private var title: String {
        user.id == store.profile?.id ? "Choose Your Picture" : "\(user.name)'s Picture"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack {
                    Text(title)
                        .font(.title2.weight(.semibold))
                    Spacer()
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("avatar-picker-done")
                }
                ForEach(collections) { collection in
                    VStack(alignment: .leading, spacing: 40) {
                        Text(collection.name)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        // Plain rows, each its own focus section: Down from
                        // any tile lands in the next row even when that row
                        // is short or starts a new collection. A lazy grid
                        // left the focus engine nothing directly below the
                        // end of a section, so Down dead-ended there.
                        ForEach(Self.rows(of: collection.icons), id: \.first?.id) { row in
                            HStack(spacing: 40) {
                                ForEach(row) { icon in
                                    tile(icon, art: collection.art)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .focusSection()
                        }
                    }
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 60)
        }
        .defaultFocus($focused, currentIconID, priority: .userInitiated)
        .accessibilityIdentifier("avatar-picker")
    }

    private func tile(_ icon: AvatarIcon, art: AvatarCollection.Art) -> some View {
        let selected = icon.id == currentIconID
        let tileArt: AvatarArt = art == .image
            ? .image(assetName: icon.id, name: icon.name)
            : .emoji(icon.emoji)
        return Button {
            store.setAvatar(icon, for: user.id)
        } label: {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Rectangle().fill(.quaternary)
                    AvatarArtView(art: tileArt, side: Self.side, glyphSize: Self.side * 0.5)
                }
                .frame(width: Self.side, height: Self.side)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .font(.system(size: 34))
                        .padding(10)
                }
            }
        }
        .buttonStyle(.card)
        .focused($focused, equals: icon.id)
        .accessibilityLabel(icon.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("avatar-\(icon.id)")
    }
}
