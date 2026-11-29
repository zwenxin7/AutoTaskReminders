import Foundation

enum ReminderTier: Int, Codable, CaseIterable {
    case passive = 0
    case nudge = 1
    case focus = 2
    case critical = 3
    
    var displayName: String {
        switch self {
        case .critical: return "Critical"
        case .focus: return "Focus"
        case .nudge: return "Nudge"
        case .passive: return "Passive"
        }
    }
}

class TaskRanker {
    static let shared = TaskRanker()
    
    func normalizedTask(_ task: TaskItem) -> TaskItem {
        var normalized = task
        normalized.difficulty = min(max(task.difficulty, 1), 10)
        if let assessment = normalized.priorityAssessment {
            normalized.priority = assessment.priority
        } else if normalized.category == .mustDo && normalized.priority == .low {
            normalized.priority = .medium
        }
        return normalized
    }
    
    func reminderTier(for task: TaskItem, at now: Date = Date()) -> ReminderTier {
        let task = TaskHierarchyRules.rankingTask(normalizedTask(task))
        guard !task.isCompleted else { return .passive }
        
        if let assessment = task.priorityAssessment {
            if DeadlineColumnRules.isOverdue(task, now: now) { return .focus }
            let urgency = effectiveUrgency(for: task, at: now)
            if urgency >= 0.85 { return .critical }
            if urgency >= 0.6 { return .focus }
            return assessment.importance >= 1.0 / 3 || urgency >= 1.0 / 3 ? .nudge : .passive
        }
        let days = daysUntilDeadline(task.dueDate)
        let dueWithinThreeDays = days.map { $0 <= 3 } ?? false
        let dueWithinSevenDays = days.map { $0 <= 7 } ?? false
        let dueWithinOneDay = days.map { $0 <= 1 } ?? false
        let overdue = days.map { $0 < 0 } ?? false
        
        if task.category == .mustDo {
            if overdue { return .critical }
            if task.priority == .high && dueWithinThreeDays { return .critical }
            if task.difficulty >= 8 && dueWithinThreeDays { return .critical }
            if task.priority == .medium && dueWithinThreeDays { return .focus }
            if task.priority == .high && dueWithinSevenDays { return .focus }
            if days.map({ $0 > 7 }) == true || days == nil { return .nudge }
            return .focus
        }
        
        if task.category == .wantTo {
            if task.priority == .high && dueWithinOneDay && task.difficulty >= 7 { return .focus }
            if dueWithinThreeDays { return .nudge }
            if (task.priority == .high || task.priority == .medium) && task.difficulty >= 7 { return .nudge }
            return .passive
        }
        
        return .passive
    }
    
    func score(task: TaskItem, at now: Date = Date()) -> Double {
        let task = TaskHierarchyRules.rankingTask(normalizedTask(task))
        guard !task.isCompleted else { return -1.0 }
        
        if let assessment = task.priorityAssessment {
            return assessment.importance * 60 + effectiveUrgency(for: task, at: now) * 40
        }
        let categoryBase = task.category == .mustDo ? 40.0 : 10.0
        let priorityWeight: Double
        switch task.priority {
        case .high: priorityWeight = 30.0
        case .medium: priorityWeight = 18.0
        case .low: priorityWeight = 6.0
        }
        
        let deadlinePressure = deadlinePressure(for: task.dueDate)
        var difficultyPressure = Double(task.difficulty * 2)
        if task.difficulty >= 8, let days = daysUntilDeadline(task.dueDate), days <= 7 {
            difficultyPressure += 10.0
        }
        let progressPressure = (1.0 - min(max(task.progress, 0.0), 1.0)) * deadlinePressure * 0.25
        
        return categoryBase + priorityWeight + deadlinePressure + difficultyPressure + progressPressure
    }
    
    func sortTasks(_ tasks: [TaskItem], at now: Date = Date()) -> [TaskItem] {
        var filtered = tasks.filter { !$0.isCompleted }
        if SettingsManager.shared.settings.onlyMustDo {
            filtered = filtered.filter { $0.category == .mustDo }
        }
        let minPriority = SettingsManager.shared.settings.minPriority
        filtered = filtered.filter { priorityValue(normalizedTask($0).priority) >= priorityValue(minPriority) }
        return ranked(filtered, at: now)
    }

    /// Sorts every task by priority, without the filters that choose reminder candidates.
    func ranked(_ tasks: [TaskItem], at now: Date = Date()) -> [TaskItem] {
        tasks.sorted { lhs, rhs in
            let lhsTier = reminderTier(for: lhs, at: now)
            let rhsTier = reminderTier(for: rhs, at: now)
            if lhsTier != rhsTier {
                return lhsTier.rawValue > rhsTier.rawValue
            }
            return score(task: lhs, at: now) > score(task: rhs, at: now)
        }
    }
    
