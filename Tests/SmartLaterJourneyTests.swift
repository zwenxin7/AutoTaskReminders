import SwiftUI
import XCTest
@testable import TaskReminder

/// Uses the real scheduler checks, reminder windows and confirmation window.
@MainActor
final class SmartLaterJourneyTests: XCTestCase {
    private let listID = "smart-later-journey-list"
    private let alerts = AlertWindowController.shared
    private let plan = DailyPlanManager.shared
    private let confirmation = LaterConfirmationController.shared
    private var restore: [() -> Void] = []
    private var now = Date()
    private var events: [CalendarEventSnapshot] = []
    private var scheduler: TaskScheduler!
    private var later: SmartLaterCoordinator!

    override func setUp() async throws {
        let noon = try XCTUnwrap(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        now = noon
        events = []
        let defaults = UserDefaults.standard
        for key in ["taskReminderSettings", "dailyPlan.globalSnoozeUntil", "dailyPlan.calendarPlans.v1",
                    "miniProgressItems", "miniProgressStartTimes", "dailyPlan.todayTaskIDs", "dailyPlan.recentlyProgressedTaskID", "dailyPlan.taskReminderDelays.v1"] {
            let value = defaults.object(forKey: key)
            restore.append { if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } }
            if key.hasPrefix("dailyPlan.") { defaults.removeObject(forKey: key) }
        }
        let settings = SettingsManager.shared, oldSettings = settings.settings
        let health = AppHealthState.shared
        let old = (health.storage, health.reminders, health.lifecycle, health.isUserSessionAvailable)
        let tasks = ReminderSyncEngine.shared.allTasks
        restore.append {
            settings.settings = oldSettings
            health.setStorage(old.0); health.setReminders(old.1); health.setLifecycle(old.2); health.setUserSessionAvailable(old.3)
            ReminderSyncEngine.shared.allTasks = tasks
        }
        settings.settings = SettingsModel()
        settings.settings.weekendMode = false
        settings.settings.behaviorTrackingEnabled = false
        health.setStorage(.ready(lastSuccess: noon)); health.setReminders(.ready(lastSuccess: noon))
        health.setLifecycle(.running); health.setUserSessionAvailable(true)
        alerts.closeAllPopups()
        confirmation.close()
        MiniProgressController.shared.closeAll()

        later = SmartLaterCoordinator(loadEvents: { [unowned self] _ in events }, nowProvider: { [unowned self] in now })
        let block = AvailabilityBlock(startDate: Calendar.current.startOfDay(for: noon),
            endDate: try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: noon)),
            taskTypeListIDs: [listID])
        scheduler = TaskScheduler(stateStore: UserDefaultsSchedulerStateStore(), stateMode: .memoryOnly,
                                  nowProvider: { [unowned self] in now },
                                  availabilityBlocks: { [block] }, smartLater: later)
    }

    override func tearDown() async throws {
        scheduler.stop()
        alerts.closeAllPopups()
        confirmation.close()
        MiniProgressController.shared.closeAll()
        restore.reversed().forEach { $0() }
        restore = []
        scheduler = nil; later = nil
    }

    private func task(_ name: String, importance: Double = 0.95) -> TaskItem {
        TaskItem(id: "\(name)-\(UUID().uuidString)", title: name, dueDate: now.addingTimeInterval(3 * 86_400), dueDateHasTime: true,
                 priorityAssessment: PriorityAssessment(importance: importance, urgency: 0.95), reminderListIdentifier: listID)
    }
    private func isReminding(_ task: TaskItem) -> Bool { alerts.popupHidesOnDeactivateForTesting(id: task.id) != nil }
    private func advance(_ minutes: Double) { now = now.addingTimeInterval(minutes * 60) }

    func testLaterQuietsTheTaskAndUndoBringsItsReminderBack() throws {
        let item = task("lab report"), other = task("other", importance: 0.5)
        ReminderSyncEngine.shared.allTasks = [item, other]
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(item))

        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        let slot = DateInterval(start: tomorrow, duration: 45 * 60)
        XCTAssertNil(scheduler.scheduleLater(slot, request: later.request(for: item, moving: nil), edits: [],
                                             popupID: item.id, fromKeyboard: false))
        alerts.closeAllPopups()
        XCTAssertTrue(confirmation.isVisible)
        XCTAssertFalse(alerts.hasBlockingPopup(), "The confirmation must not block other reminders")
        XCTAssertNil(plan.globalSnoozeUntil)

        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(other), "Another task must not appear right away")
        advance(6)
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(other), "Other reminders continue after a short pause")
        XCTAssertFalse(isReminding(item))
        alerts.closeAllPopups()

        confirmation.undo()
        XCTAssertFalse(confirmation.isVisible)
        XCTAssertEqual(plan.plannedCalendarBlocks, [])
        XCTAssertTrue(isReminding(item), "Undo brings the reminder back")
    }

    func testShortDelayReturnsWithoutAvailabilityOrPausingOtherTasks() {
        var delayed = task("delayed")
        delayed.reminderListIdentifier = "no-availability"
        let other = task("other", importance: 0.5)
        ReminderSyncEngine.shared.allTasks = [delayed, other]
        scheduler.delayReminders(for: delayed.id, until: now.addingTimeInterval(15 * 60))
        XCTAssertNil(plan.globalSnoozeUntil)
        XCTAssertEqual(DailyPlanManager().reminderDelays[delayed.id]?.until, now.addingTimeInterval(15 * 60),
                       "A restart keeps the delay")

        advance(6)
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(other))
        XCTAssertFalse(isReminding(delayed))
        alerts.closeAllPopups()
        advance(9)
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(delayed), "The chosen delay applies outside Availability")
        XCTAssertNil(plan.reminderDelays[delayed.id])
    }

    func testMissedSessionWaitsForTheEventThenRemindsOnce() async throws {
        // Exercises the old flow, which stays in the code for one release behind PlannerRetirement.
        PlannerRetirement.oldFlowsRetired = false
        defer { PlannerRetirement.oldFlowsRetired = true }
        let item = task("missed"), id = UUID().uuidString
        ReminderSyncEngine.shared.allTasks = [item]
        var block = DailyPlanBlock(task: item, startDate: now, durationMinutes: 30)
        block.id = id
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [block], deletions: []))
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(item), "The planned reminder appears first")

        events = [CalendarEventSnapshot(eventID: "e", calendarID: "c", calendarTitle: "Work", calendarColorHex: "#000000",
            title: "Team sync", location: nil, notes: nil, startDate: now.addingTimeInterval(20 * 60),
            endDate: now.addingTimeInterval(60 * 60), isAllDay: false, isFree: false, isOwnedSchedule: false,
            isOwnedAnchor: false, stableIdentity: nil)]
        advance(31)
        scheduler.evaluateNow()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(plan.scheduledBlock(id: id)?.state, .needsReplan)
        XCTAssertFalse(isReminding(item), "Neither a missed nor a regular reminder interrupts the event")

        advance(35)
        scheduler.evaluateNow()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(isReminding(item), "The missed session appears once the event is over")
        XCTAssertEqual(plan.missedBlocks(at: now), [])
        alerts.closeAllPopups()
        advance(2)
        scheduler.evaluateNow()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(isReminding(item), "The follow-up appears only once")
    }

    private func startTimer(_ task: TaskItem, blockID: String? = nil, minutes: Int = 30) {
        XCTAssertTrue(MiniProgressController.shared.show(title: task.title, id: task.id, progress: 0,
            estimatedMinutes: minutes, type: .task, plannedBlockID: blockID))
    }

    func testLateStartDoesNotDelayLaterPlannedReminders() {
        let late = task("late"), next = task("next"), third = task("third")
        ReminderSyncEngine.shared.allTasks = [late, next, third]
        let first = DailyPlanBlock(task: late, startDate: now, durationMinutes: 30)
        let second = DailyPlanBlock(task: next, startDate: now.addingTimeInterval(30 * 60), durationMinutes: 30)
        let last = DailyPlanBlock(task: third, startDate: now.addingTimeInterval(60 * 60), durationMinutes: 30)
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [first, second, last], deletions: []))
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(late))

        advance(20)
        startTimer(late, blockID: first.id)
        plan.markScheduledState(blockID: first.id, state: .started)
        alerts.closePopup(for: late.id)
        advance(9)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(next), "The next reminder must not appear early")
        advance(1)
        scheduler.evaluateNow()
        XCTAssertTrue(MiniProgressController.shared.hasActiveTaskWindow(), "The late task is still running")
        XCTAssertTrue(isReminding(next), "The next reminder appears at its planned time")
        XCTAssertFalse(isReminding(late))

        advance(30)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(next), "An unanswered reminder closes when its session ends")
        XCTAssertTrue(isReminding(third), "Later reminders also keep their planned times")
    }

    func testLaterDuringAnotherTaskMovesOnlyTheRemindedSession() throws {
        let late = task("late"), next = task("next")
        ReminderSyncEngine.shared.allTasks = [late, next]
        var first = DailyPlanBlock(task: late, startDate: now.addingTimeInterval(-30 * 60), durationMinutes: 30)
        first.state = .started
        let second = DailyPlanBlock(task: next, startDate: now, durationMinutes: 30)
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [first, second], deletions: []))
        startTimer(late, blockID: first.id)
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(next))

        let moving = try XCTUnwrap(plan.scheduledBlock(id: second.id))
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        XCTAssertNil(scheduler.scheduleLater(DateInterval(start: tomorrow, duration: 30 * 60),
            request: later.request(for: next, moving: moving), edits: [], popupID: next.id, fromKeyboard: false))
        XCTAssertEqual(plan.scheduledBlock(id: second.id)?.startDate, tomorrow)
        XCTAssertEqual(plan.scheduledBlock(id: first.id), first)
        XCTAssertTrue(MiniProgressController.shared.hasActiveTaskWindow(), "Moving the next task keeps the current timer running")
    }

    func testTheRunningTasksOwnSessionDoesNotHoldBackAnotherTask() {
        let running = task("running"), next = task("next")
        ReminderSyncEngine.shared.allTasks = [running, next]
        // Starting from Dashboard leaves the task's own session pending.
        let own = DailyPlanBlock(task: running, startDate: now, durationMinutes: 60)
        let other = DailyPlanBlock(task: next, startDate: now.addingTimeInterval(30 * 60), durationMinutes: 30)
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [own, other], deletions: []))
        startTimer(running, minutes: 60)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(running), "Don't remind about a task already in progress")
        advance(30)
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(next))
        XCTAssertFalse(isReminding(running))
    }

    func testARunningStepCountsAsWorkOnItsBigTask() {
        var step = task("step"), parent = task("parent")
        let identity = UUID()
        parent.hierarchy = .init(id: identity)
        step.hierarchy = .init(parentID: identity, parentTitle: parent.title)
        let next = task("next")
        ReminderSyncEngine.shared.allTasks = [parent, step, next]
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [
            DailyPlanBlock(task: parent, startDate: now, durationMinutes: 60),
            DailyPlanBlock(task: next, startDate: now.addingTimeInterval(30 * 60), durationMinutes: 30)
        ], deletions: []))
        startTimer(step)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(parent))
        advance(30)
        scheduler.evaluateNow()
        XCTAssertTrue(isReminding(next))
        XCTAssertFalse(isReminding(parent))
    }

    func testUnplannedRemindersStillWaitForTheRunningTimer() {
        let running = task("running"), other = task("other")
        ReminderSyncEngine.shared.allTasks = [running, other]
        startTimer(running)
        scheduler.evaluateNow()
        XCTAssertFalse(isReminding(other))
        XCTAssertFalse(isReminding(running))
    }

    func testConfirmationStaysOpenWhileInUseAndSitsAboveTheCompanion() async throws {
        let item = task("confirmation")
        ReminderSyncEngine.shared.allTasks = [item]
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        XCTAssertNil(scheduler.scheduleLater(DateInterval(start: start, duration: 1_800),
            request: later.request(for: item, moving: nil), edits: [], popupID: item.id, fromKeyboard: false))
        let model = try XCTUnwrap(confirmation.model)
        model.isHovering = true
        try await Task.sleep(nanoseconds: UInt64((LaterConfirmationController.visibleSeconds + 0.5) * 1_000_000_000))
        XCTAssertTrue(confirmation.isVisible)
        model.isHovering = false
        try await Task.sleep(nanoseconds: UInt64((LaterConfirmationController.visibleSeconds + 0.5) * 1_000_000_000))
        XCTAssertFalse(confirmation.isVisible || NSWorkspace.shared.isVoiceOverEnabled)

        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let companion = NSRect(x: 1298, y: 20, width: 122, height: 76)
        let frame = LaterConfirmationController.frame(height: 110, above: companion, in: screen)
        XCTAssertGreaterThanOrEqual(frame.minY, companion.maxY)
        XCTAssertTrue(screen.contains(frame))
        XCTAssertTrue(screen.contains(LaterConfirmationController.frame(height: 2_000, above: companion, in: screen)))
    }

    func testClickRechecksTheCalendarAndNeverTreatsAFailureAsFree() async throws {
        let item = task("recheck")
        ReminderSyncEngine.shared.allTasks = [item]
        var fails = false
        let coordinator = SmartLaterCoordinator(loadEvents: { [unowned self] _ in
            if fails { throw CocoaError(.fileReadUnknown) }
            return events
        }, nowProvider: { [unowned self] in now })
        let model = SmartLaterModel(), request = coordinator.request(for: item, moving: nil)
        XCTAssertEqual(model.suggestions(for: request, coordinator), LaterSuggestions(), "Nothing is offered while loading")
        await model.refresh(coordinator)
        let shown = try XCTUnwrap(model.suggestions(for: request, coordinator).slots.first)

        events = [CalendarEventSnapshot(eventID: "new", calendarID: "c", calendarTitle: "Work", calendarColorHex: "#000000",
            title: "New meeting", location: nil, notes: nil, startDate: shown.start, endDate: shown.end, isAllDay: false,
            isFree: false, isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)]
        var saves = 0
        let taken = await model.confirm(shown, for: request, coordinator) { saves += 1; return nil }
        XCTAssertNotNil(taken)
        XCTAssertEqual(saves, 0)
        let next = try XCTUnwrap(model.suggestions(for: request, coordinator).slots.first)
        XCTAssertNotEqual(next, shown)
        let accepted = await model.confirm(next, for: request, coordinator) { saves += 1; return nil }
        XCTAssertNil(accepted)
        XCTAssertEqual(saves, 1)

        fails = true
        let failed = await model.confirm(next, for: request, coordinator) { saves += 1; return nil }
        XCTAssertNotNil(failed)
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(model.suggestions(for: request, coordinator), LaterSuggestions())
        XCTAssertNotNil(model.notice(for: request, LaterSuggestions(), coordinator))
    }

    func testShortDelayMustEndBeforeThePlannedSession() {
        let block = DailyPlanBlock(task: task("planned"), startDate: now.addingTimeInterval(-600), durationMinutes: 30)
        XCTAssertNil(ReminderDelayRules.error(minutes: 19, block: block, now: now))
        XCTAssertNotNil(ReminderDelayRules.error(minutes: 20, block: block, now: now))
        XCTAssertNil(ReminderDelayRules.error(minutes: 600, block: nil, now: now))
    }
}
