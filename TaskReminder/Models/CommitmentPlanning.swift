import Foundation

// MARK: Commitments

/// Work that must be done by a date: a long-term plan with a target date, or any open task with
/// a due date in Reminders. A read model only: nothing here writes to Reminders.
struct Commitment: Identifiable, Equatable {
    enum Source: Equatable {
        /// A long-term plan with a target date.
        case plan(UUID)
        /// An open task with a due date and no target-date plan.
        case dueDate
    }

    var id: String
    var source: Source
    var title: String
    /// The open task this commitment belongs to. Nil when a plan's task isn't open in Reminders.
    var taskID: String?
    var reminderID: String
    /// The date used for pace: the plan's own date when there is one, else the Reminders due date.
    var mustBeDoneBy: Date
    /// The due date in Reminders, when the task has one. Shown when it differs from the local date.
    var remindersDueDate: Date? = nil
    /// The plan's own estimate, else the task's estimate (the sum of its steps).
    var effortMinutes: Int?
    /// Sessions on these tasks count toward the commitment: the task, its steps and its Reminder.
    var sessionTaskIDs: Set<String>
    /// Estimates of steps already checked off in Reminders. They count as done even without a
    /// timed session.
    var completedStepMinutes: Int = 0

    var planID: UUID? {
        if case .plan(let id) = source { return id }
        return nil
    }

    /// The local date and the Reminders due date are on different days.
    func datesDiffer(calendar: Calendar) -> Bool {
        guard let remindersDueDate else { return false }
        return !calendar.isDate(remindersDueDate, inSameDayAs: mustBeDoneBy)
    }

    func owns(_ session: PlanSession) -> Bool {
        if let planID, session.planID == planID { return true }
        return sessionTaskIDs.contains(session.taskID)
    }
}

enum CommitmentProvider {
    static let nearDays = 14

