import SwiftUI

struct WeeklyReportPromptView: View {
    let period: BehaviorReportPeriod
    let canLater: Bool
    let onView: () -> Void
    let onLater: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(spacing: Spacing.xl) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 42, weight: .semibold))
                .foregroundColor(.primaryBlue)

            VStack(spacing: Spacing.sm) {
                Text("Your Weekly Report Is Ready")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(.textPrimary)
                Text(periodLabel)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.textSecondary)
                Text("Review your progress, focus efficiency, and snooze patterns.")
                    .bodyStyle()
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: Spacing.md) {
                Button("Skip This Week", action: onSkip)
                    .buttonStyle(GhostButtonStyle())
                if canLater {
                    Button("Later", action: onLater)
                        .buttonStyle(SecondaryButtonStyle())
                }
                Button("View Report", action: onView)
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            }
        }
        .padding(Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
    }

    private var periodLabel: String {
        let endDisplay = Calendar.current.date(byAdding: .day, value: -1, to: period.end) ?? period.end
        return "\(period.start.formatted(date: .abbreviated, time: .omitted)) – \(endDisplay.formatted(date: .abbreviated, time: .omitted))"
    }
}
