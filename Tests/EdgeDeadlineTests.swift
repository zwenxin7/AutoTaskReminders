import XCTest
@testable import TaskReminder

final class EdgeDeadlineTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }

    private func date(_ year: Int = 2026, _ month: Int = 11, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func finished(_ id: String, at date: Date) -> TaskItem {
        var task = TaskItem(id: id, isCompleted: true)
        task.completedAt = date
        return task
    }

    func testTodaySitsBetweenThreePastDaysAndSixUpcomingDays() {
        let now = date(2026, 11, 10, hour: 15)
        let tasks = [
            TaskItem(id: "earlier-today", dueDate: date(2026, 11, 10, hour: 9), dueDateHasTime: true),
            TaskItem(id: "last", dueDate: date(2026, 11, 16)),
            TaskItem(id: "outside", dueDate: date(2026, 11, 17)),
            TaskItem(id: "completed", dueDate: now, isCompleted: true),
            TaskItem(id: "undated")
        ]
        let days = EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(days.count, 10)
        XCTAssertEqual(days.first?.date, date(2026, 11, 7))
        XCTAssertEqual(days[3].date, date(2026, 11, 10))
        XCTAssertEqual(days[3].tasks.map(\.id), ["earlier-today"])
        XCTAssertEqual(days[9].tasks.map(\.id), ["last"])
        XCTAssertTrue((days[..<3] + days[4..<9]).allSatisfy { $0.rowCount == 0 })
    }

    func testLateTasksLeaveTodayAtMidnightAndNeverExpire() {
        let task = TaskItem(id: "task", dueDate: date(2026, 11, 10, hour: 9), dueDateHasTime: true)
        let evening = date(2026, 11, 10, hour: 23)
        XCTAssertNil(EdgeDeadlineRules.daysLate(task, now: evening, calendar: calendar))
        for (now, late) in [(date(2026, 11, 11), 1), (date(2026, 11, 13, hour: 23), 3),
                            (date(2026, 11, 14), 4), (date(2027, 11, 10), 365)] {
            let days = EdgeDeadlineRules.days(tasks: [task], now: now, calendar: calendar)
            XCTAssertEqual(days.reduce(0) { $0 + $1.rowCount }, 0)
            XCTAssertEqual(EdgeDeadlineRules.lateTasks([task, task], days: days, now: now, calendar: calendar).map(\.id), ["task"])
            XCTAssertTrue(EdgeDeadlineRules.otherTasks([task], days: days, now: now, calendar: calendar).isEmpty)
            XCTAssertEqual(EdgeDeadlineRules.daysLate(task, now: now, calendar: calendar), late)
        }
        let allDay = TaskItem(id: "all-day", dueDate: date(2026, 11, 10))
        XCTAssertNil(EdgeDeadlineRules.daysLate(allDay, now: evening, calendar: calendar))
        XCTAssertEqual(EdgeDeadlineRules.daysLate(allDay, now: date(2026, 11, 11), calendar: calendar), 1)
        XCTAssertEqual(EdgeDeadlineRules.daysLate(TaskItem(id: "dst", dueDate: date(2026, 3, 7)),
                                                  now: date(2026, 3, 9), calendar: calendar), 2)
    }

    func testOnlyPickedLateTasksAppearInTodayAndTheRestUsePriorityOrder() {
        let now = date(2026, 11, 10, hour: 12)
        let tasks = [
            TaskItem(id: "due-today", dueDate: now, priorityAssessment: .init(importance: 1, urgency: 1)),
            TaskItem(id: "older", dueDate: date(2026, 10, 1), priorityAssessment: .init(importance: 0.1, urgency: 0.1)),
            TaskItem(id: "important", dueDate: date(2026, 11, 9), priorityAssessment: .init(importance: 0.9, urgency: 0.1))
        ]
        var days = EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(days[3].tasks.map(\.id), ["due-today"])
        XCTAssertEqual(EdgeDeadlineRules.lateTasks(tasks, days: days, now: now, calendar: calendar).map(\.id), ["important", "older"])
        days = EdgeDeadlineRules.days(tasks: tasks, todayPicks: ["older"], now: now, calendar: calendar)
        XCTAssertEqual(days[3].tasks.map(\.id), ["older", "due-today"])
        XCTAssertEqual(EdgeDeadlineRules.lateTasks(tasks, days: days, now: now, calendar: calendar).map(\.id), ["important"])
    }

    func testTodayKeepsTheUsersOrderThenScheduledThenDueWithoutLosingAnyTask() {
        let now = date(2026, 11, 10, hour: 12)
        func block(_ id: String, _ start: Date, _ state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
            var block = DailyPlanBlock(task: TaskItem(id: id), startDate: start, durationMinutes: 30)
            block.state = state
            return block
        }
        let picks = EdgeDeadlineRules.todayPicks(focus: ["undated", "due-today", "gone"], blocks: [
            block("evening", date(2026, 11, 10, hour: 20)), block("missed", date(2026, 11, 10, hour: 9), .needsReplan),
            block("undated", date(2026, 11, 10, hour: 8)), block("finished", date(2026, 11, 10, hour: 7), .completed),
            block("tomorrow", date(2026, 11, 11, hour: 9))
        ], anchors: [], now: now, calendar: calendar)
        XCTAssertEqual(picks, ["undated", "due-today", "gone", "missed", "evening"])

        let tasks = [TaskItem(id: "undated"), TaskItem(id: "due-today", dueDate: now), TaskItem(id: "also-due", dueDate: now),
                     TaskItem(id: "missed", dueDate: date(2026, 10, 1)), TaskItem(id: "evening", dueDate: date(2026, 11, 12)),
                     TaskItem(id: "tomorrow", dueDate: date(2026, 10, 2)), TaskItem(id: "someday")]
        let days = EdgeDeadlineRules.days(tasks: tasks, todayPicks: picks, now: now, calendar: calendar)
        XCTAssertEqual(days[3].tasks.map(\.id), ["undated", "due-today", "missed", "evening", "also-due"])
        XCTAssertEqual(days[5].tasks.map(\.id), ["evening"], "It also stays on its due date")
        let late = EdgeDeadlineRules.lateTasks(tasks, days: days, now: now, calendar: calendar).map(\.id)
        let other = EdgeDeadlineRules.otherTasks(tasks, days: days, now: now, calendar: calendar).map(\.id)
        XCTAssertEqual(late, ["tomorrow"])
        XCTAssertEqual(other, ["someday"])
        XCTAssertEqual(Set(days.flatMap(\.tasks).map(\.id) + late + other), Set(tasks.map(\.id)), "Every task is listed")
    }

    func testFinishedTasksStayOnTheDayTheyWereFinished() {
        let now = date(2026, 11, 10, hour: 15)
        var dueLater = finished("due-later", at: date(2026, 11, 10, hour: 14))
        dueLater.dueDate = date(2026, 11, 13)
        var wasLate = finished("was-late", at: date(2026, 11, 10, hour: 9))
        wasLate.dueDate = date(2026, 10, 1)
        let completed = [wasLate, dueLater, finished("edge", at: date(2026, 11, 7)),
                         finished("too-old", at: date(2026, 11, 6, hour: 23)),
                         finished("future", at: date(2026, 11, 11)), TaskItem(id: "no-date", isCompleted: true)]
        let days = EdgeDeadlineRules.days(tasks: [], completed: completed, now: now, calendar: calendar)
        XCTAssertEqual(days[3].completed.map(\.id), ["due-later", "was-late"])
        XCTAssertEqual(days[0].completed.map(\.id), ["edge"])
        XCTAssertEqual(days.reduce(0) { $0 + $1.rowCount }, 3)
        let tomorrow = EdgeDeadlineRules.days(tasks: [], completed: completed, now: date(2026, 11, 11), calendar: calendar)
        XCTAssertEqual(tomorrow[2].completed.map(\.id), ["due-later", "was-late"])
    }

    func testReopenedTasksShowOnceAndRepeatedCompletionsStaySeparate() {
        let now = date(2026, 11, 10, hour: 15)
        let completed = [finished("reopened", at: now), finished("repeat", at: now),
                         finished("repeat", at: now.addingTimeInterval(-60)), finished("repeat", at: now)]
        let today = EdgeDeadlineRules.days(tasks: [TaskItem(id: "reopened", dueDate: now)], completed: completed,
                                           now: now, calendar: calendar)[3]
        XCTAssertEqual(today.tasks.map(\.id), ["reopened"])
        XCTAssertEqual(today.completed.map(\.id), ["repeat", "repeat"])
        XCTAssertEqual(Set(today.completed.map(\.edgeRowID)).count, 2)
    }

    func testLateTasksUseTheEarliestUnfinishedSessionIncludingSteps() {
        let now = date(2026, 11, 10, hour: 12)
        func block(_ id: String, _ start: Date, _ state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
            var block = DailyPlanBlock(task: TaskItem(id: id), startDate: start, durationMinutes: 60)
            block.state = state
            return block
        }
        let sessions = EdgeDeadlineRules.nextSessions(blocks: [
            block("task", date(2026, 11, 10, hour: 9)),
            block("task", date(2026, 11, 10, hour: 13), .needsReplan),
            block("task", date(2026, 11, 12)), block("task", date(2026, 11, 11)),
            block("step", date(2026, 11, 10, hour: 16)), block("done-step", date(2026, 11, 10, hour: 14)),
            block("running", now.addingTimeInterval(-600), .started)
        ], anchors: [], now: now)
        XCTAssertEqual(sessions["task"]?.start, date(2026, 11, 11))
        XCTAssertNotNil(sessions["task"]?.blockID)
        XCTAssertEqual(sessions["running"]?.start, now.addingTimeInterval(-600))
        XCTAssertNil(sessions["running"]?.blockID, "A started session can't be moved")
        var parent = TaskItem(id: "task")
        parent.steps = [TaskItem(id: "step"), TaskItem(id: "done-step", isCompleted: true)]
        XCTAssertEqual(EdgeDeadlineRules.nextSession(for: parent, in: sessions)?.start, date(2026, 11, 10, hour: 16))
        XCTAssertNil(EdgeDeadlineRules.nextSession(for: TaskItem(id: "unplanned"), in: sessions))
        let labels = [date(2026, 11, 10, hour: 16), date(2026, 11, 11), date(2026, 11, 17)]
            .map { EdgeDeadlineRules.sessionLabel($0, now: now, calendar: calendar) }
        XCTAssertEqual(Set(labels).count, 3)
        XCTAssertTrue(labels[0].contains("00"), "A session today shows its time")
        XCTAssertTrue(labels[2].contains("17"), "A session next week shows its date, not a repeated weekday")
    }

    func testDateOnlyTasksFollowTimedDeadlinesAndIDsBreakTies() {
        let day = date(2026, 11, 10)
        let tasks = [
            TaskItem(id: "all-day", dueDate: day),
            TaskItem(id: "b", dueDate: day.addingTimeInterval(3600), dueDateHasTime: true),
            TaskItem(id: "a", dueDate: day.addingTimeInterval(3600), dueDateHasTime: true),
            TaskItem(id: "a", dueDate: day.addingTimeInterval(7200), dueDateHasTime: true)
        ]
        let result = EdgeDeadlineRules.days(tasks: tasks, now: day, calendar: calendar)
        XCTAssertEqual(result[3].tasks.map(\.id), ["a", "b", "all-day"])
    }

    func testCalendarDaysCrossMonthYearAndDaylightSavingBoundaries() {
        for start in [date(2026, 12, 28), date(2026, 3, 7), date(2026, 10, 31)] {
            let days = EdgeDeadlineRules.days(tasks: [], now: start, calendar: calendar)
            XCTAssertEqual(Set(days.map(\.id)).count, 10)
            for offset in -3...6 {
                XCTAssertEqual(days[offset + 3].date, calendar.date(byAdding: .day, value: offset, to: start))
            }
        }
    }

    func testSnapshotReflectsProgressMovesAndDeletionWithoutTruncatingDenseDays() {
        let now = date(2026, 11, 10)
        var tasks = (0..<100).map { TaskItem(id: "task-\($0)", dueDate: now) }
        XCTAssertEqual(EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)[3].tasks.count, 100)
        tasks[0].progress = 0.5
        tasks[0].dueDate = date(2026, 11, 11)
        tasks.removeLast()
        let days = EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(days[3].tasks.count, 98)
        XCTAssertEqual(days[4].tasks.first?.progress, 0.5)
    }

    private func overview(_ viewport: CGFloat, _ unfinished: Int, _ finished: Int = 0) -> EdgeDeadlineLayout.Overview {
        EdgeDeadlineLayout.overview(viewportHeight: viewport, unfinishedToday: unfinished, finishedToday: finished)
    }

    func testTodayGrowsWhileOtherVisibleDaysStayEqualAndReadable() {
        for count in 0...3 {
            XCTAssertEqual(overview(700, count), .init(todayRows: count, todayHeight: 100, dayHeight: 100))
        }
        for count in 0...13 {
            let layout = overview(896, count)
            XCTAssertEqual(layout.todayRows, count)
            XCTAssertGreaterThanOrEqual(layout.dayHeight, 85)
            XCTAssertEqual(layout.todayHeight + 6 * layout.dayHeight, 896, accuracy: 0.001,
                           "Today stays centered with three days on each side")
        }
        XCTAssertEqual(overview(896, 13).todayHeight, 365)
    }

    func testFinishedRowsAreHiddenBeforeAnyUnfinishedRow() {
        XCTAssertEqual(overview(896, 10, 8).todayRows, 13)
        XCTAssertEqual(overview(896, 20, 8), .init(todayRows: 20, todayHeight: 561, dayHeight: 85))
        XCTAssertEqual(overview(100, 5, 5), .init(todayRows: 5, todayHeight: 141, dayHeight: 85))
        XCTAssertEqual(overview(100, 0, 5).todayRows, 3)
        for invalid in [CGFloat.nan, .infinity, -10] {
            XCTAssertEqual(overview(invalid, 0), .init(todayRows: 0, todayHeight: 85, dayHeight: 85))
        }
    }

    func testFramesUseTheTargetDisplayIncludingNegativeAndVerticalOrigins() {
        for screen in [NSRect(x: -1728, y: 0, width: 1728, height: 1080),
                       NSRect(x: 0, y: 1080, width: 1440, height: 900),
                       NSRect(x: 0, y: 0, width: 200, height: 300)] {
            let drawer = EdgeDeadlineLayout.drawerFrame(in: screen)
            XCTAssertTrue(screen.contains(drawer))
            XCTAssertEqual(drawer.minX, screen.minX + min(8, screen.width / 4))
            let handle = EdgeDeadlineLayout.handleFrame(in: screen)
            XCTAssertEqual(handle.minX, screen.minX)
            XCTAssertEqual(handle.midY, screen.midY)
        }
    }

    func testProgressHasSafeFillBounds() {
        XCTAssertEqual(EdgeDeadlineRules.progress(-0.5), 0)
        XCTAssertEqual(EdgeDeadlineRules.progress(0.5), 0.5)
        XCTAssertEqual(EdgeDeadlineRules.progress(1.5), 1)
        XCTAssertEqual(EdgeDeadlineRules.progress(.nan), 0)
        XCTAssertEqual(EdgeDeadlineRules.progress(.infinity), 0)
    }
}