    func activeReminderCandidates(_ tasks: [TaskItem], at now: Date = Date()) -> [TaskItem] {
        sortTasks(tasks, at: now).filter { reminderTier(for: $0, at: now) != .passive }
    }

    /// Use the deadline column's calendar boundaries, independently of its display preference.
    /// Preserve the caller's ranking within the overdue and five-day groups.
    func deadlinePriorityTasks(
        _ tasks: [TaskItem], at now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> [TaskItem] {
        let cutoff = DeadlineColumnRules.cutoff(for: .nextDays(5), now: now, calendar: calendar)
        let deadlines = DeadlineColumnRules.tasks(tasks.map(TaskHierarchyRules.rankingTask), through: cutoff, now: now, calendar: calendar)
        let overdueIDs = Set(deadlines.overdue.map(\.id))
        let upcomingIDs = Set(deadlines.upcoming.map(\.id))
        return tasks.filter { overdueIDs.contains($0.id) } + tasks.filter { upcomingIDs.contains($0.id) }
    }

    func prioritizingDeadlineTasks(
        _ tasks: [TaskItem], at now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> [TaskItem] {
        // Point-based ranking already includes deadline risk; keep its result rather than
        // overriding it with the legacy five-day bucket.
        if tasks.contains(where: { $0.priorityAssessment != nil }) {
            return tasks.filter { !$0.isCompleted }
        }
        let preferred = deadlinePriorityTasks(tasks, at: now, calendar: calendar)
        let preferredIDs = Set(preferred.map(\.id))
        return preferred + tasks.filter { !$0.isCompleted && !preferredIDs.contains($0.id) }
    }
    
    func reminderIntervalMinutes(for task: TaskItem, at now: Date = Date()) -> Int {
        switch reminderTier(for: task, at: now) {
        case .critical: return 20
        case .focus: return 30
        case .nudge: return 40
        case .passive: return 24 * 60
        }
    }
    
    func topTasks(_ tasks: [TaskItem], count: Int) -> [TaskItem] {
        Array(sortTasks(tasks).prefix(count))
    }
    
    func isHighFrequency(task: TaskItem) -> Bool {
        reminderTier(for: task) == .critical
    }
    
    func deadlineUrgency(for task: TaskItem, at now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Double? {
        let task = TaskHierarchyRules.rankingTask(task)
        guard let deadline = DeadlineColumnRules.deadline(for: task, calendar: calendar) else { return nil }
        let hours = deadline.timeIntervalSince(now) / 3600
        if hours < 0 { return 0.7 }
        // ponytail: use a deadline curve until remaining total effort and feasible work windows
        // are available; session duration is not a reliable remaining-effort estimate.
        let anchors: [(Double, Double)] = [(0, 1), (2, 0.95), (24, 0.7), (72, 0.4), (168, 0.1)]
        for index in 1..<anchors.count where hours <= anchors[index].0 {
            let (start, low) = anchors[index - 1]
            let (end, high) = anchors[index]
            return low + (high - low) * (hours - start) / (end - start)
        }
        return 0.1
    }

    func effectiveUrgency(for task: TaskItem, at now: Date = Date()) -> Double {
        max(task.priorityAssessment?.urgency ?? 0, deadlineUrgency(for: task, at: now) ?? 0)
    }

    func deadlineCorrectionMessage(for task: TaskItem, at now: Date = Date()) -> String? {
        guard let assessment = task.priorityAssessment else { return nil }
        if DeadlineColumnRules.isOverdue(task, now: now) {
            return "This task is overdue. Review its deadline or next step. Your original position is unchanged."
        }
        guard let urgency = deadlineUrgency(for: task, at: now), urgency > assessment.urgency + 0.03 else { return nil }
        return "The due date suggests starting sooner. Your original position is unchanged."
    }

    private func priorityValue(_ p: TaskPriority) -> Int {
        switch p { case .low: return 0; case .medium: return 1; case .high: return 2 }
    }
    
    private func deadlinePressure(for dueDate: Date?) -> Double {
        guard let days = daysUntilDeadline(dueDate) else { return 0.0 }
        if days < 0 { return 50.0 }
        if days == 0 { return 42.0 }
        if days == 1 { return 34.0 }
        if days <= 3 { return 26.0 }
        if days <= 7 { return 14.0 }
        return 0.0
    }
    
    private func daysUntilDeadline(_ dueDate: Date?) -> Int? {
        guard let dueDate else { return nil }
        let today = Calendar.current.startOfDay(for: Date())
        let due = Calendar.current.startOfDay(for: dueDate)
        return Calendar.current.dateComponents([.day], from: today, to: due).day
    }
}
