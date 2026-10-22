import XCTest
@testable import TaskReminder

@MainActor
final class TaskShuffleTests: XCTestCase {
    func testCandidatesOnlyIncludeOtherIncompleteTasksInCurrentAvailability() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(calendar.date(
            from: DateComponents(year: 2026, month: 9, day: 29, hour: 9)
        ))
        let now = start.addingTimeInterval(30 * 60)
        let block = AvailabilityBlock(
            startDate: start,
            endDate: start.addingTimeInterval(60 * 60),
            taskTypeListIDs: ["school"]
        )
        let current = TaskItem(id: "current", reminderListIdentifier: "school")
        let other = TaskItem(id: "other", reminderListIdentifier: "school")
        let passive = TaskItem(
            id: "passive", priority: .low, category: .wantTo,
            reminderListIdentifier: "school"
        )
        let completed = TaskItem(
            id: "completed", isCompleted: true, reminderListIdentifier: "school"
        )
        let outside = TaskItem(id: "outside", reminderListIdentifier: "work")
        let unassigned = TaskItem(id: "unassigned")
        let tasks = [current, other, passive, completed, outside, unassigned]

        XCTAssertEqual(
            TaskScheduler.shuffleCandidates(
                from: tasks, excluding: current.id, at: now,
                blocks: [block], calendar: calendar
            ).map(\.id),
            [other.id, passive.id]
        )
        XCTAssertTrue(TaskScheduler.shuffleCandidates(
            from: tasks, excluding: current.id,
            at: start.addingTimeInterval(60 * 60),
            blocks: [block], calendar: calendar
        ).isEmpty)
        XCTAssertTrue(TaskScheduler.shuffleCandidates(
            from: [current, completed, outside], excluding: current.id,
            at: now, blocks: [block], calendar: calendar
        ).isEmpty)
    }
}
