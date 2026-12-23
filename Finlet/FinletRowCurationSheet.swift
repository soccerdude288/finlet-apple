import SwiftUI

// MARK: - FinletRowCurationSheet (parent-curated Home rows, one kid)
// The 16 app's `RowCurationScreen` is a sheet with hand-drawn cards, up/down
// chevrons and a Save capsule — because it also has to work on tvOS, where
// there is no drag and no `EditButton`. The fork is iOS-only, so this is the
// list iOS already knows how to edit: a `List` with `onMove` / `onDelete`,
// the system Edit button, and an "add" section underneath, the way Mail ▸
// Mailboxes orders its rows.
//
// A SHEET, not a push, and STAGED, exactly as the 16 app has it. Nothing
// reaches `setRowCuration` until Save; Cancel discards. That is the shape
// the semantics demand: a pushed screen has no native way to intercept the
// back button, so "confirm on back when dirty" would mean hiding the back
// button and drawing a Cancel in its place — which is a modal editor in a
// push's clothing. The sheet gets the same guarantee natively:
// `.interactiveDismissDisabled(isDirty)` stops an accidental swipe from
// throwing edits away, and Save stays disabled until there is something to
// save, so a parent who opened it to look leaves without writing an
// explicit curation where there was none.
//
// Reached only through a proof (see FinletSettingsSectionScreen.kidSection),
// hosted on the section screen's Form like the PIN-setup sheet. It re-checks
// identity itself because a presented sheet outlives the check that raised
// it, the same reason the pushed settings screens re-check.

struct FinletRowCurationSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let user: JellyfinUser

    /// Seeded once on appear — from the stored curation, else from today's
    /// default plan so the parent starts from what the kid actually sees.
    @State private var draft: FinletRowCurationDraft?

    private var isDirty: Bool { draft?.isDirty ?? false }

    var body: some View {
        NavigationStack {
            Group {
                if store.settingsAccessGranted {
                    editor
                } else {
                    FinletSettingsGate()
                }
            }
            .navigationTitle("Home Rows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("row-curation-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let draft else { return }
                        store.setRowCuration(draft.curation, for: user.id)
                        dismiss()
                    }
                    .disabled(!isDirty || !store.settingsAccessGranted)
                    .accessibilityIdentifier("row-curation-save")
                }
            }
        }
        .interactiveDismissDisabled(isDirty)
        .onAppear {
            store.keepGateAlive()
            seedIfNeeded()
        }
    }

    private func seedIfNeeded() {
        guard draft == nil else { return }
        let all = HomeRowPlanner.availableEntries(views: store.views, filters: store.libraryFilters)
        let defaults = FinletRowCurationDraft.defaultEntries(
            views: store.views,
            filters: store.libraryFilters,
            maxGenreRows: AppStore.maxHomeGenreRows
        )
        draft = FinletRowCurationDraft(
            stored: store.rowCuration(for: user.id),
            defaults: defaults,
            all: all
        )
    }

    /// Every edit mutates the DRAFT only. The store hears about it on Save.
    private func edit(_ change: (inout FinletRowCurationDraft) -> Void) {
        guard var next = draft else { return }
        change(&next)
        draft = next
    }

    @ViewBuilder private var editor: some View {
        if let draft {
            List {
                Section {
                    if draft.included.isEmpty {
                        Text("No rows picked — \(user.name) gets the default rows.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(draft.included) { entry in
                        entryRow(entry)
                    }
                    .onMove { source, destination in
                        edit { $0.move(from: source, to: destination) }
                    }
                    .onDelete { offsets in
                        edit { $0.remove(at: offsets) }
                    }
                } header: {
                    Text("On \(user.name)'s Home")
                } footer: {
                    Text("Keep Watching and favorites always stay. Drag to reorder; swipe to remove.")
                }

                if !draft.available.isEmpty {
                    Section("Available Rows") {
                        ForEach(draft.available) { entry in
                            Button {
                                edit { $0.add(entry) }
                            } label: {
                                Label {
                                    entryRow(entry)
                                } icon: {
                                    // The system's insert-row idiom (Contacts,
                                    // Settings ▸ Today View): green plus, plain text.
                                    Image(systemName: "plus.circle.fill")
                                        .foregroundStyle(.green)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add \(HomeRowPlanner.label(for: entry, views: store.views))")
                        }
                    }
                }

                Section {
                    // Writes at once and closes, as the 16 app's reset does —
                    // an EMPTY curation, not the default entries: the store
                    // keeps it stamped so a reset also beats a stale server
                    // copy (see `setRowCuration`), and Home renders an empty
                    // curation as the defaults anyway.
                    Button("Reset to Default Rows", role: .destructive) {
                        store.setRowCuration(HomeRowCuration(), for: user.id)
                        dismiss()
                    }
                    .accessibilityIdentifier("row-curation-reset")
                }
            }
            .toolbar {
                // Trailing, beside Save: Cancel owns the leading slot, and
                // Edit is the list's own affordance (drag handles for
                // `onMove`), not the sheet's verdict.
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
            .accessibilityIdentifier("row-curation")
        } else {
            ProgressView()
        }
    }

    private func entryRow(_ entry: HomeRowCuration.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(HomeRowPlanner.label(for: entry, views: store.views))
                .foregroundStyle(.primary)
            Text(FinletRowCurationDraft.kindLabel(entry.kind))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
