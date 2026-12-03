import Foundation

enum AchievementMetric: String, Codable, CaseIterable, Sendable {
    case completedTasks
    case focusedHours
    case completedLongTermTasks
    case light
}

struct AchievementRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var metric: AchievementMetric
    var title: String
    var detail: String
    var value: Double
    var earnedAt: Date
    var dedupeKey: String

    init(
        id: UUID = UUID(),
        metric: AchievementMetric,
        title: String,
        detail: String,
        value: Double,
        earnedAt: Date,
        dedupeKey: String
    ) {
        self.id = id
        self.metric = metric
        self.title = title
        self.detail = detail
        self.value = value
        self.earnedAt = earnedAt
        self.dedupeKey = dedupeKey
    }
}

struct AchievementMetrics: Equatable, Sendable {
    var completedTasks: Int = 0
    var focusedSeconds: TimeInterval = 0
    var completedLongTermTasks: Int = 0
    var todayFocusSeconds: TimeInterval = 0
    var weekFocusSeconds: TimeInterval = 0

    var focusedHours: Double { focusedSeconds / 3600 }

    static func make(
        events: [BehaviorEvent],
        runs: [WorkRun] = [],
        completedLongTermTasks: Int,
        now: Date,
        calendar: Calendar = .current
    ) -> AchievementMetrics {
        var metrics = AchievementMetrics(completedLongTermTasks: completedLongTermTasks)
        let dayStart = calendar.startOfDay(for: now)
        let weekStart = LongTermPlanningRules.mondayStart(for: now, calendar: calendar)
        // Timers on several tasks at once count as the clock time they share.
        for event in FocusOverlap.shared(events, runs: runs) {
            if event.type == .taskCompleted || event.type == .quickTodoCompleted {
                metrics.completedTasks += 1
            }
            guard let seconds = event.recordedFocusSeconds else { continue }
            metrics.focusedSeconds += seconds
            guard event.occurredAt <= now else { continue }
            if event.occurredAt >= dayStart { metrics.todayFocusSeconds += seconds }
            if event.occurredAt >= weekStart { metrics.weekFocusSeconds += seconds }
        }
        return metrics
    }
}

enum AchievementRules {
    static let taskMilestones = [1, 5, 10, 25, 50, 100]
    static let focusedHourMilestones = [1, 5, 10, 25, 50, 100]
    static let longTermMilestones = [1, 5, 10]

    static func milestonesReached(
        by value: Int,
        initial: [Int],
        repeatingEvery: Int
    ) -> [Int] {
        var values = initial.filter { $0 <= value }
        if let last = initial.last, value > last {
            var next = last + repeatingEvery
            while next <= value {
                values.append(next)
                next += repeatingEvery
            }
        }
        return values
    }

    static func nextMilestone(
        after value: Int,
        initial: [Int],
        repeatingEvery: Int
    ) -> Int {
        if let next = initial.first(where: { $0 > value }) { return next }
        let last = initial.last ?? 0
        return max(last + repeatingEvery, ((value / repeatingEvery) + 1) * repeatingEvery)
    }

    static func majorMilestoneKeys(for metrics: AchievementMetrics) -> Set<String> {
        var result = Set<String>()
        for milestone in milestonesReached(
            by: metrics.completedTasks,
            initial: taskMilestones,
            repeatingEvery: 50
        ) { result.insert("tasks:\(milestone)") }
        for milestone in milestonesReached(
            by: Int(metrics.focusedHours),
            initial: focusedHourMilestones,
            repeatingEvery: 50
        ) { result.insert("focus:\(milestone)") }
        for milestone in milestonesReached(
            by: metrics.completedLongTermTasks,
            initial: longTermMilestones,
            repeatingEvery: 5
        ) { result.insert("long-term:\(milestone)") }
        return result
    }
}

@MainActor
final class AchievementStore: ObservableObject {
    static let shared = AchievementStore()

    @Published private(set) var records: [AchievementRecord] = []
    @Published private(set) var metrics = AchievementMetrics()

