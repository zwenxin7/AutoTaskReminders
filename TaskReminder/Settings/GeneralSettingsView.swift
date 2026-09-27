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
                    CompactHoverWheelPicker(
                        selection: $settings.daysBeforeDeadline,
                        options: (0...30).map {
                            HoverWheelOption(value: $0, title: "\($0)")
                        },
                        compactWidth: 64,
                        panelWidth: 92,
                        accessibilityLabel: "Days before deadline"
                    )
                        .accessibilityIdentifier(TextInputIdentifier.reminderDaysBeforeDeadline.rawValue)
                    Text("days before deadline")
                }
                
                HStack {
                    Text("Reminder interval:")
                    Spacer()
                    CompactHoverWheelPicker(
                        selection: $settings.reminderIntervalMinutes,
                        options: [
                            HoverWheelOption(value: 15, title: "Every 15 min"),
                            HoverWheelOption(value: 30, title: "Every 30 min"),
                            HoverWheelOption(value: 60, title: "Every 1 hour"),
                            HoverWheelOption(value: 120, title: "Every 2 hours"),
                            HoverWheelOption(value: 240, title: "Every 4 hours")
                        ],
                        compactWidth: 132,
                        panelWidth: 156,
                        accessibilityLabel: "Reminder interval"
                    )
                }
                
                HStack {
                    Text("Snooze delay:")
                    Spacer()
                    CompactHoverWheelPicker(
                        selection: $settings.snoozeDelayMinutes,
                        options: [
                            HoverWheelOption(value: 15, title: "15 minutes"),
                            HoverWheelOption(value: 30, title: "30 minutes"),
                            HoverWheelOption(value: 60, title: "1 hour"),
                            HoverWheelOption(value: 120, title: "2 hours")
                        ],
                        compactWidth: 118,
                        panelWidth: 142,
                        accessibilityLabel: "Snooze delay"
                    )
                }
                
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
