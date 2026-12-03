import Foundation

struct PhoneTask: Identifiable, Equatable {
    let id: String
    let reference: PhoneTaskReference?
    var title: String
    var notes: String
    var due: DateComponents?
    var listID: String
    var listName: String
    var done: Bool
    var listColor: UInt32?
}

struct PhoneTaskReference: Codable, Equatable, Sendable {
    let externalID: String
    let listName: String

    /// External IDs can be ambiguous. In that case require an unambiguous list match.
    func match<ID>(among candidates: [(ID, PhoneTaskReference)]) -> ID? {
        let matches = candidates.filter { $0.1.externalID == externalID }
        if matches.count == 1 { return matches.first?.0 }
        let inList = matches.filter { $0.1.listName == listName }
        return inList.count == 1 ? inList.first?.0 : nil
    }
}

struct PhonePlanTime: Codable, Equatable, Sendable {
    /// iPhone apps built before December 2, 2026 reject the whole synced plan if any session is outside this.
    static let olderAppMinutes = 15...240
    let start: Date
    let minutes: Int
    var end: Date { start.addingTimeInterval(TimeInterval(minutes) * 60) }

    func isValid(calendar: Calendar) -> Bool {
        guard minutes >= 10, start.timeIntervalSinceReferenceDate.isFinite,
              calendar.component(.second, from: start) == 0,
              let day = calendar.dateInterval(of: .day, for: start) else { return false }
        return end <= day.end
    }

    static func snapped(_ date: Date, calendar: Calendar) -> Date {
        let minute = calendar.component(.minute, from: date)
        let second = calendar.component(.second, from: date)
        let adjustment = Int((Double(minute) / 15 + Double(second) / 900).rounded()) * 15 - minute
        return date.addingTimeInterval(TimeInterval(adjustment * 60 - second))
    }

    /// Elapsed minutes on the selected civil day. DST days can be 23 or 25 hours long.
    static func placing(at elapsedMinutes: Double, duration: Int, in day: DateInterval) -> Self {
        let availableMinutes = Int(day.duration / 60)
        let rounded = Int((elapsedMinutes / 15).rounded()) * 15
        let lastSlot = max(0, (availableMinutes - duration) / 15 * 15)
        return Self(start: day.start.addingTimeInterval(Double(min(max(0, rounded), lastSlot) * 60)), minutes: duration)
    }

    static func duration(_ estimate: Int) -> Int {
        min(240, max(15, Int((Double(min(240, max(0, estimate))) / 15).rounded()) * 15))
    }
}

struct SharedPhonePlan: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let task: PhoneTaskReference
    var time: PhonePlanTime
    var finished: Bool
}

struct LocalPhonePlan: Codable, Equatable, Identifiable {
    let id: String
    let localTaskID: String?
    let reference: PhoneTaskReference?
    var time: PhonePlanTime
    var finished = false
    var snoozedUntil: Date?

    var sharing: SharedPhonePlan? {
        reference.map { SharedPhonePlan(id: id, task: $0, time: time, finished: finished) }
    }

    /// Compare the edited fields and the task binding, ignoring a newly resolved
    /// native ID or a list rename while a user is editing the same plan.
    func matchesSchedule(of earlier: Self) -> Bool {
        guard id == earlier.id, time == earlier.time, finished == earlier.finished,
              snoozedUntil == earlier.snoozedUntil else { return false }
        // If both server IDs are known, never retarget an edit to a different reminder.
        if let reference, let prior = earlier.reference {
            return reference.externalID == prior.externalID &&
                (reference.listName == prior.listName || (localTaskID != nil && localTaskID == earlier.localTaskID))
        }
        return localTaskID != nil && localTaskID == earlier.localTaskID
    }

    func applyingSchedule(from edited: Self) -> Self {
        var result = self
        result.time = edited.time
        result.snoozedUntil = edited.snoozedUntil
        return result
    }
}

struct PhonePlanReplica: Codable, Equatable, Sendable {
    enum Entry: Codable, Equatable, Sendable {
        case plan(SharedPhonePlan)
        case deleted
    }

