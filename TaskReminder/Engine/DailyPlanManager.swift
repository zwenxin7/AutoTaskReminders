import Foundation
import Combine

/// A short delay for one task. It is stored so restarting the app cannot cancel it.
struct TaskReminderDelay: Codable, Equatable {
    var until: Date
    /// Long-term sessions have their own follow-up, so their delay only keeps the task quiet.
    var remindsWhenDue = true
    var missedBlockID: String? = nil
}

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
    private let reminderDelaysKey = "dailyPlan.taskReminderDelays.v1"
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
        get {
            if let plan = calendarPlan(on: nowProvider()) {
                var seen = Set<String>()
                return plan.blocks.compactMap { seen.insert($0.taskID).inserted ? $0.taskID : nil }
            }
            resetIfNeeded(); return defaults.stringArray(forKey: todayTaskIDsKey) ?? []
        }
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
    
    var reminderDelays: [String: TaskReminderDelay] {
        get {
            defaults.data(forKey: reminderDelaysKey)
                .flatMap { try? JSONDecoder().decode([String: TaskReminderDelay].self, from: $0) } ?? [:]
        }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: reminderDelaysKey) }
            else if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: reminderDelaysKey) }
        }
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
        var plans = storedCalendarPlans
        for i in plans.indices { plans[i].blocks.removeAll { $0.taskID == id } }
        _ = persistCalendarPlans(plans)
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
    func hasCalendarBlocks(for taskID: String) -> Bool {
        storedCalendarPlans.contains { $0.blocks.contains { $0.taskID == taskID } }
    }
    var hasCalendarPlanToday: Bool { calendarPlan(on: nowProvider()) != nil }

    /// Existing API remains available to daily-review callers.
    @discardableResult
    func saveCalendarPlan(_ blocks: [DailyPlanBlock], on day: Date, tasks: [TaskItem]) -> String? {
        do {
            let otherIDs = Set(storedCalendarPlans.filter { !samePlanDay($0, as: day) }.flatMap(\.blocks).map(\.id))
            guard !blocks.contains(where: { otherIDs.contains($0.id) }) else {
                return "This block already exists on another day. Move it instead."
            }
            let plan = try validatedPlan(blocks, on: day, tasks: tasks, old: calendarBlocks(on: day))
            persistCalendarPlan(plan)
            if calendar.isDate(day, inSameDayAs: nowProvider()) { saveTodayTaskIDs(plan.blocks.map(\.taskID)) }
            return nil
        } catch { return error.localizedDescription }
    }

    var plannedCalendarBlocks: [DailyPlanBlock] {
        storedCalendarPlans.flatMap(\.blocks).sorted { $0.startDate < $1.startDate }
    }

    func nextPlannedBlock(for taskID: String, after date: Date? = nil) -> DailyPlanBlock? {
        plannedCalendarBlocks.first {
            $0.taskID == taskID && [.pending, .started].contains($0.state) && $0.endDate > (date ?? nowProvider())
        }
    }

    /// A move edits source and destination in one encoded write. The expected original also
    /// makes Undo fail safely if a focus session or notification has advanced in the meantime.
    @discardableResult
    func editCalendarBlock(_ replacement: DailyPlanBlock?, replacing original: DailyPlanBlock?, tasks: [TaskItem]) -> String? {
        guard replacement != nil || original != nil else { return nil }
        var plans = storedCalendarPlans
        let dates = [original?.startDate, replacement?.startDate].compactMap { $0 }
        let days = Set(dates.map { calendar.startOfDay(for: $0) })
        if let original {
            guard let current = calendarBlocks(on: original.startDate).first(where: { $0.id == original.id }), current == original else {
                return "This plan changed. Select the task again before editing or undoing."
            }
            guard current.state != .started && current.state != .completed else {
                return "Finish or end the focus session before editing this task's plan."
            }
        }
        if let replacement {
            guard replacement.taskID == (original?.taskID ?? replacement.taskID), replacement.id == (original?.id ?? replacement.id) else { return "Choose the same task when moving a block." }
            if plannedCalendarBlocks.contains(where: { $0.id == replacement.id && $0 != original }) {
                return "This block already exists. Select it again before editing."
            }
        }
        do {
            for day in days {
                let old = calendarBlocks(on: day)
                var blocks = old
                if let original, calendar.isDate(original.startDate, inSameDayAs: day) {
                    blocks.removeAll { $0.id == original.id }
                }
                if let replacement, calendar.isDate(replacement.startDate, inSameDayAs: day) { blocks.append(replacement) }
                let plan = try validatedPlan(blocks, on: day, tasks: tasks, old: old)
                plans.removeAll { samePlanDay($0, as: day) }
                plans.append(plan)
            }
            guard persistCalendarPlans(plans) else { return "The plan could not be saved." }
            return nil
        } catch { return error.localizedDescription }
    }

    /// Puts back the exact previous session, including one that has started or passed. Refuses when
    /// the saved session has since been used or changed.
    func revertCalendarBlock(_ saved: DailyPlanBlock, to original: DailyPlanBlock?) -> String? {
        guard let current = scheduledBlock(id: saved.id), current.state == .pending,
              current.startDate == saved.startDate, current.durationMinutes == saved.durationMinutes,
              current.lastNotifiedAt == nil, current.snoozedUntil == nil,
              original == nil || original?.id == saved.id else {
            return "This session has changed, so it can't be undone. You can still edit it in Calendar."
        }
        var plans = storedCalendarPlans
        for index in plans.indices { plans[index].blocks.removeAll { $0.id == saved.id } }
        if let original { insert(original, into: &plans) }
        return persistCalendarPlans(plans) ? nil : "The previous time could not be restored. Try again."
    }

    /// Puts back the exact session that was removed, including one whose time has started.
    func restoreCalendarBlock(_ removed: DailyPlanBlock) -> String? {
        guard scheduledBlock(id: removed.id) == nil else {
            return "This session is already planned. You can edit it in Calendar."
        }
        var plans = storedCalendarPlans
        insert(removed, into: &plans)
        return persistCalendarPlans(plans) ? nil : "The session could not be restored. Try again."
    }

    private func insert(_ block: DailyPlanBlock, into plans: inout [DailyCalendarPlan]) {
        if let index = plans.firstIndex(where: { samePlanDay($0, as: block.startDate) }) {
            plans[index].blocks.append(block)
            plans[index].blocks.sort { ($0.startDate, $0.id) < ($1.startDate, $1.id) }
        } else {
            plans.append(DailyCalendarPlan(day: calendar.startOfDay(for: block.startDate),
                                           timeZoneIdentifier: calendar.timeZone.identifier, blocks: [block]))
        }
    }

    private func validatedPlan(_ blocks: [DailyPlanBlock], on day: Date, tasks: [TaskItem], old: [DailyPlanBlock]) throws -> DailyCalendarPlan {
        guard Set(blocks.map(\.id)).count == blocks.count else {
            throw CalendarPlanEditError.invalid("This block is duplicated in the plan.")
        }
        if old.contains(where: { current in current.state == .started && !blocks.contains { $0.id == current.id } }) {
            throw CalendarPlanEditError.invalid("End the focus session before removing this task from the plan.")
        }
        var confirmed: [DailyPlanBlock] = []
        for var block in blocks.sorted(by: { $0.startDate < $1.startDate }) {
            guard let task = tasks.first(where: { $0.id == block.taskID }) else { throw CalendarPlanEditError.invalid("A planned task is no longer available.") }
            if let existing = old.first(where: { $0.id == block.id }),
               [.started, .completed].contains(existing.state),
               (existing.startDate != block.startDate || existing.durationMinutes != block.durationMinutes) {
                throw CalendarPlanEditError.invalid("Finish or end the focus session before editing this task's plan.")
            }
            if let existing = old.first(where: { $0.id == block.id && $0.startDate == block.startDate && $0.durationMinutes == block.durationMinutes }) {
                block = existing // Preserve delivery/focus state across an unchanged confirmation.
            } else {
                block.state = .pending; block.lastNotifiedAt = nil; block.snoozedUntil = nil
            }
            block.title = task.focusTitle; block.taskTypeListID = task.reminderListIdentifier
            if task.isCompleted { block.state = .completed }
            if block.state == .pending {
                if let error = DailyPlanRules.validation(block, task: task, on: day, calendar: calendar) { throw CalendarPlanEditError.invalid(error) }
                if block.startDate < nowProvider(), !old.contains(where: {
                    $0.id == block.id && $0.startDate == block.startDate &&
                        ($0.durationMinutes == block.durationMinutes || ($0.state == .pending && $0.endDate > nowProvider() && block.endDate > nowProvider()))
                }) {
                    throw CalendarPlanEditError.invalid("Choose a future start time for a new or moved task.")
                }
                if block.endDate <= nowProvider() { block.state = .needsReplan }
            }
            confirmed.append(block)
        }
        return DailyCalendarPlan(day: calendar.startOfDay(for: day), timeZoneIdentifier: calendar.timeZone.identifier, blocks: confirmed)
    }

    /// Run even when presentation is blocked; exhausted or invalid windows must not remain queued.
    func reconcileCalendarPlan(tasks: [TaskItem], at now: Date) {
        var plans = storedCalendarPlans
        for i in plans.indices {
            plans[i].blocks.removeAll { block in !tasks.contains { $0.id == block.taskID } }
            for index in plans[i].blocks.indices {
                guard let task = tasks.first(where: { $0.id == plans[i].blocks[index].taskID }) else { continue }
                plans[i].blocks[index].title = task.focusTitle
                plans[i].blocks[index].taskTypeListID = task.reminderListIdentifier
                if task.isCompleted { plans[i].blocks[index].state = .completed; continue }
                guard plans[i].blocks[index].state == .pending else { continue }
                if now >= plans[i].blocks[index].endDate || plans[i].timeZoneIdentifier != calendar.timeZone.identifier ||
                    DailyPlanRules.validation(plans[i].blocks[index], task: task, on: plans[i].day, calendar: calendar) != nil {
                    plans[i].blocks[index].state = .needsReplan
                }
            }
        }
        _ = persistCalendarPlans(plans)
    }

    func nextScheduledBlock(at now: Date, where isIncluded: (DailyPlanBlock) -> Bool = { _ in true }) -> DailyPlanBlock? {
        guard let plan = calendarPlan(on: now), plan.timeZoneIdentifier == calendar.timeZone.identifier else { return nil }
        return plan.blocks.sorted { $0.startDate < $1.startDate }.first { $0.isDue(at: now) && isIncluded($0) }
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
        let reservedIDs = Set(plannedCalendarBlocks.filter {
            [.pending, .started].contains($0.state) && $0.endDate > now
        }.map(\.taskID))
        return tasks.filter { !$0.isCompleted && !reservedIDs.contains($0.id) &&
            !$0.steps.contains { reservedIDs.contains($0.id) } }
    }

    /// Sessions from the past day that passed without being started and haven't had a follow-up.
    /// For a session that needs replanning, a notification after its end marks it as handled.
    func missedBlocks(at now: Date) -> [DailyPlanBlock] {
        plannedCalendarBlocks.filter { block in
            block.state == .needsReplan && block.endDate <= now &&
                now.timeIntervalSince(block.endDate) < 24 * 3600 &&
                block.lastNotifiedAt.map { $0 < block.endDate } ?? true
        }
    }

    func markMissedReminderShown(blockID: String, at now: Date) {
        updateScheduledBlock(id: blockID) {
            if $0.state == .needsReplan { $0.lastNotifiedAt = max(now, $0.endDate) }
        }
    }

    /// Stopping a started session leaves it unfinished, but the user did not miss it.
    func releaseStartedBlock(id: String) {
        updateScheduledBlock(id: id) {
            guard $0.state == .started else { return }
            $0.state = .needsReplan
            $0.lastNotifiedAt = max(nowProvider(), $0.endDate)
        }
    }

    func scheduledBlock(id: String) -> DailyPlanBlock? {
        plannedCalendarBlocks.first { $0.id == id }
    }

    /// Focus controls target the running session; reminders target the current window.
    /// Fall back to the next/last block for older task-based callers.
    func scheduledBlock(for taskID: String) -> DailyPlanBlock? {
        let blocks = plannedCalendarBlocks.filter { $0.taskID == taskID }
        let now = nowProvider()
        return blocks.first { $0.state == .started }
            ?? blocks.first { $0.state == .pending && now >= $0.startDate && now < $0.endDate }
            ?? blocks.first { $0.state == .pending && $0.startDate > now }
            ?? calendarBlocks(on: now).last { $0.taskID == taskID }
    }

    func markScheduledNotification(_ block: DailyPlanBlock, at now: Date) {
        updateScheduledBlock(id: block.id) { current in
            guard current.startDate == block.startDate, current.durationMinutes == block.durationMinutes, current.isDue(at: now) else { return }
            current.lastNotifiedAt = now; current.snoozedUntil = nil
        }
    }

    func markScheduledState(taskID: String, state: DailyPlanBlock.State) {
        guard let block = scheduledBlock(for: taskID) else { return }
        markScheduledState(blockID: block.id, state: state)
    }

    func markScheduledState(blockID: String, state: DailyPlanBlock.State) {
        updateScheduledBlock(id: blockID) { $0.state = state }
    }

    @discardableResult
    func snoozeScheduledTask(taskID: String, until deadline: Date) -> Bool {
        guard let block = scheduledBlock(for: taskID) else { return false }
        return snoozeScheduledBlock(id: block.id, until: deadline)
    }

    @discardableResult
    func snoozeScheduledBlock(id: String, until deadline: Date) -> Bool {
        guard let block = scheduledBlock(id: id), block.state == .pending,
              nowProvider() >= block.startDate, nowProvider() < block.endDate,
              deadline > nowProvider(), deadline < block.endDate else { return false }
        updateScheduledBlock(id: id) { $0.snoozedUntil = deadline }
        return true
    }

    private func updateScheduledBlock(id: String, change: (inout DailyPlanBlock) -> Void) {
        guard let block = scheduledBlock(id: id), var plan = calendarPlan(on: block.startDate),
              let index = plan.blocks.firstIndex(where: { $0.id == id }) else { return }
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
        _ = persistCalendarPlans(plans)
    }

    @discardableResult
    private func persistCalendarPlans(_ values: [DailyCalendarPlan]) -> Bool {
        let today = calendar.startOfDay(for: nowProvider())
        // Keep every future commitment; only history is bounded.
        let future = values.filter { $0.day >= today }
        let history = values.filter { $0.day < today }.sorted { $0.day > $1.day }.prefix(30)
        let plans = (future + history).sorted { $0.day < $1.day }
        if plans == storedCalendarPlans.sorted(by: { $0.day < $1.day }) { return true }
        guard let data = try? JSONEncoder().encode(plans) else { return false }
        defaults.set(data, forKey: calendarPlansKey)
        calendarRevision += 1
        return true
    }

    /// Applies a remote projection as one local write, without resetting active timers or
    /// the delivery state of an unchanged block. Unknown Reminders are retried by the bridge.
    func applyPhonePlanChanges(replacements: [DailyPlanBlock], deletions: Set<String>) -> Bool {
        var plans = storedCalendarPlans
        let active = Set(plans.flatMap(\.blocks).filter { $0.state == .started }.map(\.id))
        let replacementIDs = Set(replacements.map(\.id))
        let changes = deletions.union(replacementIDs).subtracting(active)
        guard !changes.isEmpty else { return true }
        for index in plans.indices { plans[index].blocks.removeAll { changes.contains($0.id) } }
        for block in replacements where changes.contains(block.id) {
            if let index = plans.firstIndex(where: { samePlanDay($0, as: block.startDate) }) {
                plans[index].blocks.append(block)
                plans[index].blocks.sort { ($0.startDate, $0.id) < ($1.startDate, $1.id) }
            } else {
                plans.append(DailyCalendarPlan(day: calendar.startOfDay(for: block.startDate),
                                               timeZoneIdentifier: calendar.timeZone.identifier, blocks: [block]))
            }
        }
        return persistCalendarPlans(plans)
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

private enum CalendarPlanEditError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case let .invalid(message) = self { return message }; return nil }
}
