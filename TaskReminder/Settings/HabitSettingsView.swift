import SwiftUI
import CoreData

struct HabitSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    @State private var habits: [HabitItem] = []
    @State private var showAddHabit = false
    @State private var editingHabit: HabitItem? = nil
    @State private var saveError: String?
    
    var body: some View {
        Group {
            if embedded {
                content
            } else {
                ScrollView { content.padding() }
            }
        }
        .onAppear { loadHabits() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
                if !embedded { Text("My habits").subtitleStyle() }
                
                if habits.isEmpty {
                    Text("No habits yet").font(.system(size: 12)).foregroundColor(.textSecondary)
                }
                
                ForEach(habits) { habit in
                    HStack {
                        Image(systemName: habit.category.sfSymbolName)
                            .foregroundColor(Color.habitColor(for: habit.category))
                        VStack(alignment: .leading) {
                            Text(habit.name).font(.system(size: 14, weight: .medium))
                            Text("\(habit.frequency.displayName) · \(timeString(habit.preferredTimeStartMinutes))-\(timeString(habit.preferredTimeEndMinutes))")
                                .captionStyle()
                        }
                        Spacer()
                        Text("\(habit.currentStreak)d").font(.system(size: 14, weight: .bold))
                            .foregroundColor(.primaryOrange)
                        
                        Button(action: {
                            editingHabit = habit
                            showAddHabit = true
                        }) {
                            Image(systemName: "pencil").font(.caption)
                        }
                        .buttonStyle(.plain)
                        .disabled(showAddHabit)
                        .help(showAddHabit ? "Save or cancel the open habit first" : "Edit habit")
                        .accessibilityLabel("Edit \(habit.name)")
                        .accessibilityIdentifier("settings-habit-edit-\(habit.id.uuidString)")
                        
                        Button(action: { deleteHabit(habit) }) {
                            Image(systemName: "trash").font(.caption)
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                        .disabled(showAddHabit && editingHabit?.id == habit.id)
                        .accessibilityLabel("Delete \(habit.name)")
                    }
                    .padding(.vertical, 4)
                }
                
                // The form keeps its own draft, so it must close before another habit opens.
                if !showAddHabit {
                    Button("+ Add New Habit") {
                        editingHabit = nil
                        showAddHabit = true
                    }
                    .buttonStyle(PrimaryButtonStyle(color: .primaryGreen))
                    .accessibilityIdentifier("settings-habit-add")
                } else {
                    HabitFormView(habit: editingHabit, onSave: { habit in
                        guard HabitScheduler.shared.saveDetails(of: habit, isNew: editingHabit == nil) else {
                            saveError = "The habit couldn't be saved. It may have been deleted."
                            return
                        }
                        closeForm()
                        loadHabits()
                    }, onCancel: closeForm, embedded: embedded)
                    if let saveError {
                        Text(saveError).captionStyle().foregroundColor(.primaryRed)
                    }
                }
                
                Divider()
                
                Text("Habit reminders").font(.system(size: 12, weight: .medium))
                Toggle("Remind habits on weekends", isOn: $settings.remindHabitsOnWeekends)
                Toggle("Suggest habits when no urgent tasks", isOn: $settings.remindHabitsWhenFree)

                SettingsRow("Reminder interval") {
                    CompactHoverWheelPicker(
                        selection: $settings.habitReminderIntervalMinutes,
                        options: [
                            HoverWheelOption(value: 120, title: "2 h"),
                            HoverWheelOption(value: 240, title: "4 h"),
                            HoverWheelOption(value: 360, title: "6 h")
                        ],
                        compactWidth: 78,
                        accessibilityLabel: "Habit reminder interval"
                    )
                }
        }
    }
    
    private func closeForm() {
        showAddHabit = false
        editingHabit = nil
        saveError = nil
    }

    func timeString(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
    
    func loadHabits() {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")
        request.predicate = NSPredicate(format: "isArchived == NO")
        if let results = try? context.fetch(request) {
            habits = results.compactMap { habitEntityToItem($0) }
        }
    }
    
    func deleteHabit(_ item: HabitItem) {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")
        request.predicate = NSPredicate(format: "id == %@", item.id as CVarArg)
        if let results = try? context.fetch(request) {
            for obj in results { context.delete(obj) }
            guard CoreDataStack.shared.saveContextReportingFailure() else { return }
        }
        loadHabits()
    }
    
    func habitEntityToItem(_ entity: NSManagedObject) -> HabitItem? {
        guard let id = entity.value(forKey: "id") as? UUID,
              let name = entity.value(forKey: "name") as? String,
              let categoryRaw = entity.value(forKey: "categoryRaw") as? String,
              let category = HabitCategory(rawValue: categoryRaw) else { return nil }
        
        var frequency: HabitFrequency = .daily
        if let freqData = entity.value(forKey: "frequencyData") as? Data,
           let decoded = try? JSONDecoder().decode(HabitFrequency.self, from: freqData) {
            frequency = decoded
        }
        
        return HabitItem(
            id: id, name: name, category: category, frequency: frequency,
            preferredTimeStartMinutes: entity.value(forKey: "preferredTimeStartMinutes") as? Int ?? 1200,
            preferredTimeEndMinutes: entity.value(forKey: "preferredTimeEndMinutes") as? Int ?? 1260,
            durationMinutes: entity.value(forKey: "durationMinutes") as? Int ?? 30,
            currentStreak: entity.value(forKey: "currentStreak") as? Int ?? 0,
            longestStreak: entity.value(forKey: "longestStreak") as? Int ?? 0,
            totalCompletions: entity.value(forKey: "totalCompletions") as? Int ?? 0,
            lastCompletedDate: entity.value(forKey: "lastCompletedDate") as? Date,
            completions: (try? JSONDecoder().decode([Date].self, from: (entity.value(forKey: "completions") as? Data) ?? Data())) ?? [],
            isArchived: entity.value(forKey: "isArchived") as? Bool ?? false,
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date()
        )
    }
}
