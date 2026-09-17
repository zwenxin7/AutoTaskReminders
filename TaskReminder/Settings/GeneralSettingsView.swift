import SwiftUI

struct GeneralSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    
    var body: some View {
        Group {
            if embedded {
                content
            } else {
                ScrollView { content.padding() }
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
                Text("Task Reminders").subtitleStyle()
                
                HStack {
                    Text("Remind me")
                    TextField("", value: $settings.daysBeforeDeadline, format: .number)
                        .accessibilityIdentifier(TextInputIdentifier.reminderDaysBeforeDeadline.rawValue)
                        .frame(width: 50)
                    Text("days before deadline")
                }
                
                Picker("Reminder interval:", selection: $settings.reminderIntervalMinutes) {
                    Text("Every 15 min").tag(15)
                    Text("Every 30 min").tag(30)
                    Text("Every 1 hour").tag(60)
                    Text("Every 2 hours").tag(120)
                    Text("Every 4 hours").tag(240)
                }
                .pickerStyle(.menu)
                
                Picker("Snooze delay:", selection: $settings.snoozeDelayMinutes) {
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                }
                .pickerStyle(.menu)
                
                Picker("Minimum priority:", selection: $settings.minPriority) {
                    ForEach(TaskPriority.allCases, id: \.self) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                
                Toggle("Only remind \"Must Do\" tasks", isOn: $settings.onlyMustDo)
                
                Text("All Apple Reminders lists are always included.")
                    .captionStyle()
        }
    }
}
