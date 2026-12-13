import Foundation

/// How the Plan window suggests tasks to mark. Kept in TaskReminder only.
struct SuggestionSettings: Codable, Equatable {
    static let key = "plan.suggestionSettings.v1"
    static let dayChoices = [1, 2, 3, 5, 7]
    static let maximumChoices = [1, 2, 3, 5]

    /// Suggest unmarked tasks due within this many days.
    var days = 3
    /// Also suggest tasks that are new in Reminders.
    var includesNew = true
    /// At most this many at a time.
    var maximum = 3

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        days = try values.decodeIfPresent(Int.self, forKey: .days) ?? 3
        includesNew = try values.decodeIfPresent(Bool.self, forKey: .includesNew) ?? true
        maximum = try values.decodeIfPresent(Int.self, forKey: .maximum) ?? 3
    }

    static func load(_ defaults: UserDefaults = .standard) -> SuggestionSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(SuggestionSettings.self, from: $0) } ?? SuggestionSettings()
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

/// An unmarked task the Plan window offers to mark.
struct PlanSuggestion: Identifiable, Equatable {
    enum Reason: Equatable { case dueSoon, pastDue, new }
    var id: String { task.id }
    var task: TaskItem
    var reason: Reason
    /// Calendar days from today to the Reminders due date; negative when past due.
    var daysLeft: Int?
    var due: Date?

    /// "due tomorrow", "past due", "new in Reminders".
    var reasonText: String {
        switch reason {
        case .pastDue: return "past due"
        case .new where daysLeft == nil: return "new in Reminders"
        default:
            switch daysLeft {
            case 0: return "due today"
            case 1: return "due tomorrow"
            case let days?: return reason == .new ? "new · due in \(days) days" : "due in \(days) days"
            case nil: return "new in Reminders"
            }
        }
    }

    var detailText: String { "Suggested · \(reasonText) · ~\(PlanText.duration(max(task.durationMinutes, 5)))" }
}

enum PlanSuggestionRules {
    /// A task counts as new in Reminders for this long after it was created there.
    static let newWindow: TimeInterval = 48 * 3600

    /// Unmarked, not done, not already planned, and due within the window, past due, or new in
    /// Reminders (when that's on). "Not now" hides one until fewer days are left than when it was
    /// dismissed. Soonest first, at most `settings.maximum`.
    static func suggestions(tasks: [TaskItem], commitments: [Commitment], sessions: [PlanSession],
                            dismissed: [String: Int], settings: SuggestionSettings, now: Date,
                            calendar: Calendar) -> [PlanSuggestion] {
        let stepIDs = Set(tasks.flatMap { $0.steps.map(\.id) })
        let markedIDs = Set(commitments.flatMap { [$0.taskID, $0.reminderID].compactMap { $0 } })
        let plannedIDs = Set(sessions.filter { $0.state == .planned && $0.end > now }.map(\.taskID))
        let today = calendar.startOfDay(for: now)
        let found = tasks.compactMap { task -> PlanSuggestion? in
            guard !task.isCompleted, !stepIDs.contains(task.id),
                  !markedIDs.contains(task.id), !markedIDs.contains(task.reminderID),
                  !plannedIDs.contains(task.id), !task.steps.contains(where: { plannedIDs.contains($0.id) }) else { return nil }
            let due = task.dueDate
            let daysLeft = due.map { calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: $0)).day ?? 0 }
            let isNew = settings.includesNew && now.timeIntervalSince(task.createdAt) < newWindow && task.createdAt <= now
            let reason: PlanSuggestion.Reason
            if let daysLeft, daysLeft < 0 { reason = .pastDue }
            else if let daysLeft, daysLeft <= settings.days { reason = .dueSoon }
            else if isNew { reason = .new }
            else { return nil }
            if let hiddenAt = dismissed[task.reminderID] ?? dismissed[task.id] {
                guard let daysLeft, daysLeft < hiddenAt else { return nil }
            }
            return PlanSuggestion(task: task, reason: reason, daysLeft: daysLeft, due: due)
        }
        return Array(found.sorted {
            let lhs = $0.daysLeft ?? .max, rhs = $1.daysLeft ?? .max
            return lhs != rhs ? lhs < rhs : $0.task.title.localizedCaseInsensitiveCompare($1.task.title) == .orderedAscending
        }.prefix(max(settings.maximum, 0)))
    }

    /// What "Not now" stores: the days left now, or "never again" for a task with no date.
    static func dismissalValue(for suggestion: PlanSuggestion) -> Int {
        suggestion.daysLeft ?? .max
    }
}

// MARK: Retiring the old planning flows

/// Phase 4: the Plan window replaces Plan Today, Plan Week, the long-term review popups and the
/// per-session missed prompts. Their code and saved data stay for one release; this switch keeps
/// them from showing. Tests of the old flows turn it off.
enum PlannerRetirement {
    nonisolated(unsafe) static var oldFlowsRetired = true
    static let migratedKey = "planner.migratedFocusSelections.v1"
}

/// One planned session made from an old Plan Today pick.
struct MigratedSession: Equatable {
    var taskID: String
    var start: Date
    var minutes: Int
}

enum FocusSelectionMigration {
    /// Today's and later days' Plan Today picks become planned sessions in each day's first free
    /// time, unless the task already has a session that day or is done. Week picks have no day, so
    /// they stay where they are (no longer shown).
    static func sessions(from selections: FocusSelections, tasks: [TaskItem], existing: [DailyPlanBlock],
                         busy: [LaterBusyTime], hours: [DateInterval], now: Date,
                         calendar: Calendar) -> [MigratedSession] {
        let open = TaskHierarchyRules.grouped(tasks).flatMap { [$0] + $0.steps }.filter { !$0.isCompleted }
        let today = calendar.startOfDay(for: now)
        var blocked = busy + existing.filter { $0.state == .pending || $0.state == .started }
            .map { LaterBusyTime(interval: $0.interval, title: $0.title) }
        var result: [MigratedSession] = []
        let days = selections.choices.keys.filter { $0.hasPrefix("day:") }.sorted()
        for key in days {
            guard let day = dayDate(key, calendar: calendar), day >= today else { continue }
            for id in selections.choices[key] ?? [] {
                guard let task = open.first(where: { $0.id == id }),
                      !existing.contains(where: { $0.taskID == id && calendar.isDate($0.startDate, inSameDayAs: day) }),
                      !result.contains(where: { $0.taskID == id && calendar.isDate($0.start, inSameDayAs: day) }) else { continue }
                let minutes = min(max((task.durationMinutes + 14) / 15 * 15, 15), 60)
                guard let slot = PlanPlacementRules.firstFreeSlot(on: day, minutes: minutes, busy: blocked, hours: hours,
                                                                  now: now, calendar: calendar) else { continue }
                result.append(MigratedSession(taskID: id, start: slot.start, minutes: minutes))
                blocked.append(LaterBusyTime(interval: slot, title: task.title))
            }
        }
        return result
    }

    static func dayDate(_ key: String, calendar: Calendar) -> Date? {
        let parts = key.dropFirst(4).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
