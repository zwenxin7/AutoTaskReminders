import SwiftUI

struct ScheduleSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    @State private var showAddDND = false
    @State private var newDNDDay: Int? = nil
    @State private var newDNDStart = Date()
    @State private var newDNDEnd = Date().addingTimeInterval(3600)
    
    let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    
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
                Text("Automatic Reminder Hours").subtitleStyle()
                Text("Plan Today reminds you at your chosen time, even outside these hours. Do Not Disturb silences all reminders.").captionStyle()
                
                HStack(spacing: Spacing.lg) {
                    timeRow("From", minutes: Binding(
                        get: { settings.activeTimeStartMinutes ?? 0 },
                        set: { settings.activeTimeStartMinutes = $0 }
                    ))
                    timeRow("To", minutes: Binding(
                        get: { settings.activeTimeEndMinutes ?? 1439 },
                        set: { settings.activeTimeEndMinutes = $0 }
                    ))
                }
                
                Divider()
                
                Text("Do Not Disturb").subtitleStyle()
                
                ForEach(settings.dndSlots) { slot in
                    HStack {
                        Text(dayName(slot.dayOfWeek))
                        Text(timeString(slot.startMinutes) + " - " + timeString(slot.endMinutes))
                        Spacer()
                        Button(action: {
                            settings.dndSlots.removeAll { $0.id == slot.id }
                        }) {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                }
                
                Button("+ Add DND Slot") {
                    showAddDND.toggle()
                }
                .buttonStyle(SecondaryButtonStyle())

                if showAddDND {
                    VStack(spacing: Spacing.lg) {
                        Text("Add DND Slot").subtitleStyle()
                        
                        Picker("Day:", selection: $newDNDDay) {
                            Text("Every day").tag(nil as Int?)
                            ForEach(1..<8) { day in
                                Text(weekdays[day - 1]).tag(day)
                            }
                        }
                        
                        timeRow("Start:", minutes: dateMinutesBinding($newDNDStart))
                        timeRow("End:", minutes: dateMinutesBinding($newDNDEnd))
                        
                        HStack {
                            Button("Cancel") { showAddDND = false }
                            Button("Add") {
                                let slot = DNDSlot(
                                    dayOfWeek: newDNDDay,
                                    startMinutes: dateToMinutes(newDNDStart),
                                    endMinutes: dateToMinutes(newDNDEnd)
                                )
                                settings.dndSlots.append(slot)
                                showAddDND = false
                            }
                            .buttonStyle(PrimaryButtonStyle())
                        }
                    }
                    .padding(Spacing.md)
                    .background(Color.appBackground)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.borderColor))
                }
                
                Divider()
                
                Toggle("Weekend mode (less frequent reminders)", isOn: $settings.weekendMode)
                Toggle("Auto-detect holidays from Calendar", isOn: $settings.detectHolidays)
        }
    }
    
    func minutesToDate(_ minutes: Int) -> Date {
        let hour = minutes / 60
        let min = minutes % 60
        let components = DateComponents(hour: hour, minute: min)
        return Calendar.current.date(from: components) ?? Date()
    }

    private func dateMinutesBinding(_ date: Binding<Date>) -> Binding<Int> {
        Binding(
            get: { dateToMinutes(date.wrappedValue) },
            set: { date.wrappedValue = minutesToDate($0) }
        )
    }

    private func timeRow(_ title: String, minutes: Binding<Int>) -> some View {
        HStack {
            Text(title)
            CompactHoverTimeWheel(
                minutesSinceMidnight: minutes,
                accessibilityLabel: title.replacingOccurrences(of: ":", with: "")
            )
        }
    }
    
    func dateToMinutes(_ date: Date) -> Int {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }
    
    func dayName(_ day: Int?) -> String {
        guard let day = day, day >= 1, day <= 7 else { return "Every day" }
        return weekdays[day - 1]
    }
    
    func timeString(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        return String(format: "%02d:%02d", h, m)
    }
}
