import SwiftUI

// MARK: - RowCurationScreen (parent-curated Home rows)
// Presented as a sheet from Settings behind the parent proof, one kid
// profile at a time. Lists the rows Home CAN show (libraries, genres, tags
// from the server's own facets) with include/exclude and up/down reorder —
// plain buttons, no drag, so the same editor works on tvOS. Saving writes
// the per-profile curation (mirrored via DisplayPreferences like avatars);
// resetting returns the profile to the default rows.

struct RowCurationScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    let user: JellyfinUser

    /// The working order — seeded from the stored curation, else from
    /// today's default plan so the parent starts from what the kid sees.
    @State private var included: [HomeRowCuration.Entry] = []
    @State private var seeded = false

    private var available: [HomeRowCuration.Entry] {
        HomeRowPlanner.availableEntries(views: store.views, filters: store.libraryFilters)
            .filter { !included.contains($0) }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
                header

                sectionTitle("On \(user.name)'s Home")
                if included.isEmpty {
                    Text("No rows picked — \(user.name) gets the default rows.")
                        .font(theme.body(14, weight: .semibold))
                        .foregroundColor(theme.dim)
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(included.enumerated()), id: \.element.id) { index, entry in
                            includedRow(entry, index: index)
                        }
                    }
                }

                if !available.isEmpty {
                    sectionTitle("Available rows")
                    VStack(spacing: 8) {
                        ForEach(available) { entry in
                            availableRow(entry)
                        }
                    }
                }

                resetButton
            }
            .padding(30)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(theme.bg.ignoresSafeArea())
        .onAppear {
            guard !seeded else { return }
            seeded = true
            if let stored = store.rowCuration(for: user.id), !stored.isEmpty {
                included = stored.entries
            } else {
                included = defaultEntries
            }
        }
        .accessibilityIdentifier("row-curation")
    }

    /// Today's default plan expressed as entries, so an unedited profile's
    /// editor mirrors what Home actually shows.
    private var defaultEntries: [HomeRowCuration.Entry] {
        HomeRowPlanner.contentRowPlan(
            curation: nil,
            views: store.views,
            filters: store.libraryFilters,
            maxGenreRows: AppStore.maxHomeGenreRows
        ).compactMap { spec in
            switch spec {
            case .library(let view):
                return view.collectionType.map { HomeRowCuration.Entry(kind: .library, value: $0) }
            case .genre(let genre):
                return HomeRowCuration.Entry(kind: .genre, value: genre)
            case .tag(let tag):
                return HomeRowCuration.Entry(kind: .tag, value: tag)
            }
        }
    }

    // MARK: Header (title + save/done)

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Home rows for \(user.name)")
                    .font(theme.display(30, weight: .semibold))
                    .foregroundColor(theme.text)
                Text("Pick which shelves show on their Home, and their order. Keep Watching and favorites always stay.")
                    .font(theme.body(14, weight: .semibold))
                    .foregroundColor(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                store.setRowCuration(HomeRowCuration(entries: included), for: user.id)
                dismiss()
            } label: {
                Text("Save")
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(Brand.inkOnAccent)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(theme.accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(CardPressStyle())
            .accessibilityIdentifier("row-curation-save")
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(theme.display(18, weight: .semibold))
            .foregroundColor(theme.accent)
    }

    // MARK: Rows

    private func kindBadge(_ entry: HomeRowCuration.Entry) -> String {
        switch entry.kind {
        case .library: return "Library"
        case .genre: return "Genre"
        case .tag: return "Topic"
        }
    }

    private func includedRow(_ entry: HomeRowCuration.Entry, index: Int) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(HomeRowPlanner.label(for: entry, views: store.views))
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(theme.text)
                    .lineLimit(1)
                Text(kindBadge(entry))
                    .font(theme.body(11, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            Spacer(minLength: 10)
            controlButton(icon: "chevron.up", label: "Move \(entry.value) up", disabled: index == 0) {
                included.swapAt(index, index - 1)
            }
            controlButton(
                icon: "chevron.down",
                label: "Move \(entry.value) down",
                disabled: index == included.count - 1
            ) {
                included.swapAt(index, index + 1)
            }
            controlButton(icon: "xmark", label: "Remove \(entry.value)", disabled: false) {
                included.removeAll { $0 == entry }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(theme.card)
        )
    }

    private func availableRow(_ entry: HomeRowCuration.Entry) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(HomeRowPlanner.label(for: entry, views: store.views))
                    .font(theme.body(15, weight: .bold))
                    .foregroundColor(theme.text)
                    .lineLimit(1)
                Text(kindBadge(entry))
                    .font(theme.body(11, weight: .semibold))
                    .foregroundColor(theme.dim)
            }
            Spacer(minLength: 10)
            controlButton(icon: "plus", label: "Add \(entry.value)", disabled: false) {
                included.append(entry)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
    }

    private func controlButton(
        icon: String,
        label: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(disabled ? theme.dim.opacity(0.35) : theme.text)
                .frame(width: 36, height: 36)
                .background(Circle().fill(theme.bg))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(disabled)
        .accessibilityLabel(label)
    }

    // MARK: Reset

    private var resetButton: some View {
        Button {
            store.setRowCuration(HomeRowCuration(), for: user.id)
            dismiss()
        } label: {
            Text("Reset to default rows")
                .font(theme.body(14, weight: .bold))
                .foregroundColor(Palette.alertSoft)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(Capsule().fill(Palette.alert.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("row-curation-reset")
    }
}