@MainActor
final class EdgeDeadlineActionTests: XCTestCase {
    private func readyHealth() -> AppHealthState {
        AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()), lifecycle: .running)
    }

    func testStartResolvesTheLatestTaskAndHandsItToTheExistingSessionOwner() {
        var latest = TaskItem(id: "task", title: "Original", progress: 0.1)
        var received: [TaskItem] = []
        let controller = EdgeDeadlinesWindowController(health: readyHealth(),
            lookupTask: { $0 == latest.id ? latest : nil },
            performStart: { received.append($0); return true }, screens: { [] })
        latest.title = "Saved elsewhere"
        latest.progress = 0.6
        controller.presentation.isPresented = true
        XCTAssertTrue(controller.startTask(id: "task"))
        XCTAssertEqual(received.map(\.title), ["Saved elsewhere"])
        XCTAssertEqual(received.first?.progress, 0.6)
        XCTAssertFalse(controller.presentation.isPresented)
        XCTAssertNil(controller.presentation.actionError)
    }

    func testDeletedAndCompletedTasksNeverStartAStaleSnapshot() {
        let completed = TaskItem(id: "done", isCompleted: true)
        var starts = 0
        let controller = EdgeDeadlinesWindowController(health: readyHealth(),
            lookupTask: { $0 == "done" ? completed : nil },
            performStart: { _ in starts += 1; return true }, screens: { [] })
        XCTAssertFalse(controller.startTask(id: "deleted"))
        XCTAssertFalse(controller.startTask(id: "done"))
        XCTAssertEqual(starts, 0)
        XCTAssertNotNil(controller.presentation.actionError)
    }

    func testFailedStartKeepsTheDrawerOpenAndReportsTheFailure() {
        let controller = EdgeDeadlinesWindowController(health: readyHealth(),
            lookupTask: { TaskItem(id: $0) }, performStart: { _ in false },
            failureMessage: { "The session could not be saved" }, screens: { [] })
        controller.presentation.isPresented = true
        XCTAssertFalse(controller.startTask(id: "task"))
        XCTAssertTrue(controller.presentation.isPresented)
        XCTAssertEqual(controller.presentation.actionError, "The session could not be saved")
    }

    func testSleepAndLoadingPreventTaskStarts() {
        let health = readyHealth()
        var starts = 0
        let controller = EdgeDeadlinesWindowController(health: health,
            lookupTask: { TaskItem(id: $0) }, performStart: { _ in starts += 1; return true }, screens: { [] })
        health.setLifecycle(.sleeping)
        XCTAssertFalse(controller.startTask(id: "task"))
        health.setLifecycle(.running)
        health.setReminders(.starting)
        XCTAssertFalse(controller.startTask(id: "task"))
        XCTAssertEqual(starts, 0)
    }
}