    /// Every target-date plan that isn't completed, then every open top-level task with a due
    /// date that has no such plan, sorted by must-be-done-by date.
    ///
    /// Only what the user marked counts: a target-date plan, or a task in `preferences.marked`
    /// (marked, edited, given an effort, or chosen in + New). A due date in Reminders alone never
    /// adds an item. Anything the user removed stays out until added back.
    static func commitments(
        plans: [LongTermPlan],
        tasks: [TaskItem],
        preferences: CommitmentPreferences = CommitmentPreferences(),
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> [Commitment] {
        let stepIDs = Set(tasks.flatMap { $0.steps.map(\.id) })
        let topLevel = tasks.filter { !$0.isCompleted && !stepIDs.contains($0.id) }
        func matches(_ task: TaskItem, _ plan: LongTermPlan) -> Bool {
            task.reminderID == plan.reminderID || task.id == plan.reminderID
        }
        func sessionIDs(_ task: TaskItem?, reminderID: String) -> Set<String> {
            var ids: Set<String> = [reminderID]
            if let task {
                ids.insert(task.id)
                if !task.reminderID.isEmpty { ids.insert(task.reminderID) }
                for step in task.steps {
                    ids.insert(step.id)
                    if !step.reminderID.isEmpty { ids.insert(step.reminderID) }
                }
            }
            return ids
        }

        let targetPlans = plans.filter { $0.horizonKind == .targetDate && $0.state != .completed }
        var result: [Commitment] = targetPlans.compactMap { plan in
            guard !preferences.isRemoved(plan.reminderID) else { return nil }
            let task = topLevel.first { matches($0, plan) }
            return Commitment(
                id: "plan:\(plan.id.uuidString)",
                source: .plan(plan.id),
                title: preferences.titles[plan.reminderID] ?? task?.title ?? plan.title,
                taskID: task?.id,
                reminderID: plan.reminderID,
                // The user's own date wins; Reminders is never changed to match it.
                mustBeDoneBy: plan.horizonDate,
                remindersDueDate: task.flatMap { DeadlineColumnRules.deadline(for: $0, calendar: calendar) },
                effortMinutes: plan.effectiveEffortMinutes(taskMinutes: task?.durationMinutes),
                sessionTaskIDs: sessionIDs(task, reminderID: plan.reminderID),
                completedStepMinutes: task.map(completedStepMinutes) ?? 0
            )
        }
        for task in topLevel where !targetPlans.contains(where: { matches(task, $0) }) {
            guard let due = DeadlineColumnRules.deadline(for: task, calendar: calendar),
                  !preferences.isRemoved(task.reminderID),
                  preferences.marked.contains(task.reminderID) || preferences.marked.contains(task.id) else { continue }
            result.append(Commitment(
                id: "task:\(task.id)",
                source: .dueDate,
                title: preferences.titles[task.reminderID] ?? task.title,
                taskID: task.id,
                reminderID: task.reminderID,
                mustBeDoneBy: due,
                remindersDueDate: due,
                effortMinutes: preferences.efforts[task.reminderID] ?? task.durationMinutes,
                sessionTaskIDs: sessionIDs(task, reminderID: task.reminderID),
                completedStepMinutes: completedStepMinutes(task)
            ))
        }
        return result.sorted {
            $0.mustBeDoneBy != $1.mustBeDoneBy ? $0.mustBeDoneBy < $1.mustBeDoneBy
                : ($0.title != $1.title ? $0.title < $1.title : $0.id < $1.id)
        }
    }

    static func completedStepMinutes(_ task: TaskItem) -> Int {
        task.steps.filter(\.isCompleted).reduce(0) { $0 + max($1.durationMinutes, 0) }
    }

    /// Overdue commitments and those due within the next 14 days come first; the rest are later.
    static func split(
        _ commitments: [Commitment], now: Date, days: Int = nearDays,
        calendar: Calendar = .autoupdatingCurrent
    ) -> (next: [Commitment], later: [Commitment]) {
        let cutoff = DeadlineColumnRules.cutoff(for: .nextDays(days), now: now, calendar: calendar)
        let sorted = commitments.sorted { $0.mustBeDoneBy < $1.mustBeDoneBy }
        return (sorted.filter { $0.mustBeDoneBy <= cutoff }, sorted.filter { $0.mustBeDoneBy > cutoff })
    }
}

// MARK: Sessions

/// One planned stretch of work, read from either a Plan Today session or a long-term focus
/// block. Changes are still written to the store that owns it.
struct PlanSession: Identifiable, Equatable {
    enum State: String, Equatable { case planned, done, missed, moved }
    enum Source: Equatable {
        case block(String)
        case anchor(UUID)
    }

    var id: String
    var source: Source
    var taskID: String
    var reminderID: String?
    var planID: UUID?
    var title: String
    var start: Date
    var minutes: Int
    var state: State
    /// Keys that identify the same focus time recorded in more than one place.
    var dedupeKeys: Set<String>

    var end: Date { start.addingTimeInterval(TimeInterval(minutes * 60)) }
    var interval: DateInterval { DateInterval(start: start, end: end) }
}

enum PlanSessionReader {
    static func session(_ block: DailyPlanBlock, now: Date) -> PlanSession {
        let state: PlanSession.State
        switch block.state {
        case .pending: state = block.endDate <= now ? .missed : .planned
        case .started: state = .planned
        case .completed: state = .done
        case .needsReplan: state = .missed
        case .moved: state = .moved
        }
        return PlanSession(
            id: "block:\(block.id)", source: .block(block.id), taskID: block.taskID, reminderID: nil,
            planID: nil, title: block.displayTitle, start: block.startDate,
            minutes: max(block.durationMinutes, 0), state: state, dedupeKeys: ["block:\(block.id)"]
        )
    }

