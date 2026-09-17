import Foundation

class DailyPlanManager {
    static let shared = DailyPlanManager()
    
    private let defaults: UserDefaults
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private let lastPlanShownDateKey = "dailyPlan.lastShownDate"
    private let todayTaskIDsKey = "dailyPlan.todayTaskIDs"
    private let recentlyProgressedTaskIDKey = "dailyPlan.recentlyProgressedTaskID"
    private let globalSnoozeUntilKey = "dailyPlan.globalSnoozeUntil"
    
    init(
        defaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.defaults = defaults
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    var hasShownPlanToday: Bool {
        defaults.string(forKey: lastPlanShownDateKey) == todayKey
    }
    
    var todayTaskIDs: [String] {
        get { resetIfNeeded(); return defaults.stringArray(forKey: todayTaskIDsKey) ?? [] }
        set { defaults.set(newValue, forKey: todayTaskIDsKey) }
    }
    
    var recentlyProgressedTaskID: String? {
        get { resetIfNeeded(); return defaults.string(forKey: recentlyProgressedTaskIDKey) }
        set { defaults.set(newValue, forKey: recentlyProgressedTaskIDKey) }
    }
    
    var globalSnoozeUntil: Date? {
        get {
            resetIfNeeded()
            guard let date = defaults.object(forKey: globalSnoozeUntilKey) as? Date else { return nil }
            return date > nowProvider() ? date : nil
        }
        set { defaults.set(newValue, forKey: globalSnoozeUntilKey) }
    }
    
    func shouldShowPlanToday() -> Bool {
        resetIfNeeded()
        return !hasShownPlanToday
    }
    
    func markPlanShown() {
        defaults.set(todayKey, forKey: lastPlanShownDateKey)
    }
    
    func saveTodayTaskIDs(_ ids: [String]) {
        todayTaskIDs = Array(ids.prefix(5))
        markPlanShown()
    }

    func removeTaskID(_ id: String) {
        todayTaskIDs.removeAll { $0 == id }
        if recentlyProgressedTaskID == id {
            recentlyProgressedTaskID = nil
        }
    }
    
    func clearDailyState() {
        defaults.removeObject(forKey: todayTaskIDsKey)
        defaults.removeObject(forKey: recentlyProgressedTaskIDKey)
        defaults.removeObject(forKey: globalSnoozeUntilKey)
    }
    
    func plannedTasks(from tasks: [TaskItem]) -> [TaskItem] {
        let ids = todayTaskIDs
        guard !ids.isEmpty else { return [] }
        return ids.compactMap { id in tasks.first(where: { $0.id == id && !$0.isCompleted }) }
    }
    
    func otherTasks(from tasks: [TaskItem]) -> [TaskItem] {
        let planned = Set(todayTaskIDs)
        return tasks.filter { !$0.isCompleted && !planned.contains($0.id) }
    }
    
    func defaultPlan(from tasks: [TaskItem], maximumTasks: Int = 5) -> (today: [TaskItem], later: [TaskItem]) {
        let sorted = TaskRanker.shared.sortTasks(tasks).filter { !$0.isCompleted }
        let today = Array(sorted.prefix(maximumTasks))
        let todayIDs = Set(today.map(\.id))
        let later = sorted.filter { !todayIDs.contains($0.id) }
        return (today, later)
    }
    
    private func resetIfNeeded() {
        guard let shownDate = defaults.string(forKey: lastPlanShownDateKey), shownDate == todayKey else {
            clearDailyState()
            return
        }
    }
    
    private var todayKey: String {
        let start = calendar.startOfDay(for: nowProvider())
        return ISO8601DateFormatter().string(from: start)
    }
}
