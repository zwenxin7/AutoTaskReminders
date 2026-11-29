import AppKit

struct EdgeDeadlineDay: Identifiable, Equatable {
    let date: Date
    /// Unfinished tasks. Today's list starts with late tasks.
    var tasks: [TaskItem] = []
    /// Tasks finished on this day, newest first.
    var completed: [TaskItem] = []
    var id: Date { date }
    var rowCount: Int { tasks.count + completed.count }
}

enum EdgeDeadlineRules {
    static let pastDayCount = 3
    static let futureDayCount = 6
    /// Three days on each side of today. Scroll down for the remaining days.
    static let visibleDayCount = 7
    static let collapsedTaskLimit = 3

    /// Finished tasks go on the day they were finished, and upcoming tasks on their due date.
    /// Late tasks stay in Today until they are finished or their deadline changes.
    static func days(
        tasks: [TaskItem], completed: [TaskItem] = [], now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> [EdgeDeadlineDay] {
        let today = calendar.startOfDay(for: now)
        var result = (-pastDayCount...futureDayCount).compactMap { offset -> EdgeDeadlineDay? in
            calendar.date(byAdding: .day, value: offset, to: today).map { EdgeDeadlineDay(date: $0) }
        }
        let indexes = Dictionary(uniqueKeysWithValues: result.enumerated().map { ($1.date, $0) })
        guard let todayIndex = indexes[today] else { return result }

        var seen = Set<String>()
        var late: [TaskItem] = []
        let entries = tasks.filter { !$0.isCompleted }.compactMap { task -> (TaskItem, Date)? in
            DeadlineColumnRules.deadline(for: task, calendar: calendar).map { (task, $0) }
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.id < rhs.0.id : lhs.1 < rhs.1
        }
        for (task, deadline) in entries where seen.insert(task.id).inserted {
            if deadline < today {
                late.append(task)
            } else if let index = indexes[calendar.startOfDay(for: deadline)] {
                result[index].tasks.append(task)
            }
        }
        result[todayIndex].tasks = TaskRanker.shared.ranked(late, at: now) + result[todayIndex].tasks

        // A reopened task can still be in the last completed list that was read.
        let unfinishedIDs = Set(tasks.filter { !$0.isCompleted }.map(\.id))
        var seenCompletions = Set<String>()
        let newestFirst = completed.sorted { lhs, rhs in
            let left = lhs.completedAt ?? .distantPast
            let right = rhs.completedAt ?? .distantPast
            return left == right ? lhs.id < rhs.id : left > right
        }
        for task in newestFirst where !unfinishedIDs.contains(task.id) &&
            seenCompletions.insert(task.edgeRowID).inserted {
            guard let date = task.completedAt,
                  let index = indexes[calendar.startOfDay(for: date)], index <= todayIndex else { continue }
            result[index].completed.append(task)
        }
        return result
    }

    /// Whole days since the due date, or nil if the task was due today or later.
    static func daysLate(_ task: TaskItem, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Int? {
        guard let deadline = DeadlineColumnRules.deadline(for: task, calendar: calendar),
              let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: deadline),
                                                 to: calendar.startOfDay(for: now)).day,
              days > 0 else { return nil }
        return days
    }

    /// Each task's next current or upcoming session, including long-term sessions.
    static func nextSessions(blocks: [DailyPlanBlock], anchors: [LongTermAnchor], now: Date) -> [String: Date] {
        let sessions = blocks.filter { [.pending, .started].contains($0.state) && $0.endDate > now }
            .map { ($0.taskID, $0.startDate) } +
            anchors.filter { [.planned, .started].contains($0.state) && $0.endDate > now }
            .map { ($0.reminderID, $0.startDate) }
        return Dictionary(sessions, uniquingKeysWith: min)
    }

    /// A planned step counts as planned time for its big task.
    static func nextSession(for task: TaskItem, in sessions: [String: Date]) -> Date? {
        ([task] + task.steps.filter { !$0.isCompleted }).compactMap { sessions[$0.id] }.min()
    }

    /// Uses the shortest clear label: a time today, a weekday this week, or a date after that.
    static func sessionLabel(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        if (1...6).contains(days) {
            style = Date.FormatStyle().weekday(.abbreviated)
        } else if days != 0 {
            style = Date.FormatStyle().month(.abbreviated).day()
        }
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func progress(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}

enum EdgeDeadlineLayout {
    static let rowHeight: CGFloat = 28
    static let dateWidth: CGFloat = 43
    static let timeColumnWidth: CGFloat = 44
    static let hoverDelay: TimeInterval = 0.5
    static let leaveDelay: TimeInterval = 0.12
    static let animationDuration: TimeInterval = 0.34
    static let collapseDuration: TimeInterval = 0.26

    static func height(rows: Int) -> CGFloat { CGFloat(max(0, rows)) * rowHeight + 1 }

    struct Overview: Equatable {
        var todayRows: Int
        var todayHeight: CGFloat
        var dayHeight: CGFloat
    }

    /// Today has the same height on quiet days and grows when needed. The other visible days shrink
    /// equally, down to three rows. Finished tasks can be hidden until hover, but unfinished tasks
    /// always stay visible in Today, even if the panel has to scroll.
    static func overview(viewportHeight: CGFloat, unfinishedToday: Int, finishedToday: Int) -> Overview {
        let viewport = viewportHeight.isFinite ? max(0, viewportHeight) : 0
        let minimum = height(rows: EdgeDeadlineRules.collapsedTaskLimit)
        let otherDays = CGFloat(EdgeDeadlineRules.visibleDayCount - 1)
        let equal = max(minimum, viewport / (otherDays + 1))
        let available = max(minimum, viewport - otherDays * minimum)
        let fitting = Int((available - 1) / rowHeight)
        let rows = min(unfinishedToday + finishedToday, max(unfinishedToday, fitting))
        let today = max(equal, height(rows: rows))
        return Overview(todayRows: rows, todayHeight: today,
                        dayHeight: max(minimum, (viewport - today) / otherDays))
    }

    static func handleFrame(in screen: NSRect) -> NSRect {
        let height = min(88, screen.height)
        return NSRect(x: screen.minX, y: screen.midY - height / 2,
                      width: min(22, screen.width), height: height)
    }

    static func drawerFrame(in available: NSRect) -> NSRect {
        let horizontalMargin = min(8, available.width / 4)
        let verticalMargin = min(12, available.height / 4)
        let width = min(max(248, available.width / 6), 360, available.width - 2 * horizontalMargin)
        return NSRect(x: available.minX + horizontalMargin,
                      y: available.minY + verticalMargin,
                      width: width, height: available.height - 2 * verticalMargin)
    }
}

extension TaskItem {
    /// Repeated completions of one reminder need separate rows.
    var edgeRowID: String {
        completedAt.map { "\(id)-\($0.timeIntervalSinceReferenceDate)" } ?? id
    }
}
