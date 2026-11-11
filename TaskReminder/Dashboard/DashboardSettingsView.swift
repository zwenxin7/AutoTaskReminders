import SwiftUI

struct DashboardSettingsView: View {
    @ObservedObject private var settings = SettingsManager.shared.settings
    @State private var confirmClearHistory = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.xl) {
            settingsSection("Completion and Achievements", icon: "trophy") {
                Toggle("Track completion history locally", isOn: $settings.behaviorTrackingEnabled)
                Button(action: { confirmClearHistory = true }) {
                    Label("Clear Completion History", systemImage: "trash")
                }
                .buttonStyle(DangerButtonStyle())
                .alert("Clear completion history?", isPresented: $confirmClearHistory) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear", role: .destructive) {
                        BehaviorAnalyticsStore.shared.clearHistory()
                        AchievementStore.shared.refreshMetrics()
                    }
                } message: {
                    Text("Completion and focus history will be permanently removed from this Mac.")
                }
            }
            .dashboardEntrance(order: 0, pop: false)

            settingsSection("General", icon: "gearshape") {
                GeneralSettingsView(embedded: true)
            }
            .dashboardEntrance(order: 1, pop: false)

            settingsSection("Schedule", icon: "clock") {
                ScheduleSettingsView(embedded: true)
            }
            .dashboardEntrance(order: 2, pop: false)

            settingsSection("Habits", icon: "leaf") {
                HabitSettingsView(embedded: true)
            }
            .dashboardEntrance(order: 3, pop: false)

            settingsSection("Appearance", icon: "paintpalette") {
                AppearanceSettingsView(embedded: true)
            }
            .dashboardEntrance(order: 4, pop: false)

            settingsSection("About", icon: "info.circle") {
                HStack(spacing: Spacing.md) {
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 28))
                        .foregroundColor(.primaryOrange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TaskReminder 1.0.0")
                            .font(.system(size: 14, weight: .semibold))
                        Text("SwiftUI · EventKit · Core Data")
                            .captionStyle()
                    }
                }
            }
            .dashboardEntrance(order: 5, pop: false)
        }
    }

    private func settingsSection<Content: View>(
        _ title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.textPrimary)
            content()
        }
    }

}