@MainActor
final class EdgeDeadlineWindowTests: XCTestCase {
    func testHandlePanelsStayPassiveAndHideAcrossSleepAndStop() async throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Requires a WindowServer display") }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let health = AppHealthState(storage: .ready(lastSuccess: Date()), reminders: .ready(lastSuccess: Date()), lifecycle: .running)
        let controller = EdgeDeadlinesWindowController(health: health,
            lookupTask: { _ in nil }, performStart: { _ in false },
            pointerState: { .init(location: NSPoint(x: 10_000_000, y: 10_000_000)) })
        controller.start()
        defer { controller.stop() }
        let handles = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }
        XCTAssertEqual(handles.count, NSScreen.screens.count)
        for panel in handles {
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(panel.canBecomeMain)
            XCTAssertEqual(panel.level, .floating)
            XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
            XCTAssertTrue(panel.isVisible)
        }
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        health.setLifecycle(.sleeping)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(handles.allSatisfy { !$0.isVisible })
        health.setLifecycle(.running)
        try await Task.sleep(nanoseconds: 30_000_000)
        // Returning from sleep uses new handles, which join every Space again.
        let woken = NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
        XCTAssertEqual(woken.count, NSScreen.screens.count)
        XCTAssertTrue(woken.allSatisfy { panel in !handles.contains { $0 === panel } })
        controller.handleActiveSpaceChange()
        controller.stop()
        try await Task.sleep(nanoseconds: 1_400_000_000)
        XCTAssertTrue((handles + woken).allSatisfy { !$0.isVisible }, "Queued recovery must not restore stopped edge panels")
    }
}
