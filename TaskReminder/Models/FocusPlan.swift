import Foundation

/// A day, or a week starting on Monday. The ID uses the calendar date, so choices stay on
/// the same day after a time zone change.
struct FocusPeriod: Hashable {
    enum Kind: String { case day, week }
    let kind: Kind
    let start: Date
    let id: String

    init(_ kind: Kind, containing date: Date, calendar: Calendar) {
        self.kind = kind
        start = kind == .day ? calendar.startOfDay(for: date)
            : LongTermPlanningRules.mondayStart(for: date, calendar: calendar)
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: start)
        id = String(format: "%@:%04d-%02d-%02d", kind.rawValue, parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func moved(by count: Int, calendar: Calendar) -> FocusPeriod {
        let date = calendar.date(byAdding: .day, value: kind == .day ? count : count * 7, to: start) ?? start
        return FocusPeriod(kind, containing: date, calendar: calendar)
    }
}

/// Focus stores only task IDs. Titles, deadlines, steps and sessions stay with their own data.
struct FocusSelections: Codable, Equatable {
    /// Ordered task IDs by period ID.
    var choices: [String: [String]] = [:]
    /// Carryover that a confirmed plan left out, by period ID.
    var leftOut: [String: [String]] = [:]
    /// Periods whose plan was used or skipped after they began.
    var handled: Set<String> = []
    /// Weeks whose plan was confirmed. Skipping a plan or adding tasks by hand doesn't count.
    var planned: Set<String> = []
}

extension FocusSelections {
    /// Choices saved before `planned` was added must still load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(choices: try values.decode([String: [String]].self, forKey: .choices),
                  leftOut: try values.decode([String: [String]].self, forKey: .leftOut),
                  handled: try values.decode(Set<String>.self, forKey: .handled),
                  planned: try values.decodeIfPresent(Set<String>.self, forKey: .planned) ?? [])
    }
}

struct FocusSession: Identifiable, Equatable {
    enum Status { case live, started, done, unfinished }
    var id: String
    var taskID: String
    var title: String
    var start: Date
    var end: Date
    var status: Status
    var anchorID: UUID?
    var snoozedUntil: Date?
    /// The app never asked about this session after it passed.
    var isMissed = false

    var isOpen: Bool { status == .live || status == .started }
}

struct FocusDraft: Equatable {
    enum Kind { case today, thisWeek, nextWeek }
    struct Item: Identifiable, Equatable {
        var id: String
        var reason: String
        /// The late or due-soon task behind this row. It can be the row's own step or big task.
        var dueTaskID: String?
        var isOn: Bool
        var isMore = false
    }
    var kind: Kind
    var period: FocusPeriod
    var items: [Item]
    var showsMore = false
    /// Planning Today comes next.
    var continuesToToday = false
    /// Today's unsaved choices, kept while the user changes the week.
    var todayDraft: TodayDraft?

    struct TodayDraft: Equatable {
        var periodID: String
        var items: [Item]
    }

    /// Brings back the user's choices for tasks that are still offered, and tasks they added.
    mutating func restore(_ saved: TodayDraft) {
        guard saved.periodID == period.id else { return }
        for old in saved.items {
            if let index = items.firstIndex(where: { $0.id == old.id }) {
                items[index].isOn = old.isOn
                items[index].isMore = !old.isOn && old.isMore && items[index].dueTaskID == nil
            } else if old.reason == "Added" {
                items.append(old)
            }
        }
    }

    /// Adds new suggestions without changing anything the user has already decided.
    mutating func merge(_ fresh: FocusDraft) {
        for item in fresh.items {
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].dueTaskID = item.dueTaskID
                if item.dueTaskID != nil { items[index].isMore = false }
            } else {
                var added = item
                added.isOn = false
                added.isMore = kind == .today && item.dueTaskID == nil
                items.append(added)
            }
        }
    }
}

/// Recorded focus used to estimate how much fits in a day.
struct FocusHistory: Equatable {
    var minutesToday = 0
    var minutesTodayByTask: [String: Int] = [:]
    /// Nil until there is enough history to show a useful number.
    var usualMinutes: Int?

    static let requiredDays = 5

