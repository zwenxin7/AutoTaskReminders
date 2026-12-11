import Foundation

/// What to work on next, offered right after finishing something.
struct NextUp: Equatable {
    var taskID: String
    var title: String
    /// The planned session it comes from, if any. Nil for a ranked suggestion.
    var session: PlanSession?
    var detail: String
}

enum MomentumRules {
    /// Today's planned sessions come first, earliest first; otherwise the best-ranked open task.
    /// The task just finished (and its family) is never suggested.
    static func nextUp(excluding finishedIDs: Set<String>, sessions: [PlanSession], ranked: [TaskItem],
                       openTaskIDs: Set<String>, now: Date, calendar: Calendar) -> NextUp? {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone)
        if let session = todaysPlanned(sessions, now: now, calendar: calendar).first(where: {
            !finishedIDs.contains($0.taskID) && openTaskIDs.contains($0.taskID)
        }) {
            let when = session.start > now ? "Planned \(session.start.formatted(time))" : "Planned now"
            return NextUp(taskID: session.taskID, title: session.title, session: session,
                          detail: "\(when) · \(PlanText.duration(session.minutes))")
        }
        guard let task = ranked.first(where: { !finishedIDs.contains($0.id) && !$0.isCompleted }) else { return nil }
        return NextUp(taskID: task.id, title: task.focusTitle, session: nil, detail: "Suggested next")
    }

    /// A planned session is running now or starts within `window`.
    static func hasSessionSoon(_ sessions: [PlanSession], now: Date, within window: TimeInterval) -> Bool {
        sessions.contains { $0.state == .planned && $0.end > now && $0.start <= now.addingTimeInterval(window) }
    }

    /// Planned sessions still ahead today (or running now), earliest first.
    static func todaysPlanned(_ sessions: [PlanSession], now: Date, calendar: Calendar) -> [PlanSession] {
        sessions.filter { $0.state == .planned && $0.end > now && calendar.isDate($0.start, inSameDayAs: now) }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
    }

    /// The pill's next-task list: tasks with a session planned today first, in session order, then
    /// the usual ranking.
    static func orderedNextTasks(_ ranked: [TaskItem], planned: [PlanSession], open: [TaskItem],
                                 excluding ids: Set<String>) -> [TaskItem] {
        var seen = ids
        var result: [TaskItem] = []
        for session in planned {
            guard !seen.contains(session.taskID),
                  let task = open.first(where: { $0.id == session.taskID && !$0.isCompleted }) else { continue }
            seen.insert(task.id)
            result.append(task)
        }
        for task in ranked where !seen.contains(task.id) {
            seen.insert(task.id)
            result.append(task)
        }
        return result
    }
}

/// A nudge to get going again, after a break ends, after finishing a task, or after a stretch with
/// nothing started. It asks once, once more five minutes later, and can be snoozed once.
struct Nudge: Equatable {
    enum Reason: Equatable {
        case breakEnded(taskID: String)
        case finished(taskID: String)
        case idle
    }

    static let followUp: TimeInterval = 5 * 60
    static let snoozeLength: TimeInterval = 10 * 60
    static let maximumAsks = 2

    let reason: Reason
    /// How many times to ask without a snooze. A break's end is already announced by the timer,
    /// so its nudge is the one follow-up.
    let maximumAsks: Int
    private(set) var nextAt: Date?
    private(set) var asked = 0
    private(set) var snoozeUsed = false

    init(reason: Reason, firstAt: Date, maximumAsks: Int = Nudge.maximumAsks) {
        self.reason = reason
        self.maximumAsks = max(maximumAsks, 1)
        nextAt = firstAt
    }

    /// A break that ended: the timer already asked, so this asks once more five minutes later.
    static func breakEnded(taskID: String, at end: Date) -> Nudge {
        Nudge(reason: .breakEnded(taskID: taskID), firstAt: end.addingTimeInterval(followUp), maximumAsks: 1)
    }

    /// A task just finished: asks when a short break would end, then five minutes later.
    static func finished(taskID: String, at time: Date, breakMinutes: Int) -> Nudge {
        Nudge(reason: .finished(taskID: taskID), firstAt: time.addingTimeInterval(TimeInterval(max(breakMinutes, 1) * 60)))
    }

    var isFinished: Bool { nextAt == nil }
    var canSnooze: Bool { !snoozeUsed }

    func isDue(at now: Date) -> Bool { nextAt.map { now >= $0 } ?? false }

    /// Call when the nudge is shown. After a snooze, that ask is the last.
    mutating func didAsk(at now: Date) {
        asked += 1
        nextAt = !snoozeUsed && asked < maximumAsks ? now.addingTimeInterval(Self.followUp) : nil
    }

