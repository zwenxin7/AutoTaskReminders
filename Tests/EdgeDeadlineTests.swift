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

    func testIncludesEarlierTodayButNotEarlierDaysOrTheEighthDay() {
        let now = date(2026, 11, 10, hour: 15)
        let tasks = [
            TaskItem(id: "earlier-today", dueDate: date(2026, 11, 10, hour: 9), dueDateHasTime: true),
            TaskItem(id: "yesterday", dueDate: date(2026, 11, 9)),
            TaskItem(id: "last", dueDate: date(2026, 11, 16)),
            TaskItem(id: "outside", dueDate: date(2026, 11, 17)),
            TaskItem(id: "completed", dueDate: now, isCompleted: true),
            TaskItem(id: "undated")
        ]
        let days = EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days[0].tasks.map(\.id), ["earlier-today"])
        XCTAssertEqual(days[6].tasks.map(\.id), ["last"])
        XCTAssertTrue(days[1..<6].allSatisfy { $0.tasks.isEmpty })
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
        XCTAssertEqual(result[0].tasks.map(\.id), ["a", "b", "all-day"])
    }

    func testSevenCalendarDaysCrossMonthYearAndDaylightSavingBoundaries() {
        for start in [date(2026, 12, 28), date(2026, 3, 7), date(2026, 10, 31)] {
            let days = EdgeDeadlineRules.days(tasks: [], now: start, calendar: calendar)
            XCTAssertEqual(Set(days.map(\.id)).count, 7)
            for offset in 0..<7 {
                XCTAssertEqual(days[offset].date, calendar.date(byAdding: .day, value: offset, to: start))
            }
        }
    }

    func testSnapshotReflectsProgressMovesAndDeletionWithoutTruncatingDenseDays() {
        let now = date(2026, 11, 10)
        var tasks = (0..<100).map { TaskItem(id: "task-\($0)", dueDate: now) }
        XCTAssertEqual(EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)[0].tasks.count, 100)
        tasks[0].progress = 0.5
        tasks[0].dueDate = date(2026, 11, 11)
        tasks.removeLast()
        let days = EdgeDeadlineRules.days(tasks: tasks, now: now, calendar: calendar)
        XCTAssertEqual(days[0].tasks.count, 98)
        XCTAssertEqual(days[1].tasks.first?.progress, 0.5)
    }

    func testEqualDayGeometryRetainsBlankSpaceAndExpandedRowsGrow() {
        let baseline = EdgeDeadlineLayout.dayHeight(viewportHeight: 700, taskCount: 0, expanded: false)
        for count in [0, 1, 2, 3, 12, 100] {
            XCTAssertEqual(EdgeDeadlineLayout.dayHeight(viewportHeight: 700, taskCount: count, expanded: false), baseline)
        }
        XCTAssertEqual(baseline, 100)
        XCTAssertEqual(EdgeDeadlineLayout.dayHeight(viewportHeight: 100, taskCount: 3, expanded: false), 85)
        XCTAssertEqual(EdgeDeadlineLayout.dayHeight(viewportHeight: 700, taskCount: 12, expanded: true), 337)
        XCTAssertEqual(EdgeDeadlineLayout.dayHeight(viewportHeight: .nan, taskCount: 0, expanded: false), 85)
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
        XCTAssertTrue(handles.allSatisfy { $0.isVisible })
        controller.handleActiveSpaceChange()
        controller.stop()
        try await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertTrue(handles.allSatisfy { !$0.isVisible }, "Queued recovery must not restore stopped edge panels")
    }
}
