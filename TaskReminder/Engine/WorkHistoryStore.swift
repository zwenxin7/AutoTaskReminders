import Foundation
import Combine

/// One stretch of timed work on a task. `end` is nil while the timer runs.
struct WorkRun: Codable, Equatable {
    var taskID: String
    var title: String
    var listID: String?
    var start: Date
    var end: Date?
    /// The last time the timer was seen running, so a crash doesn't count the time the app was closed.
    var lastSeen: Date
}

/// When tasks were actually worked on. Plans keep the planned time; this keeps what happened.
/// Pauses and Pomodoro breaks end a run, so runs add up to focus time.
final class WorkHistoryStore: ObservableObject {
    static let shared = WorkHistoryStore()
    static let keptDays = 45

    @Published private(set) var runs: [WorkRun] = []
    /// Start times the user added to tasks finished without the timer. Never counted as focus.
    @Published private(set) var addedStarts: [String: Date] = [:]
    /// Tasks with an open session, and whether its timer is counting work. Not saved: sessions restore themselves.
    @Published private(set) var sessions: [String: Bool] = [:]

    private let defaults: UserDefaults
    private let runsKey = "workHistory.runs.v1"
    private let startsKey = "workHistory.addedStarts.v1"
    private var savedAt = Date.distantPast
    /// Kept out of `runs` between saves, so a running timer doesn't redraw the Calendar every second.
    private var lastSeen: Date?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        runs = defaults.data(forKey: runsKey).flatMap { try? decoder.decode([WorkRun].self, from: $0) } ?? []
        addedStarts = defaults.data(forKey: startsKey).flatMap { try? decoder.decode([String: Date].self, from: $0) } ?? [:]
        // The app stopped while these were running. Keep them up to when they were last seen.
        if runs.contains(where: { $0.end == nil }) {
            for index in runs.indices where runs[index].end == nil { runs[index].end = runs[index].lastSeen }
            save(at: Date())
        }
    }

    func isWorking(on taskID: String) -> Bool { runs.contains { $0.taskID == taskID && $0.end == nil } }

    /// Opens or closes the task's run so it matches the timer. `isOpen` is false once the session ends.
    func update(taskID: String, title: String, listID: String?, working: Bool, isOpen: Bool = true, at now: Date = Date()) {
        let session = isOpen ? working : nil
        if sessions[taskID] != session { sessions[taskID] = session }
        let open = runs.lastIndex { $0.taskID == taskID && $0.end == nil }
        switch (working, open) {
        case (true, nil):
            runs.append(WorkRun(taskID: taskID, title: title, listID: listID, start: now, end: nil, lastSeen: now))
            save(at: now)
        case (false, let index?):
            runs[index].end = max(runs[index].start, now)
            save(at: now)
        case (true, let index?):
            seen(index, title: title, listID: listID, at: now)
        case (false, nil):
            break
        }
    }

    /// Saves at most once a minute while timers run.
    func heartbeat(at now: Date = Date()) {
        lastSeen = now
        if now.timeIntervalSince(savedAt) >= 60 || now < savedAt { save(at: now) }
    }

    func stopAll(at now: Date = Date()) {
        guard runs.contains(where: { $0.end == nil }) else { return }
        for index in runs.indices where runs[index].end == nil { runs[index].end = max(runs[index].start, now) }
        save(at: now)
    }

    func addStart(_ date: Date?, for taskID: String) {
        addedStarts[taskID] = date
        save(at: Date())
    }

    private func seen(_ index: Int, title: String, listID: String?, at now: Date) {
        if runs[index].title != title { runs[index].title = title }
        if runs[index].listID != listID { runs[index].listID = listID }
        heartbeat(at: now)
    }

    private func save(at now: Date) {
        if let lastSeen {
            for index in runs.indices where runs[index].end == nil { runs[index].lastSeen = max(runs[index].lastSeen, lastSeen) }
            self.lastSeen = nil
        }
        let cutoff = now.addingTimeInterval(-Double(Self.keptDays) * 86_400)
        runs.removeAll { ($0.end ?? now) < cutoff }
        let keptTasks = Set(runs.map(\.taskID))
        addedStarts = addedStarts.filter { $0.value >= cutoff || keptTasks.contains($0.key) }
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(runs) { defaults.set(data, forKey: runsKey) }
        if let data = try? encoder.encode(addedStarts) { defaults.set(data, forKey: startsKey) }
        savedAt = now
    }
}