    struct Conflict: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let local: Entry
        let cloud: Entry
    }

    private(set) var baseline: [String: Entry] = [:]
    private(set) var entries: [String: Entry] = [:]
    private(set) var conflicts: [String: Conflict] = [:]

    var pending: Bool { entries != baseline }

    mutating func edit(_ id: String, _ entry: Entry) {
        entries[id] = entry
        if let conflict = conflicts[id] {
            conflicts[id] = Conflict(id: id, local: entry, cloud: conflict.cloud)
        }
    }

    /// A conflicted entry remains local until the user picks a side. Unrelated changes continue to sync.
    mutating func merge(_ cloud: [String: Entry]) -> [String: Entry] {
        // Neither client physically removes records. A previously seen record missing from a
        // replaced/reset cloud store is treated as a deletion, not an invitation to upload it again.
        let ids = Set(baseline.keys).union(entries.keys).union(cloud.keys)
        var proposal = cloud
        for id in ids {
            let old = baseline[id]
            let local = entries[id]
            let remote = cloud[id] ?? (old == nil ? nil : .deleted)
            if local == remote || local == old {
                baseline[id] = remote
                entries[id] = remote
                conflicts[id] = nil
                proposal[id] = remote
            } else if old == remote {
                if conflicts[id] == nil { proposal[id] = local }
            } else if let local, let remote {
                conflicts[id] = Conflict(id: id, local: local, cloud: remote)
            }
        }
        return proposal
    }

    mutating func acknowledge(_ uploaded: [String: Entry]) {
        for (id, value) in uploaded where conflicts[id] == nil {
            baseline[id] = value
        }
    }

    mutating func resolve(_ id: String, keepLocal: Bool) {
        guard let conflict = conflicts.removeValue(forKey: id) else { return }
        baseline[id] = conflict.cloud
        entries[id] = keepLocal ? conflict.local : conflict.cloud
    }
}

struct PhoneFocusSession: Codable, Equatable, Sendable {
    enum Clock: Codable, Equatable, Sendable {
        case running(since: Date, ends: Date)
        case paused(remaining: TimeInterval)
    }

    let id: UUID
    let blockID: String
    let taskID: String
    let title: String
    let duration: TimeInterval
    let started: Date
    private(set) var clock: Clock

    init(blockID: String, taskID: String, title: String, minutes: Int, now: Date) {
        id = UUID()
        self.blockID = blockID
        self.taskID = taskID
        self.title = title
        self.duration = Double(minutes * 60)
        started = now
        clock = .running(since: now, ends: now.addingTimeInterval(duration))
    }

    var isPaused: Bool { if case .paused = clock { return true }; return false }
    var interval: ClosedRange<Date>? {
        if case let .running(since, ends) = clock, since <= ends { return since...ends }
        return nil
    }

    func remaining(at now: Date) -> TimeInterval {
        switch clock {
        case let .running(since, ends):
            return min(duration, max(0, ends.timeIntervalSince(max(since, now))))
        case let .paused(remaining):
            return min(duration, max(0, remaining))
        }
    }

    mutating func togglePause(now: Date) {
        let time = remaining(at: now)
        guard time > 0 else { return }
        switch clock {
        case .running: clock = .paused(remaining: time)
        case .paused: clock = .running(since: now, ends: now.addingTimeInterval(time))
        }
    }
}


/// Read-only projection of the Apple Reminders lists and deadlines for the Tasks page.
struct PhoneTaskBoard {
    struct Row: Identifiable {
        let task: PhoneTask
        let dueDate: Date?
        let deadline: Date?
        var id: String { task.id }
    }

    struct Group: Identifiable {
        let id: String
        let name: String
        let color: UInt32?
        let rows: [Row]
    }

    let groups: [Group]
    let upcoming: [Row]
    var usesCompactCards: Bool { groups.count > 6 }

    init(tasks: [PhoneTask], completed: Bool, query: String = "", now: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = tasks.lazy.filter { task in
            task.done == completed && (query.isEmpty ||
                [task.title, task.notes, task.listName].contains { $0.localizedStandardContains(query) })
        }.map { task -> Row in
            let due = task.due.flatMap { calendar.date(from: $0) }
            let deadline = due.flatMap { date in
                task.due?.hour == nil && task.due?.minute == nil ? calendar.dateInterval(of: .day, for: date)?.end : date
            }
            return Row(task: task, dueDate: due, deadline: deadline)
        }
        func alphabetical(_ a: String, _ b: String, lhsID: String, rhsID: String) -> Bool {
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? lhsID < rhsID : order == .orderedAscending
        }
        func taskOrder(_ a: Row, _ b: Row) -> Bool {
            let first = a.deadline ?? .distantFuture, second = b.deadline ?? .distantFuture
            if first != second { return first < second }
            return alphabetical(a.task.title, b.task.title, lhsID: a.id, rhsID: b.id)
        }
        groups = Dictionary(grouping: rows, by: { $0.task.listID }).compactMap { id, rows in
            guard let task = rows.first?.task else { return nil }
            let name = task.listName.isEmpty ? String(localized: "Unassigned") : task.listName
            return Group(id: id, name: name, color: task.listColor, rows: rows.sorted(by: taskOrder))
        }.sorted { alphabetical($0.name, $1.name, lhsID: $0.id, rhsID: $1.id) }

        if !completed, query.isEmpty, groups.count <= 4,
           let end = calendar.date(byAdding: .day, value: 8, to: calendar.startOfDay(for: now)) {
            let previewIDs = Set(groups.flatMap { $0.rows.prefix(2).map(\.id) })
            upcoming = Array(groups.flatMap(\.rows).filter { row in
                guard !previewIDs.contains(row.id), let deadline = row.deadline, let due = row.dueDate else { return false }
                return deadline > now && due < end
            }.sorted(by: taskOrder).prefix(3))
        } else {
            upcoming = []
        }
    }
}
