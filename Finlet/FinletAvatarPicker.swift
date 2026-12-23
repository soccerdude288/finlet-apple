import SwiftUI

// MARK: - Avatar picker
//
// The iOS 26 app's "choose a picture" sheet. The catalog, the art and the
// sync are shared (`AvatarCatalog`, `AvatarArtView`, `AppStore.setAvatar`), so
// a pick here reaches every app through the server exactly as one made in the
// 16 app's `AvatarPickerModal` does.
//
// Who may open it is the caller's decision, with the 16 app's rule: a profile
// changes its OWN picture freely (Settings header); another profile's goes
// through `requestParentProof` first (that kid's Parental section).
//
// A tap picks at once and stays open, so you can try a few and watch the ring
// move; Done (or a swipe down) closes. Image icons appear only when their art
// is bundled (`pickerCollections`), so a build without some art never offers
// an icon it would draw as an emoji.

struct FinletAvatarPicker: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title) private var tile: CGFloat = 64

    let user: JellyfinUser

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
        NavigationStack {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: tile + 14), spacing: 10)],
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(collections) { collection in
                        Section {
                            ForEach(collection.icons) { icon in
                                tileButton(icon, art: collection.art)
                            }
                        } header: {
                            Text(collection.name)
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 14)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("avatar-picker-done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: currentIconID)
        .accessibilityIdentifier("avatar-picker")
    }

    private func tileButton(_ icon: AvatarIcon, art: AvatarCollection.Art) -> some View {
        let selected = icon.id == currentIconID
        let tileArt: AvatarArt = art == .image
            ? .image(assetName: icon.id, name: icon.name)
            : .emoji(icon.emoji)
        return Button {
            store.setAvatar(icon, for: user.id)
        } label: {
            ZStack {
                // The profile's own colour, so each icon previews as it will
                // sit on the "Who's watching?" tile.
                Circle().fill(FinletProfilePicker.tileColor(for: user))
                AvatarArtView(art: tileArt, side: tile, glyphSize: tile * 0.55)
            }
            .frame(width: tile, height: tile)
            .clipShape(Circle())
            .padding(4)
            .overlay(
                Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 3 : 0)
            )
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("avatar-\(icon.id)")
    }
}
