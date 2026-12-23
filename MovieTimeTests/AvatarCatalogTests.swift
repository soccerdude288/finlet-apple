import XCTest
@testable import MovieTime

/// The avatar manifest and how a stored pick is resolved.
final class AvatarCatalogTests: XCTestCase {
    private let catalog = AvatarCatalog.bundled
    private let noImages: (String) -> Bool = { _ in false }
    private let allImages: (String) -> Bool = { _ in true }

    // MARK: Manifest

    func testBundledManifestLoadsAndValidates() {
        XCTAssertFalse(catalog.collections.isEmpty, "avatars.json must be bundled into the app")
        XCTAssertEqual(catalog.validationErrors(), [])
    }

    /// Every image icon the manifest lists has its art in `Avatars.xcassets`.
    /// Without this, a missing image set only shows up as an icon quietly
    /// absent from the picker.
    func testEveryImageIconHasBundledArt() {
        let imageIcons = catalog.collections.filter { $0.art == .image }.flatMap(\.icons)
        XCTAssertFalse(imageIcons.isEmpty)
        for icon in imageIcons {
            XCTAssertTrue(AvatarImages.isAvailable(icon.id), "no art bundled for \(icon.id)")
        }
    }

    func testEveryLegacyPickerEmojiMapsToAnIcon() {
        // The 30 emoji the picker offered before collections: a device that
        // picked one must still resolve to a catalog icon.
        let legacy = Palette.avatarCharacters + [
            "🐶", "🐱", "🦄", "🐉", "🦖", "🐳", "🦋", "🐞",
            "🐝", "🦕", "🚀", "🤖", "👾", "⭐️", "🌈", "🍉",
            "⚽️", "🎸", "🧁", "🛸", "🦩", "🐧",
        ]
        for emoji in legacy {
            XCTAssertNotNil(catalog.emojiIcon(for: emoji), "no icon for legacy \(emoji)")
        }
    }

    func testValidationCatchesBadIDs() {
        let bad = AvatarCatalog(collections: [
            AvatarCollection(id: "pets", name: "Pets", art: .emoji, icons: [
                AvatarIcon(id: "pets.Dog", name: "Dog", emoji: "🐶"),
                AvatarIcon(id: "other.cat", name: "Cat", emoji: "🐱"),
                AvatarIcon(id: "pets.fish", name: "", emoji: ""),
            ]),
            AvatarCollection(id: "art", name: "Art", art: .image, icons: [
                AvatarIcon(id: "art.owl", name: "Owl", emoji: "🦉"),
            ]),
        ])
        let errors = bad.validationErrors()
        XCTAssertTrue(errors.contains("bad icon id pets.Dog in pets"))
        XCTAssertTrue(errors.contains("bad icon id other.cat in pets"))
        XCTAssertTrue(errors.contains("pets.fish: no name"))
        XCTAssertTrue(errors.contains("pets.fish: no emoji"))
        XCTAssertTrue(errors.contains("art: image collection without style"))
        XCTAssertTrue(errors.contains("art.owl: image icon without subject"))
    }

    // MARK: Read rule

    func testLegacyEmojiOnlyMapsOntoCatalog() {
        XCTAssertEqual(
            catalog.resolve(iconID: nil, emoji: "🦊"),
            AvatarSelection(iconID: "animals.fox", emoji: "🦊")
        )
    }

    func testEmojiOutsideCatalogStillResolves() {
        XCTAssertEqual(
            catalog.resolve(iconID: nil, emoji: "🐯"),
            AvatarSelection(iconID: nil, emoji: "🐯")
        )
    }

    func testMatchingIDWins() {
        XCTAssertEqual(
            catalog.resolve(iconID: "storybook.fox", emoji: "🦊"),
            AvatarSelection(iconID: "storybook.fox", emoji: "🦊")
        )
    }

    func testStaleIDLosesToEmojiChangedByOlderApp() {
        // An older app changed avatarEmoji to 🐼 and left avatarId alone.
        XCTAssertEqual(
            catalog.resolve(iconID: "storybook.fox", emoji: "🐼"),
            AvatarSelection(iconID: "animals.panda", emoji: "🐼")
        )
    }

    func testUnknownIDIsKeptAndDrawsEmoji() {
        let selection = catalog.resolve(iconID: "future.robot", emoji: "🤖")
        XCTAssertEqual(selection, AvatarSelection(iconID: "future.robot", emoji: "🤖"))
        XCTAssertEqual(catalog.art(for: selection!, imageAvailable: allImages), .emoji("🤖"))
    }

    func testNoEmojiMeansNoPick() {
        XCTAssertNil(catalog.resolve(iconID: "animals.fox", emoji: nil))
        XCTAssertNil(catalog.resolve(iconID: "animals.fox", emoji: ""))
    }

    func testVariationSelectorDoesNotMatter() {
        XCTAssertEqual(catalog.emojiIcon(for: "⭐")?.id, "space.star")
        XCTAssertEqual(catalog.emojiIcon(for: "⭐️")?.id, "space.star")
    }

    // MARK: Art and picker

    func testImageIconDrawsImageOnlyWhenBundled() {
        let pick = AvatarSelection(iconID: "storybook.fox", emoji: "🦊")
        XCTAssertEqual(catalog.art(for: pick, imageAvailable: noImages), .emoji("🦊"))
        XCTAssertEqual(
            catalog.art(for: pick, imageAvailable: allImages),
            .image(assetName: "storybook.fox", name: "Fox")
        )
    }

    func testEmojiIconNeverDrawsImage() {
        let pick = AvatarSelection(iconID: "animals.fox", emoji: "🦊")
        XCTAssertEqual(catalog.art(for: pick, imageAvailable: allImages), .emoji("🦊"))
    }

    func testPickerHidesImageIconsWithoutArt() {
        let ids = catalog.pickerCollections(imageAvailable: noImages).map(\.id)
        XCTAssertFalse(ids.contains("storybook"), "no art bundled yet, so not offered")
        XCTAssertEqual(Array(ids.prefix(4)), ["animals", "fantasy", "space", "fun"])

        let withFox = catalog.pickerCollections(imageAvailable: { $0 == "storybook.fox" })
        XCTAssertEqual(withFox.first { $0.id == "storybook" }?.icons.map(\.id), ["storybook.fox"])
    }

    func testPickerSkipsHiddenIconsButTheyStillResolve() {
        let c = AvatarCatalog(collections: [
            AvatarCollection(id: "pets", name: "Pets", art: .emoji, icons: [
                AvatarIcon(id: "pets.cat", name: "Cat", emoji: "🐱", hidden: true),
                AvatarIcon(id: "pets.dog", name: "Dog", emoji: "🐶"),
            ]),
        ])
        XCTAssertEqual(c.pickerCollections(imageAvailable: noImages).first?.icons.map(\.id), ["pets.dog"])
        XCTAssertEqual(c.resolve(iconID: "pets.cat", emoji: "🐱")?.iconID, "pets.cat")
    }

    func testPickerSkipsHiddenCollections() {
        let c = AvatarCatalog(collections: [
            AvatarCollection(id: "old", name: "Old", art: .emoji, hidden: true, icons: [
                AvatarIcon(id: "old.cat", name: "Cat", emoji: "🐱"),
            ]),
        ])
        XCTAssertEqual(c.pickerCollections(imageAvailable: noImages).count, 0)
        XCTAssertEqual(c.resolve(iconID: "old.cat", emoji: "🐱")?.iconID, "old.cat")
    }
}