    static func session(_ anchor: LongTermAnchor, now: Date) -> PlanSession {
        let state: PlanSession.State
        switch anchor.state {
        // A planned block whose time has passed is missed, even before the coordinator marks it.
        case .planned: state = anchor.endDate <= now ? .missed : .planned
        case .started: state = .planned
        case .valid, .completed: state = .done
        case .missed, .needsReplan: state = .missed
        case .moved: state = .moved
        }
        let minutes = Int((anchor.endDate.timeIntervalSince(anchor.startDate) / 60).rounded())
        // Recorded keys may name the Plan Today session the anchor's time was logged in.
        let keys = Set(anchor.sessionDedupeKeys.flatMap { [$0, "block:\($0)"] })
            .union(["anchor:\(anchor.id.uuidString)"])
        return PlanSession(
            id: "anchor:\(anchor.id.uuidString)", source: .anchor(anchor.id), taskID: anchor.reminderID,
            reminderID: anchor.reminderID, planID: anchor.planID, title: anchor.title,
            start: anchor.startDate, minutes: max(minutes, 0), state: state, dedupeKeys: keys
        )
    }

    static func sessions(blocks: [DailyPlanBlock], anchors: [LongTermAnchor], now: Date) -> [PlanSession] {
        (blocks.map { session($0, now: now) } + anchors.map { session($0, now: now) })
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
    }
}

// MARK: Pace

struct CommitmentPace: Equatable {
    var effortMinutes: Int
    var hasEffort: Bool
    var doneMinutes: Int
    var remainingMinutes: Int
    /// Planned time from now through the must-be-done-by date.
    var plannedMinutes: Int
    /// Remaining work that no planned session covers. Zero when on pace.
    var shortByMinutes: Int
    /// Planned time beyond what's needed.
    var extraPlannedMinutes: Int
    /// Nil when there is no effort to measure against.
    var percentDone: Double?
    var isPastDue: Bool
    var missedSessionCount: Int

    var isOnPace: Bool { shortByMinutes == 0 }

    static func make(for commitment: Commitment, sessions: [PlanSession], now: Date) -> CommitmentPace {
        let owned = sessions.filter(commitment.owns)
        let effort = max(commitment.effortMinutes ?? 0, 0)
        // Checked-off steps move the bar even when no session was timed.
        let done = max(doneMinutes(owned), commitment.completedStepMinutes)
        let remaining = max(0, effort - done)
        let deadline = commitment.mustBeDoneBy
        let planned: Int
        if deadline > now {
            let seconds = owned.filter { $0.state == .planned }.reduce(0.0) { total, session in
                let start = max(session.start, now), end = min(session.end, deadline)
                return total + max(0, end.timeIntervalSince(start))
            }
            planned = Int((seconds / 60).rounded(.down))
        } else {
            planned = 0
        }
        return CommitmentPace(
            effortMinutes: effort,
            hasEffort: effort > 0,
            doneMinutes: done,
            remainingMinutes: remaining,
            plannedMinutes: planned,
            shortByMinutes: max(0, remaining - planned),
            extraPlannedMinutes: max(0, planned - remaining),
            percentDone: effort > 0 ? min(1, Double(done) / Double(effort)) : nil,
            isPastDue: deadline <= now,
            missedSessionCount: owned.filter { $0.state == .missed }.count
        )
    }

    /// Completed time, counted once: a session also recorded under another key, or two sessions
    /// covering the same minutes, never add up twice.
    static func doneMinutes(_ sessions: [PlanSession]) -> Int {
        var seen: Set<String> = []
        var intervals: [DateInterval] = []
        for session in sessions.filter({ $0.state == .done }).sorted(by: { $0.id < $1.id }) {
            guard seen.isDisjoint(with: session.dedupeKeys) else { continue }
            seen.formUnion(session.dedupeKeys)
            if session.minutes > 0 { intervals.append(session.interval) }
        }
        var total: TimeInterval = 0
        var current: DateInterval?
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            guard let last = current, interval.start <= last.end else {
                if let last = current { total += last.duration }
                current = interval
                continue
            }
            current = DateInterval(start: last.start, end: max(last.end, interval.end))
        }
        if let last = current { total += last.duration }
        return Int((total / 60).rounded())
    }
}

// MARK: Capacity

