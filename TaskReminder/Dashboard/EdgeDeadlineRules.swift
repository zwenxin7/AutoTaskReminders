import AppKit

struct EdgeDeadlineDay: Identifiable, Equatable {
    let date: Date
    /// Unfinished tasks. Today's list starts with tasks chosen or scheduled for today.
    var tasks: [TaskItem] = []
    /// Tasks finished on this day, newest first.
    var completed: [TaskItem] = []
    var id: Date { date }
    var rowCount: Int { tasks.count + completed.count }
}

/// A task's current or next planned time.
struct EdgeSession: Equatable {
    var start: Date
    var end: Date
    /// Set when the panel can move this session. Started and long-term sessions can't be moved here.
    var blockID: String?
}

enum EdgeDeadlineRules {
    static let pastDayCount = 3
    static let futureDayCount = 6
    /// Three days on each side of today. Scroll down for the remaining days.
    static let visibleDayCount = 7
    static let collapsedTaskLimit = 3

    /// Tasks in Focus for today come first, in the user's order, then tasks scheduled for today.
    /// A missed session still counts, so its task doesn't drop out of Today.
    static func todayPicks(focus: [String], blocks: [DailyPlanBlock], anchors: [LongTermAnchor], now: Date,
                           calendar: Calendar = .autoupdatingCurrent) -> [String] {
        let sessions = blocks.filter { $0.state != .completed }.map { ($0.startDate, $0.taskID) } +
            anchors.filter { [.planned, .started, .missed, .needsReplan].contains($0.state) }.map { ($0.startDate, $0.reminderID) }
        let scheduled = sessions.filter { calendar.isDate($0.0, inSameDayAs: now) }
            .sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }.map(\.1)
        var seen = Set<String>()
        return (focus + scheduled).filter { seen.insert($0).inserted }
    }

    /// Finished tasks go on the day they were finished, and upcoming tasks on their due date.
    /// Today also has the tasks picked for it. Other late tasks are in `lateTasks`, so they don't crowd Today.
    static func days(
        tasks: [TaskItem], completed: [TaskItem] = [], todayPicks: [String] = [], now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> [EdgeDeadlineDay] {
        let today = calendar.startOfDay(for: now)
        var result = (-pastDayCount...futureDayCount).compactMap { offset -> EdgeDeadlineDay? in
            calendar.date(byAdding: .day, value: offset, to: today).map { EdgeDeadlineDay(date: $0) }
        }
        let indexes = Dictionary(uniqueKeysWithValues: result.enumerated().map { ($1.date, $0) })
        guard let todayIndex = indexes[today] else { return result }

        var seen = Set<String>()
        let entries = tasks.filter { !$0.isCompleted }.compactMap { task -> (TaskItem, Date)? in
            DeadlineColumnRules.deadline(for: task, calendar: calendar).map { (task, $0) }
        }.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.0.id < rhs.0.id : lhs.1 < rhs.1
        }
        for (task, deadline) in entries where seen.insert(task.id).inserted {
            if deadline >= today, let index = indexes[calendar.startOfDay(for: deadline)] {
                result[index].tasks.append(task)
            }
        }
        let unfinished = Dictionary(tasks.filter { !$0.isCompleted }.map { ($0.id, $0) }) { first, _ in first }
        let picked = todayPicks.compactMap { unfinished[$0] }
        let pickedIDs = Set(picked.map(\.id))
        result[todayIndex].tasks = picked + result[todayIndex].tasks.filter { !pickedIDs.contains($0.id) }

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

    /// Late tasks that aren't in Today, in priority order. They stay here until they are finished,
    /// picked for today or given a new deadline.
    static func lateTasks(_ tasks: [TaskItem], days: [EdgeDeadlineDay], now: Date,
                          calendar: Calendar = .autoupdatingCurrent) -> [TaskItem] {
        var seen = Set(days.flatMap(\.tasks).map(\.id))
        return TaskRanker.shared.ranked(tasks.filter {
            !$0.isCompleted && daysLate($0, now: now, calendar: calendar) != nil && seen.insert($0.id).inserted
        }, at: now)
    }

    /// Unfinished tasks missing from the days and Late: This Week first, each group in priority order. Steps are left out because
    /// they belong to a big task that is already listed.
    static func otherTasks(_ tasks: [TaskItem], days: [EdgeDeadlineDay], now: Date,
                           thisWeek: Set<String> = [], calendar: Calendar = .autoupdatingCurrent) -> [TaskItem] {
        var seen = Set(days.flatMap(\.tasks).map(\.id))
        let ranked = TaskRanker.shared.ranked(tasks.filter {
            !$0.isCompleted && $0.hierarchy?.parentID == nil &&
                daysLate($0, now: now, calendar: calendar) == nil && seen.insert($0.id).inserted
        }, at: now)
        return ranked.filter { isInWeek($0, thisWeek) } + ranked.filter { !isInWeek($0, thisWeek) }
    }

    /// Choosing a step also marks its big task.
    static func isInWeek(_ task: TaskItem, _ thisWeek: Set<String>) -> Bool {
        thisWeek.contains(task.id) || task.steps.contains { !$0.isCompleted && thisWeek.contains($0.id) }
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
    static func nextSessions(blocks: [DailyPlanBlock], anchors: [LongTermAnchor], now: Date) -> [String: EdgeSession] {
        let sessions = blocks.filter { [.pending, .started].contains($0.state) && $0.endDate > now }
            .map { ($0.taskID, EdgeSession(start: $0.startDate, end: $0.endDate,
                                           blockID: $0.state == .pending ? $0.id : nil)) } +
            anchors.filter { [.planned, .started].contains($0.state) && $0.endDate > now }
            .map { ($0.reminderID, EdgeSession(start: $0.startDate, end: $0.endDate)) }
        return Dictionary(sessions) { $1.start < $0.start ? $1 : $0 }
    }

    /// A planned step counts as planned time for its big task.
    static func nextSession(for task: TaskItem, in sessions: [String: EdgeSession]) -> EdgeSession? {
        ([task] + task.steps.filter { !$0.isCompleted }).compactMap { sessions[$0.id] }
            .min { $0.start < $1.start }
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

    /// Also shows the time for a session on another day.
    static func sessionTime(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let label = sessionLabel(date, now: now, calendar: calendar)
        guard !calendar.isDate(date, inSameDayAs: now) else { return label }
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return "\(label) \(date.formatted(style))"
    }

    /// Date-only deadlines end a fraction of a second before midnight. Formatting that directly
    /// would round it to the next day.
    static func deadlineLabel(_ deadline: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let seconds = deadline.timeIntervalSinceReferenceDate
        let isDateOnly = seconds != seconds.rounded(.down)
        var style = Date.FormatStyle(date: .abbreviated, time: isDateOnly ? .omitted : .shortened)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return Date(timeIntervalSinceReferenceDate: seconds.rounded(.down)).formatted(style)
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
    static let otherHoverDelay: TimeInterval = 0.16
    static let otherLeaveDelay: TimeInterval = 0.12
    static let otherBarHeight: CGFloat = 30
    /// Undo and Change fit in the same space as the summary, so planning doesn't move any rows.
    static let footerHeight: CGFloat = 36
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
