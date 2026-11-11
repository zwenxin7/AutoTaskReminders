import SwiftUI

struct ScheduleSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    @State private var showAddDND = false
    @State private var showsDND = false
    @State private var showsCalendarRules = false
    @State private var newDNDDay: Int? = nil
    @State private var newDNDStart = Date()
    @State private var newDNDEnd = Date().addingTimeInterval(3600)
    let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    var body: some View {
        Group {
            if embedded { content }
            else { ScrollView { content.padding() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !embedded { Text("Reminder hours").subtitleStyle() }
            SettingsRow("Automatic reminders") {
                CompactHoverTimeWheel(minutesSinceMidnight: Binding(
                    get: { settings.activeTimeStartMinutes ?? 0 },
                    set: { settings.activeTimeStartMinutes = $0 }
                ), compactWidth: 78, accessibilityLabel: "Automatic reminders start")
                Text("–").foregroundColor(.textSecondary)
                CompactHoverTimeWheel(minutesSinceMidnight: Binding(
                    get: { settings.activeTimeEndMinutes ?? 1439 },
                    set: { settings.activeTimeEndMinutes = $0 }
                ), compactWidth: 78, accessibilityLabel: "Automatic reminders end")
            }
            .help("Plan Today still reminds you at the chosen time outside these hours. Do Not Disturb silences all reminders.")

            DisclosureGroup(isExpanded: $showsDND) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(settings.dndSlots) { slot in
                        HStack(spacing: 8) {
                            Text(dayName(slot.dayOfWeek))
                            Text(timeString(slot.startMinutes) + " – " + timeString(slot.endMinutes))
                                .monospacedDigit().foregroundColor(.textSecondary)
                            Button { settings.dndSlots.removeAll { $0.id == slot.id } } label: {
                                Image(systemName: "minus.circle").foregroundColor(.textSecondary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .help("Remove quiet time")
                            .accessibilityLabel("Remove quiet time for \(dayName(slot.dayOfWeek))")
                            .accessibilityIdentifier("settings-dnd-remove-\(slot.id.uuidString)")
                        }
                    }
                    Button("Add quiet time") { showAddDND.toggle() }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("settings-dnd-add")
                    if showAddDND { quietTimeEditor }
                }.padding(.top, 8)
            } label: {
                Text(settings.dndSlots.isEmpty ? "Do Not Disturb" : "Do Not Disturb · \(settings.dndSlots.count) time ranges")
            }

            DisclosureGroup("Weekend & holidays", isExpanded: $showsCalendarRules) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Fewer task reminders on weekends", isOn: $settings.weekendMode)
                    Toggle("Detect holidays from Calendar", isOn: $settings.detectHolidays)
                }.padding(.top, 8)
            }
        }
        .font(.system(size: 12))
    }

    private var quietTimeEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsRow("Day") {
                Picker("Day", selection: $newDNDDay) {
                    Text("Every day").tag(nil as Int?)
                    ForEach(1..<8) { day in Text(weekdays[day - 1]).tag(day) }
                }.labelsHidden().frame(width: 150)
            }
            timeRow("Start", minutes: dateMinutesBinding($newDNDStart))
            timeRow("End", minutes: dateMinutesBinding($newDNDEnd))
            HStack(spacing: 8) {
                Button("Cancel") { showAddDND = false }
                Button("Add") {
                    settings.dndSlots.append(DNDSlot(dayOfWeek: newDNDDay,
                        startMinutes: dateToMinutes(newDNDStart), endMinutes: dateToMinutes(newDNDEnd)))
                    showAddDND = false
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("settings-dnd-save")
            }
        }
        .padding(10)
        .background(WorkspaceSurface(kind: .inset))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }

    func minutesToDate(_ minutes: Int) -> Date {
        Calendar.current.date(from: DateComponents(hour: minutes / 60, minute: minutes % 60)) ?? Date()
    }

    private func dateMinutesBinding(_ date: Binding<Date>) -> Binding<Int> {
        Binding(get: { dateToMinutes(date.wrappedValue) }, set: { date.wrappedValue = minutesToDate($0) })
    }

    private func timeRow(_ title: String, minutes: Binding<Int>) -> some View {
        SettingsRow(title) {
            CompactHoverTimeWheel(minutesSinceMidnight: minutes, compactWidth: 78, accessibilityLabel: title)
        }
    }

    func dateToMinutes(_ date: Date) -> Int {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    func dayName(_ day: Int?) -> String {
        guard let day, day >= 1, day <= 7 else { return "Every day" }
        return weekdays[day - 1]
    }

    func timeString(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}