    /// Day totals count timers on several tasks at once as the clock time they share.
    /// Each task's own minutes today stay whole: it was worked on for all of that time.
    static func make(events: [BehaviorEvent], runs: [WorkRun] = [], now: Date, calendar: Calendar) -> FocusHistory {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -28, to: today) else { return FocusHistory() }
        var days: [Date: TimeInterval] = [:]
        var tasks: [String: TimeInterval] = [:]
        let shared = FocusOverlap.shared(events, runs: runs)
        for (event, sharedEvent) in zip(events, shared) where event.occurredAt >= start && event.occurredAt <= now {
            guard let seconds = event.recordedFocusSeconds else { continue }
            let day = calendar.startOfDay(for: event.occurredAt)
            days[day, default: 0] += sharedEvent.recordedFocusSeconds ?? 0
            if day == today { tasks[event.itemID, default: 0] += seconds }
        }
        let past = days.filter { $0.key != today }.values.sorted()
        var result = FocusHistory(minutesToday: Int((days[today] ?? 0) / 60),
                                  minutesTodayByTask: tasks.mapValues { Int($0 / 60) })
        if past.count >= requiredDays {
            // The middle day isn't skewed by one unusually long or short day.
            let middle = past.count / 2
            let seconds = past.count.isMultiple(of: 2) ? (past[middle - 1] + past[middle]) / 2 : past[middle]
            result.usualMinutes = max(15, Int((seconds / 900).rounded()) * 15)
        }
        return result
    }
}

/// Works out suggestions and totals from one snapshot of tasks, sessions and goals.
struct FocusPlanner {
    /// Used only to decide what starts selected when there isn't enough history. Never shown.
    static let fallbackMinutes = 180

    let now: Date
    let calendar: Calendar
    let sessions: [FocusSession]
    let history: FocusHistory
    private(set) var tasks: [String: TaskItem] = [:]
    /// Unfinished tasks in order, each followed by its unfinished steps.
    private(set) var openTasks: [TaskItem] = []
    private var parents: [String: String] = [:]
    /// Task IDs of long-term goals, by week ID.
    private let goals: [String: [String]]
    /// When delayed reminders return, by big task ID.
    private let delays: [String: Date]
    private let rank: ([TaskItem]) -> [TaskItem]

    init(roots: [TaskItem], completed: [TaskItem] = [], sessions: [FocusSession] = [], goals: [String: [String]] = [:],
         delays: [String: Date] = [:], history: FocusHistory = FocusHistory(), now: Date, calendar: Calendar,
         rank: @escaping ([TaskItem]) -> [TaskItem] = { $0 }) {
        self.now = now; self.calendar = calendar; self.goals = goals; self.delays = delays
        self.history = history; self.rank = rank
        self.sessions = sessions.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        for task in completed { tasks[task.id] = task }
        for root in roots {
            for task in [root] + root.steps {
                tasks[task.id] = task
                if task.id != root.id { parents[task.id] = root.id }
                if !task.isCompleted { openTasks.append(task) }
            }
        }
    }

    var today: FocusPeriod { FocusPeriod(.day, containing: now, calendar: calendar) }
    var thisWeek: FocusPeriod { FocusPeriod(.week, containing: now, calendar: calendar) }
    var nextWeek: FocusPeriod { thisWeek.moved(by: 1, calendar: calendar) }

    func period(for kind: FocusDraft.Kind) -> FocusPeriod {
        switch kind {
        case .today: return today
        case .thisWeek: return thisWeek
        case .nextWeek: return nextWeek
        }
    }

    // MARK: Tasks

    /// Missing tasks are hidden, not removed. One incomplete sync doesn't prove a task was deleted.
    func isOpen(_ id: String) -> Bool { tasks[id].map { !$0.isCompleted } ?? false }
    func parent(of id: String) -> TaskItem? { parents[id].flatMap { tasks[$0] } }
    func startable(_ task: TaskItem) -> TaskItem { task.nextStep ?? task }
    func goalIDs(in period: FocusPeriod) -> [String] { goals[period.id] ?? [] }

    /// This Week's choices and long-term goals. Today's plan comes only from these.
    func weekTaskIDs(_ state: FocusSelections) -> Set<String> {
        Set((state.choices[thisWeek.id] ?? []) + goalIDs(in: thisWeek))
    }

    /// Choosing a big task for the week includes its steps. Choosing a step doesn't include the rest of the task.
    func isInWeek(_ id: String, _ state: FocusSelections) -> Bool {
        let week = weekTaskIDs(state)
        return week.contains(id) || (parents[id].map(week.contains) ?? false)
    }