enum PlanCapacity {
    static let fallbackMinutes = FocusPlanner.fallbackMinutes

    /// How much focus fits in a usual day, from recorded history.
    static func usualMinutesPerDay(_ history: FocusHistory) -> Int {
        history.usualMinutes ?? fallbackMinutes
    }
}

// MARK: Re-spread

/// A new session the re-spread adds. Written as a Plan Today session.
struct RespreadSession: Equatable {
    var taskID: String
    var title: String
    var start: Date
    var minutes: Int
    var end: Date { start.addingTimeInterval(TimeInterval(minutes * 60)) }
}

/// Extra minutes added to the end of a session already planned that day.
struct RespreadExtension: Equatable {
    var session: PlanSession
    var extraMinutes: Int
}

struct RespreadPlan: Equatable {
    /// Missed sessions that become records only.
    var moved: [PlanSession] = []
    var added: [RespreadSession] = []
    /// A day that already has a session for this item gets more time on it, not a second session.
    var extended: [RespreadExtension] = []
    /// Time that found no free slot before the must-be-done-by date.
    var unplacedMinutes = 0

    var isEmpty: Bool { moved.isEmpty && added.isEmpty && extended.isEmpty }
}

enum RespreadRules {
    static let maximumSessionMinutes = 60
    static let minimumSessionMinutes = 15
    /// A session grown by re-spread stays at most this long.
    static let maximumMergedMinutes = 180

