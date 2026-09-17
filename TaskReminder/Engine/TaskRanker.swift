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
        if normalized.category == .mustDo && normalized.priority == .low {
            normalized.priority = .medium
        }
        return normalized
    }
    
    func reminderTier(for task: TaskItem) -> ReminderTier {
        let task = normalizedTask(task)
        guard !task.isCompleted else { return .passive }
        if task.status == .inProgress { return .passive }
        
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
    
    func score(task: TaskItem) -> Double {
        let task = normalizedTask(task)
        guard !task.isCompleted else { return -1.0 }
        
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
    
    func sortTasks(_ tasks: [TaskItem]) -> [TaskItem] {
        var filtered = tasks.filter { !$0.isCompleted }
        if SettingsManager.shared.settings.onlyMustDo {
            filtered = filtered.filter { $0.category == .mustDo }
        }
        let minPriority = SettingsManager.shared.settings.minPriority
        filtered = filtered.filter { priorityValue(normalizedTask($0).priority) >= priorityValue(minPriority) }
        return filtered.sorted { lhs, rhs in
            let lhsTier = reminderTier(for: lhs)
            let rhsTier = reminderTier(for: rhs)
            if lhsTier != rhsTier {
                return lhsTier.rawValue > rhsTier.rawValue
            }
            return score(task: lhs) > score(task: rhs)
        }
    }
    
    func activeReminderCandidates(_ tasks: [TaskItem]) -> [TaskItem] {
        sortTasks(tasks).filter { reminderTier(for: $0) != .passive }
    }
    
    func reminderIntervalMinutes(for task: TaskItem) -> Int {
        switch reminderTier(for: task) {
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