    func isWeekPlanned(_ state: FocusSelections) -> Bool {
        state.planned.contains(thisWeek.id) && !weekTaskIDs(state).isEmpty
    }

    /// The same task, or a big task and one of its steps. Two steps of the same task are separate.
    func overlaps(_ first: String, _ second: String) -> Bool {
        first == second || parents[first] == second || parents[second] == first
    }

    func deadline(_ task: TaskItem) -> Date? { DeadlineColumnRules.deadline(for: task, calendar: calendar) }
    func isLate(_ task: TaskItem) -> Bool { deadline(task).map { $0 < now } ?? false }
    func isDueSoon(_ task: TaskItem) -> Bool {
        guard let end = calendar.date(byAdding: .day, value: 2, to: today.start) else { return false }
        return deadline(task).map { $0 < end } ?? false
    }
    func isDueToday(_ task: TaskItem) -> Bool {
        task.dueDate.map { calendar.isDate($0, inSameDayAs: now) } ?? false
    }

    /// Time left, without counting the same work in both progress and today's focus.
    func remainingMinutes(_ task: TaskItem) -> Int {
        guard !task.isCompleted else { return 0 }
        guard task.steps.isEmpty else { return task.steps.reduce(0) { $0 + remainingMinutes($1) } }
        let byProgress = Double(task.durationMinutes) * (1 - min(max(task.progress, 0), 1))
        return max(0, min(Int(byProgress.rounded()), task.durationMinutes - (history.minutesTodayByTask[task.id] ?? 0)))
    }

    // MARK: Sessions

    func openSessions(for id: String) -> [FocusSession] {
        sessions.filter { $0.isOpen && $0.end > now && ($0.taskID == id || parents[$0.taskID] == id) }
    }
    func sessionsToday() -> [FocusSession] { sessions.filter { calendar.isDate($0.start, inSameDayAs: now) } }
    private func hasSessionToday(_ id: String) -> Bool {
        openSessions(for: id).contains { calendar.isDate($0.start, inSameDayAs: now) }
    }
    func sessionDueNow() -> FocusSession? {
        sessions.last {
            $0.isOpen && $0.start <= now && now < $0.end && ($0.snoozedUntil.map { $0 <= now } ?? true) && isOpen($0.taskID)
        }
    }
    func nextSessionToday() -> FocusSession? {
        sessionsToday().first { $0.isOpen && $0.start > now && isOpen($0.taskID) }
    }

    private func delay(for id: String) -> Date? {
        delays[parents[id] ?? id].flatMap { $0 > now ? $0 : nil }
    }

    /// The first task in Today that has no set time today.
    func firstUnscheduled(in choices: [String]) -> TaskItem? {
        choices.compactMap { tasks[$0] }.first {
            !$0.isCompleted && delay(for: $0.id) == nil && !hasSessionToday($0.id)
        }
    }

    /// Counts each task once, using its sessions today when it has any, plus focus already recorded.
    func plannedMinutes(for choices: [String]) -> Int {
        let tomorrow = today.moved(by: 1, calendar: calendar).start
        let selected = Set(choices)
        let blocks = sessionsToday().filter { $0.isOpen && $0.end > now && isOpen($0.taskID) }
        func minutes(_ session: FocusSession) -> Int {
            Int((session.end.timeIntervalSince(max(session.start, now)) / 60).rounded(.up))
        }
        var counted = Set<String>()
        var total = history.minutesToday
        for id in selected {
            guard let task = tasks[id], !task.isCompleted, !(parents[id].map(selected.contains) ?? false),
                  delay(for: id).map({ $0 < tomorrow }) ?? true else { continue }
            let own = blocks.filter { $0.taskID == id || parents[$0.taskID] == id }
            counted.formUnion(own.map(\.id))
            total += own.isEmpty ? remainingMinutes(task) : own.reduce(0) { $0 + minutes($1) }
        }
        return total + blocks.filter { !counted.contains($0.id) }.reduce(0) { $0 + minutes($1) }
    }

    // MARK: Suggestions

