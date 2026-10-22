import XCTest
@testable import TaskReminder

final class DailyCalendarPlanTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c
    }
    private func date(_ hour: Int, _ minute: Int = 0, day: Int = 14, month: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    private func task(_ id: String = "task", list: String = "study") -> TaskItem {
        TaskItem(id: id, title: id, dueDate: date(0, day: 16), priority: .low, category: .wantTo, reminderListIdentifier: list)
    }
    private func withManager(_ body: (DailyPlanManager, UserDefaults, @escaping () -> Date, @escaping (Date) -> Void) throws -> Void) throws {
        let suite = "DailyCalendarPlanTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = date(9)
        let get = { now }, set: (Date) -> Void = { now = $0 }
        try body(DailyPlanManager(defaults: defaults, nowProvider: get, calendar: calendar), defaults, get, set)
    }

    func testConfirmationPersistsAcrossRestartAndKeepsDeadlineIndependent() throws {
        try withManager { manager, defaults, clock, set in
            let t = task(), b = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 45)
            XCTAssertNil(manager.nextScheduledBlock(at: date(10)), "An unconfirmed draft cannot trigger")
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            XCTAssertNil(manager.nextScheduledBlock(at: date(9,59)))
            set(date(10))
            XCTAssertEqual(manager.nextScheduledBlock(at: clock())?.taskID, t.id)
            manager.markScheduledNotification(b, at: clock())
            let restored = DailyPlanManager(defaults: defaults, nowProvider: clock, calendar: calendar)
            XCTAssertNil(restored.nextScheduledBlock(at: date(10,5)), "Repeated ticks and restarts do not repeat delivery")
            XCTAssertNil(restored.saveCalendarPlan([b], on: date(9), tasks: [t]))
            XCTAssertNil(restored.nextScheduledBlock(at: date(10,10)), "Unchanged confirmation preserves delivery state")
            XCTAssertEqual(t.dueDate, date(0, day: 16))
            XCTAssertEqual(restored.scheduledBlock(for: t.id)?.durationMinutes, 45)
        }
    }

    func testSnoozeStaysInsideWindowAndOnlyExplicitSnoozeRetriggers() throws {
        try withManager { manager, _, clock, set in
            let t = task(), b = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            set(date(10)); manager.markScheduledNotification(b, at: clock())
            XCTAssertFalse(manager.snoozeScheduledTask(taskID: t.id, until: date(10,30)))
            XCTAssertTrue(manager.snoozeScheduledTask(taskID: t.id, until: date(10,10)))
            XCTAssertNil(manager.nextScheduledBlock(at: date(10,9)))
            set(date(10,10)); XCTAssertEqual(manager.nextScheduledBlock(at: clock())?.taskID, t.id)
            manager.markScheduledNotification(b, at: clock())
            XCTAssertNil(manager.nextScheduledBlock(at: date(10,15)))
            XCTAssertNil(manager.nextScheduledBlock(at: date(9,59)), "A backward clock does not deliver early")
            XCTAssertNil(manager.nextScheduledBlock(at: date(10,30)), "End boundary is exclusive")
            manager.reconcileCalendarPlan(tasks: [t], at: date(10,30))
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.state, .needsReplan)
        }
    }

    func testLateWakeAndBlockedExpiryThenReschedule() throws {
        try withManager { manager, _, _, set in
            let t = task(), b = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 45)
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            XCTAssertNotNil(manager.nextScheduledBlock(at: date(10,20)), "Late wake inside the window can remind")
            manager.reconcileCalendarPlan(tasks: [t], at: date(10,45))
            XCTAssertNil(manager.nextScheduledBlock(at: date(10,45)), "A window missed during a blocker does not fire stale")
            set(date(10,45))
            let moved = DailyPlanBlock(task: t, startDate: date(11), durationMinutes: 60)
            XCTAssertNil(manager.saveCalendarPlan([moved], on: date(9), tasks: [t]))
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.state, .pending)
            XCTAssertNotNil(manager.nextScheduledBlock(at: date(11)))
        }
    }

    func testManualPlanIgnoresAvailabilityTypesCalendarAndTaskCap() throws {
        try withManager { manager, _, _, _ in
            var tasks = (0..<8).map { task("task-\($0)", list: $0.isMultiple(of: 2) ? "career" : "study") }
            tasks[0].reminderListIdentifier = nil
            let blocks = tasks.enumerated().map {
                DailyPlanBlock(task: $0.element, startDate: date(18).addingTimeInterval(Double($0.offset) * 1800), durationMinutes: 30)
            }
            XCTAssertNil(manager.saveCalendarPlan(blocks, on: date(9), tasks: tasks))
            XCTAssertEqual(manager.calendarBlocks(on: date(9)).count, 8)
            XCTAssertEqual(manager.todayTaskIDs.count, 8)
            manager.reconcileCalendarPlan(tasks: tasks, at: date(18))
            XCTAssertEqual(manager.nextScheduledBlock(at: date(18))?.taskID, tasks[0].id)
            XCTAssertTrue(manager.calendarBlocks(on: date(9)).allSatisfy { $0.state == .pending })
        }
    }

    func testInvalidManualPlanPreservesPreviousPlanAtomically() throws {
        try withManager { manager, _, _, _ in
            let t = task(), b = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 45)
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            XCTAssertNotNil(manager.saveCalendarPlan([b,b], on: date(9), tasks: [t]))
            let second = task("second")
            let overlap = DailyPlanBlock(task: second, startDate: date(10,30), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([b,overlap], on: date(9), tasks: [t,second]), "Manual overlaps are allowed")
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            let past = DailyPlanBlock(task: t, startDate: date(8), durationMinutes: 30)
            XCTAssertNotNil(manager.saveCalendarPlan([past], on: date(9), tasks: [t]))
            let midnight = DailyPlanBlock(task: t, startDate: date(23,45), durationMinutes: 30)
            XCTAssertNotNil(manager.saveCalendarPlan([midnight], on: date(9), tasks: [t]))
            XCTAssertEqual(manager.calendarBlocks(on: date(9)), [b])
            let adjacent = DailyPlanBlock(task: second, startDate: date(10,45), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([b,adjacent], on: date(9), tasks: [t,second]))
        }
    }

    func testTaskCompletionAndDeletionReconcileWithoutCancellingManualPlans() throws {
        try withManager { manager, _, _, set in
            var t = task(); let b = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 45)
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            manager.reconcileCalendarPlan(tasks: [t], at: date(10))
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.state, .pending)
            let moved = DailyPlanBlock(task: t, startDate: date(11), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([moved], on: date(9), tasks: [t]))
            manager.markScheduledState(taskID: t.id, state: .started)
            XCTAssertNotNil(manager.saveCalendarPlan([], on: date(9), tasks: [t]), "Cannot remove a running focus session")
            XCTAssertNil(manager.nextScheduledBlock(at: date(11,5)))
            XCTAssertNotNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]), "Cannot move a running focus session")
            t.isCompleted = true; manager.reconcileCalendarPlan(tasks: [t], at: date(11,5))
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.state, .completed)
            manager.reconcileCalendarPlan(tasks: [], at: date(11,10))
            XCTAssertTrue(manager.hasCalendarPlanToday, "An empty plan remains saved while automatic reminders can continue")
            XCTAssertTrue(manager.calendarBlocks(on: date(9)).isEmpty)
            set(date(9, day: 15)); XCTAssertFalse(manager.hasCalendarPlanToday)
            XCTAssertNotNil(manager.calendarPlan(on: date(9)), "Past plans remain visible in Calendar")
        }
    }

    func testTimeZoneChangeStopsDeliveryWithoutFallingBackToLegacyPool() throws {
        try withManager { manager, defaults, clock, _ in
            let t = task(), b = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 45)
            XCTAssertNil(manager.saveCalendarPlan([b], on: date(9), tasks: [t]))
            var changedCalendar = calendar; changedCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            let changed = DailyPlanManager(defaults: defaults, nowProvider: clock, calendar: changedCalendar)
            XCTAssertTrue(changed.hasCalendarPlanToday)
            XCTAssertNil(changed.nextScheduledBlock(at: date(10)))
            changed.reconcileCalendarPlan(tasks: [t], at: date(10))
            XCTAssertEqual(changed.scheduledBlock(for: t.id)?.state, .needsReplan)
        }
    }

    func testAutomaticRemindersResumeInUnplannedGapsAndEmptyPlans() throws {
        try withManager { manager, _, clock, set in
            let planned = task("planned"), ordinary = task("ordinary")
            let block = DailyPlanBlock(task: planned, startDate: date(10), durationMinutes: 30)
            let tasks = [planned, ordinary]
            XCTAssertNil(manager.saveCalendarPlan([block], on: date(9), tasks: tasks))
            XCTAssertEqual(manager.automaticReminderTasks(from: tasks, at: date(9)).map(\.id), [ordinary.id])
            XCTAssertFalse(manager.hasActiveCalendarBlock(at: date(9,59)))
            XCTAssertTrue(manager.hasActiveCalendarBlock(at: date(10)))
            set(date(10)); manager.markScheduledNotification(block, at: clock())
            XCTAssertNil(manager.nextScheduledBlock(at: date(10,5)))
            XCTAssertTrue(manager.automaticReminderTasks(from: tasks, at: date(10,5)).isEmpty)
            XCTAssertFalse(manager.hasActiveCalendarBlock(at: date(10,30)))
            XCTAssertEqual(manager.automaticReminderTasks(from: tasks, at: date(10,30)).count, 2)
            XCTAssertNil(manager.saveCalendarPlan([], on: date(9), tasks: tasks))
            XCTAssertEqual(manager.automaticReminderTasks(from: tasks, at: date(10,10)).count, 2)
        }
    }

    func testStartedBlockReservesItsWindowButCompletedBlockReleasesIt() throws {
        try withManager { manager, _, _, _ in
            let planned = task(), ordinary = task("ordinary")
            let block = DailyPlanBlock(task: planned, startDate: date(10), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([block], on: date(9), tasks: [planned,ordinary]))
            manager.markScheduledState(taskID: planned.id, state: .started)
            XCTAssertTrue(manager.hasActiveCalendarBlock(at: date(10,5)))
            XCTAssertTrue(manager.automaticReminderTasks(from: [ordinary], at: date(10,5)).isEmpty)
            manager.markScheduledState(taskID: planned.id, state: .completed)
            XCTAssertFalse(manager.hasActiveCalendarBlock(at: date(10,5)))
            XCTAssertEqual(manager.automaticReminderTasks(from: [ordinary], at: date(10,5)).map(\.id), [ordinary.id])
        }
    }

    func testPlannedReminderPrecedesClassificationAndAutomaticActiveHours() {
        for hasPending in [false, true] {
            for active in [false, true] {
                XCTAssertEqual(TaskSchedulerTickPolicy.action(hasPendingClassification: hasPending, hasBlockingPopup: false, isWithinActiveTime: active, isInDND: false, hasPlannedReminder: true), .presentPlannedReminder)
                XCTAssertEqual(TaskSchedulerTickPolicy.action(hasPendingClassification: hasPending, hasBlockingPopup: true, isWithinActiveTime: active, isInDND: false, hasPlannedReminder: true), .waitForBlockingPopup)
                XCTAssertEqual(TaskSchedulerTickPolicy.action(hasPendingClassification: hasPending, hasBlockingPopup: false, isWithinActiveTime: active, isInDND: true, hasPlannedReminder: true), .stopForSchedule)
            }
        }
    }

    func testPixelDragCommitsOnlyQuarterHourChangesAndKeepsDuration() throws {
        try withManager { manager, _, _, _ in
            let t = task()
            let original = DailyPlanBlock(task: t, startDate: date(10), durationMinutes: 45)
            XCTAssertNil(manager.saveCalendarPlan([original], on: date(9), tasks: [t]))
            for pixels in [-17.5, -4, 0, 4, 17.5, 33.25] {
                let minutes = DailyPlanRules.snappedMinutes(pixels / 64 * 60)
                XCTAssertEqual(minutes % 15, 0, "Pointer precision must not leak into the saved schedule")
                var moved = original
                moved.startDate = moved.startDate.addingTimeInterval(Double(minutes) * 60)
                XCTAssertNil(manager.saveCalendarPlan([moved], on: date(9), tasks: [t]))
                XCTAssertEqual(manager.scheduledBlock(for: t.id)?.durationMinutes, 45)
                XCTAssertEqual(manager.scheduledBlock(for: t.id)?.startDate, moved.startDate)
            }
            XCTAssertEqual(DailyPlanRules.snappedMinutes(4 / 64.0 * 60), 0)
            XCTAssertEqual(DailyPlanRules.snappedMinutes(17.5 / 64 * 60), 15)
            XCTAssertEqual(DailyPlanRules.snappedMinutes(-17.5 / 64 * 60), -15)
        }
    }

    func testOverlappingBlocksUseSeparateColumnsAndReuseFreeSpace() {
        let a = DailyPlanBlock(task: task("a"), startDate: date(10), durationMinutes: 60)
        let b = DailyPlanBlock(task: task("b"), startDate: date(10,30), durationMinutes: 60)
        let c = DailyPlanBlock(task: task("c"), startDate: date(11), durationMinutes: 60)
        let d = DailyPlanBlock(task: task("d"), startDate: date(12), durationMinutes: 30)
        let columns = DailyPlanRules.columns(for: [d,c,b,a])
        XCTAssertEqual(columns[a.id]?.count, 2)
        XCTAssertEqual(columns[b.id]?.count, 2)
        XCTAssertEqual(columns[c.id]?.count, 2)
        XCTAssertNotEqual(columns[a.id]?.index, columns[b.id]?.index)
        XCTAssertNotEqual(columns[b.id]?.index, columns[c.id]?.index)
        XCTAssertEqual(columns[a.id]?.index, columns[c.id]?.index)
        XCTAssertEqual(columns[d.id]?.count, 1)
        XCTAssertTrue(DailyPlanRules.columns(for: []).isEmpty)
    }

    func testRecurringEventsUseTheSameExceptionAndOvernightExpansion() {
        let event = ScheduleEvent(title: "Weekly", startDate: date(23, day: 7), endDate: date(1, day: 8), recurrence: .weekly)
        let occurrences = CalendarScheduleRules.occurrences(events: [event], exceptions: [], on: date(9), calendar: calendar)
        XCTAssertEqual(occurrences.first?.startDate, date(23))
        XCTAssertEqual(occurrences.first?.endDate, date(1, day: 15))
        let exception = ScheduleEventException(id: UUID(), scheduleEventID: event.id, originalStartDate: date(23), kind: .cancelled, createdAt: date(9))
        XCTAssertTrue(CalendarScheduleRules.occurrences(events: [event], exceptions: [exception], on: date(9), calendar: calendar).isEmpty)
        let t = task()
        XCTAssertNil(DailyPlanRules.validation(DailyPlanBlock(task: t, startDate: date(9, day: 1, month: 11), durationMinutes: 45), task: t, on: date(9, day: 1, month: 11), calendar: calendar))
    }
}
