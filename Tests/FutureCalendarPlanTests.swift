import XCTest
@testable import TaskReminder

final class FutureCalendarPlanTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c
    }
    private func date(_ offset: Int = 0, hour: Int = 10, minute: Int = 0) -> Date {
        let start = calendar.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: hour, minute: minute))!
        return calendar.date(byAdding: .day, value: offset, to: start)!
    }
    private func withManager(_ run: (DailyPlanManager, UserDefaults, @escaping (Date) -> Void, @escaping () -> Date) throws -> Void) rethrows {
        let suite = "FutureCalendarPlanTests.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: suite)!
        defer { isolated.removePersistentDomain(forName: suite) }
        var now = date(hour: 9)
        try run(DailyPlanManager(defaults: isolated, nowProvider: { now }, calendar: calendar), isolated, { now = $0 }, { now })
    }
    private func task(_ id: String = "task") -> TaskItem { TaskItem(id: id, title: id, dueDate: date(3)) }

    func testFortyFiveFutureDatesDoNotEvictTodayOrTomorrowAcrossRestart() throws {
        try withManager { manager, defaults, _, clock in
            let t = task()
            for offset in 0...45 {
                XCTAssertNil(manager.saveCalendarPlan([DailyPlanBlock(task: t, startDate: date(offset), durationMinutes: 30)], on: date(offset), tasks: [t]))
            }
            let restored = DailyPlanManager(defaults: defaults, nowProvider: clock, calendar: calendar)
            XCTAssertEqual(restored.plannedCalendarBlocks.count, 46)
            XCTAssertEqual(restored.calendarBlocks(on: date()).count, 1)
            XCTAssertEqual(restored.calendarBlocks(on: date(1)).count, 1)
            XCTAssertEqual(restored.calendarBlocks(on: date(45)).count, 1)
        }
    }
    func testCrossDayMoveIsOneRevisionAndInvalidMovePreservesBothDays() throws {
        try withManager { manager, _, _, _ in
            let t = task(), old = DailyPlanBlock(task: task(), startDate: date(), durationMinutes: 30)
            XCTAssertNil(manager.editCalendarBlock(old, replacing: nil, tasks: [t]))
            let revision = manager.calendarRevision
            var invalid = old; invalid.startDate = date(1, hour: 23, minute: 45)
            XCTAssertNotNil(manager.editCalendarBlock(invalid, replacing: old, tasks: [t]))
            XCTAssertEqual(manager.calendarRevision, revision)
            XCTAssertEqual(manager.calendarBlocks(on: date()), [old])
            XCTAssertTrue(manager.calendarBlocks(on: date(1)).isEmpty)
            var moved = old; moved.startDate = date(1)
            XCTAssertNil(manager.editCalendarBlock(moved, replacing: old, tasks: [t]))
            XCTAssertEqual(manager.calendarRevision, revision + 1)
            XCTAssertTrue(manager.calendarBlocks(on: date()).isEmpty)
            XCTAssertEqual(manager.calendarBlocks(on: date(1)), [moved])
            XCTAssertEqual(t.dueDate, date(3))
        }
    }
    func testMoveOntoDayWithAnotherSessionPreservesBothSessions() throws {
        try withManager { manager, _, _, _ in
            let t = task(), first = DailyPlanBlock(task: task(), startDate: date(), durationMinutes: 30)
            let second = DailyPlanBlock(task: t, startDate: date(1), durationMinutes: 60)
            XCTAssertNil(manager.saveCalendarPlan([first], on: first.startDate, tasks: [t]))
            XCTAssertNil(manager.saveCalendarPlan([second], on: second.startDate, tasks: [t]))
            var moved = first; moved.startDate = second.startDate
            XCTAssertNil(manager.editCalendarBlock(moved, replacing: first, tasks: [t]))
            XCTAssertTrue(manager.calendarBlocks(on: first.startDate).isEmpty)
            XCTAssertEqual(Set(manager.calendarBlocks(on: second.startDate).map(\.id)), [first.id, second.id])
        }
    }
    func testFuturePlanningDoesNotReviewTodayAndActivatesAfterMidnight() throws {
        try withManager { manager, _, set, _ in
            let t = task(), b = DailyPlanBlock(task: task(), startDate: date(1), durationMinutes: 30)
            XCTAssertNil(manager.editCalendarBlock(b, replacing: nil, tasks: [t]))
            XCTAssertFalse(manager.hasShownPlanToday)
            XCTAssertTrue(manager.todayTaskIDs.isEmpty)
            XCTAssertNil(manager.nextScheduledBlock(at: date()))
            set(date(1, hour: 9))
            XCTAssertEqual(manager.todayTaskIDs, [t.id])
            XCTAssertNil(manager.nextScheduledBlock(at: date(1, hour: 9)))
            XCTAssertEqual(manager.nextScheduledBlock(at: date(1)), b)
        }
    }
    func testFutureSessionsReserveOnlyTheirTasksAndMissedSessionsReleaseThem() throws {
        try withManager { manager, _, set, _ in
            let planned = task(), ordinary = task("ordinary")
            let b = DailyPlanBlock(task: planned, startDate: date(1), durationMinutes: 30)
            XCTAssertNil(manager.editCalendarBlock(b, replacing: nil, tasks: [planned, ordinary]))
            XCTAssertEqual(manager.automaticReminderTasks(from: [planned, ordinary], at: date()).map(\.id), [ordinary.id])
            set(date(1, hour: 11)); manager.reconcileCalendarPlan(tasks: [planned, ordinary], at: date(1, hour: 11))
            XCTAssertEqual(manager.automaticReminderTasks(from: [planned, ordinary], at: date(1, hour: 11)).count, 2)
        }
    }
    func testCompletionDeletionAndRemovalCleanAllFutureDates() throws {
        try withManager { manager, _, _, _ in
            var t = task()
            for offset in 1...3 {
                let b = DailyPlanBlock(task: t, startDate: date(offset), durationMinutes: 30)
                XCTAssertNil(manager.saveCalendarPlan([b], on: b.startDate, tasks: [t]))
            }
            t.isCompleted = true
            manager.reconcileCalendarPlan(tasks: [t], at: date())
            XCTAssertTrue(manager.plannedCalendarBlocks.allSatisfy { $0.state == .completed })
            manager.removeTaskID(t.id)
            XCTAssertTrue(manager.plannedCalendarBlocks.isEmpty)
        }
    }
    func testStaleEditsAndRunningFocusCannotBeMovedOrRemoved() throws {
        try withManager { manager, _, _, _ in
            let t = task(), b = DailyPlanBlock(task: task(), startDate: date(), durationMinutes: 30)
            XCTAssertNil(manager.editCalendarBlock(b, replacing: nil, tasks: [t]))
            manager.markScheduledState(taskID: t.id, state: .started)
            var moved = b; moved.startDate = date(1)
            XCTAssertNotNil(manager.editCalendarBlock(moved, replacing: b, tasks: [t]))
            let running = try XCTUnwrap(manager.scheduledBlock(for: t.id))
            XCTAssertNotNil(manager.editCalendarBlock(nil, replacing: running, tasks: [t]))
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.state, .started)
        }
    }
    func testSameTaskSessionsPersistAndMoveRemoveIndependentlyWithUndo() throws {
        try withManager { manager, defaults, _, clock in
            let t = task()
            let morning = DailyPlanBlock(task: t, startDate: date(), durationMinutes: 30)
            let afternoon = DailyPlanBlock(task: t, startDate: date(hour: 14), durationMinutes: 60)
            XCTAssertNotEqual(morning.id, afternoon.id)
            XCTAssertNil(manager.editCalendarBlock(morning, replacing: nil, tasks: [t]))
            XCTAssertNil(manager.editCalendarBlock(afternoon, replacing: nil, tasks: [t]))
            let restored = DailyPlanManager(defaults: defaults, nowProvider: clock, calendar: calendar)
            XCTAssertEqual(restored.calendarBlocks(on: date()), [morning, afternoon])
            var moved = afternoon; moved.startDate = date(hour: 15); moved.durationMinutes = 45
            XCTAssertNil(restored.editCalendarBlock(moved, replacing: afternoon, tasks: [t]))
            XCTAssertEqual(restored.calendarBlocks(on: date()), [morning, moved])
            XCTAssertNil(restored.editCalendarBlock(nil, replacing: morning, tasks: [t]))
            XCTAssertEqual(restored.calendarBlocks(on: date()), [moved])
            XCTAssertNil(restored.editCalendarBlock(morning, replacing: nil, tasks: [t]))
            XCTAssertEqual(restored.calendarBlocks(on: date()), [morning, moved])
            XCTAssertEqual(t.dueDate, date(3))
        }
    }

    func testNotificationsSnoozeAndStartedStateTargetExactSession() throws {
        try withManager { manager, _, set, _ in
            let t = task()
            let first = DailyPlanBlock(task: t, startDate: date(), durationMinutes: 60)
            let second = DailyPlanBlock(task: t, startDate: date(hour: 10, minute: 15), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([first, second], on: date(), tasks: [t]))
            set(date(hour: 10, minute: 15))
            manager.markScheduledNotification(second, at: date(hour: 10, minute: 15))
            XCTAssertNil(manager.scheduledBlock(id: first.id)?.lastNotifiedAt)
            XCTAssertNotNil(manager.scheduledBlock(id: second.id)?.lastNotifiedAt)
            XCTAssertTrue(manager.snoozeScheduledBlock(id: second.id, until: date(hour: 10, minute: 30)))
            XCTAssertNil(manager.scheduledBlock(id: first.id)?.snoozedUntil)
            XCTAssertEqual(manager.scheduledBlock(id: second.id)?.snoozedUntil, date(hour: 10, minute: 30))
            manager.markScheduledState(blockID: second.id, state: .started)
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.id, second.id)
            manager.markScheduledState(taskID: t.id, state: .needsReplan)
            XCTAssertEqual(manager.scheduledBlock(id: first.id)?.state, .pending)
            XCTAssertEqual(manager.scheduledBlock(id: second.id)?.state, .needsReplan)
        }
    }

    func testLaterSessionBecomesDueAfterEarlierSessionWasDelivered() throws {
        try withManager { manager, _, set, _ in
            let t = task()
            let first = DailyPlanBlock(task: t, startDate: date(), durationMinutes: 30)
            let second = DailyPlanBlock(task: t, startDate: date(hour: 14), durationMinutes: 30)
            XCTAssertNil(manager.saveCalendarPlan([first, second], on: date(), tasks: [t]))
            set(date()); manager.markScheduledNotification(first, at: date())
            set(date(hour: 14)); manager.reconcileCalendarPlan(tasks: [t], at: date(hour: 14))
            XCTAssertEqual(manager.nextScheduledBlock(at: date(hour: 14))?.id, second.id)
            XCTAssertEqual(manager.scheduledBlock(for: t.id)?.id, second.id)
            XCTAssertTrue(manager.snoozeScheduledTask(taskID: t.id, until: date(hour: 14, minute: 15)))
            XCTAssertNil(manager.scheduledBlock(id: first.id)?.snoozedUntil)
        }
    }

    func testLegacySessionIdentityIsStableAndPreservesDeliveryState() throws {
        let t = task()
        var block = DailyPlanBlock(task: t, startDate: date(), durationMinutes: 45)
        block.lastNotifiedAt = date(); block.snoozedUntil = date(hour: 10, minute: 15)
        let data = try JSONEncoder().encode(block)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "id")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let first = try JSONDecoder().decode(DailyPlanBlock.self, from: legacy)
        let second = try JSONDecoder().decode(DailyPlanBlock.self, from: legacy)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.lastNotifiedAt, block.lastNotifiedAt)
        XCTAssertEqual(first.snoozedUntil, block.snoozedUntil)
        XCTAssertEqual(try JSONDecoder().decode(DailyPlanBlock.self, from: JSONEncoder().encode(first)), first)
    }

    func testRunningSessionDoesNotPreventAddingOrEditingAnotherSession() throws {
        try withManager { manager, _, _, _ in
            let t = task()
            let first = DailyPlanBlock(task: t, startDate: date(), durationMinutes: 30)
            let second = DailyPlanBlock(task: t, startDate: date(hour: 14), durationMinutes: 30)
            XCTAssertNil(manager.editCalendarBlock(first, replacing: nil, tasks: [t]))
            manager.markScheduledState(blockID: first.id, state: .started)
            XCTAssertNil(manager.editCalendarBlock(second, replacing: nil, tasks: [t]))
            var moved = second; moved.startDate = date(hour: 15)
            XCTAssertNil(manager.editCalendarBlock(moved, replacing: second, tasks: [t]))
            XCTAssertEqual(manager.scheduledBlock(id: first.id)?.state, .started)
            XCTAssertNotNil(manager.editCalendarBlock(nil, replacing: manager.scheduledBlock(id: first.id), tasks: [t]))
            XCTAssertNil(manager.editCalendarBlock(nil, replacing: moved, tasks: [t]))
            XCTAssertEqual(manager.calendarBlocks(on: date()).count, 1)
        }
    }

}