    func carryover(to period: FocusPeriod, state: FocusSelections) -> [FocusDraft.Item] {
        let chosen = state.choices[period.id] ?? []
        let left = Set(state.leftOut[period.id] ?? [])
        func isOffered(_ id: String) -> Bool {
            isOpen(id) && !left.contains(id) && !chosen.contains { overlaps($0, id) } &&
                !(period.kind == .day && (hasSessionToday(id) || !isInWeek(id, state)))
        }
        // Look back a week for days and four weeks for weeks, in case some had no plan.
        var items: [FocusDraft.Item] = []
        for offset in 1...(period.kind == .day ? 7 : 4) {
            let previous = period.moved(by: -offset, calendar: calendar)
            guard let ids = state.choices[previous.id], !ids.isEmpty else { continue }
            let reason = carryoverReason(previous, offset: offset, to: period)
            items = ids.filter(isOffered).map { FocusDraft.Item(id: $0, reason: reason, isOn: false) }
            break
        }
        guard period.kind == .day, let earliest = calendar.date(byAdding: .day, value: -2, to: period.start) else { return items }
        for session in sessions where session.isMissed && session.start >= earliest && session.start < period.start {
            guard isOffered(session.taskID), openSessions(for: session.taskID).isEmpty,
                  !items.contains(where: { $0.id == session.taskID }) else { continue }
            items.append(FocusDraft.Item(id: session.taskID, reason: "Missed session", isOn: false))
        }
        return items
    }

    private func carryoverReason(_ previous: FocusPeriod, offset: Int, to period: FocusPeriod) -> String {
        if period.kind == .day {
            return offset == 1 ? "Unfinished yesterday"
                : "Unfinished \(previous.start.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide)))"
        }
        if previous == thisWeek { return "Unfinished this week" }
        return offset == 1 ? "Unfinished last week" : "Unfinished \(offset) weeks ago"
    }

    /// Late tasks and tasks due by the end of tomorrow that don't have a plan.
    private func urgent(_ state: FocusSelections) -> [TaskItem] {
        let chosen = state.choices[today.id] ?? []
        let tomorrow = state.choices[today.moved(by: 1, calendar: calendar).id] ?? []
        let found = openTasks.filter { task in
            guard isDueSoon(task), let deadline = deadline(task),
                  !chosen.contains(where: { overlaps($0, task.id) }) else { return false }
            if !isDueToday(task) || isLate(task), tomorrow.contains(where: { overlaps($0, task.id) }) { return false }
            return !sessions.contains {
                $0.isOpen && $0.end > now && overlaps($0.taskID, task.id) && (isLate(task) || $0.end <= deadline)
            }
        }
        func byDeadline(_ tasks: [TaskItem]) -> [TaskItem] {
            tasks.sorted { (deadline($0) ?? .distantFuture, $0.id) < (deadline($1) ?? .distantFuture, $1.id) }
        }
        let late = found.filter(isLate)
        let upcoming = found.filter { !isLate($0) }
        return byDeadline(upcoming.filter(isDueToday)) + rank(late) + byDeadline(upcoming.filter { !isDueToday($0) })
    }

    /// How many unplanned tasks are due today or tomorrow but aren't in This Week.
    func dueOutsideWeek(_ state: FocusSelections, choosing selected: [String]) -> Int {
        let covered = weekTaskIDs(state).union(selected)
        let due = urgent(state).filter { task in
            (!isLate(task) || isDueToday(task)) && !covered.contains { overlaps($0, task.id) }
        }
        let ids = Set(due.map(\.id))
        return due.filter { !(parents[$0.id].map(ids.contains) ?? false) }.count
    }

    func draft(_ kind: FocusDraft.Kind, state: FocusSelections) -> FocusDraft {
        let period = period(for: kind)
        return FocusDraft(kind: kind, period: period, items: kind == .today ? todayItems(state) : weekItems(period, state))
    }

