import SwiftUI

struct DashboardSettingsView: View {
    @ObservedObject private var settings = SettingsManager.shared.settings
    @State private var confirmClearHistory = false

    private let weekdays = [
        (1, "Sunday"), (2, "Monday"), (3, "Tuesday"), (4, "Wednesday"),
        (5, "Thursday"), (6, "Friday"), (7, "Saturday")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            settingsSection("Behavior Reports", icon: "chart.xyaxis.line") {
                Toggle("Track behavior locally", isOn: $settings.behaviorTrackingEnabled)
                Toggle("Ask before showing a weekly report", isOn: $settings.weeklyReportEnabled)
                    .disabled(!settings.behaviorTrackingEnabled)
                HStack {
                    Picker("Report day", selection: $settings.weeklyReportWeekday) {
                        ForEach(weekdays, id: \.0) { value in
                            Text(value.1).tag(value.0)
                        }
                    }
                    DatePicker(
                        "Time",
                        selection: weeklyTimeBinding,
                        displayedComponents: .hourAndMinute
                    )
                }
                .disabled(!settings.weeklyReportEnabled || !settings.behaviorTrackingEnabled)
                Button(action: { confirmClearHistory = true }) {
                    Label("Clear Behavior History", systemImage: "trash")
                }
                .buttonStyle(DangerButtonStyle())
                .alert("Clear behavior history?", isPresented: $confirmClearHistory) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear", role: .destructive) {
                        BehaviorAnalyticsStore.shared.clearHistory()
                        AchievementStore.shared.refreshMetrics()
                    }
                } message: {
                    Text("Snooze, progress, completion, and focus history will be permanently removed from this Mac.")
                }
            }

            settingsSection("General", icon: "gearshape") {
                GeneralSettingsView(embedded: true)
            }

            settingsSection("Schedule", icon: "clock") {
                ScheduleSettingsView(embedded: true)
            }

            settingsSection("Habits", icon: "leaf") {
                HabitSettingsView(embedded: true)
            }

            settingsSection("Appearance", icon: "paintpalette") {
                AppearanceSettingsView(embedded: true)
            }

            settingsSection("About", icon: "info.circle") {
                HStack(spacing: Spacing.md) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 28))
                        .foregroundColor(.primaryOrange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TaskReminder 1.0.0")
                            .font(.system(size: 14, weight: .semibold))
                        Text("SwiftUI · EventKit · Core Data · Swift Charts")
                            .captionStyle()
                    }
                }
            }
        }
        .onChange(of: settings.behaviorTrackingEnabled) { _ in WeeklyReportScheduler.shared.settingsDidChange() }
        .onChange(of: settings.weeklyReportEnabled) { _ in WeeklyReportScheduler.shared.settingsDidChange() }
        .onChange(of: settings.weeklyReportWeekday) { _ in WeeklyReportScheduler.shared.settingsDidChange() }
        .onChange(of: settings.weeklyReportTimeMinutes) { _ in WeeklyReportScheduler.shared.settingsDidChange() }
    }

    private func settingsSection<Content: View>(
        _ title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Label(title, systemImage: icon)
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.textPrimary)
            content()
        }
    }

    private var weeklyTimeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    from: DateComponents(
                        hour: settings.weeklyReportTimeMinutes / 60,
                        minute: settings.weeklyReportTimeMinutes % 60
                    )
                ) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                settings.weeklyReportTimeMinutes = (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
            }
        )
    }
}
