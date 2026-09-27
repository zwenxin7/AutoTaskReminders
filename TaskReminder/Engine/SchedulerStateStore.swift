import Foundation

/// Durable, process-independent state used by the task and habit schedulers.
///
/// Only stable identifiers and absolute dates belong here. `TaskItem` and `HabitItem`
/// deliberately remain outside the payload so a stored snapshot cannot become a second
/// source of truth for Reminder or Core Data content.
struct SchedulerSnapshot: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var dailyStateDate: Date
    var taskSnoozeDeadlines: [String: Date]
    var taskLastPopupTimes: [String: Date]
    var pendingClassificationTaskIDs: [String]
    var classificationSnoozeDeadlines: [String: Date]
    var habitLastReminderTimes: [String: Date]
    var habitSkippedTodayIDs: [String]

    init(
        version: Int = SchedulerSnapshot.currentVersion,
        dailyStateDate: Date = Date(),
        taskSnoozeDeadlines: [String: Date] = [:],
        taskLastPopupTimes: [String: Date] = [:],
        pendingClassificationTaskIDs: [String] = [],
        classificationSnoozeDeadlines: [String: Date] = [:],
        habitLastReminderTimes: [String: Date] = [:],
        habitSkippedTodayIDs: [String] = []
    ) {
        self.version = version
        self.dailyStateDate = dailyStateDate
        self.taskSnoozeDeadlines = taskSnoozeDeadlines
        self.taskLastPopupTimes = taskLastPopupTimes
        self.pendingClassificationTaskIDs = pendingClassificationTaskIDs
        self.classificationSnoozeDeadlines = classificationSnoozeDeadlines
        self.habitLastReminderTimes = habitLastReminderTimes
        self.habitSkippedTodayIDs = habitSkippedTodayIDs
    }

    /// Applies forward-compatible hygiene and clears only state whose meaning is limited
    /// to a local calendar day. Interval throttles and the classification queue survive a
    /// date rollover because they are based on absolute timestamps or durable work intent.
    mutating func normalize(for now: Date, calendar: Calendar) {
        pendingClassificationTaskIDs = Self.uniqueNonEmptyStrings(
            pendingClassificationTaskIDs
        )
        habitSkippedTodayIDs = Self.uniqueUUIDStrings(habitSkippedTodayIDs)
        taskSnoozeDeadlines = taskSnoozeDeadlines.filter { !$0.key.isEmpty }
        taskLastPopupTimes = taskLastPopupTimes.filter { !$0.key.isEmpty }
        classificationSnoozeDeadlines = classificationSnoozeDeadlines.filter {
            !$0.key.isEmpty && $0.value > now
        }
        habitLastReminderTimes = habitLastReminderTimes.reduce(into: [:]) { result, entry in
            guard let id = UUID(uuidString: entry.key) else { return }
            result[id.uuidString] = entry.value
        }

        guard !calendar.isDate(dailyStateDate, inSameDayAs: now) else { return }
        dailyStateDate = now
        taskSnoozeDeadlines.removeAll()
        habitSkippedTodayIDs.removeAll()
    }

    private enum CodingKeys: String, CodingKey {
        case version, dailyStateDate, taskSnoozeDeadlines, taskLastPopupTimes
        case pendingClassificationTaskIDs, classificationSnoozeDeadlines
        case habitLastReminderTimes, habitSkippedTodayIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version)
            ?? Self.currentVersion
        dailyStateDate = try container.decodeIfPresent(Date.self, forKey: .dailyStateDate)
            ?? Date()
        taskSnoozeDeadlines = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .taskSnoozeDeadlines
        ) ?? [:]
        taskLastPopupTimes = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .taskLastPopupTimes
        ) ?? [:]
        pendingClassificationTaskIDs = try container.decodeIfPresent(
            [String].self,
            forKey: .pendingClassificationTaskIDs
        ) ?? []
        classificationSnoozeDeadlines = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .classificationSnoozeDeadlines
        ) ?? [:]
        habitLastReminderTimes = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .habitLastReminderTimes
        ) ?? [:]
        habitSkippedTodayIDs = try container.decodeIfPresent(
            [String].self,
            forKey: .habitSkippedTodayIDs
        ) ?? []
    }

    private static func uniqueNonEmptyStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func uniqueUUIDStrings(_ values: [String]) -> [String] {
        var seen = Set<UUID>()
        return values.compactMap { value in
            guard let id = UUID(uuidString: value), seen.insert(id).inserted else {
                return nil
            }
            return id.uuidString
        }
    }
}

/// The update operation is atomic at the store boundary. Task and habit schedulers share
/// one snapshot, so a read/modify/write pair must not overwrite fields owned by the other.
protocol SchedulerStateStoring: AnyObject {
    func load() -> SchedulerSnapshot?

    @discardableResult
    func update(
        _ mutation: (inout SchedulerSnapshot) -> Void
    ) -> SchedulerSnapshot
}

final class UserDefaultsSchedulerStateStore: SchedulerStateStoring {
    static let shared = UserDefaultsSchedulerStateStore()
    static let defaultStorageKey = "TaskReminderSchedulerSnapshot"

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = UserDefaultsSchedulerStateStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    func load() -> SchedulerSnapshot? {
        withLock {
            decodeSnapshot()
        }
    }

    @discardableResult
    func update(
        _ mutation: (inout SchedulerSnapshot) -> Void
    ) -> SchedulerSnapshot {
        withLock {
            var snapshot = decodeSnapshot() ?? SchedulerSnapshot()
            mutation(&snapshot)
            snapshot.version = SchedulerSnapshot.currentVersion
            do {
                defaults.set(try encoder.encode(snapshot), forKey: storageKey)
            } catch {
                // Encoding only contains Foundation value types. If that invariant ever
                // changes, keep the in-memory scheduler alive and surface the failure in logs.
                print("Could not persist scheduler state: \(error)")
            }
            return snapshot
        }
    }

    private func decodeSnapshot() -> SchedulerSnapshot? {
        guard let data = defaults.data(forKey: storageKey) else { return nil }
        do {
            let snapshot = try decoder.decode(SchedulerSnapshot.self, from: data)
            guard snapshot.version == SchedulerSnapshot.currentVersion else {
                print("Ignoring unsupported scheduler state version \(snapshot.version)")
                return nil
            }
            return snapshot
        } catch {
            print("Ignoring unreadable scheduler state: \(error)")
            return nil
        }
    }

    private func withLock<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}
