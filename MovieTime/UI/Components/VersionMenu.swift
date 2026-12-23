import SwiftUI

// MARK: - VersionMenu
// The 16 app's picker for a title stored as several files (2D / 3D, cuts).
// One capsule on its own row under the action buttons, which are already full:
// tapping it opens a system menu of the versions with the chosen one ticked.
//
// Shown only when a title has more than one version (`MediaVersions.offered`),
// so an ordinary movie never sees it. The choice is the store's
// (`setPreferredVersion`) and every play path reads it from there; this view
// only draws and reports the tap.

#if os(iOS)
struct VersionMenu: View {
    @Environment(\.theme) private var theme

    let versions: [MediaVersion]
    /// The version Play will use: the stored choice while the server still
    /// lists it, else the first.
    let selectedID: String
    /// Set when the saved copy is a different version than the one selected.
    let note: String?
    let onSelect: (String) -> Void

    private var selected: MediaVersion? {
        versions.first { $0.id == selectedID } ?? versions.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(versions) { version in
                    Button {
                        onSelect(version.id)
                    } label: {
                        if version.id == selected?.id {
                            Label(version.label, systemImage: "checkmark")
                        } else {
                            Text(version.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 14, weight: .semibold))
                    Text(selected?.label ?? "Version")
                        .font(theme.display(15, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundColor(theme.text)
                .padding(.horizontal, 15)
                .padding(.vertical, 9)
                .background(Capsule().fill(theme.surface))
            }
            .accessibilityLabel("Version, \(selected?.label ?? "")")
            .accessibilityIdentifier("detail-version")

            if let detail = selected?.detail, !detail.isEmpty {
                Text(detail)
                    .font(theme.display(13, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            if let note {
                Text(note)
                    .font(theme.display(13, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
        }
    }
}
#endif
