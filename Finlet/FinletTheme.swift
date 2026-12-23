import SwiftUI

// MARK: - The fork's one theme
//
// A semantic `AppTheme` — every token is a system colour rather than a hex
// literal, so the kept cards follow the device's light/dark appearance
// instead of assuming the dark ground they were drawn against.
//
// It is scoped to the fork, and expressible as a value because `Theme.swift`
// compiles INTO this target: same module, so the memberwise initialiser is
// reachable and no shared file has to change. The 16 app keeps all six of its
// palettes, untouched.
//
// Why it was needed the moment the fork went to one look: `AppTheme.grownUp`
// pairs `text: Brand.bone` — a warm near-white — with `bg: Brand.inkDeep`.
// That reads correctly in the 16 app, which paints its own dark ground
// everywhere. The fork's chrome is standard `Form` / `ScrollView` / `TabView`
// and follows the system, so on a light device the cards were drawing
// near-white captions onto white. Verified in the simulator: the titles were
// there and unreadable.
//
// `mode: .grownup` is not a mode choice so much as the shape of the layout —
// captions under the card rather than burned into the art, calmer radii, SF
// Pro over SF Rounded. It is the only mode the fork ships.

extension AppTheme {
    static let finlet = AppTheme(
        name: "finlet",
        mode: .grownup,
        bg: Color(.systemBackground),
        surface: Color(.secondarySystemBackground),
        // Cards sit ON the background, so their own ground is the next step
        // up the elevation scale in either appearance.
        card: Color(.secondarySystemBackground),
        rail: Color(.systemBackground),
        railActive: Color(.tertiarySystemFill),
        // The tint, not a brand colour: this is what colours the resume bar
        // and the badges, and matching the system accent is most of why the
        // result reads as the platform.
        accent: .accentColor,
        accent2: .accentColor,
        dim: Color(.secondaryLabel),
        text: Color(.label),
        hairline: Color(.separator)
    )
}
