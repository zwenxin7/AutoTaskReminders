import SwiftUI

struct LongTermTargetReviewView: View {
    let report: TargetDateReviewReport
    let onClose: () -> Void
    let onPlan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Label("Two-Week Goal Review", systemImage: "chart.bar.xaxis")
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.primaryBlue)
            Text(report.plan.title).font(.system(size: 18, weight: .semibold))
            Text("\(report.windowStart.formatted(date: .abbreviated, time: .omitted))–\(report.windowEnd.formatted(date: .abbreviated, time: .omitted)) · Target \(report.plan.horizonDate.formatted(date: .abbreviated, time: .omitted))")
                .captionStyle()

            HStack(spacing: Spacing.sm) {
                metric("Focus time", value: duration(report.totalFocusSeconds))
                metric("Current progress", value: "\(percent(report.currentProgress))%")
                metric("Change", value: progressChange)
            }

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Progress toward target").font(.system(size: 15, weight: .semibold))
                HStack {
                    if let baseline = report.progressAtStart {
                        Text("\(percent(baseline))% two weeks ago → \(percent(report.currentProgress))% now")
                    } else {
                        Text("\(percent(report.currentProgress))% now")
                    }
                    Spacer()
                    Text(daysRemaining)
                }
                .captionStyle()
                ProgressView(value: min(max(report.currentProgress, 0), 1))
                    .tint(.primaryGreen)
            }

            Text("Days with recorded focus")
                .font(.system(size: 15, weight: .semibold))
            if report.focusDays.isEmpty {
                Text("No focus time was recorded in these two weeks.")
                    .foregroundColor(.textSecondary)
            } else {
                ScrollView {
                    VStack(spacing: Spacing.sm) {
                        ForEach(report.focusDays, id: \.date) { day in
                            HStack(spacing: Spacing.sm) {
                                Text(day.date.formatted(date: .abbreviated, time: .omitted))
                                    .frame(width: 80, alignment: .leading)
                                    .foregroundColor(.textSecondary)
                                ProgressView(value: day.seconds, total: maxFocusSeconds)
                                    .tint(.primaryBlue)
                                    .accessibilityLabel("\(day.date.formatted(date: .abbreviated, time: .omitted)): \(duration(day.seconds))")
                                Text(duration(day.seconds))
                                    .frame(width: 78, alignment: .trailing)
                                    .monospacedDigit()
                            }
                            .font(.system(size: 13))
                        }
                    }
                }
                .frame(maxHeight: 155)
            }

            Text(report.progressAtStart == nil
                 ? "Focus time uses recorded sessions. No earlier progress record is available to calculate the change."
                 : "Focus time uses recorded sessions; untracked work is not included.")
                .captionStyle()

            HStack {
                Button("Close", action: onClose).buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Plan Next Week", action: onPlan)
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            }
        }
        .padding(Spacing.xl)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
        .listTheme(report.plan.taskTypeListIdentifier)
    }

    private func metric(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(label).captionStyle()
            Text(value).font(.system(size: 18, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.sm)
        .listThemeSurface(.inner, radius: 10)
    }

    private var maxFocusSeconds: TimeInterval {
        max(report.focusDays.map(\.seconds).max() ?? 0, 1)
    }

    private var progressChange: String {
        guard let baseline = report.progressAtStart else { return "—" }
        let points = percent(report.currentProgress) - percent(baseline)
        return "\(points >= 0 ? "+" : "")\(points) pts"
    }

    private var daysRemaining: String {
        let days = Calendar.autoupdatingCurrent.dateComponents(
            [.day],
            from: Calendar.autoupdatingCurrent.startOfDay(for: report.windowEnd),
            to: Calendar.autoupdatingCurrent.startOfDay(for: report.plan.horizonDate)
        ).day ?? 0
        if days < 0 { return "\(-days) days overdue" }
        return days == 0 ? "Target date today" : "\(days) days left"
    }

    private func percent(_ value: Double) -> Int {
        Int((min(max(value, 0), 1) * 100).rounded())
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes == 0 { return "0 min" }
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        return remainder == 0 ? "\(hours) hr" : "\(hours) hr \(remainder) min"
    }
}
