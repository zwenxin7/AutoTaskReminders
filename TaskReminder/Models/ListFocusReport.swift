import Foundation

/// Seven completed local calendar days or weeks, including periods with zero recorded focus.
/// Averages leave out days and weeks without focus.
struct ListFocusReport {
    enum Granularity: String, CaseIterable {
        case day = "Days"
        case week = "Weeks"

        var calendarComponent: Calendar.Component { self == .day ? .day : .weekOfYear }

        /// Weeks always start on Monday, like Focus planning, whatever the Mac's calendar setting.
        func start(of date: Date, calendar: Calendar) -> Date {
            self == .day ? calendar.startOfDay(for: date) : LongTermPlanningRules.mondayStart(for: date, calendar: calendar)
        }
    }

    struct ListTotal: Identifiable {
        let id: String
        let reminderListIdentifier: String?
        let name: String
        var seconds: TimeInterval
    }

    struct TaskFocus: Identifiable {
        struct ID: Hashable {
            let listID: String
            let taskID: String
        }
        let id: ID
        var title: String
        var seconds: TimeInterval
    }

    struct Period: Identifiable {
        let date: Date
        let lastDate: Date
        let tasks: [TaskFocus]
        /// Total focus for each day in this period that counts toward averages.
        let focusedDays: [TimeInterval]
        var id: Date { date }
        var isCounted: Bool { !focusedDays.isEmpty }
        var dailyAverageSeconds: TimeInterval? { ListFocusReport.mean(focusedDays) }
        var seconds: TimeInterval { tasks.reduce(0) { $0 + $1.seconds } }

        func seconds(for listID: String) -> TimeInterval {
            tasks.filter { $0.id.listID == listID }.reduce(0) { $0 + $1.seconds }
        }
    }

    let start: Date
    let end: Date
    let granularity: Granularity
    let periods: [Period]
    let lists: [ListTotal]
    let usesLegacyListAttribution: Bool
    let hasEarlierFocus: Bool

    var totalSeconds: TimeInterval { lists.reduce(0) { $0 + $1.seconds } }
    var countedPeriods: [Period] { periods.filter(\.isCounted) }
    /// Average per counted day or week. Nil when none count.
    var averageSeconds: TimeInterval? { Self.mean(countedPeriods.map(\.seconds)) }
    /// Average per counted day, for both days and weeks.
    var dailyAverageSeconds: TimeInterval? { Self.mean(periods.flatMap(\.focusedDays)) }

    /// Task focus across all seven periods, using each task's latest title.
    var tasks: [TaskFocus] {
        var merged: [TaskFocus.ID: TaskFocus] = [:]
        for task in periods.flatMap(\.tasks) {
            let earlier = merged[task.id]?.seconds ?? 0
            merged[task.id] = TaskFocus(id: task.id, title: task.title, seconds: earlier + task.seconds)
        }
        return Self.sorted(Array(merged.values))
    }

    /// The top of the chart's scale, chosen so the top and middle labels stay simple.
    var axisHours: Double {
        let hours = (periods.map(\.seconds).max() ?? 0) / 3600
        return [1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 30, 40, 60, 80, 120, 168].first { $0 >= hours } ?? hours.rounded(.up)
    }

    func share(for listID: String) -> Double {
        guard totalSeconds > 0 else { return 0 }
        return (lists.first { $0.id == listID }?.seconds ?? 0) / totalSeconds
    }

    /// Lists with focus in one period, or in all seven when no period is given.
    func lists(in period: Period?) -> [ListTotal] {
        guard let period else { return lists }
        return Self.sorted(lists.compactMap { list in
            var list = list
            list.seconds = period.seconds(for: list.id)
            return list.seconds > 0 ? list : nil
        })
    }

    /// Anything shown as 0m or <1m doesn't count as focus in averages.
    static func countsTowardAverage(_ seconds: TimeInterval) -> Bool {
        seconds.isFinite && (seconds / 60).rounded() >= 1
    }

    static func percentChange(to current: TimeInterval?, from previous: TimeInterval?) -> Int? {
        guard let current, let previous, previous > 0 else { return nil }
        return Int(((current / previous - 1) * 100).rounded())
    }

