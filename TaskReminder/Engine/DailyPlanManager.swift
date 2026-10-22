import Foundation
import Combine

class DailyPlanManager: ObservableObject {
    static let shared = DailyPlanManager()
    
    @Published private(set) var calendarRevision = 0
    private let calendarPlansKey = "dailyPlan.calendarPlans.v1"

    private let defaults: UserDefaults
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private let lastPlanShownDateKey = "dailyPlan.lastShownDate"
    private let todayTaskIDsKey = "dailyPlan.todayTaskIDs"
    private let recentlyProgressedTaskIDKey = "dailyPlan.recentlyProgressedTaskID"
    private let globalSnoozeUntilKey = "dailyPlan.globalSnoozeUntil"
    
    init(
        defaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.defaults = defaults
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    var hasShownPlanToday: Bool {
        defaults.string(forKey: lastPlanShownDateKey) == todayKey
    }
    
    var todayTaskIDs: [String] {
        get { resetIfNeeded(); return defaults.stringArray(forKey: todayTaskIDsKey) ?? [] }
        set { defaults.set(newValue, forKey: todayTaskIDsKey) }
    }
    
    var recentlyProgressedTaskID: String? {
        get { resetIfNeeded(); return defaults.string(forKey: recentlyProgressedTaskIDKey) }
        set { defaults.set(newValue, forKey: recentlyProgressedTaskIDKey) }
    }
    
    var globalSnoozeUntil: Date? {
        get {
            resetIfNeeded()
            guard let date = defaults.object(forKey: globalSnoozeUntilKey) as? Date else { return nil }
            return date > nowProvider() ? date : nil
        }
        set { defaults.set(newValue, forKey: globalSnoozeUntilKey) }
    }
    
    func shouldShowPlanToday() -> Bool {
        resetIfNeeded()
        return calendar.component(.hour, from: nowProvider()) >= 6 && !hasShownPlanToday
    }
    
    func markPlanShown() {
        defaults.set(todayKey, forKey: lastPlanShownDateKey)
    }
    
    func saveTodayTaskIDs(_ ids: [String]) {
        todayTaskIDs = ids
        markPlanShown()
    }

    func removeTaskID(_ id: String) {
        if var plan = calendarPlan(on: nowProvider()) {
            plan.blocks.removeAll { $0.taskID == id }
            persistCalendarPlan(plan)
        }
        todayTaskIDs.removeAll { $0 == id }
        if recentlyProgressedTaskID == id {
            recentlyProgressedTaskID = nil
        }
    }
    
    func clearDailyState() {
        defaults.removeObject(forKey: todayTaskIDsKey)
        defaults.removeObject(forKey: recentlyProgressedTaskIDKey)
    }
    
    func plannedTasks(from tasks: [TaskItem]) -> [TaskItem] {
        let ids = todayTaskIDs
        guard !ids.isEmpty else { return [] }
        return ids.compactMap { id in tasks.first(where: { $0.id == id && !$0.isCompleted }) }
    }
    
    func otherTasks(from tasks: [TaskItem]) -> [TaskItem] {
        let planned = Set(todayTaskIDs)
        return tasks.filter { !$0.isCompleted && !planned.contains($0.id) }
    }
    
    func defaultPlan(from tasks: [TaskItem], maximumTasks: Int = 5) -> (today: [TaskItem], later: [TaskItem]) {
        let sorted = TaskRanker.shared.prioritizingDeadlineTasks(
            TaskRanker.shared.sortTasks(tasks, at: nowProvider()), at: nowProvider(), calendar: calendar
        )
        let today = Array(sorted.prefix(maximumTasks))
        let todayIDs = Set(today.map(\.id))
        let later = sorted.filter { !todayIDs.contains($0.id) }
        return (today, later)
    }
    
    private var storedCalendarPlans: [DailyCalendarPlan] {
        guard let data = defaults.data(forKey: calendarPlansKey) else { return [] }
        return (try? JSONDecoder().decode([DailyCalendarPlan].self, from: data)) ?? []
    }

    func calendarPlan(on day: Date) -> DailyCalendarPlan? {
        storedCalendarPlans.first { samePlanDay($0, as: day) }
    }

    func calendarBlocks(on day: Date) -> [DailyPlanBlock] { calendarPlan(on: day)?.blocks ?? [] }
    var hasCalendarPlanToday: Bool { calendarPlan(on: nowProvider()) != nil }

    /// Confirmation is atomic: a cancelled editor never changes the active schedule.
    @discardableResult
    func saveCalendarPlan(_ blocks: [DailyPlanBlock], on day: Date, tasks: [TaskItem]) -> String? {
        guard Set(blocks.map(\.taskID)).count == blocks.count else {
            return "This task is already in today's plan. Drag its block to move it."
        }
        let old = calendarBlocks(on: day)
        if old.contains(where: { current in current.state == .started && !blocks.contains { $0.taskID == current.taskID } }) {
            return "End the focus session before removing this task from the plan."
        }
        var confirmed: [DailyPlanBlock] = []
        for var block in blocks.sorted(by: { $0.startDate < $1.startDate }) {
            guard let task = tasks.first(where: { $0.id == block.taskID }) else { return "A planned task is no longer available." }
            if let existing = old.first(where: { $0.taskID == block.taskID }),
               [.started, .completed].contains(existing.state),
               (existing.startDate != block.startDate || existing.durationMinutes != block.durationMinutes) {
                return "Finish or end the focus session before editing this task's plan."
            }
            if let existing = old.first(where: { $0.taskID == block.taskID && $0.startDate == block.startDate && $0.durationMinutes == block.durationMinutes }) {
                block = existing // Preserve delivery/focus state across an unchanged confirmation.
            } else {
                block.state = .pending; block.lastNotifiedAt = nil; block.snoozedUntil = nil
            }
            block.title = task.focusTitle; block.taskTypeListID = task.reminderListIdentifier
            if task.isCompleted { block.state = .completed }
            if block.state == .pending {
                if let error = DailyPlanRules.validation(block, task: task, on: day, calendar: calendar) { return error }
                if block.startDate < nowProvider(), !old.contains(where: {
                    $0.taskID == block.taskID && $0.startDate == block.startDate &&
                        ($0.durationMinutes == block.durationMinutes || ($0.state == .pending && $0.endDate > nowProvider() && block.endDate > nowProvider()))
                }) {
                    return "Choose a future start time for a new or moved task."
                }
                if block.endDate <= nowProvider() { block.state = .needsReplan }
            }
            confirmed.append(block)
        }
        let plan = DailyCalendarPlan(day: calendar.startOfDay(for: day), timeZoneIdentifier: calendar.timeZone.identifier, blocks: confirmed)
        persistCalendarPlan(plan)
        if calendar.isDate(day, inSameDayAs: nowProvider()) { saveTodayTaskIDs(confirmed.map(\.taskID)) }
        return nil
    }

    /// Run even when presentation is blocked; exhausted or invalid windows must not remain queued.
    func reconcileCalendarPlan(tasks: [TaskItem], at now: Date) {
        guard var plan = calendarPlan(on: now) else { return }
        plan.blocks.removeAll { block in !tasks.contains { $0.id == block.taskID } }
        for index in plan.blocks.indices {
            let task = tasks.first { $0.id == plan.blocks[index].taskID }!
            plan.blocks[index].title = task.focusTitle
            plan.blocks[index].taskTypeListID = task.reminderListIdentifier
            if task.isCompleted { plan.blocks[index].state = .completed; continue }
            guard plan.blocks[index].state == .pending else { continue }
            if now >= plan.blocks[index].endDate || plan.timeZoneIdentifier != calendar.timeZone.identifier ||
                DailyPlanRules.validation(plan.blocks[index], task: task, on: now, calendar: calendar) != nil {
                plan.blocks[index].state = .needsReplan
            }
        }
        persistCalendarPlan(plan)
    }

    func nextScheduledBlock(at now: Date) -> DailyPlanBlock? {
        guard let plan = calendarPlan(on: now), plan.timeZoneIdentifier == calendar.timeZone.identifier else { return nil }
        return plan.blocks.sorted { $0.startDate < $1.startDate }.first { $0.isDue(at: now) }
    }

    func hasActiveCalendarBlock(at now: Date) -> Bool {
        guard let plan = calendarPlan(on: now), plan.timeZoneIdentifier == calendar.timeZone.identifier else { return false }
        return plan.blocks.contains {
            [.pending, .started].contains($0.state) && now >= $0.startDate && now < $0.endDate
        }
    }

    /// Reserve upcoming planned tasks for their chosen time; use ordinary ranking in the gaps.
    func automaticReminderTasks(from tasks: [TaskItem], at now: Date) -> [TaskItem] {
        guard !hasActiveCalendarBlock(at: now) else { return [] }
        let reservedIDs = Set(calendarBlocks(on: now).filter {
            [.pending, .started].contains($0.state) && $0.endDate > now
        }.map(\.taskID))
        return tasks.filter { !$0.isCompleted && !reservedIDs.contains($0.id) &&
            !$0.steps.contains { reservedIDs.contains($0.id) } }
    }

    func scheduledBlock(for taskID: String) -> DailyPlanBlock? { calendarBlocks(on: nowProvider()).first { $0.taskID == taskID } }

    func markScheduledNotification(_ block: DailyPlanBlock, at now: Date) {
        updateScheduledBlock(block.taskID) { current in
            guard current.startDate == block.startDate, current.durationMinutes == block.durationMinutes, current.isDue(at: now) else { return }
            current.lastNotifiedAt = now; current.snoozedUntil = nil
        }
    }

    func markScheduledState(taskID: String, state: DailyPlanBlock.State) {
        updateScheduledBlock(taskID) { $0.state = state }
    }

    @discardableResult
    func snoozeScheduledTask(taskID: String, until deadline: Date) -> Bool {
        guard let block = scheduledBlock(for: taskID), block.state == .pending,
              nowProvider() >= block.startDate, nowProvider() < block.endDate,
              deadline > nowProvider(), deadline < block.endDate else { return false }
        updateScheduledBlock(taskID) { $0.snoozedUntil = deadline }
        return true
    }

    private func updateScheduledBlock(_ taskID: String, change: (inout DailyPlanBlock) -> Void) {
        guard var plan = calendarPlan(on: nowProvider()), let index = plan.blocks.firstIndex(where: { $0.taskID == taskID }) else { return }
        change(&plan.blocks[index]); persistCalendarPlan(plan)
    }

    private func planDayComponents(_ plan: DailyCalendarPlan) -> DateComponents {
        var originalCalendar = calendar
        originalCalendar.timeZone = TimeZone(identifier: plan.timeZoneIdentifier) ?? calendar.timeZone
        let parts: Set<Calendar.Component> = [.era, .year, .month, .day]
        return originalCalendar.dateComponents(parts, from: plan.day)
    }

    private func samePlanDay(_ plan: DailyCalendarPlan, as date: Date) -> Bool {
        planDayComponents(plan) == calendar.dateComponents([.era, .year, .month, .day], from: date)
    }

    private func persistCalendarPlan(_ plan: DailyCalendarPlan) {
        var plans = storedCalendarPlans
        if plans.first(where: { planDayComponents($0) == planDayComponents(plan) }) == plan { return }
        plans.removeAll { planDayComponents($0) == planDayComponents(plan) }
        plans.append(plan)
        // ponytail: retain 30 days in UserDefaults; use Core Data if full history is needed.
        plans = Array(plans.sorted { $0.day > $1.day }.prefix(30))
        guard let data = try? JSONEncoder().encode(plans) else { return }
        defaults.set(data, forKey: calendarPlansKey)
        calendarRevision += 1
    }

    private func resetIfNeeded() {
        guard let shownDate = defaults.string(forKey: lastPlanShownDateKey), shownDate == todayKey else {
            clearDailyState()
            return
        }
    }
    
    private var todayKey: String {
        let start = calendar.startOfDay(for: nowProvider())
        return ISO8601DateFormatter().string(from: start)
    }
}