    private let defaults: UserDefaults
    private let recordsKey = "achievements.records.v1"
    private let claimedKey = "achievements.claimed.v1"
    private let baselineKey = "achievements.baseline.v1"
    private var claimed: Set<String> = []
    private var isPrepared = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: recordsKey),
           let decoded = try? JSONDecoder().decode([AchievementRecord].self, from: data) {
            records = decoded.sorted { $0.earnedAt > $1.earnedAt }
        }
        claimed = Set(defaults.stringArray(forKey: claimedKey) ?? [])
    }

    func prepare(now: Date = Date()) {
        metrics = currentMetrics(now: now)
        if !defaults.bool(forKey: baselineKey) {
            claimed.formUnion(AchievementRules.majorMilestoneKeys(for: metrics))
            defaults.set(true, forKey: baselineKey)
            persist()
        }
        isPrepared = true
    }

    @discardableResult
    func evaluate(
        now: Date = Date(),
        completingTaskID: String? = nil,
        focusSessionID: String? = nil,
        focusSessionSeconds: TimeInterval? = nil,
        smallTodosCleared: Bool = false
    ) -> Bool {
        guard isPrepared else { return false }
        metrics = currentMetrics(now: now)
        var earned = majorRecords(now: now)

        if let completingTaskID {
            // Today in Focus is the plan when it has choices. Otherwise, use today's sessions.
            let focus = FocusStore.shared.choices(on: now)
            let planned = focus.isEmpty ? DailyPlanManager.shared.todayTaskIDs : focus
            let planner = focus.isEmpty ? nil : FocusStore.shared.planner()
            if focus.isEmpty || focus.contains(completingTaskID), !planned.isEmpty, planned.allSatisfy({ id in
                if id == completingTaskID { return true }
                if let planner { return planner.tasks[id]?.isCompleted == true }
                return ReminderSyncEngine.shared.allTasks.first(where: { $0.id == id })?.isCompleted == true
            }) {
                earned += lightRecord(
                    key: "today-plan:\(dayKey(now))",
                    title: "Today's plan complete",
                    detail: "You completed every task in today's plan.",
                    now: now
                )
            }
        }

        if let focusSessionSeconds, focusSessionSeconds >= 3600 {
            let session = focusSessionID ?? "\(dayKey(now))-unknown"
            earned += lightRecord(
                key: "focus-60:\(session)",
                title: "60-minute focus",
                detail: "A full hour of focused work.",
                now: now
            )
            if focusSessionSeconds >= 5400 {
                earned += lightRecord(
                    key: "focus-90:\(session)",
                    title: "90-minute deep focus",
                    detail: "Ninety minutes of sustained focus.",
                    now: now
                )
            }
        }

        if smallTodosCleared {
            earned += lightRecord(
                key: "small-todos-cleared:\(dayKey(now))",
                title: "Small To-Dos cleared",
                detail: "You cleared the full Small To-Dos checklist.",
                now: now
            )
        }

        return commit(earned)
    }

    @discardableResult
    func recordSmallTodosCleared(now: Date = Date()) -> Bool {
        guard isPrepared else { return false }
        return commit(lightRecord(
            key: "small-todos-cleared:\(dayKey(now))",
            title: "Small To-Dos cleared",
            detail: "You cleared the full Small To-Dos checklist.",
            now: now
        ))
    }

    @discardableResult
    func recordWeeklyAnchorGoal(weekID: UUID, now: Date = Date()) -> Bool {
        guard isPrepared else { return false }
        return commit(lightRecord(
            key: "weekly-anchor-goal:\(weekID.uuidString)",
            title: "Weekly Anchor goal complete",
            detail: "You completed this week's planned Anchor work.",
            now: now
        ))
    }

    var nextTaskMilestone: Int {
        AchievementRules.nextMilestone(
            after: metrics.completedTasks,
            initial: AchievementRules.taskMilestones,
            repeatingEvery: 50
        )
    }

    var nextFocusedHourMilestone: Int {
        AchievementRules.nextMilestone(
            after: Int(metrics.focusedHours),
            initial: AchievementRules.focusedHourMilestones,
            repeatingEvery: 50
        )
    }

    var nextLongTermMilestone: Int {
        AchievementRules.nextMilestone(
            after: metrics.completedLongTermTasks,
            initial: AchievementRules.longTermMilestones,
            repeatingEvery: 5
        )
    }

    func refreshMetrics(now: Date = Date()) {
        let updated = currentMetrics(now: now)
        if updated != metrics { metrics = updated }
    }

    private func currentMetrics(now: Date) -> AchievementMetrics {
        AchievementMetrics.make(
            events: BehaviorAnalyticsStore.shared.fetchAllEvents(),
            runs: WorkHistoryStore.shared.runs,
            completedLongTermTasks: LongTermStore.shared.plans.filter {
                $0.state == .completed
            }.count,
            now: now
        )
    }

    private func majorRecords(now: Date) -> [AchievementRecord] {
        var result: [AchievementRecord] = []
        for milestone in AchievementRules.milestonesReached(
            by: metrics.completedTasks,
            initial: AchievementRules.taskMilestones,
            repeatingEvery: 50
        ) where !claimed.contains("tasks:\(milestone)") {
            result.append(AchievementRecord(
                metric: .completedTasks,
                title: "\(milestone) tasks completed",
                detail: "Main tasks and Small To-Dos count together.",
                value: Double(milestone),
                earnedAt: now,
                dedupeKey: "tasks:\(milestone)"
            ))
        }
        for milestone in AchievementRules.milestonesReached(
            by: Int(metrics.focusedHours),
            initial: AchievementRules.focusedHourMilestones,
            repeatingEvery: 50
        ) where !claimed.contains("focus:\(milestone)") {
            result.append(AchievementRecord(
                metric: .focusedHours,
                title: "\(milestone) focused hours",
                detail: "Focused time recorded by TaskReminder.",
                value: Double(milestone),
                earnedAt: now,
                dedupeKey: "focus:\(milestone)"
            ))
        }
        for milestone in AchievementRules.milestonesReached(
            by: metrics.completedLongTermTasks,
            initial: AchievementRules.longTermMilestones,
            repeatingEvery: 5
        ) where !claimed.contains("long-term:\(milestone)") {
            result.append(AchievementRecord(
                metric: .completedLongTermTasks,
                title: "\(milestone) long-term tasks completed",
                detail: "A linked long-term Apple Reminder was completed.",
                value: Double(milestone),
                earnedAt: now,
                dedupeKey: "long-term:\(milestone)"
            ))
        }
        return result
    }

    private func lightRecord(
        key: String,
        title: String,
        detail: String,
        now: Date
    ) -> [AchievementRecord] {
        guard !claimed.contains(key) else { return [] }
        return [AchievementRecord(
            metric: .light,
            title: title,
            detail: detail,
            value: 1,
            earnedAt: now,
            dedupeKey: key
        )]
    }

    private func commit(_ earned: [AchievementRecord]) -> Bool {
        let unique = earned.filter { !claimed.contains($0.dedupeKey) }
        guard !unique.isEmpty else { return false }
        claimed.formUnion(unique.map(\.dedupeKey))
        records = (unique + records).sorted { $0.earnedAt > $1.earnedAt }
        persist()
        let title = unique.count == 1 ? unique[0].title : "\(unique.count) achievements unlocked"
        let detail = unique.map(\.title).joined(separator: " • ")
        AlertWindowController.shared.showCelebration(
            title: title,
            message: detail,
            style: unique.allSatisfy { $0.metric == .light } ? .light : .strong
        )
        return true
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: recordsKey)
        }
        defaults.set(Array(claimed).sorted(), forKey: claimedKey)
    }

    private func dayKey(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: Calendar.current.startOfDay(for: date))
    }
}
