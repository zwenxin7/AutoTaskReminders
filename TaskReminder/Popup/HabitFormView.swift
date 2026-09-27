import SwiftUI

struct HabitFormView: View {
    let habit: HabitItem?
    let onSave: (HabitItem) -> Void
    let onCancel: () -> Void
    var embedded = false
    
    @State private var name: String = ""
    @State private var category: HabitCategory = .other
    @State private var frequency: HabitFrequency = .daily
    @State private var startTime: Date = Calendar.current.date(from: DateComponents(hour: 20, minute: 0)) ?? Date()
    @State private var endTime: Date = Calendar.current.date(from: DateComponents(hour: 21, minute: 0)) ?? Date()
    @State private var durationMinutes: Int = 30
    @State private var selectedDays: Set<Int> = [2, 3, 4, 5, 6]
    @State private var weeklyCount: Int = 3
    @State private var frequencyType: String = "daily"
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    var body: some View {
        VStack(spacing: Spacing.md) {
            Text(habit == nil ? "New Habit" : "Edit Habit").titleStyle()
            
            TextField("Habit name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(TextInputIdentifier.habitName.rawValue)
                .focused($isNameFocused)
                .onSubmit(saveHabit)
            
            Picker("Category:", selection: $category) {
                ForEach(HabitCategory.allCases, id: \.self) { cat in
                    Label(cat.displayName, systemImage: cat.sfSymbolName).tag(cat)
                }
            }
            
            Picker("Frequency:", selection: $frequencyType) {
                Text("Daily").tag("daily")
                Text("Weekdays").tag("weekdays")
                Text("Weekends").tag("weekends")
                Text("Custom days").tag("custom")
                Text("Weekly count").tag("weeklyCount")
            }
            .onChange(of: frequencyType) { _ in updateFrequency() }
            
            if frequencyType == "custom" {
                HStack {
                    ForEach(1..<8) { day in
                        Text(["Sun","Mon","Tue","Wed","Thu","Fri","Sat"][day-1])
                            .font(.caption)
                            .padding(4)
                            .background(selectedDays.contains(day) ? Color.primaryBlue : Color.clear)
                            .cornerRadius(4)
                            .onTapGesture {
                                if selectedDays.contains(day) { selectedDays.remove(day) }
                                else { selectedDays.insert(day) }
                            }
                    }
                }
            }
            
            if frequencyType == "weeklyCount" {
                HStack {
                    Text("Times per week")
                    Spacer()
                    CompactHoverWheelPicker(
                        selection: $weeklyCount,
                        options: (1...7).map {
                            HoverWheelOption(value: $0, title: "\($0)")
                        },
                        compactWidth: 64,
                        panelWidth: 92,
                        accessibilityLabel: "Times per week"
                    )
                }
            }

            HStack {
                Text("Start time:")
                Spacer()
                CompactHoverTimeWheel(
                    minutesSinceMidnight: dateMinutesBinding($startTime),
                    accessibilityLabel: "Habit start time"
                )
            }
            HStack {
                Text("End time:")
                Spacer()
                CompactHoverTimeWheel(
                    minutesSinceMidnight: dateMinutesBinding($endTime),
                    accessibilityLabel: "Habit end time"
                )
            }
            HStack {
                Text("Duration:")
                Spacer()
                CompactHoverWheelPicker(
                    selection: $durationMinutes,
                    options: stride(from: 5, through: 480, by: 5).map {
                        HoverWheelOption(
                            value: $0,
                            title: HoverWheelRules.durationTitle(minutes: $0)
                        )
                    },
                    compactWidth: 108,
                    accessibilityLabel: "Habit duration"
                )
            }
            
            HStack(spacing: Spacing.lg) {
                Button("Cancel", action: onCancel)
                    .buttonStyle(SecondaryButtonStyle())
                Button("Save", action: saveHabit)
                .buttonStyle(PrimaryButtonStyle(color: .primaryGreen))
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding()
        .frame(width: embedded ? nil : 420)
        .frame(maxWidth: embedded ? .infinity : nil)
        .solidPanelStyle(cornerRadius: 16, borderWidth: 1.5)
        .background(
            WindowFocusActivator { window in
                WindowPresenter.bringToFront(window, level: window.level, makeMain: window.canBecomeMain)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    isNameFocused = true
                }
            }
        )
        .onAppear {
            if let habit = habit {
                name = habit.name
                category = habit.category
                frequency = habit.frequency
                startTime = minutesToDate(habit.preferredTimeStartMinutes)
                endTime = minutesToDate(habit.preferredTimeEndMinutes)
                durationMinutes = habit.durationMinutes
                switch habit.frequency {
                case .daily: frequencyType = "daily"
                case .weekdays: frequencyType = "weekdays"
                case .weekends: frequencyType = "weekends"
                case .custom(let days): frequencyType = "custom"; selectedDays = days
                case .weeklyCount(let n): frequencyType = "weeklyCount"; weeklyCount = n
                }
            }
        }
    }

    private func dateMinutesBinding(_ date: Binding<Date>) -> Binding<Int> {
        Binding(
            get: { dateToMinutes(date.wrappedValue) },
            set: { date.wrappedValue = minutesToDate($0) }
        )
    }

    private func saveHabit() {
        guard !trimmedName.isEmpty else { return }
        updateFrequency()
        let item = HabitItem(
            id: habit?.id ?? UUID(),
            name: trimmedName,
            category: category,
            frequency: frequency,
            preferredTimeStartMinutes: dateToMinutes(startTime),
            preferredTimeEndMinutes: dateToMinutes(endTime),
            durationMinutes: durationMinutes,
            currentStreak: habit?.currentStreak ?? 0,
            longestStreak: habit?.longestStreak ?? 0,
            totalCompletions: habit?.totalCompletions ?? 0,
            lastCompletedDate: habit?.lastCompletedDate,
            completions: habit?.completions ?? [],
            createdAt: habit?.createdAt ?? Date()
        )
        onSave(item)
    }
    
    func updateFrequency() {
        switch frequencyType {
        case "daily": frequency = .daily
        case "weekdays": frequency = .weekdays
        case "weekends": frequency = .weekends
        case "custom": frequency = .custom(days: selectedDays)
        case "weeklyCount": frequency = .weeklyCount(weeklyCount)
        default: frequency = .daily
        }
    }
    
    func minutesToDate(_ minutes: Int) -> Date {
        Calendar.current.date(from: DateComponents(hour: minutes/60, minute: minutes%60)) ?? Date()
    }
    
    func dateToMinutes(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}
