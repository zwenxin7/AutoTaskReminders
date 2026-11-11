import SwiftUI

struct GeneralSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    @State private var showsFilters = false

    var body: some View {
        Group {
            if embedded { content }
            else { ScrollView { content.padding() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !embedded { Text("Task reminders").subtitleStyle() }
            SettingsRow("Before deadline") {
                CompactHoverWheelPicker(selection: $settings.daysBeforeDeadline,
                    options: (0...30).map { HoverWheelOption(value: $0, title: "\($0)") },
                    compactWidth: 48, accessibilityLabel: "Days before deadline")
                    .accessibilityIdentifier(TextInputIdentifier.reminderDaysBeforeDeadline.rawValue)
                Text("days").font(.system(size: 12)).foregroundColor(.textSecondary)
            }
            SettingsRow("Reminder interval") {
                CompactHoverWheelPicker(selection: $settings.reminderIntervalMinutes,
                    options: [15, 30, 60, 120, 240].map {
                        HoverWheelOption(value: $0, title: $0 < 60 ? "\($0) min" : "\($0 / 60) h")
                    }, compactWidth: 78, accessibilityLabel: "Reminder interval")
            }
            SettingsRow("Default snooze") {
                CompactHoverWheelPicker(selection: $settings.snoozeDelayMinutes,
                    options: [15, 30, 60, 120].map {
                        HoverWheelOption(value: $0, title: $0 < 60 ? "\($0) min" : "\($0 / 60) h")
                    }, compactWidth: 78, accessibilityLabel: "Snooze delay")
            }
            DisclosureGroup(isExpanded: $showsFilters) {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow("Minimum priority") {
                        Picker("Minimum priority", selection: $settings.minPriority) {
                            ForEach(TaskPriority.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                    }
                    Toggle("Only remind Must Do tasks", isOn: $settings.onlyMustDo)
                        .accessibilityIdentifier("settings-only-must-do")
                }.padding(.top, 8)
            } label: {
                Text(settings.minPriority != .low || settings.onlyMustDo ? "Task filters · Active" : "Task filters")
            }
            .font(.system(size: 12))
            .help("Filter automatic reminders by priority and task category. All Apple Reminders lists are included.")
            .padding(.top, 6)
        }
    }
}
