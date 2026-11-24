import Foundation

/// The seven completed local calendar days or weeks, including periods with zero recorded focus.
struct ListFocusReport {
    enum Granularity: String, CaseIterable {
        case day = "Days"
        case week = "Weeks"

        var calendarComponent: Calendar.Component { self == .day ? .day : .weekOfYear }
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
        var id: Date { date }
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

    var totalSeconds: TimeInterval { lists.reduce(0) { $0 + $1.seconds } }
    var averageSeconds: TimeInterval { totalSeconds / 7 }

    func share(for listID: String) -> Double {
        guard totalSeconds > 0 else { return 0 }
        return (lists.first { $0.id == listID }?.seconds ?? 0) / totalSeconds
    }

    static func make(
        events: [BehaviorEvent],
        tasks: [TaskItem] = [],
        listNames: [String: String] = [:],
        granularity: Granularity = .day,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ListFocusReport {
        let component = granularity.calendarComponent
        let end = calendar.dateInterval(of: component, for: now)?.start ?? calendar.startOfDay(for: now)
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
        var usesLegacyAttribution = false

        for event in events.sorted(by: { $0.occurredAt < $1.occurredAt }) {
            guard event.occurredAt >= start, event.occurredAt < end,
                  let seconds = event.recordedFocusSeconds,
                  let periodStart = calendar.dateInterval(of: component, for: event.occurredAt)?.start else { continue }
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
                return Period(date: date, lastDate: lastDate, tasks: Array(byPeriod[date, default: [:]].values).sorted {
                    if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                    if $0.title != $1.title { return $0.title < $1.title }
                    if $0.id.listID != $1.id.listID { return $0.id.listID < $1.id.listID }
                    return $0.id.taskID < $1.id.taskID
                })
            },
            lists: totals.values.sorted {
                if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
                if $0.name != $1.name { return $0.name < $1.name }
                return $0.id < $1.id
            },
            usesLegacyListAttribution: usesLegacyAttribution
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