    /// Marks the commitment's missed sessions as moved, keeps every planned session, and adds
    /// catch-up sessions until the commitment is on pace again. Each new session goes on the
    /// least-loaded day from today through the must-be-done-by date, in a free time found the same
    /// way Later finds one (`busy` and `hours` come from Smart Later).
    static func plan(
        for commitment: Commitment,
        sessions: [PlanSession],
        busy: [LaterBusyTime],
        hours: [DateInterval],
        now: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> RespreadPlan {
        let owned = sessions.filter(commitment.owns)
        var result = RespreadPlan()
        result.moved = owned.filter { $0.state == .missed }
        let pace = CommitmentPace.make(for: commitment, sessions: sessions, now: now)
        var needed = pace.shortByMinutes
        let deadline = commitment.mustBeDoneBy
        guard needed > 0, deadline > now else {
            result.unplacedMinutes = needed
            return result
        }

        var blocked = busy
        for session in sessions where session.state == .planned && session.end > now {
            blocked.append(LaterBusyTime(interval: session.interval, title: session.title))
        }
        var load: [Date: Int] = [:]
        for session in sessions where session.state == .planned {
            load[calendar.startOfDay(for: session.start), default: 0] += session.minutes
        }
        var days: [Date] = []
        var day = calendar.startOfDay(for: now)
        while day < deadline {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }

        // Catch-ups name the missed sessions they replace, oldest first.
        var missedQueue = result.moved.sorted { $0.start < $1.start }.map { ($0, $0.minutes) }
        func consumeMissed(_ minutes: Int) {
            var remaining = minutes
            while remaining > 0, !missedQueue.isEmpty {
                let used = min(remaining, missedQueue[0].1)
                missedQueue[0].1 -= used
                remaining -= used
                if missedQueue[0].1 <= 0 { missedQueue.removeFirst() }
            }
        }
        // This item's sessions per day that can grow: planned ones ahead, and ones added here.
        var existing: [Date: PlanSession] = [:]
        var anchoredDays: Set<Date> = []
        for session in owned where session.state == .planned && session.start > now {
            let day = calendar.startOfDay(for: session.start)
            guard case .block = session.source else { anchoredDays.insert(day); continue }
            if existing[day].map({ session.end > $0.end }) ?? true { existing[day] = session }
        }
        var addedIndex: [Date: Int] = [:]
        var extraByID: [String: Int] = [:]

        func extensionSlot(after end: Date, minutes: Int, ignoring own: DateInterval, day: Date) -> Int? {
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: day)!
            var length = minutes
            while length >= minimumSessionMinutes {
                let interval = DateInterval(start: end, duration: TimeInterval(length * 60))
                let fits = interval.end <= min(dayEnd, deadline) &&
                    hours.contains { $0.start <= interval.start && interval.end <= $0.end } &&
                    !blocked.contains {
                        $0.interval != own && $0.interval.start < interval.end.addingTimeInterval(SmartLaterRules.buffer) &&
                            interval.start < $0.interval.end
                    }
                if fits { return length }
                length -= 15
            }
            return nil
        }

        while needed > 0 {
            let candidates = days.sorted { (load[$0] ?? 0, $0) < (load[$1] ?? 0, $1) }
            var placed = false
            for day in candidates {
                let want = chunk(needed)
                if anchoredDays.contains(day) { continue }
                if let index = addedIndex[day] {
                    // A session added earlier in this re-spread grows instead of a second one.
                    let current = result.added[index]
                    let own = DateInterval(start: current.start, end: current.end)
                    guard current.minutes < maximumMergedMinutes,
                          let extra = extensionSlot(after: current.end, minutes: min(want, maximumMergedMinutes - current.minutes),
                                                    ignoring: own, day: day) else { continue }
                    result.added[index].minutes += extra
                    blocked.removeAll { $0.interval == own }
                    blocked.append(LaterBusyTime(interval: DateInterval(start: current.start, end: result.added[index].end),
                                                 title: current.title))
                    consumeMissed(extra)
                    load[day, default: 0] += extra
                    needed -= extra
                    placed = true
                    break
                }
                if let session = existing[day] {
                    // The day already has a session for this item: make it longer.
                    let total = session.minutes + (extraByID[session.id] ?? 0)
                    let end = session.start.addingTimeInterval(TimeInterval(total * 60))
                    let own = DateInterval(start: session.start, end: end)
                    guard total < maximumMergedMinutes,
                          let extra = extensionSlot(after: end, minutes: min(want, maximumMergedMinutes - total),
                                                    ignoring: own, day: day) else { continue }
                    extraByID[session.id, default: 0] += extra
                    blocked.removeAll { $0.interval == own || $0.interval == session.interval }
                    blocked.append(LaterBusyTime(interval: DateInterval(start: session.start, duration: TimeInterval((total + extra) * 60)),
                                                 title: session.title))
                    consumeMissed(extra)
                    load[day, default: 0] += extra
                    needed -= extra
                    placed = true
                    break
                }
                guard let interval = slot(on: day, minutes: want, deadline: deadline, busy: blocked, hours: hours,
                                          now: now, calendar: calendar) else { continue }
                let minutes = Int(interval.duration / 60)
                var title = "Extra time: \(commitment.title)"
                var taskID = commitment.taskID
                if let first = missedQueue.first {
                    title = "Catch up: \(first.0.title)"
                    taskID = first.0.planID == nil ? first.0.taskID : (commitment.taskID ?? first.0.taskID)
                }
                guard let taskID else { continue }
                consumeMissed(minutes)
                result.added.append(RespreadSession(taskID: taskID, title: title, start: interval.start, minutes: minutes))
                addedIndex[day] = result.added.count - 1
                blocked.append(LaterBusyTime(interval: interval, title: title))
                load[day, default: 0] += minutes
                needed -= minutes
                placed = true
                break
            }
            if !placed { break }
        }
        result.extended = owned.compactMap { session in
            extraByID[session.id].map { RespreadExtension(session: session, extraMinutes: $0) }
        }
        result.unplacedMinutes = max(needed, 0)
        return result
    }

    /// Up to an hour, in quarter hours.
    private static func chunk(_ needed: Int) -> Int {
        let rounded = (max(needed, minimumSessionMinutes) + 14) / 15 * 15
        return min(rounded, maximumSessionMinutes)
    }

