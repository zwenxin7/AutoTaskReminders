import XCTest
@testable import TaskReminder

final class DeadlineColumnTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private func snapshot(_ tasks: [TaskItem], days: Int = 3, now: Date? = nil) -> (overdue: [TaskItem], upcoming: [TaskItem]) {
        let reference = now ?? date(12, hour: 10, minute: 30)
        return DeadlineColumnRules.tasks(tasks, through: DeadlineColumnRules.cutoff(
            for: .nextDays(days), now: reference, calendar: calendar
        ), now: reference, calendar: calendar)
    }

    func testThreeAndFiveDaysIncludeTodayThroughTheSelectedLastDay() {
        let tasks = [
            TaskItem(id: "today", dueDate: date(12)),
            TaskItem(id: "third", dueDate: date(15)),
            TaskItem(id: "fourth", dueDate: date(16)),
            TaskItem(id: "fifth", dueDate: date(17)),
            TaskItem(id: "sixth", dueDate: date(18))
        ]
        XCTAssertEqual(snapshot(tasks).upcoming.map(\.id), ["today", "third"])
        XCTAssertEqual(snapshot(tasks, days: 5).upcoming.map(\.id), ["today", "third", "fourth", "fifth"])
    }

    func testDateOnlyTodayStaysUpcomingAndTimedPastDeadlineIsOverdue() {
        let now = date(12, hour: 10, minute: 30)
        let tasks = [
            TaskItem(id: "date-only", dueDate: date(12)),
            TaskItem(id: "timed-past", dueDate: date(12, hour: 9), dueDateHasTime: true),
            TaskItem(id: "yesterday", dueDate: date(11)),
            TaskItem(id: "exact-now", dueDate: now, dueDateHasTime: true)
        ]
        let result = snapshot(tasks, now: now)
        XCTAssertEqual(result.overdue.map(\.id), ["yesterday", "timed-past"])
        XCTAssertEqual(result.upcoming.map(\.id), ["exact-now", "date-only"])
    }

    func testOverviewIncludesLowPriorityWantToAndInProgressTasksButExcludesCompletedAndUndated() {
        let tasks = [
            TaskItem(id: "low-want", dueDate: date(13), priority: .low, category: .wantTo),
            TaskItem(id: "in-progress", dueDate: date(14), status: .inProgress),
            TaskItem(id: "completed", dueDate: date(13), isCompleted: true),
            TaskItem(id: "undated"),
            TaskItem(id: "old-overdue", dueDate: date(1))
        ]
        let result = snapshot(tasks)
        XCTAssertEqual(result.upcoming.map(\.id), ["low-want", "in-progress"])
        XCTAssertEqual(result.overdue.map(\.id), ["old-overdue"])
    }

    func testCustomDateIncludesTheEntireDayIncludingFractionalSeconds() {
        let now = date(12, hour: 10)
        let cutoff = DeadlineColumnRules.cutoff(for: .through(date(15, hour: 9), hasTime: false), now: now, calendar: calendar)
        let tasks = [
            TaskItem(id: "last-second", dueDate: date(16).addingTimeInterval(-0.1), dueDateHasTime: true),
            TaskItem(id: "all-day", dueDate: date(15)),
            TaskItem(id: "next-day", dueDate: date(16), dueDateHasTime: true)
        ]
        let result = DeadlineColumnRules.tasks(tasks, through: cutoff, now: now, calendar: calendar)
        XCTAssertEqual(result.upcoming.map(\.id), ["last-second", "all-day"])
        XCTAssertLessThan(cutoff, date(16))
    }

    func testCustomTimeIncludesExactBoundaryAndExcludesLaterDeadlines() {
        let now = date(12, hour: 10)
        let cutoff = DeadlineColumnRules.cutoff(for: .through(date(15, hour: 9), hasTime: true), now: now, calendar: calendar)
        let tasks = [
            TaskItem(id: "at-cutoff", dueDate: date(15, hour: 9), dueDateHasTime: true),
            TaskItem(id: "later", dueDate: date(15, hour: 10), dueDateHasTime: true),
            TaskItem(id: "all-day", dueDate: date(15))
        ]
        let result = DeadlineColumnRules.tasks(tasks, through: cutoff, now: now, calendar: calendar)
        XCTAssertEqual(result.upcoming.map(\.id), ["at-cutoff"])
    }

    func testRollingRangeAndOverdueRefreshWhenTheDayChanges() {
        let tasks = [TaskItem(id: "today", dueDate: date(12)), TaskItem(id: "newly-in-range", dueDate: date(16))]
        XCTAssertEqual(snapshot(tasks).upcoming.map(\.id), ["today"])
        let nextDay = snapshot(tasks, now: date(13, hour: 0))
        XCTAssertEqual(nextDay.overdue.map(\.id), ["today"])
        XCTAssertEqual(nextDay.upcoming.map(\.id), ["newly-in-range"])
    }

    func testCalendarDayRangeAcrossDaylightSavingUsesLocalMidnight() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 6, hour: 12))!
        let nextMidnight = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let cutoff = DeadlineColumnRules.cutoff(for: .nextDays(3), now: now, calendar: calendar)
        XCTAssertEqual(cutoff.timeIntervalSinceReferenceDate, nextMidnight.timeIntervalSinceReferenceDate.nextDown)
        XCTAssertEqual(calendar.component(.day, from: cutoff), 9)
        XCTAssertEqual(calendar.component(.hour, from: cutoff), 23)
    }

    func testSameDeadlineHasStableOrderingAndDoesNotMutateTheInput() {
        let tasks = [TaskItem(id: "b", dueDate: date(13)), TaskItem(id: "a", dueDate: date(13))]
        XCTAssertEqual(snapshot(tasks).upcoming.map(\.id), ["a", "b"])
        XCTAssertEqual(tasks.map(\.id), ["b", "a"])
    }

    func testColumnStartsVisibleByDefault() {
        XCTAssertTrue(DashboardWindowController().isDeadlineColumnVisible)
    }
}