    /// One snooze: asks again ten minutes later, then stops.
    @discardableResult
    mutating func snooze(at now: Date) -> Bool {
        guard !snoozeUsed else { return false }
        snoozeUsed = true
        nextAt = now.addingTimeInterval(Self.snoozeLength)
        return true
    }

    mutating func stop() { nextAt = nil }
}

enum IdleRules {
    static let threshold: TimeInterval = 20 * 60

    /// Nothing has run for 20 minutes, and now is inside the reminder hours set in Schedule
    /// settings (Active Hours, outside Do Not Disturb).
    static func shouldStartNudge(now: Date, lastActivity: Date, isRunning: Bool, hours: [DateInterval]) -> Bool {
        !isRunning && now.timeIntervalSince(lastActivity) >= threshold && isWithin(now, hours)
    }

    static func isWithin(_ date: Date, _ hours: [DateInterval]) -> Bool {
        hours.contains { $0.start <= date && date < $0.end }
    }
}

/// What the nudges know, and what they do next. Every decision is made from live state at the
/// moment a nudge would show, and anything the user does cancels what the timer had planned.
struct MomentumState: Equatable {
    /// What the app sees right now.
    struct Live: Equatable {
        var isWorking: Bool
        /// The best next session or task right now, already excluding the one just finished.
        var next: NextUp?
        /// Start times of sessions planned for today.
        var plannedStarts: [Date]
        var isWithinHours: Bool
        var canPresent: Bool
        /// A planned session is current or starts within 15 minutes, or a task reminder or new
        /// task review is due. That reminder owns the moment; no nudge.
        var taskReminderOwnsNow = false
    }

    enum Decision: Equatable {
        case none
        case present(NextUp, reason: Nudge.Reason, canSnooze: Bool)
    }

    private(set) var nudge: Nudge?
    /// The last thing the user did: started, finished, changed the plan, or the app started.
    private(set) var lastAction: Date
    /// Set by "Not now": quiet until the user acts again or the next planned session starts.
    private(set) var quietSince: Date?

    init(now: Date) { lastAction = now }

    var isQuiet: Bool { quietSince != nil }

    // MARK: The user acts

    /// Starting, finishing, or changing the plan. Cancels any pending nudge, snoozed or not,
    /// ends a "Not now" quiet time, and restarts the idle clock.
    mutating func userActed(at now: Date) {
        nudge = nil
        quietSince = nil
        lastAction = max(lastAction, now)
    }

    /// A finished task: a nudge when a short break would end, then once more.
    mutating func didFinish(taskID: String, at now: Date, breakMinutes: Int) {
        userActed(at: now)
        nudge = .finished(taskID: taskID, at: now, breakMinutes: breakMinutes)
    }

    /// A timer break ended and is waiting. Ignored while the user asked for quiet.
    mutating func breakEnded(taskID: String, at now: Date) {
        guard quietSince == nil, nudge == nil else { return }
        nudge = .breakEnded(taskID: taskID, at: now)
    }

    /// "Not now": no more nudges until the user acts or the next planned session starts.
    mutating func notNow(at now: Date) {
        nudge = nil
        quietSince = now
    }

    /// "In 10 min": one snooze. Any action before then cancels it.
    mutating func snooze(at now: Date) {
        nudge?.snooze(at: now)
    }

    // MARK: Deciding

    /// A task reminder took over: drop the nudge, and count idle time from now.
    mutating func yieldToTaskReminder(at now: Date) {
        nudge = nil
        lastAction = max(lastAction, now)
    }

    mutating func decide(at now: Date, live: Live) -> Decision {
        if live.isWorking {
            userActed(at: now)
            return .none
        }
        if live.taskReminderOwnsNow {
            yieldToTaskReminder(at: now)
            return .none
        }
        if let current = nudge, current.isFinished {
            // Every ask went unanswered: treat it as "Not now" rather than starting another loop.
            nudge = nil
            quietSince = now
        }
        if let quietSince {
            // Quiet lasts until the next planned session's start.
            guard let resume = live.plannedStarts.filter({ $0 > quietSince }).min(), now >= resume else { return .none }
            self.quietSince = nil
            lastAction = max(lastAction, resume)
        }
        if nudge == nil, live.isWithinHours, now.timeIntervalSince(lastAction) >= IdleRules.threshold {
            nudge = Nudge(reason: .idle, firstAt: now)
        }
        guard var current = nudge, current.isDue(at: now) else { return .none }
        if case .idle = current.reason, !live.isWithinHours { return .none }
        guard live.canPresent else { return .none }
        guard let next = live.next else {
            // Nothing left to suggest: done, moved away or deleted.
            nudge = nil
            return .none
        }
        current.didAsk(at: now)
        nudge = current
        return .present(next, reason: current.reason, canSnooze: current.canSnooze)
    }
}
