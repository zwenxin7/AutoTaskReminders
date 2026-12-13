import CoreData
import Foundation

/// Runs the phase 4 change once: backs up the database and settings, then turns today's and
/// later days' old Plan Today picks into planned sessions. The old picks stay saved, unread.
@MainActor
final class PlannerMigrationRunner {
    static let shared = PlannerMigrationRunner()

    private let defaults: UserDefaults
    private let plan: DailyPlanManager
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private let backup: () throws -> Void
    private var isRunning = false

    init(defaults: UserDefaults = .standard, plan: DailyPlanManager = .shared,
         nowProvider: @escaping () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent,
         backup: (() throws -> Void)? = nil) {
        self.defaults = defaults
        self.plan = plan
        self.nowProvider = nowProvider
        self.calendar = calendar
        self.backup = backup ?? { try PlannerMigrationRunner.backUpProductionData() }
    }

    var hasRun: Bool { defaults.bool(forKey: PlannerRetirement.migratedKey) }

    /// Waits for Reminders and local data; does nothing while the old flows are still on.
    func runIfReady() {
        guard PlannerRetirement.oldFlowsRetired, !hasRun, !isRunning,
              AppHealthState.shared.canUseLocalData, AppHealthState.shared.hasReminderSnapshot else { return }
        let focus = defaults.data(forKey: "focus.state.v1")
            .flatMap { try? JSONDecoder().decode(FocusSelections.self, from: $0) } ?? FocusSelections()
        let end = calendar.date(byAdding: .day, value: 14, to: nowProvider()) ?? nowProvider()
        let later = SmartLaterCoordinator.shared
        run(selections: focus, tasks: ReminderSyncEngine.shared.allTasks,
            busy: later.busyTimes(events: [], through: end), hours: later.reminderHours(through: end))
    }

    /// Returns the sessions added. Nothing is added if the backup fails.
    @discardableResult
    func run(selections: FocusSelections, tasks: [TaskItem], busy: [LaterBusyTime], hours: [DateInterval]) -> [DailyPlanBlock] {
        guard !hasRun, !isRunning else { return [] }
        isRunning = true
        defer { isRunning = false }
        do { try backup() } catch { return [] }
        let open = TaskHierarchyRules.grouped(tasks).flatMap { [$0] + $0.steps }
        let sessions = FocusSelectionMigration.sessions(from: selections, tasks: tasks, existing: plan.plannedCalendarBlocks,
                                                        busy: busy, hours: hours, now: nowProvider(), calendar: calendar)
        var added: [DailyPlanBlock] = []
        for session in sessions {
            guard let task = open.first(where: { $0.id == session.taskID }) else { continue }
            let block = DailyPlanBlock(task: task, startDate: session.start, durationMinutes: session.minutes)
            if plan.editCalendarBlock(block, replacing: nil, tasks: open) == nil,
               let saved = plan.scheduledBlock(id: block.id) { added.append(saved) }
        }
        defaults.set(true, forKey: PlannerRetirement.migratedKey)
        return added
    }

    /// The database and this app's settings, copied beside the database before the change.
    nonisolated static func backUpProductionData(now: Date = Date()) throws {
        guard case .production = CoreDataStack.shared.configuration.storeLocation else { return }
        try PersistentStoreBackupManager().createVerifiedSnapshot(now: now, prefix: "TaskReminder-pre-plan-home")
        let folder = CoreDataStack.productionStoreURL.deletingLastPathComponent().appendingPathComponent("Backups")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let id = Bundle.main.bundleIdentifier, let settings = UserDefaults.standard.persistentDomain(forName: id) {
            let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
            let stamp = Int(now.timeIntervalSince1970)
            try data.write(to: folder.appendingPathComponent("settings-pre-plan-home-\(stamp).plist"), options: .atomic)
        }
    }
}
