import XCTest
@testable import TaskReminder

@MainActor
final class DeadlinePriorityTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ day: Int, hour: Int = 0, month: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    private var now: Date { date(13, hour: 10) }

    private func withAllPriorities(_ body: () throws -> Void) rethrows {
        let settings = SettingsManager.shared.settings
        let previousOnlyMustDo = settings.onlyMustDo
        let previousPriority = settings.minPriority
        defer {
            settings.onlyMustDo = previousOnlyMustDo
            settings.minPriority = previousPriority
        }
        settings.onlyMustDo = false
        settings.minPriority = .low
        try body()
    }

    func testFiveDayPriorityIncludesOverdueAndFullFifthDayWhilePreservingRankingInsideGroups() {
        let tasks = [
            TaskItem(id: "undated"),
            TaskItem(id: "fifth-timed", dueDate: date(19).addingTimeInterval(-0.1), dueDateHasTime: true),
            TaskItem(id: "overdue", dueDate: date(12)),
            TaskItem(id: "sixth", dueDate: date(19)),
            TaskItem(id: "today-all-day", dueDate: date(13)),
            TaskItem(id: "fifth-all-day", dueDate: date(18)),
            TaskItem(id: "completed", dueDate: date(14), isCompleted: true)
        ]
        let prioritized = TaskRanker.shared.prioritizingDeadlineTasks(tasks, at: now, calendar: calendar)
        XCTAssertEqual(prioritized.map(\.id), [
            "overdue", "fifth-timed", "today-all-day", "fifth-all-day", "undated", "sixth"
        ])
        XCTAssertEqual(tasks.first?.id, "undated", "Prioritization must not mutate the input")
    }

    func testDefaultPlanPrefersNearDeadlinesOverHigherRankedTasksAndRespectsSlotLimit() throws {
        try withAllPriorities {
            let suite = "DeadlinePriorityTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = DailyPlanManager(defaults: defaults, nowProvider: { self.now }, calendar: calendar)
            let near = TaskItem(id: "near", dueDate: date(18), priority: .low, category: .wantTo)
            let far = TaskItem(id: "far", dueDate: date(19), priority: .high, category: .mustDo, difficulty: 10)
            XCTAssertEqual(TaskRanker.shared.sortTasks([near, far]).first?.id, far.id)
            let plan = manager.defaultPlan(from: [far, near], maximumTasks: 1)
            XCTAssertEqual(plan.today.map(\.id), [near.id])
            XCTAssertEqual(plan.later.map(\.id), [far.id])
            XCTAssertTrue(manager.defaultPlan(from: [far, near], maximumTasks: 0).today.isEmpty)
        }
    }

    func testSavedManualPlanKeepsItsTasksAndOrder() throws {
        let suite = "DeadlinePriorityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = DailyPlanManager(defaults: defaults, nowProvider: { self.now }, calendar: calendar)
        let tasks = [TaskItem(id: "near", dueDate: date(14)), TaskItem(id: "chosen-a"), TaskItem(id: "chosen-b")]
        manager.saveTodayTaskIDs(["chosen-b", "chosen-a"])
        XCTAssertEqual(manager.plannedTasks(from: tasks).map(\.id), ["chosen-b", "chosen-a"])
        XCTAssertEqual(manager.otherTasks(from: tasks).map(\.id), ["near"])
    }

    func testAutomaticReminderOrderingPrefersEligibleNearTaskWithoutPromotingPassiveTasks() {
        withAllPriorities {
            let reference = Date()
            let today = calendar.startOfDay(for: reference)
            let near = TaskItem(id: "near", dueDate: calendar.date(byAdding: .day, value: 2, to: today), priority: .low, category: .wantTo)
            let far = TaskItem(id: "far", dueDate: calendar.date(byAdding: .day, value: 6, to: today), priority: .high, category: .mustDo, difficulty: 10)
            let passive = TaskItem(id: "passive", priority: .low, category: .wantTo)
            let active = TaskRanker.shared.activeReminderCandidates([far, near, passive])
            let preferred = TaskRanker.shared.prioritizingDeadlineTasks(active, at: reference, calendar: calendar)
            XCTAssertEqual(preferred.map(\.id), ["near", "far"])
        }
    }

    func testReminderPriorityFiltersStillApplyBeforeDeadlinePreference() {
        withAllPriorities {
            let settings = SettingsManager.shared.settings
            settings.onlyMustDo = true
            settings.minPriority = .high
            let near = TaskItem(id: "near-want", dueDate: date(14), priority: .low, category: .wantTo)
            let far = TaskItem(id: "far-must", dueDate: date(19), priority: .high, category: .mustDo)
            let eligible = TaskRanker.shared.activeReminderCandidates([near, far])
            XCTAssertEqual(TaskRanker.shared.prioritizingDeadlineTasks(eligible, at: now, calendar: calendar).map(\.id), ["far-must"])
        }
    }

    func testRandomPoolPrefersFiveDayDeadlinesAfterExcludingCurrentCompletedAndUnavailableTasks() {
        let block = AvailabilityBlock(startDate: now.addingTimeInterval(-1_800), endDate: now.addingTimeInterval(1_800), taskTypeListIDs: ["school"])
        let tasks = [
            TaskItem(id: "far", dueDate: date(19), reminderListIdentifier: "school"),
            TaskItem(id: "current", dueDate: date(14), reminderListIdentifier: "school"),
            TaskItem(id: "near", dueDate: date(18), priority: .low, category: .wantTo, reminderListIdentifier: "school"),
            TaskItem(id: "unavailable", dueDate: date(14), reminderListIdentifier: "work"),
            TaskItem(id: "completed", dueDate: date(14), isCompleted: true, reminderListIdentifier: "school"),
            TaskItem(id: "undated", reminderListIdentifier: "school")
        ]
        XCTAssertEqual(TaskScheduler.shuffleCandidates(
            from: tasks, excluding: "current", at: now, blocks: [block], calendar: calendar
        ).map(\.id), ["near"])
        XCTAssertTrue(TaskScheduler.shuffleCandidates(
            from: tasks, excluding: "current", at: now.addingTimeInterval(1_800), blocks: [block], calendar: calendar
        ).isEmpty)
    }

    func testRandomPoolFallsBackWhenNoEligibleFiveDayDeadlinesRemain() {
        let block = AvailabilityBlock(startDate: now.addingTimeInterval(-1_800), endDate: now.addingTimeInterval(1_800), taskTypeListIDs: ["school"])
        let tasks = [
            TaskItem(id: "current", dueDate: date(14), reminderListIdentifier: "school"),
            TaskItem(id: "unavailable", dueDate: date(14), reminderListIdentifier: "work"),
            TaskItem(id: "far", dueDate: date(19), reminderListIdentifier: "school"),
            TaskItem(id: "undated", reminderListIdentifier: "school")
        ]
        XCTAssertEqual(TaskScheduler.shuffleCandidates(
            from: tasks, excluding: "current", at: now, blocks: [block], calendar: calendar
        ).map(\.id), ["far", "undated"])
    }

    func testPriorityWindowRefreshesAfterMidnight() {
        let tasks = [TaskItem(id: "entering-window", dueDate: date(19)), TaskItem(id: "today", dueDate: date(13))]
        XCTAssertEqual(TaskRanker.shared.deadlinePriorityTasks(tasks, at: now, calendar: calendar).map(\.id), ["today"])
        XCTAssertEqual(TaskRanker.shared.deadlinePriorityTasks(tasks, at: date(14), calendar: calendar).map(\.id), ["today", "entering-window"])
    }

    func testFiveDayPriorityUsesCalendarDaysAcrossDaylightSavingChange() {
        let tasks = [TaskItem(id: "fifth", dueDate: date(11, month: 3)), TaskItem(id: "sixth", dueDate: date(12, month: 3))]
        XCTAssertEqual(TaskRanker.shared.deadlinePriorityTasks(tasks, at: date(6, hour: 12, month: 3), calendar: calendar).map(\.id), ["fifth"])
    }
}
