import Foundation

/// What Later is scheduling, based on the popup's unsaved edits.
struct LaterRequest {
    let taskID: String
    let title: String
    let minutes: Int
    let deadline: Date?
    /// The task is longer than one session can be.
    var isCapped = false
    var movingBlock: DailyPlanBlock?
}

struct LaterChange {
    let request: LaterRequest
    let original: DailyPlanBlock?
    var saved: DailyPlanBlock
}

@MainActor
final class SmartLaterCoordinator {
    typealias EventLoader = @MainActor (DateInterval) async throws -> [CalendarEventSnapshot]

    static let shared = SmartLaterCoordinator()

    private let plan: DailyPlanManager
    private let sync: ReminderSyncEngine
    private let store: LongTermStore
    private let loadEvents: EventLoader
    private let runningTasks: @MainActor () -> [MiniProgressItem]
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private var eventCheck: (checkedAt: Date, isBusy: Bool)?
    private var isCheckingEvent = false

    init(plan: DailyPlanManager = .shared, sync: ReminderSyncEngine? = nil, store: LongTermStore? = nil,
         loadEvents: @escaping EventLoader = SmartLaterCoordinator.liveEvents,
         runningTasks: @escaping @MainActor () -> [MiniProgressItem] = { MiniProgressController.shared.runningTasks },
         nowProvider: @escaping () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.plan = plan
        self.sync = sync ?? .shared
        self.store = store ?? .shared
        self.loadEvents = loadEvents
        self.runningTasks = runningTasks
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    /// Uses the calendars shown in TaskReminder. With no usable selection, checks every calendar,
    /// because an empty selection returns no events and would make every hour look free.
    static func liveEvents(in range: DateInterval) async throws -> [CalendarEventSnapshot] {
        let service = QuickTodoCalendarSyncService.shared
        let selected = LongTermStore.shared.selectedCalendarIDs
        let available = Set(try await service.listEventCalendars(selectedIDs: selected).map(\.calendarID))
        let usable = selected.intersection(available)
        return try await service.fetchCalendarEvents(in: range, selectedCalendarIDs: usable.isEmpty ? available : usable)
    }

    func upcomingEvents() async throws -> [CalendarEventSnapshot] {
        let now = nowProvider()
        // One extra day covers sessions and buffers at the end of the search.
        let end = calendar.date(byAdding: .day, value: SmartLaterRules.searchDays + 1, to: now)!
        return try await loadEvents(DateInterval(start: now, end: end))
    }

    /// Calendar events from now through `end`, for planning further ahead than Later's week.
    func events(through end: Date) async throws -> [CalendarEventSnapshot] {
        let now = nowProvider()
        // One extra day covers sessions and buffers at the end of the range.
        let last = calendar.date(byAdding: .day, value: 1, to: max(end, now))!
        return try await loadEvents(DateInterval(start: now, end: last))
    }

    /// The same busy time Later avoids (calendar events, the user's schedule, planned sessions
    /// and running timers), from now through `lastDate`.
    func busyTimes(events: [CalendarEventSnapshot], through lastDate: Date) -> [LaterBusyTime] {
        busyTimes(for: LaterRequest(taskID: "", title: "", minutes: 0, deadline: nil), events: events,
                  from: nowProvider(), through: lastDate)
    }

    /// The hours Later suggests times in, from today through `lastDate`.
    func reminderHours(through lastDate: Date) -> [DateInterval] {
        let now = nowProvider()
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: max(lastDate, now))).day ?? 0
        return SmartLaterRules.reminderHours(settings: SettingsManager.shared.settings, from: now,
                                             calendar: calendar, days: max(days, SmartLaterRules.searchDays))
    }

    // MARK: Finding a time

    func request(for task: TaskItem, parent: TaskItem? = nil, moving block: DailyPlanBlock?) -> LaterRequest {
        let savedMinutes = sync.task(withID: task.id)?.durationMinutes ?? task.durationMinutes
        // A move keeps the session's length unless the duration was edited in this popup.
        let keepsLength = block != nil && task.durationMinutes == savedMinutes
        return LaterRequest(
            taskID: block?.taskID ?? task.id,
            title: block?.title ?? task.focusTitle,
            minutes: keepsLength ? block!.durationMinutes : SmartLaterRules.sessionMinutes(for: task.durationMinutes),
            deadline: [task, parent].compactMap { $0 }
                .compactMap { DeadlineColumnRules.deadline(for: $0, calendar: calendar) }.min(),
            isCapped: !keepsLength && task.durationMinutes > SmartLaterRules.sessionRange.upperBound,
            movingBlock: block
        )
    }

    /// Uses the saved task. A step also respects its big task's deadline.
    func request(forTaskID id: String, moving block: DailyPlanBlock? = nil) -> LaterRequest? {
        guard let task = sync.task(withID: block?.taskID ?? id), !task.isCompleted else { return nil }
        let group = sync.groupTask(for: task)
        return request(for: task, parent: group.id == task.id ? nil : group, moving: block)
    }

    func session(id: String) -> DailyPlanBlock? { plan.scheduledBlock(id: id) }

    /// A missed session that the app would still ask about.
    func missedSession(for taskID: String) -> DailyPlanBlock? {
        plan.missedBlocks(at: nowProvider()).last { $0.taskID == taskID }
    }

    func suggestions(for request: LaterRequest, events: [CalendarEventSnapshot]) -> LaterSuggestions {
        let now = nowProvider()
        return SmartLaterRules.suggestions(minutes: request.minutes, now: now, limit: limit(for: request, now: now),
                                           busy: busyTimes(for: request, events: events, from: now), hours: hours(from: now))
    }

    func isStillFree(_ slot: DateInterval, for request: LaterRequest, events: [CalendarEventSnapshot]) -> Bool {
        let now = nowProvider()
        return SmartLaterRules.isStillFree(slot, now: now, limit: limit(for: request, now: now),
                                           busy: busyTimes(for: request, events: events, from: now), hours: hours(from: now))
    }

    func hasUpcomingDeadline(_ request: LaterRequest) -> Bool {
        request.deadline.map { $0 > nowProvider() } ?? false
    }

    /// Manual times are allowed to overlap. Errors prevent saving; warnings do not.
    func review(_ slot: DateInterval, for request: LaterRequest,
                events: [CalendarEventSnapshot]) -> (error: String?, warning: String?) {
        let now = nowProvider()
        guard slot.start > now else { return ("Choose a time later than now.", nil) }
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: slot.start))!
        guard slot.end <= midnight else { return ("Choose a time that ends the same day.", nil) }
        var warnings: [String] = []
        if let conflict = busyTimes(for: request, events: events, from: now, through: slot.end)
            .first(where: { $0.interval.start < slot.end && slot.start < $0.interval.end }) {
            warnings.append("Overlaps \(conflict.title).")
        }
        if let deadline = request.deadline, deadline > now, slot.end > deadline { warnings.append("Ends after the deadline.") }
        if CalendarDetector.shared.isInDNDPeriod(date: slot.start) {
            warnings.append("Do Not Disturb will silence this reminder when it starts.")
        }
        return (nil, warnings.isEmpty ? nil : warnings.joined(separator: " ") + " You can still use it.")
    }

    private func limit(for request: LaterRequest, now: Date) -> Date {
        SmartLaterRules.searchLimit(deadline: request.deadline, now: now, calendar: calendar)
    }

    private func hours(from now: Date) -> [DateInterval] {
        SmartLaterRules.reminderHours(settings: SettingsManager.shared.settings, from: now, calendar: calendar)
    }

    private func busyTimes(for request: LaterRequest, events: [CalendarEventSnapshot], from now: Date,
                           through lastDate: Date? = nil) -> [LaterBusyTime] {
        func entry(_ start: Date, _ end: Date, _ title: String) -> LaterBusyTime? {
            end > start ? LaterBusyTime(interval: DateInterval(start: start, end: end), title: title.isEmpty ? "an event" : title) : nil
        }
        // All-day items include holidays and TaskReminder's Small To-Dos. They don't block a day.
        var busy = events.filter(Self.isTimedBusyEvent).compactMap { entry($0.startDate, $0.endDate, $0.title) }
        let searchEnd = calendar.date(byAdding: .day, value: SmartLaterRules.searchDays, to: now)!
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: max(searchEnd, lastDate ?? searchEnd))).day ?? 0
        for offset in 0...max(0, days) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            busy += CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions,
                                                      on: day, calendar: calendar)
                .filter { !$0.event.isAllDay }.compactMap { entry($0.startDate, $0.endDate, $0.event.title) }
        }
        busy += plan.plannedCalendarBlocks
            .filter { [.pending, .started].contains($0.state) && $0.id != request.movingBlock?.id }
            .compactMap { entry($0.startDate, $0.endDate, $0.title) }
        busy += store.anchors.filter { [.planned, .started].contains($0.state) }
            .compactMap { entry($0.startDate, $0.endDate, $0.title) }
        // A session that started late can run past its planned end. Whole minutes keep the estimate
        // steady as the timer ticks.
        busy += runningTasks().compactMap { item in
            let end = now.addingTimeInterval(TimeInterval(item.estimatedMinutes * 60) - item.elapsedTime)
            let minute = (end.timeIntervalSinceReferenceDate / 60).rounded() * 60
            return entry(now, Date(timeIntervalSinceReferenceDate: minute), item.title)
        }
        return busy.filter { $0.interval.end.addingTimeInterval(SmartLaterRules.buffer) > now }
    }

    private static func isTimedBusyEvent(_ event: CalendarEventSnapshot) -> Bool {
        !event.isAllDay && !event.isFree && !event.isOwnedSchedule && !event.isOwnedAnchor
    }

    // MARK: Saving, changing and undoing

    /// Plans and edits use separate stores. The plan is validated and written first, then every edit
    /// is saved together. If that save fails, the exact previous plan is put back.
    func schedule(_ slot: DateInterval, for request: LaterRequest, edits: [TaskItem]) -> Result<LaterChange, LaterError> {
        var original: DailyPlanBlock?
        if let moving = request.movingBlock {
            guard let current = plan.scheduledBlock(id: moving.id), [.pending, .needsReplan].contains(current.state),
                  current.startDate == moving.startDate, current.durationMinutes == moving.durationMinutes else {
                return .failure(LaterError("This session has changed. Nothing was moved."))
            }
            original = current
        }
        guard let replacement = block(at: slot, for: request, replacing: original) else {
            return .failure(LaterError("This task is no longer available."))
        }
        if let error = plan.editCalendarBlock(replacement, replacing: original, tasks: sync.allTasks) {
            return .failure(LaterError(error))
        }
        guard let saved = plan.scheduledBlock(id: replacement.id) else {
            return .failure(LaterError("The new time could not be saved. Try again."))
        }
        guard sync.updateTasksTogether(edits) else {
            if plan.revertCalendarBlock(saved, to: original) != nil {
                return .failure(LaterError("Your edits couldn't be saved, and the session may have moved. Check it in Calendar."))
            }
            return .failure(LaterError("Your changes couldn't be saved, so nothing moved. Try again."))
        }
        return .success(LaterChange(request: request, original: original, saved: saved))
    }

    func change(_ change: LaterChange, to slot: DateInterval) -> Result<LaterChange, LaterError> {
        guard let current = plan.scheduledBlock(id: change.saved.id), current.state == .pending,
              current.startDate == change.saved.startDate, current.durationMinutes == change.saved.durationMinutes,
              let replacement = block(at: slot, for: change.request, replacing: current) else {
            return .failure(LaterError("This session has changed. You can edit it in Calendar."))
        }
        if let error = plan.editCalendarBlock(replacement, replacing: current, tasks: sync.allTasks) {
            return .failure(LaterError(error))
        }
        var updated = change
        updated.saved = plan.scheduledBlock(id: replacement.id) ?? replacement
        return .success(updated)
    }

    /// Restores the session as it was before Later, even after Change. Saved edits stay.
    func undo(_ change: LaterChange) -> String? {
        plan.revertCalendarBlock(change.saved, to: change.original)
    }

    /// A time chosen by hand, such as a drag in the sidebar Calendar. Overlaps are allowed.
    func edit(_ block: DailyPlanBlock, to interval: DateInterval) -> Result<DailyPlanBlock, LaterError> {
        var value = block
        value.startDate = interval.start
        value.durationMinutes = Int((interval.duration / 60).rounded())
        if let error = plan.editCalendarBlock(value, replacing: block, tasks: sync.allTasks) { return .failure(LaterError(error)) }
        guard let saved = plan.scheduledBlock(id: block.id) else { return .failure(LaterError("The new time could not be saved. Try again.")) }
        return .success(saved)
    }

    func revert(_ saved: DailyPlanBlock, to original: DailyPlanBlock) -> String? {
        plan.revertCalendarBlock(saved, to: original)
    }

    func editAnchor(_ anchor: LongTermAnchor, to interval: DateInterval) -> Result<LongTermAnchor, LaterError> {
        store.moveAnchor(anchor, to: interval, now: nowProvider())
    }

    func restoreAnchor(_ saved: LongTermAnchor, to original: LongTermAnchor) -> String? {
        store.restoreAnchor(saved, to: original)
    }

    func anchor(id: UUID) -> LongTermAnchor? { store.anchors.first { $0.id == id } }

    func remove(_ block: DailyPlanBlock) -> String? {
        plan.editCalendarBlock(nil, replacing: block, tasks: sync.allTasks)
    }

    func restore(_ removed: DailyPlanBlock) -> String? {
        guard let task = sync.allTasks.first(where: { $0.id == removed.taskID }), !task.isCompleted else {
            return "This task is no longer available."
        }
        return plan.restoreCalendarBlock(removed)
    }

    private func block(at slot: DateInterval, for request: LaterRequest, replacing original: DailyPlanBlock?) -> DailyPlanBlock? {
        let minutes = Int(slot.duration / 60)
        if var block = original {
            block.startDate = slot.start
            block.durationMinutes = minutes
            return block
        }
        return sync.allTasks.first { $0.id == request.taskID }
            .map { DailyPlanBlock(task: $0, startDate: slot.start, durationMinutes: minutes) }
    }

    // MARK: Waiting for an event to end

    /// Returns nil until the calendar is checked. A failed check counts as free, so a missed
    /// session is never silently dropped. `onChecked` runs when a new result is ready.
    func isDuringEvent(onChecked: @escaping @MainActor () -> Void) -> Bool? {
        let now = nowProvider()
        if let check = eventCheck, now >= check.checkedAt, now.timeIntervalSince(check.checkedAt) < 60 {
            return check.isBusy
        }
        guard !isCheckingEvent else { return nil }
        isCheckingEvent = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Look back as well, so a reminder also waits a few minutes after an event ends.
            let range = DateInterval(start: now.addingTimeInterval(-SmartLaterRules.buffer), end: now.addingTimeInterval(60))
            let events = (try? await loadEvents(range)) ?? []
            eventCheck = (now, events.contains {
                Self.isTimedBusyEvent($0) && $0.startDate <= now && now < $0.endDate.addingTimeInterval(SmartLaterRules.buffer)
            })
            isCheckingEvent = false
            onChecked()
        }
        return nil
    }
}

struct LaterError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}
