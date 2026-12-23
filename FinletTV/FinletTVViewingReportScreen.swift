import SwiftUI
import Charts

// MARK: - FinletTVViewingReportScreen (watch time on this Apple TV)
// The iOS fork's FinletViewingReportScreen restated for tvOS: the same
// ledger read (`AppStore.viewingLedger` — 7 daily totals and the
// most-watched titles), a `Chart` per profile in a `List`. With a `userID`
// it is one kid's report; with nil it is the 16 app's all-profiles report,
// current profile first, which is the only way a grown-up's own ledger is
// reachable.
//
// Reached only through a proof, and re-checks identity itself because a
// presented sheet outlives the check that raised it. Loaded once on
// appear, not per body: each read is a disk load plus a prune.

struct FinletTVViewingReportScreen: View {
    @EnvironmentObject private var store: AppStore

    let userID: String?

    @State private var reports: [(user: JellyfinUser, ledger: ViewingLedger)] = []
    @State private var loaded = false
    private let copy = FinletCopy()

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

    private var subjectName: String {
        guard let userID else { return copy.viewingSubjectAnyone }
        return store.users.first { $0.id == userID }?.name ?? copy.viewingSubjectFallback
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.settingsAccessGranted {
                    report
                } else {
                    FinletTVSettingsGate()
                }
            }
            .navigationTitle(copy.viewingTitle)
        }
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
            ContentUnavailableView(
                copy.emptyViewingReportTitle,
                systemImage: "chart.bar",
                description: Text(copy.emptyViewingReportHint(name: subjectName))
            )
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

    @ViewBuilder private func profileSections(_ user: JellyfinUser, _ ledger: ViewingLedger) -> some View {
        let week = ledger.dailyTotals(lastDays: 7, endingOn: Date())
        let weekTotal = week.reduce(0) { $0 + $1.seconds }
        let named = userID == nil
        Section {
            FinletTVWeekChart(days: week)
                .focusable()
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
                        .focusable()
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct FinletTVWeekChart: View {
    let days: [(date: Date, seconds: Double)]
    private let copy = FinletCopy()

    var body: some View {
        Chart(Array(days.enumerated()), id: \.offset) { _, day in
            BarMark(
                x: .value(copy.chartDayValue, day.date, unit: .day),
                y: .value(copy.chartMinutesValue, day.seconds / 60)
            )
            .foregroundStyle(.tint)
            .accessibilityLabel(day.date.formatted(date: .abbreviated, time: .omitted))
            .accessibilityValue(
                day.seconds > 0 ? FinletViewingFormat.duration(day.seconds) : copy.nothingWatched
            )
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow))
            }
        }
        .chartYAxisLabel(copy.minutesAxisLabel)
        .frame(height: 260)
        .padding(.vertical, 16)
    }
}
