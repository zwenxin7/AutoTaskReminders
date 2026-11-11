import SwiftUI

struct DashboardSettingsView: View {
    @ObservedObject private var settings = SettingsManager.shared.settings
    @State private var showsFeedback = false
    @State private var showsHabits = false
    @State private var showsHistory = false
    @State private var confirmClearHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup("Task reminders", icon: "bell") {
                GeneralSettingsView(embedded: true)
            }
            SettingsGroup("Reminder hours", icon: "clock") {
                ScheduleSettingsView(embedded: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                DisclosureGroup("Sound & feedback", isExpanded: $showsFeedback) {
                    AppearanceSettingsView(embedded: true).padding(.top, 10)
                }
                WorkspaceDivider()
                DisclosureGroup("Habits", isExpanded: $showsHabits) {
                    HabitSettingsView(embedded: true).padding(.top, 10)
                }
                WorkspaceDivider()
                DisclosureGroup("History & app info", isExpanded: $showsHistory) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Track completion history locally", isOn: $settings.behaviorTrackingEnabled)
                        Button("Clear completion history…") { confirmClearHistory = true }
                            .buttonStyle(.plain).foregroundColor(.primaryRed)
                            .accessibilityIdentifier("settings-clear-history")
                            .alert("Clear completion history?", isPresented: $confirmClearHistory) {
                                Button("Cancel", role: .cancel) {}
                                Button("Clear", role: .destructive) {
                                    BehaviorAnalyticsStore.shared.clearHistory()
                                    AchievementStore.shared.refreshMetrics()
                                }
                            } message: {
                                Text("Completion and focus history will be permanently removed from this Mac.")
                            }
                        Text("TaskReminder 1.0.0").font(.system(size: 11)).foregroundColor(.textSecondary)
                    }.padding(.top, 10)
                }
            }
            .font(.system(size: 12))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WorkspaceSurface())
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        }
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