    private static func slot(
        on day: Date, minutes: Int, deadline: Date, busy: [LaterBusyTime], hours: [DateInterval],
        now: Date, calendar: Calendar
    ) -> DateInterval? {
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: day)!
        let dayHours = hours.compactMap { hour -> DateInterval? in
            let start = max(hour.start, day), end = min(hour.end, dayEnd)
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        guard !dayHours.isEmpty else { return nil }
        let found = SmartLaterRules.suggestions(minutes: minutes, now: now, limit: min(dayEnd, deadline),
                                                busy: busy, hours: dayHours)
        guard let first = found.slots.first,
              first.duration >= TimeInterval(minimumSessionMinutes * 60) else { return nil }
        return first
    }
}

// MARK: Local choices

/// The user's own choices about the must-be-done-by list. Stored only in TaskReminder; nothing
/// here changes Reminders.
struct CommitmentPreferences: Codable, Equatable {
    /// Items taken off the list, by Reminder ID, with the title shown when they were removed.
    var removed: [String: String] = [:]
    /// Tasks the user put on the list, by Reminder ID. Saved under its first name, "kept".
    var marked: Set<String> = []
    /// 2 once older lists have been converted to marked items only.
    var version = 1
    /// Names chosen in the Plan window, by Reminder ID.
    var titles: [String: String] = [:]
    /// Effort chosen for a task that has only a Reminders due date, by Reminder ID.
    var efforts: [String: Int] = [:]
    /// Suggestions answered "Not now", by Reminder ID, with the days left at that moment
    /// (`Int.max` for a task with no date). One comes back only once fewer days are left.
    var dismissedSuggestions: [String: Int] = [:]

    func isRemoved(_ reminderID: String) -> Bool { removed[reminderID] != nil }

    init() {}

    private enum CodingKeys: String, CodingKey { case removed, marked = "kept", titles, efforts, version, dismissedSuggestions }

    /// Fields added later read as empty from older saves.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        removed = try values.decodeIfPresent([String: String].self, forKey: .removed) ?? [:]
        marked = try values.decodeIfPresent(Set<String>.self, forKey: .marked) ?? []
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        dismissedSuggestions = try values.decodeIfPresent([String: Int].self, forKey: .dismissedSuggestions) ?? [:]
        titles = try values.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
        efforts = try values.decodeIfPresent([String: Int].self, forKey: .efforts) ?? [:]
    }
}

/// Keeps `CommitmentPreferences` in UserDefaults.
final class CommitmentPreferencesStore: ObservableObject {
    static let shared = CommitmentPreferencesStore()
    static let key = "plan.commitmentPreferences.v1"

    @Published private(set) var value: CommitmentPreferences
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        value = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(CommitmentPreferences.self, from: $0) } ?? CommitmentPreferences()
    }

    func update(_ change: (inout CommitmentPreferences) -> Void) {
        var next = value
        change(&next)
        guard next != value else { return }
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.key) }
        value = next
    }

    func remove(reminderID: String, title: String) { update { $0.removed[reminderID] = title } }

    /// Puts an item back on the list. A past-due task stays, because the user asked for it.
    func addBack(reminderID: String) {
        update {
            $0.removed[reminderID] = nil
            $0.marked.insert(reminderID)
        }
    }

    /// Nil or the task's own title clears the local name.
    func setTitle(_ title: String?, for reminderID: String, taskTitle: String?) {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        update {
            if let trimmed, !trimmed.isEmpty, trimmed != taskTitle { $0.titles[reminderID] = trimmed }
            else { $0.titles[reminderID] = nil }
        }
    }

    func restore(_ previous: CommitmentPreferences) { update { $0 = previous } }

    /// Lists from before "only marked items count" keep what the user touched: edited names or
    /// efforts, kept past-due items, and tasks with sessions the Plan window made (`touched`).
    /// Items that were only there because of a Reminders due date drop off.
    func migrateToMarkedOnly(touched: Set<String>) {
        update {
            guard $0.version < 2 else { return }
            $0.marked.formUnion($0.titles.keys)
            $0.marked.formUnion($0.efforts.keys)
            $0.marked.formUnion(touched)
            $0.version = 2
        }
    }
}
