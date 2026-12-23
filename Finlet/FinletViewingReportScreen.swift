import SwiftUI
import Charts

// MARK: - FinletViewingReportScreen (watch time on this device)
// The 16 app's `ViewingReportScreen` is one sheet over every profile, with
// bars drawn by hand because Swift Charts is iOS 16 and the file also
// compiles into tvOS 16. The fork links Charts, so this is the same ledger
// read — 7 daily totals and the most-watched titles — in a `List` with a
// `Chart` per profile. With a `userID` it is one kid's report (reached from
// that kid's section); with nil it is the 16 app's all-profiles report,
// current profile first, which is the only way a grown-up's own ledger is
// reachable. Still `AppStore.viewingLedger`, still local, still pruned on
// read.
//
// Loaded once on appear, not per body: each read is a disk load plus a
// prune, and a static screen must not re-run that on every render.

struct FinletViewingReportScreen: View {
    @EnvironmentObject private var store: AppStore

    /// One profile, or nil for every profile watched from this device.
    let userID: String?

    @State private var reports: [(user: JellyfinUser, ledger: ViewingLedger)] = []
    @State private var loaded = false

    /// Known profiles, current one first — the ledger covers every profile
    /// watched FROM this device (the 16 app's `profiles`).
    private var profiles: [JellyfinUser] {
        if let userID {
            return store.users.filter { $0.id == userID }
        }
        var list = store.users
        if let current = store.profile, !list.contains(where: { $0.id == current.id }) {
            list.insert(current, at: 0)
        }
        return list
    }

    /// Wording comes from `FinletCopy` so this screen, Home, and Browse
    /// share one voice.
    private let copy = FinletCopy()

    private var subjectName: String {
        guard let userID else { return copy.viewingSubjectAnyone }
        return store.users.first { $0.id == userID }?.name ?? copy.viewingSubjectFallback
    }

    var body: some View {
        Group {
            if store.settingsAccessGranted {
                report
            } else {
                FinletSettingsGate()
            }
        }
        .navigationTitle(copy.viewingTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.keepGateAlive()
            guard !loaded else { return }
            loaded = true
            reports = profiles.compactMap { user in
                guard let ledger = store.viewingLedger(profileID: user.id), !ledger.isEmpty else {
                    return nil
                }
                return (user, ledger)
            }
        }
    }

    @ViewBuilder private var report: some View {
        if reports.isEmpty {
            FinletEmptyState {
                ContentUnavailableView(
                    copy.emptyViewingReportTitle,
                    systemImage: "chart.bar",
                    description: Text(copy.emptyViewingReportHint(name: subjectName))
                )
            }
            .accessibilityIdentifier("viewing-report")
        } else {
            List {
                ForEach(reports, id: \.user.id) { entry in
                    profileSections(entry.user, entry.ledger)
                }
            }
            .accessibilityIdentifier("viewing-report")
        }
    }

    /// One profile's report: the week chart with its total underneath, then
    /// the most-watched titles. In the all-profiles report the headers
    /// carry the name so the sections read as one block per profile.
    @ViewBuilder private func profileSections(_ user: JellyfinUser, _ ledger: ViewingLedger) -> some View {
        let week = ledger.dailyTotals(lastDays: 7, endingOn: Date())
        let weekTotal = week.reduce(0) { $0 + $1.seconds }
        let named = userID == nil
        Section {
            FinletWeekChart(days: week)
                .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 12, trailing: 16))
        } header: {
            Text(named ? copy.namedSection(user.name, copy.thisWeekSection) : copy.thisWeekSection)
        } footer: {
            Text(copy.weekTotalFooter(FinletViewingFormat.duration(weekTotal)))
        }

        let top = ledger.topTitles(limit: 10)
        if !top.isEmpty {
            Section(named ? copy.namedSection(user.name, copy.mostWatchedSection) : copy.mostWatchedSection) {
                ForEach(Array(top.enumerated()), id: \.offset) { _, title in
                    LabeledContent(title.title, value: FinletViewingFormat.duration(title.seconds))
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: - The week chart

private struct FinletWeekChart: View {
    let days: [(date: Date, seconds: Double)]

    var body: some View {
        Chart(Array(days.enumerated()), id: \.offset) { _, day in
            BarMark(
                x: .value("Day", day.date, unit: .day),
                y: .value("Minutes", day.seconds / 60)
            )
            .foregroundStyle(.tint)
            .accessibilityLabel(day.date.formatted(date: .abbreviated, time: .omitted))
            .accessibilityValue(
                day.seconds > 0 ? FinletViewingFormat.duration(day.seconds) : FinletCopy().nothingWatched
            )
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow))
            }
        }
        .chartYAxisLabel(FinletCopy().minutesAxisLabel)
        .frame(height: 160)
    }
}
