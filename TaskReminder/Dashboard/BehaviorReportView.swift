import SwiftUI
import Charts

struct BehaviorReportView: View {
    @ObservedObject private var store = BehaviorAnalyticsStore.shared
    @State private var report = BehaviorAnalyticsStore.shared.reportForLastSevenCompleteDays()

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Behavior Report")
                        .font(.system(size: 18, weight: .bold))
                    Text(periodLabel).captionStyle()
                }
                Spacer()
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Analyze the last seven complete days")
            }

            if !report.hasActivity {
                VStack(spacing: Spacing.sm) {
                    Image(systemName: "chart.bar.doc.horizontal")
                        .font(.system(size: 32))
                        .foregroundColor(.textSecondary)
                    Text("No tracked activity yet").subtitleStyle()
                    Text("Snoozes, progress, focus time, and Small To-Dos will appear here.")
                        .captionStyle()
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.xl)
            } else {
                chartSection("Snooze by Difficulty", subtitle: "How often reminders were deferred") {
                    Chart(report.snoozes) { point in
                        BarMark(
                            x: .value("Difficulty", point.difficulty),
                            y: .value("Snoozes", point.count)
                        )
                        .foregroundStyle(Color.primaryOrange)
                    }
                    .chartXScale(domain: 1...10)
                    .frame(height: 150)
                }

                chartSection("Focus Efficiency", subtitle: "Projected active minutes to reach 100%") {
                    if report.efficiency.isEmpty {
                        missingTimedData
                    } else {
                        Chart(report.efficiency) { point in
                            RectangleMark(
                                x: .value("Difficulty", point.difficulty),
                                y: .value("Priority", point.priority.displayName)
                            )
                            .foregroundStyle(by: .value("Projected minutes", point.projectedCompletionMinutes))
                            .annotation(position: .overlay) {
                                Text(shortMinutes(point.projectedCompletionMinutes))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                        }
                        .chartXScale(domain: 1...10)
                        .frame(height: 160)

                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(report.efficiency) { point in
                                HStack(spacing: Spacing.sm) {
                                    Text("D\(point.difficulty) · \(point.priority.displayName)")
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(width: 92, alignment: .leading)
                                    Text("\(shortMinutes(point.minutesPerTenPercent)) / 10%")
                                        .frame(width: 74, alignment: .leading)
                                    Text(estimateLabel(point))
                                        .foregroundColor(estimateColor(point))
                                    Spacer(minLength: 4)
                                    Text("n=\(point.sampleCount)")
                                }
                                .font(.system(size: 10))
                                .foregroundColor(.textSecondary)
                            }
                        }
                    }
                }

                chartSection("Daily Completion", subtitle: "Main-task progress and Small To-Dos") {
                    Text("Main task progress").captionStyle()
                    Chart(report.dailyCompletion) { point in
                        BarMark(
                            x: .value("Day", point.weekdayLabel),
                            y: .value("Progress", point.mainProgressPercent)
                        )
                        .foregroundStyle(Color.primaryBlue)
                    }
                    .chartYAxisLabel("Progress %")
                    .frame(height: 145)

                    Text("Small To-Dos completed").captionStyle()
                    Chart(report.dailyCompletion) { point in
                        BarMark(
                            x: .value("Day", point.weekdayLabel),
                            y: .value("Small To-Dos", point.quickTodoCount)
                        )
                        .foregroundStyle(Color.primaryGreen)
                    }
                    .frame(height: 120)
                }

                chartSection("Average Daily Time Distribution", subtitle: "Average output per day, grouped by hour") {
                    if report.hourlyCompletion.isEmpty {
                        Text("No completion times in this period.").captionStyle()
                    } else {
                        Text("Main task progress").captionStyle()
                        Chart(report.hourlyCompletion) { point in
                            AreaMark(
                                x: .value("Hour", point.hourLabel),
                                y: .value("Average progress", point.averageMainProgressPercent)
                            )
                            .foregroundStyle(Color.primaryBlue.opacity(0.25))
                            LineMark(
                                x: .value("Hour", point.hourLabel),
                                y: .value("Average progress", point.averageMainProgressPercent)
                            )
                            .foregroundStyle(Color.primaryBlue)
                        }
                        .frame(height: 135)

                        Text("Small To-Dos completed").captionStyle()
                        Chart(report.hourlyCompletion) { point in
                            BarMark(
                                x: .value("Hour", point.hourLabel),
                                y: .value("Average Small To-Dos", point.averageQuickTodoCount)
                            )
                            .foregroundStyle(Color.primaryGreen)
                        }
                        .frame(height: 110)
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: store.revision) { _ in refresh() }
    }

    private var missingTimedData: some View {
        VStack(spacing: Spacing.xs) {
            Image(systemName: "timer")
                .font(.system(size: 24))
                .foregroundColor(.textSecondary)
            Text("No timed progress samples yet").captionStyle()
            Text("Start a task and update progress from its mini window to measure focus efficiency.")
                .font(.system(size: 11))
                .foregroundColor(.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.md)
    }

    private func chartSection<Content: View>(
        _ title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(title).subtitleStyle()
            Text(subtitle).captionStyle()
            content()
        }
        .padding(Spacing.md)
        .background(Color.appBackground)
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.borderColor))
    }

    private var periodLabel: String {
        let end = Calendar.current.date(byAdding: .day, value: -1, to: report.period.end) ?? report.period.end
        return "\(report.period.start.formatted(date: .abbreviated, time: .omitted)) – \(end.formatted(date: .abbreviated, time: .omitted))"
    }

    private func refresh() {
        report = store.reportForLastSevenCompleteDays()
    }

    private func shortMinutes(_ minutes: Double) -> String {
        if minutes >= 60 { return String(format: "%.1fh", minutes / 60) }
        return "\(Int(minutes.rounded()))m"
    }

    private func estimateLabel(_ point: EfficiencyPoint) -> String {
        guard let difference = point.estimateDifferencePercent else {
            return "No Time Duration estimate"
        }
        let magnitude = Int(abs(difference).rounded())
        if magnitude < 1 { return "On estimate" }
        return difference < 0 ? "\(magnitude)% faster than estimate" : "\(magnitude)% slower than estimate"
    }

    private func estimateColor(_ point: EfficiencyPoint) -> Color {
        guard let difference = point.estimateDifferencePercent else { return .textSecondary }
        return difference <= 0 ? .primaryGreen : .primaryOrange
    }
}