    /// The week is chosen from every unfinished task, so none are hidden. Only earlier choices and
    /// unfinished priorities start selected.
    private func weekItems(_ period: FocusPeriod, _ state: FocusSelections) -> [FocusDraft.Item] {
        let goals = Set(goalIDs(in: period))
        let items = (state.choices[period.id] ?? []).filter(isOpen).map {
            FocusDraft.Item(id: $0, reason: "Already chosen", isOn: true)
        } + carryover(to: period, state: state).filter { !goals.contains($0.id) }.map {
            FocusDraft.Item(id: $0.id, reason: $0.reason, isOn: true)
        }
        let listed = goals.union(items.map(\.id))
        // A big task is as urgent as its earliest unfinished step.
        let others = openTasks.filter { parents[$0.id] == nil && !listed.contains($0.id) }.map { task in
            (task: task, due: ([task] + task.steps.filter { !$0.isCompleted }).filter { deadline($0) != nil }
                .min { deadline($0)! < deadline($1)! })
        }
        let due = Dictionary(uniqueKeysWithValues: others.map { ($0.task.id, $0.due) })
        func date(_ task: TaskItem) -> Date { due[task.id].flatMap { $0 }.flatMap(deadline) ?? .distantFuture }
        let late = others.map(\.task).filter { date($0) < now }
        let upcoming = others.map(\.task).filter { date($0) >= now && date($0) != .distantFuture }
        let undated = others.map(\.task).filter { date($0) == .distantFuture }
        let sorted = rank(late) + upcoming.sorted { (date($0), $0.id) < (date($1), $1.id) } + rank(undated)
        return items + sorted.map {
            FocusDraft.Item(id: $0.id, reason: "", dueTaskID: due[$0.id].flatMap { $0?.id }, isOn: false)
        }
    }

    private func todayItems(_ state: FocusSelections) -> [FocusDraft.Item] {
        enum Group { case chosen, week, scheduledLater, carryover, due }
        var rows: [(item: FocusDraft.Item, group: Group)] = []
        // A task with several reasons appears once. Being late or due soon is the most useful one.
        func put(_ id: String, _ reason: String, _ group: Group) {
            guard let task = tasks[id], !task.isCompleted else { return }
            let due = isDueSoon(task) ? id : nil
            if let index = rows.firstIndex(where: { overlaps($0.item.id, id) }) {
                if let due, rows[index].group != .chosen,
                   rows[index].item.dueTaskID.flatMap({ tasks[$0] }).flatMap(deadline).map({ deadline(task)! < $0 }) ?? true {
                    rows[index].item.dueTaskID = due
                }
                return
            }
            guard isInWeek(id, state) else { return }
            rows.append((FocusDraft.Item(id: id, reason: reason, dueTaskID: due, isOn: false), group))
        }

        // Tasks the user already put in Today stay, even if they aren't in This Week.
        let chosen = (state.choices[today.id] ?? []).filter(isOpen)
        for id in chosen where !rows.contains(where: { $0.item.id == id }) {
            let due = tasks[id].map(isDueSoon) == true ? id : nil
            rows.append((FocusDraft.Item(id: id, reason: "Already in Today", dueTaskID: due, isOn: false), .chosen))
        }
        let week = state.choices[thisWeek.id] ?? []
        let weekEnd = nextWeek.start
        var seen = Set<String>()
        for id in week + goalIDs(in: thisWeek) where isOpen(id) && seen.insert(id).inserted {
            guard let task = tasks[id], !hasSessionToday(id) else { continue }
            let target = startable(task)
            let reason = target.id != id ? task.title : week.contains(id) ? "This Week" : "Long-term goal"
            let isScheduled = openSessions(for: id).contains { $0.start < weekEnd }
            put(target.id, reason, isScheduled ? .scheduledLater : .week)
        }
        for item in carryover(to: today, state: state) { put(item.id, item.reason, .carryover) }
        for task in urgent(state) { put(task.id, "", .due) }

        // Start with work that can't wait and one weekly priority. Add the rest only if it fits.
        var total = plannedMinutes(for: chosen)
        func choose(_ index: Int) {
            rows[index].item.isOn = true
            if rows[index].group != .chosen { total += tasks[rows[index].item.id].map(remainingMinutes) ?? 0 }
        }
        for index in rows.indices {
            let isDue = rows[index].item.dueTaskID.flatMap { tasks[$0] }.map(isDueToday) ?? false
            if rows[index].group == .chosen || isDue { choose(index) }
        }
        if !rows.contains(where: { $0.group == .week && $0.item.isOn }),
           let first = rows.firstIndex(where: { $0.group == .week }) { choose(first) }
        let limit = history.usualMinutes ?? Self.fallbackMinutes
        for index in rows.indices where !rows[index].item.isOn && rows[index].group != .scheduledLater {
            let minutes = tasks[rows[index].item.id].map(remainingMinutes) ?? 0
            if total + minutes <= limit { choose(index) }
        }
        return rows.map { row in
            var item = row.item
            item.isMore = !item.isOn && item.dueTaskID == nil // Never hide the week's late or due-soon tasks.
            return item
        }
    }
}
