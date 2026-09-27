import SwiftUI
import CoreData

struct HabitSettingsView: View {
    var embedded = false
    @ObservedObject var settings = SettingsManager.shared.settings
    @State private var habits: [HabitItem] = []
    @State private var showAddHabit = false
    @State private var editingHabit: HabitItem? = nil
    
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
                Text("My Habits").subtitleStyle()
                
                if habits.isEmpty {
                    VStack(spacing: Spacing.lg) {
                        Image(systemName: "leaf.arrow.circlepath")
                            .font(.system(size: 36))
                            .foregroundColor(.secondary)
                        Text("No Habits Yet")
                            .subtitleStyle()
                        Text("Tap + to create your first habit")
                            .bodyStyle()
                            .foregroundColor(.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Spacing.xxl)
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
                        
                        Button(action: { deleteHabit(habit) }) {
                            Image(systemName: "trash").font(.caption)
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                }
                
                Button("+ Add New Habit") {
                    editingHabit = nil
                    showAddHabit = true
                }
                .buttonStyle(PrimaryButtonStyle(color: .primaryGreen))

                if showAddHabit {
                    HabitFormView(habit: editingHabit, onSave: { habit in
                        saveHabit(habit)
                        showAddHabit = false
                        editingHabit = nil
                    }, onCancel: {
                        showAddHabit = false
                        editingHabit = nil
                    }, embedded: embedded)
                }
                
                Divider()
                
                Text("Habit Settings").subtitleStyle()
                Toggle("Remind habits on weekends", isOn: $settings.remindHabitsOnWeekends)
                Toggle("Suggest habits when no urgent tasks", isOn: $settings.remindHabitsWhenFree)
                HStack {
                    Text("Extra reminders on free days:")
                    Spacer()
                    CompactHoverWheelPicker(
                        selection: $settings.freeDayExtraReminders,
                        options: (1...5).map {
                            HoverWheelOption(value: $0, title: "\($0)")
                        },
                        compactWidth: 64,
                        panelWidth: 92,
                        accessibilityLabel: "Extra reminders on free days"
                    )
                }

                HStack {
                    Text("Habit reminder interval:")
                    Spacer()
                    CompactHoverWheelPicker(
                        selection: $settings.habitReminderIntervalMinutes,
                        options: [
                            HoverWheelOption(value: 120, title: "Every 2 hours"),
                            HoverWheelOption(value: 240, title: "Every 4 hours"),
                            HoverWheelOption(value: 360, title: "Every 6 hours")
                        ],
                        compactWidth: 132,
                        panelWidth: 156,
                        accessibilityLabel: "Habit reminder interval"
                    )
                }
        }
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
    
    func saveHabit(_ item: HabitItem) {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")
        request.predicate = NSPredicate(format: "id == %@", item.id as CVarArg)
        request.fetchLimit = 1
        
        let entity: NSManagedObject
        if let existing = try? context.fetch(request).first {
            entity = existing
        } else {
            let desc = NSEntityDescription.entity(forEntityName: "HabitEntity", in: context)!
            entity = NSManagedObject(entity: desc, insertInto: context)
            entity.setValue(item.id, forKey: "id")
            entity.setValue(Date(), forKey: "createdAt")
        }
        
        entity.setValue(item.name, forKey: "name")
        entity.setValue(item.category.rawValue, forKey: "categoryRaw")
        if let freqData = try? JSONEncoder().encode(item.frequency) {
            entity.setValue(freqData, forKey: "frequencyData")
        }
        entity.setValue(item.preferredTimeStartMinutes, forKey: "preferredTimeStartMinutes")
        entity.setValue(item.preferredTimeEndMinutes, forKey: "preferredTimeEndMinutes")
        entity.setValue(item.durationMinutes, forKey: "durationMinutes")
        entity.setValue(item.currentStreak, forKey: "currentStreak")
        entity.setValue(item.longestStreak, forKey: "longestStreak")
        entity.setValue(item.totalCompletions, forKey: "totalCompletions")
        entity.setValue(item.lastCompletedDate, forKey: "lastCompletedDate")
        if let compData = try? JSONEncoder().encode(item.completions) {
            entity.setValue(compData, forKey: "completions")
        }
        entity.setValue(item.isArchived, forKey: "isArchived")
        
        guard CoreDataStack.shared.saveContextReportingFailure() else { return }
        loadHabits()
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
