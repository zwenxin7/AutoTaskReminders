import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class CalendarResponsivenessTests: XCTestCase {
    func testSidebarSectionsPreserveFamilyDeadlinesSearchAndOrphans() {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 12))!
        let cutoff = calendar.date(byAdding: .day, value: 7, to: now)!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        var family = TaskItem(id: "family", title: "Parent", dueDate: cutoff.addingTimeInterval(86400))
        family.steps = [TaskItem(id: "step", title: "Earlier step", dueDate: yesterday),
                        TaskItem(id: "done", title: "Completed", dueDate: yesterday, isCompleted: true)]
        let today = TaskItem(id: "today", title: "Today all-day", dueDate: calendar.startOfDay(for: now))
        let later = TaskItem(id: "later", title: "Later", dueDate: cutoff.addingTimeInterval(86400))
        let orphan = TaskItem(id: "orphan", title: "Detached step", hierarchy: TaskHierarchyMetadata(parentID: UUID()))
        let tasks = [later, today, family, orphan, TaskItem(id: "done", isCompleted: true)]
        let sections = DeadlinePanelSections(tasks: tasks, search: "", through: cutoff, now: now,
            includesStepDeadlines: true, includesUndated: true, calendar: calendar)
        XCTAssertEqual(sections.overdue.map(\.id), ["family"])
        XCTAssertEqual(sections.upcoming.map(\.id), ["today"])
        XCTAssertEqual(sections.later.map(\.id), ["later", "orphan"])
        XCTAssertEqual(family.dueDate, cutoff.addingTimeInterval(86400))
        let searched = DeadlinePanelSections(tasks: tasks, search: "earlier", through: cutoff, now: now,
            includesStepDeadlines: true, includesUndated: true, calendar: calendar)
        XCTAssertEqual(searched.overdue.map(\.id), ["family"])
        XCTAssertTrue(searched.upcoming.isEmpty)
        family.steps[0].isCompleted = true
        let finished = DeadlinePanelSections(tasks: [family], search: "", through: cutoff, now: now,
            includesStepDeadlines: true, includesUndated: true, calendar: calendar)
        XCTAssertTrue(finished.overdue.isEmpty)
        XCTAssertEqual(finished.later.map(\.id), ["family"])
    }

    /// Opt-in native layout benchmark: no EventKit access or production-data writes.
    func testCalendarInteractionBenchmark() throws {
        guard ProcessInfo.processInfo.environment["TASKREMINDER_CALENDAR_PERFORMANCE"] == "1" else {
            throw XCTSkip("Set TASKREMINDER_CALENDAR_PERFORMANCE=1 to measure native Calendar layout")
        }
        let sync = ReminderSyncEngine.shared, original = ReminderSyncEngine.shared.allTasks
        defer { sync.allTasks = original; ForegroundApplication.handBack() }
        let now = Date(), calendar = Calendar.autoupdatingCurrent
        for count in [60, 180] {
            sync.allTasks = (0..<count).map { index in
                TaskItem(id: "performance-\(index)", title: "Task \(index) · Calendar performance fixture",
                    dueDate: calendar.date(byAdding: .day, value: index % 9 - 4, to: now),
                    reminderListIdentifier: "performance-\(index % 4)")
            }
            let navigation = CalendarNavigation(date: now)
            let controller = WeeklyCalendarWindowController(navigation: navigation, usesLiveData: false)
            let started = ProcessInfo.processInfo.systemUptime
            controller.showWindow(view: .week)
            let window = try XCTUnwrap(controller.window)
            window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            let opened = ProcessInfo.processInfo.systemUptime
            for index in 0..<4 {
                navigation.mode = index.isMultiple(of: 2) ? .day : .week
                window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            }
            let finished = ProcessInfo.processInfo.systemUptime
            // Catch the multi-second sidebar regression without imposing a frame-time target on CI.
            XCTAssertLessThan((finished - opened) / 4, 1, "Calendar updates must not repeatedly sort the full task list per row")
            print("CALENDAR_BENCH tasks=\(count) open_ms=\(Int((opened-started)*1000)) switch_mean_ms=\(Int((finished-opened)*250))")
            controller.closeWindow()
        }
    }
}
