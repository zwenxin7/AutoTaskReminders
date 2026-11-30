import Foundation
import CoreData

class HabitScheduler: ObservableObject {
    static let shared = HabitScheduler()

    typealias NowProvider = () -> Date
    
    private var lastHabitReminderTimes: [UUID: Date] = [:]
    private var habitSkippedToday: Set<UUID> = []
    private var dailyStateDate: Date

    private let stateStore: SchedulerStateStoring
    private let stateMode: SchedulerStateExecutionMode
    private let nowProvider: NowProvider
    private let calendar: Calendar
    private let coreDataStack: CoreDataStack
    private let celebrate: () -> Void

    init(
        stateStore: SchedulerStateStoring = UserDefaultsSchedulerStateStore.shared,
        stateMode: SchedulerStateExecutionMode = ReliabilityFeatureFlags.shared.schedulerStateMode,
        nowProvider: @escaping NowProvider = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        coreDataStack: CoreDataStack = .shared,
        celebrate: @escaping () -> Void = { AlertWindowController.shared.showCelebration(after: 0.25) }
    ) {
        self.stateStore = stateStore
        self.stateMode = stateMode
        self.nowProvider = nowProvider
        self.calendar = calendar
        self.coreDataStack = coreDataStack
        self.celebrate = celebrate
        self.dailyStateDate = nowProvider()

        if stateMode == .restore {
            restorePersistedHabitState()
        }
    }
    
    func checkHabits(
        tasks: [TaskItem],
        allowFreePeriodInference: Bool = true
    ) {
        let now = nowProvider()
        refreshDailyStateIfNeeded(at: now)
        let habits = fetchAllActiveHabits()
        pruneStateForMissingHabits(activeHabitIDs: Set(habits.map(\.id)), now: now)
        for habit in habits {
            guard shouldSuggestHabit(
                habit,
                tasks: tasks,
                now: now,
                allowFreePeriodInference: allowFreePeriodInference
            ) else { continue }
            let interval = TimeInterval(SettingsManager.shared.settings.habitReminderIntervalMinutes * 60)
            if let last = lastHabitReminderTimes[habit.id],
               now.timeIntervalSince(last) < interval { continue }
            showHabitPopup(habit: habit)
            lastHabitReminderTimes[habit.id] = now
            persistHabitState(now: now)
            break
        }
    }
    
    private func shouldSuggestHabit(
        _ habit: HabitItem,
        tasks: [TaskItem],
        now: Date,
        allowFreePeriodInference: Bool
    ) -> Bool {
        let cal = calendar
        guard !habit.isArchived else { return false }
        if let last = habit.lastCompletedDate, cal.isDate(last, inSameDayAs: now) { return false }
        guard !habitSkippedToday.contains(habit.id) else { return false }
        guard habit.frequency.shouldRemind(on: now) else { return false }
        if cal.isDateInWeekend(now) && !SettingsManager.shared.settings.remindHabitsOnWeekends { return false }
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let inTimeWindow = nowMin >= habit.preferredTimeStartMinutes && nowMin <= habit.preferredTimeEndMinutes
        if inTimeWindow { return true }
        guard allowFreePeriodInference else { return false }
        if SettingsManager.shared.settings.remindHabitsWhenFree &&
            CalendarDetector.shared.isFreePeriod(tasks: tasks, date: now) {
            return true
        }
        if SettingsManager.shared.settings.detectHolidays &&
            CalendarDetector.shared.isAnyHoliday(date: now) &&
            CalendarDetector.shared.isFreePeriod(tasks: tasks, date: now) {
            return true
        }
        return false
    }
    
    func startHabit(_ habit: HabitItem) {
        _ = MiniProgressController.shared.show(
            title: habit.name, id: habit.id.uuidString,
            progress: 0.0, estimatedMinutes: habit.durationMinutes, type: .habit
        )
    }
    
    func skipHabitToday(_ habit: HabitItem) {
        refreshDailyStateIfNeeded(at: nowProvider())
        habitSkippedToday.insert(habit.id)
        persistHabitState()
    }
    
    /// Uses the saved habit, not the copy a popup or timer opened with, and saves only progress.
    @discardableResult
    func completeHabit(id: UUID) -> Bool {
        guard let habit = fetchAllActiveHabits().first(where: { $0.id == id }) else {
            return false
        }
        let today = nowProvider()
        let cal = calendar
        // The popup and the timer can both report the same day's completion.
        if let last = habit.lastCompletedDate, cal.isDate(last, inSameDayAs: today) { return true }
        var updatedHabit = habit
        updatedHabit.completions.append(today)
        updatedHabit.totalCompletions += 1
        updatedHabit.lastCompletedDate = today
        if let last = habit.lastCompletedDate {
            let days = cal.dateComponents([.day], from: last, to: today).day ?? 0
            if days == 1 { updatedHabit.currentStreak += 1 }
            else if days > 1 { updatedHabit.currentStreak = 1 }
        } else { updatedHabit.currentStreak = 1 }
        updatedHabit.longestStreak = max(updatedHabit.longestStreak, updatedHabit.currentStreak)
        guard saveProgress(of: updatedHabit) else { return false }
        celebrate()
        return true
    }