    private static func mean(_ values: [TimeInterval]) -> TimeInterval? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private static func sorted(_ tasks: [TaskFocus]) -> [TaskFocus] {
        tasks.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            if $0.title != $1.title { return $0.title < $1.title }
            if $0.id.listID != $1.id.listID { return $0.id.listID < $1.id.listID }
            return $0.id.taskID < $1.id.taskID
        }
    }

    private static func sorted(_ lists: [ListTotal]) -> [ListTotal] {
        lists.sorted {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.id < $1.id
        }
    }

    /// Page 0 is the latest seven completed periods. Each higher page goes back another seven.
    /// Time with timers on several tasks at once is split among them, so totals match the clock.
    static func make(
        events: [BehaviorEvent],
        runs: [WorkRun] = [],
        tasks: [TaskItem] = [],
        listNames: [String: String] = [:],
        granularity: Granularity = .day,
        page: Int = 0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ListFocusReport {
        let component = granularity.calendarComponent
        let current = granularity.start(of: now, calendar: calendar)
        let end = calendar.date(byAdding: component, value: -7 * max(0, page), to: current)
            .map { calendar.startOfDay(for: $0) } ?? current
        let dates = (-7..<0).compactMap { offset in
            calendar.date(byAdding: component, value: offset, to: end).map { calendar.startOfDay(for: $0) }
        }
        let start = dates.first ?? end
        let tasksByID = tasks.reduce(into: [String: TaskItem]()) { result, task in
            if !task.reminderID.isEmpty { result[task.reminderID] = task }
            result[task.id] = task
        }
        var totals: [String: ListTotal] = [:]
        var byPeriod: [Date: [TaskFocus.ID: TaskFocus]] = [:]
        var byDay: [Date: TimeInterval] = [:]
        var usesLegacyAttribution = false
        var hasEarlierFocus = false

        for event in FocusOverlap.shared(events, runs: runs).sorted(by: { $0.occurredAt < $1.occurredAt }) {
            guard event.occurredAt < end, let seconds = event.recordedFocusSeconds else { continue }
            guard event.occurredAt >= start else {
                hasEarlierFocus = true
                continue
            }
            let periodStart = granularity.start(of: event.occurredAt, calendar: calendar)
            // New records keep their original List after a task is moved or deleted.
            // Older events can only recover the List from the current task snapshot.
            let hasSnapshot = event.reminderListIdentifier != nil || event.reminderListName != nil
            let task = tasksByID[event.itemID]
            let listIdentifier = hasSnapshot ? event.reminderListIdentifier : task?.reminderListIdentifier
            let recordedName = hasSnapshot ? event.reminderListName : task?.reminderListName
            let name = listIdentifier.flatMap { listNames[$0] } ?? recordedName ?? "Unassigned"
            let listID = listIdentifier.map { "list:\($0)" }
                ?? (name == "Unassigned" ? "unassigned" : "name:\(name)")
            usesLegacyAttribution = usesLegacyAttribution || !hasSnapshot

            var list = totals[listID] ?? ListTotal(
                id: listID, reminderListIdentifier: listIdentifier, name: name, seconds: 0
            )
            list.seconds += seconds
            totals[listID] = list
            byDay[calendar.startOfDay(for: event.occurredAt), default: 0] += seconds

            let key = TaskFocus.ID(listID: listID, taskID: event.itemID)
            var focus = byPeriod[periodStart]?[key] ?? TaskFocus(id: key, title: event.title, seconds: 0)
            focus.title = event.title
            focus.seconds += seconds
            byPeriod[periodStart, default: [:]][key] = focus
        }

        return ListFocusReport(
            start: start, end: end, granularity: granularity,
            periods: dates.map { date in
                let lastDate = granularity == .day ? date : calendar.date(byAdding: .day, value: 6, to: date) ?? date
                return Period(
                    date: date, lastDate: lastDate,
                    tasks: sorted(Array(byPeriod[date, default: [:]].values)),
                    focusedDays: byDay.filter { $0.key >= date && $0.key <= lastDate && countsTowardAverage($0.value) }
                        .sorted { $0.key < $1.key }.map(\.value)
                )
            },
            lists: sorted(Array(totals.values)),
            usesLegacyListAttribution: usesLegacyAttribution,
            hasEarlierFocus: hasEarlierFocus
        )
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0m" }
        let minutes = Int((seconds / 60).rounded())
        if minutes == 0 { return "<1m" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return hours > 0 ? "\(hours)h" + (remainder > 0 ? " \(remainder)m" : "") : "\(minutes)m"
    }
}
