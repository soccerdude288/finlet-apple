import SwiftUI

// MARK: - ViewingReportScreen (parent viewing report)
// Presented as a sheet from Settings (all three platforms) behind the
// parent proof. Renders the LOCAL per-profile viewing ledgers this device
// has recorded: a 7-day bar chart, day totals, and the most-watched titles
// per profile. Plain SwiftUI bars, theme tokens, no external chart lib.

struct ViewingReportScreen: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    /// Known profiles, current one first — the ledger covers every profile
    /// watched FROM this device.
    private var profiles: [JellyfinUser] {
        var list = store.users
        if let current = store.profile, !list.contains(where: { $0.id == current.id }) {
            list.insert(current, at: 0)
        }
        return list
    }

    /// Loaded ONCE on appear (not per body): each report is a disk read —
    /// re-reading every ledger on every render would thrash for nothing on
    /// a static sheet.
    @State private var reports: [(user: JellyfinUser, ledger: ViewingLedger)] = []
    @State private var loaded = false

    private func loadReports() {
        guard !loaded else { return }
        loaded = true
        reports = profiles.compactMap { user in
            guard let ledger = store.viewingLedger(profileID: user.id), !ledger.isEmpty else {
                return nil
            }
            return (user, ledger)
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Viewing")
                            .font(theme.display(34, weight: .semibold))
                            .foregroundColor(theme.text)
                        Text("What each profile watched on this \(AppCopy.deviceWord) — the last 8 weeks.")
                            .font(theme.body(14, weight: .semibold))
                            .foregroundColor(theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Text("Done")
                            .font(theme.body(15, weight: .bold))
                            .foregroundColor(theme.accent)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(theme.card))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("viewing-done")
                }

                if reports.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundColor(theme.dim)
                        Text("Nothing recorded yet")
                            .font(theme.display(20, weight: .semibold))
                            .foregroundColor(theme.text)
                        Text("Watch time shows up here after someone watches on this \(AppCopy.deviceWord).")
                            .font(theme.body(14, weight: .semibold))
                            .foregroundColor(theme.dim)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    ForEach(reports, id: \.user.id) { report in
                        ProfileViewingSection(user: report.user, ledger: report.ledger)
                    }
                }
            }
            .padding(30)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(theme.bg.ignoresSafeArea())
        .onAppear { loadReports() }
        .accessibilityIdentifier("viewing-report")
    }
}

// MARK: - One profile's section (week bars + top titles)

private struct ProfileViewingSection: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.theme) private var theme

    let user: JellyfinUser
    let ledger: ViewingLedger

    private var week: [(date: Date, seconds: Double)] {
        ledger.dailyTotals(lastDays: 7, endingOn: Date())
    }

    private var weekTotal: Double {
        week.reduce(0) { $0 + $1.seconds }
    }

    private var topTitles: [(title: String, seconds: Double)] {
        ledger.topTitles(limit: 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ProfileAvatar(
                    name: user.name,
                    index: store.users.firstIndex(where: { $0.id == user.id }) ?? 0,
                    size: 44,
                    character: store.avatarCharacter(for: user.id),
                    art: store.avatarArt(for: user.id),
                    imageURL: store.serverAvatarURL(for: user)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(user.name)
                        .font(theme.display(20, weight: .semibold))
                        .foregroundColor(theme.text)
                    Text("This week: \(ViewingReportFormat.duration(weekTotal))")
                        .font(theme.body(13, weight: .semibold))
                        .foregroundColor(theme.dim)
                }
            }

            WeekBarChart(days: week)

            if !topTitles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Most watched")
                        .font(theme.body(13, weight: .bold))
                        .foregroundColor(theme.dim)
                    ForEach(Array(topTitles.enumerated()), id: \.offset) { _, entry in
                        HStack {
                            Text(entry.title)
                                .font(theme.body(14, weight: .semibold))
                                .foregroundColor(theme.text)
                                .lineLimit(1)
                            Spacer(minLength: 12)
                            Text(ViewingReportFormat.duration(entry.seconds))
                                .font(theme.body(13, weight: .bold))
                                .foregroundColor(theme.accent)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .fill(theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.panelRadius, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 1)
        )
    }
}

// MARK: - Simple week bar chart (theme tokens, no libraries)

private struct WeekBarChart: View {
    @Environment(\.theme) private var theme

    let days: [(date: Date, seconds: Double)]

    private var maxSeconds: Double {
        max(days.map(\.seconds).max() ?? 0, 60)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEEE" // narrow weekday ("M")
        return formatter
    }()

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                VStack(spacing: 6) {
                    Text(day.seconds > 0 ? ViewingReportFormat.short(day.seconds) : " ")
                        .font(theme.body(10.5, weight: .bold, cap: AppFont.cardMaxScale))
                        .foregroundColor(theme.dim)
                        .lineLimit(1)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(day.seconds > 0 ? theme.accent : theme.card)
                        .frame(height: max(4, CGFloat(day.seconds / maxSeconds) * 96))
                    Text(Self.dayFormatter.string(from: day.date))
                        .font(theme.body(11, weight: .bold, cap: AppFont.cardMaxScale))
                        .foregroundColor(theme.dim)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel(for: day))
            }
        }
        .frame(height: 140, alignment: .bottom)
    }

    private func accessibilityLabel(for day: (date: Date, seconds: Double)) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        let name = formatter.string(from: day.date)
        guard day.seconds > 0 else { return "\(name), nothing watched" }
        return "\(name), \(ViewingReportFormat.duration(day.seconds))"
    }
}

// MARK: - Duration formatting

enum ViewingReportFormat {
    /// "1h 20m" / "45m" / "under a minute".
    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        guard minutes > 0 else { return "under a minute" }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours > 0 {
            return rest > 0 ? "\(hours)h \(rest)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// Compact bar caption ("1.5h" / "45m").
    static func short(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        guard minutes > 0 else { return "<1m" }
        if minutes >= 60 {
            let hours = Double(minutes) / 60
            return hours == hours.rounded()
                ? "\(Int(hours))h"
                : String(format: "%.1fh", hours)
        }
        return "\(minutes)m"
    }
}