    /// Saves only what the form edits, so an open form can't undo a newer completion.
    /// Returns false, without adding it again, if a habit being edited has since been deleted.
    func saveDetails(of item: HabitItem, isNew: Bool) -> Bool {
        do {
            let entity: NSManagedObject
            if isNew {
                entity = NSEntityDescription.insertNewObject(
                    forEntityName: "HabitEntity", into: coreDataStack.viewContext
                )
                entity.setValue(item.id, forKey: "id")
                entity.setValue(item.createdAt, forKey: "createdAt")
            } else {
                guard let existing = try habitEntity(id: item.id) else { return false }
                entity = existing
            }
            let frequency = try JSONEncoder().encode(item.frequency)
            entity.setValue(item.name, forKey: "name")
            entity.setValue(item.category.rawValue, forKey: "categoryRaw")
            entity.setValue(frequency, forKey: "frequencyData")
            entity.setValue(item.preferredTimeStartMinutes, forKey: "preferredTimeStartMinutes")
            entity.setValue(item.preferredTimeEndMinutes, forKey: "preferredTimeEndMinutes")
            entity.setValue(item.durationMinutes, forKey: "durationMinutes")
            return coreDataStack.saveContextReportingFailure()
        } catch {
            coreDataStack.viewContext.rollback()
            RuntimeStorageFailureReporter.report(error)
            return false
        }
    }

    func clearDailyState() {
        habitSkippedToday.removeAll()
        dailyStateDate = nowProvider()
        persistHabitState()
    }
    
    private func showHabitPopup(habit: HabitItem) {
        AlertWindowController.shared.showHabitAlert(
            for: habit,
            onStart: { [weak self] h in self?.startHabit(h) },
            onSkip: { [weak self] h in self?.skipHabitToday(h) },
            onComplete: { [weak self] h in _ = self?.completeHabit(id: h.id) }
        )
    }
    
    private func fetchAllActiveHabits() -> [HabitItem] {
        let ctx = coreDataStack.viewContext
        let req = NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")
        req.predicate = NSPredicate(format: "isArchived == NO")
        guard let results = try? ctx.fetch(req) else { return [] }
        return results.compactMap { entity in
            guard let id = entity.value(forKey: "id") as? UUID,
                  let name = entity.value(forKey: "name") as? String,
                  let catRaw = entity.value(forKey: "categoryRaw") as? String,
                  let cat = HabitCategory(rawValue: catRaw) else { return nil }
            var freq: HabitFrequency = .daily
            if let d = entity.value(forKey: "frequencyData") as? Data,
               let f = try? JSONDecoder().decode(HabitFrequency.self, from: d) { freq = f }
            return HabitItem(
                id: id, name: name, category: cat, frequency: freq,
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
    
    private func habitEntity(id: UUID) throws -> NSManagedObject? {
        let req = NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")
        req.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        req.fetchLimit = 1
        return try coreDataStack.viewContext.fetch(req).first
    }

    private func saveProgress(of item: HabitItem) -> Bool {
        do {
            guard let entity = try habitEntity(id: item.id) else { return false }
            let completions = try JSONEncoder().encode(item.completions)
            entity.setValue(item.currentStreak, forKey: "currentStreak")
            entity.setValue(item.longestStreak, forKey: "longestStreak")
            entity.setValue(item.totalCompletions, forKey: "totalCompletions")
            entity.setValue(item.lastCompletedDate, forKey: "lastCompletedDate")
            entity.setValue(completions, forKey: "completions")
            return coreDataStack.saveContextReportingFailure()
        } catch {
            coreDataStack.viewContext.rollback()
            RuntimeStorageFailureReporter.report(error)
            return false
        }
    }

    private func restorePersistedHabitState() {
        let now = nowProvider()
        let snapshot = stateStore.update { snapshot in
            snapshot.normalize(for: now, calendar: calendar)
        }
        dailyStateDate = snapshot.dailyStateDate
        lastHabitReminderTimes = snapshot.habitLastReminderTimes.reduce(into: [:]) {
            result, entry in
            guard let id = UUID(uuidString: entry.key) else { return }
            result[id] = entry.value
        }
        habitSkippedToday = Set(snapshot.habitSkippedTodayIDs.compactMap {
            UUID(uuidString: $0)
        })
    }

    private func refreshDailyStateIfNeeded(at now: Date) {
        guard !calendar.isDate(dailyStateDate, inSameDayAs: now) else { return }
        dailyStateDate = now
        habitSkippedToday.removeAll()
        persistHabitState(now: now)
    }

    private func persistHabitState(now: Date? = nil) {
        guard stateMode != .memoryOnly else { return }
        let currentDate = now ?? nowProvider()
        let reminderTimes = Dictionary(
            uniqueKeysWithValues: lastHabitReminderTimes.map { ($0.key.uuidString, $0.value) }
        )
        let skippedIDs = habitSkippedToday.map(\.uuidString).sorted()
        _ = stateStore.update { snapshot in
            snapshot.normalize(for: currentDate, calendar: calendar)
            snapshot.habitLastReminderTimes = reminderTimes
            snapshot.habitSkippedTodayIDs = skippedIDs
        }
    }

    private func pruneStateForMissingHabits(
        activeHabitIDs: Set<UUID>,
        now: Date
    ) {
        let reminderCount = lastHabitReminderTimes.count
        let skippedCount = habitSkippedToday.count
        lastHabitReminderTimes = lastHabitReminderTimes.filter {
            activeHabitIDs.contains($0.key)
        }
        habitSkippedToday = habitSkippedToday.intersection(activeHabitIDs)
        if reminderCount != lastHabitReminderTimes.count || skippedCount != habitSkippedToday.count {
            persistHabitState(now: now)
        }
    }

    // Internal diagnostics keep persistence tests independent from AppKit presentation.
    func wasSkippedToday(habitID: UUID) -> Bool {
        habitSkippedToday.contains(habitID)
    }

    func lastReminderTime(for habitID: UUID) -> Date? {
        lastHabitReminderTimes[habitID]
    }
}
