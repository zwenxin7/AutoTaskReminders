import Foundation
@testable import TaskReminder

struct TaskRankerTests {
    
    static func runAll() -> (passed: Int, failed: Int) {
        var passed = 0
        var failed = 0
        
        func assert(_ condition: Bool, _ name: String) {
            if condition { passed += 1 }
            else { failed += 1; print("FAIL: \(name)") }
        }
        
        let ranker = TaskRanker.shared
        let now = Date()
        
        var critical = TaskItem(id: "critical", title: "Critical", reminderID: "critical", priority: .high, category: .mustDo, difficulty: 8)
        critical.dueDate = now.addingTimeInterval(86400 * 2)
        assert(ranker.reminderTier(for: critical) == .critical, "High Must Do due within 3 days should be critical")
        assert(ranker.reminderIntervalMinutes(for: critical) == 20, "Critical interval should be 20 min")
        
        var focus = TaskItem(id: "focus", title: "Focus", reminderID: "focus", priority: .medium, category: .mustDo, difficulty: 5)
        focus.dueDate = now.addingTimeInterval(86400 * 2)
        assert(ranker.reminderTier(for: focus) == .focus, "Medium Must Do due within 3 days should be focus")
        assert(ranker.reminderIntervalMinutes(for: focus) == 30, "Focus interval should be 30 min")
        
        var nudge = TaskItem(id: "nudge", title: "Nudge", reminderID: "nudge", priority: .low, category: .wantTo, difficulty: 5)
        nudge.dueDate = now.addingTimeInterval(86400 * 2)
        assert(ranker.reminderTier(for: nudge) == .nudge, "Want To Do due within 3 days should be nudge")
        assert(ranker.reminderIntervalMinutes(for: nudge) == 40, "Nudge interval should be 40 min")
        
        let passive = TaskItem(id: "passive", title: "Passive", reminderID: "passive", priority: .low, category: .wantTo, difficulty: 2)
        assert(ranker.reminderTier(for: passive) == .passive, "Low Want To Do without close deadline should be passive")
        
        var highDifficultyWant = TaskItem(id: "hardWant", title: "Hard Want", reminderID: "hardWant", priority: .low, category: .wantTo, difficulty: 9)
        highDifficultyWant.dueDate = now.addingTimeInterval(86400 * 2)
        assert(ranker.reminderTier(for: highDifficultyWant) == .nudge, "High difficulty Want To Do close to due should remain nudge")
        assert(ranker.score(task: highDifficultyWant) > ranker.score(task: nudge), "Higher difficulty should increase score inside the same tier")
        
        var hardLater = TaskItem(id: "hardLater", title: "Hard Later", reminderID: "hardLater", priority: .high, category: .mustDo, difficulty: 10)
        hardLater.dueDate = now.addingTimeInterval(86400 * 10)
        assert(ranker.reminderTier(for: hardLater) == .nudge, "Must Do due later than 7 days should be nudge")
        assert(ranker.reminderTier(for: focus).rawValue > ranker.reminderTier(for: hardLater).rawValue, "Close Must Do should outrank hard later Must Do by tier")
        
        var oldInvalid = TaskItem(id: "old", title: "Old", reminderID: "old", priority: .low, category: .mustDo, difficulty: 5)
        oldInvalid.dueDate = now.addingTimeInterval(86400 * 2)
        let normalized = ranker.normalizedTask(oldInvalid)
        assert(normalized.priority == .medium, "Must Do Low should normalize to Medium")
        assert(TaskCategory.mustDo.allowedPriorities == [.medium, .high], "Must Do should only allow Medium and High")
        assert(TaskCategory.wantTo.allowedPriorities == TaskPriority.allCases, "Want To Do should allow all priorities")
        
        var completed = TaskItem(id: "completed", title: "Completed", reminderID: "completed", priority: .high, category: .mustDo, difficulty: 8)
        completed.dueDate = now.addingTimeInterval(86400 * 2)
        completed.isCompleted = true
        let sorted = ranker.sortTasks([passive, nudge, focus, critical, completed])
        assert(!sorted.contains(where: { $0.isCompleted }), "Completed tasks should be filtered out")
        assert(sorted.first?.id == critical.id, "Critical task should sort first")
        assert(ranker.activeReminderCandidates([passive, nudge]).map(\.id) == [nudge.id], "Passive tasks should not be active reminder candidates")
        
        assert(ranker.topTasks([passive, nudge, focus], count: 2).count == 2, "topTasks should return requested count")
        assert(ranker.sortTasks([]).isEmpty, "Empty list should return empty")

        let dailyPlan = DailyPlanManager.shared
        dailyPlan.clearDailyState()
        let planTasks = [
            critical,
            focus,
            nudge,
            hardLater,
            highDifficultyWant,
            passive
        ]
        let defaultPlan = dailyPlan.defaultPlan(from: planTasks)
        assert(defaultPlan.today.count == 5, "Daily plan should select five tasks by default")
        assert(defaultPlan.today.first?.id == critical.id, "Daily plan should use ranked order for today's tasks")
        assert(defaultPlan.later.count == 1, "Daily plan should put remaining tasks in later list")
        
        dailyPlan.saveTodayTaskIDs([focus.id, nudge.id])
        assert(dailyPlan.plannedTasks(from: planTasks).map(\.id) == [focus.id, nudge.id], "Saved daily plan should preserve manual order")
        assert(!dailyPlan.otherTasks(from: planTasks).contains(where: { $0.id == focus.id }), "Saved daily plan tasks should be excluded from other tasks")
        
        dailyPlan.recentlyProgressedTaskID = nudge.id
        assert(dailyPlan.recentlyProgressedTaskID == nudge.id, "Recently progressed task should persist for next selection skip")
        
        dailyPlan.globalSnoozeUntil = now.addingTimeInterval(1800)
        assert(dailyPlan.globalSnoozeUntil != nil, "Global snooze should persist while active")
        dailyPlan.globalSnoozeUntil = now.addingTimeInterval(-60)
        assert(dailyPlan.globalSnoozeUntil == nil, "Expired global snooze should clear itself")
        dailyPlan.clearDailyState()
        
        print("TaskRankerTests: \(passed)/\(passed + failed) passed")
        return (passed, failed)
    }
}
