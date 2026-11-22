import Foundation

enum FocusTimerMode: String, Codable, CaseIterable {
    case simple, pomodoro
    var title: String { self == .simple ? "Simple Timer" : "Pomodoro" }
}

struct FocusTimerSettings: Codable, Equatable {
    static let maximumWorkMinutes = 240
    static let breakMinutesRange = 1...60
    var mode: FocusTimerMode = .simple
    var workMinutes = 25
    var breakMinutes = 5
    /// nil means stay on this task until the user completes it.
    var cyclesBeforeSwitch: Int? = nil

    var normalized: Self {
        var value = self
        value.workMinutes = min(max(workMinutes, 1), Self.maximumWorkMinutes)
        value.breakMinutes = min(max(breakMinutes, Self.breakMinutesRange.lowerBound), Self.breakMinutesRange.upperBound)
        value.cyclesBeforeSwitch = cyclesBeforeSwitch.map { min(max($0, 1), 99) }
        return value
    }
}

enum FocusTimerPhase: String, Codable {
    case work, workComplete, rest, restComplete
    var isRunning: Bool { self == .work || self == .rest }
    var title: String {
        switch self {
        case .work: return "Focus"
        case .workComplete: return "Focus complete"
        case .rest: return "Break"
        case .restComplete: return "Break complete"
        }
    }
}

enum FocusTimerAction {
    case startBreak, continueTask, skipBreak, keepWorking
    case continueBreak(minutes: Int)
}

/// One phase at a time: an unattended clock never starts another work session.
struct FocusTimerState: Codable, Equatable {
    var settings: FocusTimerSettings
    private(set) var phase: FocusTimerPhase = .work
    private(set) var phaseDuration: TimeInterval
    private(set) var remaining: TimeInterval
    private(set) var completedCycles = 0
    private(set) var lastTick: Date
    private(set) var alertID: UUID?
    // Saved timers from before break extensions decode this as nil.
    private var isContinuedBreak: Bool?

    init(settings: FocusTimerSettings, at now: Date = Date()) {
        self.settings = settings.normalized
        phaseDuration = TimeInterval(settings.normalized.workMinutes * 60)
        remaining = phaseDuration
        lastTick = now
    }

    var shouldChooseNextTask: Bool {
        phase == .restComplete && settings.cyclesBeforeSwitch.map { completedCycles >= $0 } == true
    }

    var currentCycle: Int { completedCycles + (isContinuedBreak == true ? 0 : 1) }

    var phaseProgress: Double {
        guard phaseDuration.isFinite, phaseDuration > 0 else { return 0 }
        return min(max(1 - remaining / phaseDuration, 0), 1)
    }

    /// Returns work seconds only. Rest, pause and time after a phase ends are excluded.
    @discardableResult
    mutating func advance(to now: Date, paused: Bool) -> TimeInterval {
        let delta = max(0, now.timeIntervalSince(lastTick))
        lastTick = max(lastTick, now)
        guard !paused, phase.isRunning, delta.isFinite else { return 0 }
        let working = phase == .work
        let consumed = min(max(0, remaining), delta)
        remaining = max(0, remaining - consumed)
        if remaining == 0 { finishPhase() }
        return working ? consumed : 0
    }

    mutating func startBreak(at now: Date = Date()) {
        guard phase == .workComplete else { return }
        start(.rest, seconds: settings.normalized.breakMinutes * 60, at: now)
    }

    mutating func continueBreak(minutes: Int, at now: Date = Date()) -> Bool {
        guard phase == .restComplete, FocusTimerSettings.breakMinutesRange.contains(minutes) else { return false }
        start(.rest, seconds: minutes * 60, at: now)
        isContinuedBreak = true
        return true
    }

    mutating func startWork(at now: Date = Date()) {
        if shouldChooseNextTask { completedCycles = 0 }
        start(.work, seconds: settings.normalized.workMinutes * 60, at: now)
    }

    mutating func skipBreak(at now: Date = Date()) {
        guard phase == .rest else { return }
        lastTick = now
        remaining = 0
        finishPhase()
    }

    /// Sleep/relaunch may finish the current phase, but never earns sleeping work time
    /// or replays several cycles. A still-running phase waits for an explicit resume.
    mutating func recover(at now: Date, wasPaused: Bool) {
        if !wasPaused, phase.isRunning {
            remaining = max(0, remaining - max(0, now.timeIntervalSince(lastTick)))
            if remaining == 0 { finishPhase() }
        }
        lastTick = now
    }

    private mutating func finishPhase() {
        guard phase.isRunning else { return }
        if phase == .rest, isContinuedBreak != true { completedCycles += 1 }
        phase = phase == .work ? .workComplete : .restComplete
        alertID = UUID()
    }

    private mutating func start(_ phase: FocusTimerPhase, seconds: Int, at now: Date) {
        settings = settings.normalized
        self.phase = phase
        phaseDuration = TimeInterval(seconds)
        remaining = phaseDuration
        lastTick = now
        alertID = nil
        isContinuedBreak = nil
    }
}

extension TaskRanker {
    /// A user-chosen focus task is independent of automatic-reminder eligibility.
    func focusCandidates(_ tasks: [TaskItem], excluding ids: Set<String>, at now: Date = Date(),
                         calendar: Calendar = .autoupdatingCurrent) -> [TaskItem] {
        let roots = TaskHierarchyRules.grouped(tasks)
        let cutoff = DeadlineColumnRules.cutoff(for: .nextDays(5), now: now, calendar: calendar)
        let ranked = DeadlineColumnRules.tasks(roots.map(TaskHierarchyRules.rankingTask), through: cutoff, now: now, calendar: calendar).upcoming
            .filter { !ids.contains($0.id) && $0.status != .completed }
            .sorted {
                let lhs = focusScore($0, at: now), rhs = focusScore($1, at: now)
                if lhs != rhs { return lhs > rhs }
                let left = DeadlineColumnRules.deadline(for: $0, calendar: calendar)!
                let right = DeadlineColumnRules.deadline(for: $1, calendar: calendar)!
                return left == right ? $0.id < $1.id : left < right
            }
        return ranked.compactMap { ranked in roots.first { $0.id == ranked.id } }
            .map { $0.nextStep ?? $0 }.filter { !ids.contains($0.id) }
    }

    func focusScore(_ task: TaskItem, at now: Date = Date()) -> Double {
        if task.priorityAssessment != nil { return score(task: task, at: now) }
        let importance: Double
        switch task.priority {
        case .high: importance = 0.85
        case .medium: importance = 0.5
        case .low: importance = 0.15
        }
        return importance * 60 + effectiveUrgency(for: task, at: now) * 40
    }
}
