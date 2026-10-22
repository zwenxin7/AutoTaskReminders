import Foundation
import CoreData
import Combine

final class BehaviorAnalyticsStore: ObservableObject {
    static let shared = BehaviorAnalyticsStore()

    @Published private(set) var revision: Int = 0

    private struct TimedCheckpoint: Codable {
        var elapsedSeconds: TimeInterval
        var sessionID: UUID?
    }

    private let checkpointKey = "behaviorTimedCheckpoints"
    private let backfillKey = "behaviorAnalyticsBackfillCompleted"
    private var timedCheckpoints: [String: TimedCheckpoint]

    init(defaults: UserDefaults = .standard) {
        if let data = defaults.data(forKey: checkpointKey),
           let decoded = try? JSONDecoder().decode([String: TimedCheckpoint].self, from: data) {
            timedCheckpoints = decoded
        } else {
            timedCheckpoints = [:]
        }
    }

    func beginTimedSession(for taskID: String) {
        guard SettingsManager.shared.settings.behaviorTrackingEnabled else { return }
        timedCheckpoints[taskID] = TimedCheckpoint(elapsedSeconds: 0, sessionID: UUID())
        saveCheckpoints()
    }

    func timedSessionID(for taskID: String) -> UUID? {
        timedCheckpoints[taskID]?.sessionID
    }

    func recordSnooze(task: TaskItem, at date: Date = Date()) {
        guard SettingsManager.shared.settings.behaviorTrackingEnabled else { return }
        insertEvent(
            type: .snoozed,
            occurredAt: date,
            itemID: task.id,
            itemKind: .task,
            title: task.title,
            difficulty: task.difficulty,
            priority: task.priority,
            category: task.category,
            estimatedMinutes: task.durationMinutes,
            progressBefore: task.progress,
            progressAfter: task.progress,
            creditedProgress: 0,
            activeSeconds: nil,
            source: .app,
            dedupeKey: nil
        )
    }

    @discardableResult
    func recordProgress(
        task: TaskItem,
        previousProgress: Double,
        cumulativeActiveSeconds: TimeInterval? = nil,
        at date: Date = Date(),
        source: BehaviorEventSource = .app,
        classificationKnown: Bool = true
    ) -> Double {
        guard SettingsManager.shared.settings.behaviorTrackingEnabled else { return 0 }
        let before = min(max(previousProgress, 0), 1)
        let after = min(max(task.progress, 0), 1)
        let previousHigh = max(highestRecordedProgress(for: task.id), before)
        let credited = Self.creditedProgress(after: after, previousHigh: previousHigh)

        var activeDelta: TimeInterval?
        if let cumulativeActiveSeconds {
            let previousElapsed = timedCheckpoints[task.id]?.elapsedSeconds ?? 0
            let delta = max(0, cumulativeActiveSeconds - previousElapsed)
            if delta > 0 { activeDelta = delta }
            let sessionID = timedCheckpoints[task.id]?.sessionID ?? UUID()
            timedCheckpoints[task.id] = TimedCheckpoint(
                elapsedSeconds: cumulativeActiveSeconds,
                sessionID: sessionID
            )
            saveCheckpoints()
        }
        guard credited > 0 || activeDelta != nil else { return 0 }

        insertEvent(
            type: .progress,
            occurredAt: date,
            itemID: task.id,
            itemKind: .task,
            title: task.title,
            difficulty: classificationKnown ? task.difficulty : nil,
            priority: classificationKnown ? task.priority : nil,
            category: classificationKnown ? task.category : nil,
            estimatedMinutes: classificationKnown ? task.durationMinutes : nil,
            progressBefore: before,
            progressAfter: after,
            creditedProgress: credited,
            activeSeconds: activeDelta,
            source: source,
            dedupeKey: nil,
            reminderListIdentifier: task.reminderListIdentifier,
            reminderListName: task.reminderListName ?? "Unassigned"
        )
        return credited
    }

    func recordTaskCompletion(
        task: TaskItem,
        previousProgress: Double,
        cumulativeActiveSeconds: TimeInterval? = nil,
        at date: Date = Date(),
        source: BehaviorEventSource = .app,
        classificationKnown: Bool = true,
        dedupeKey: String? = nil,
        completionCorrelationID: UUID? = nil
    ) {
        guard SettingsManager.shared.settings.behaviorTrackingEnabled else { return }
        var completedTask = task
        completedTask.progress = 1
        _ = recordProgress(
            task: completedTask,
            previousProgress: previousProgress,
            cumulativeActiveSeconds: cumulativeActiveSeconds,
            at: date,
            source: source,
            classificationKnown: classificationKnown
        )

        insertEvent(
            type: .taskCompleted,
            occurredAt: date,
            itemID: task.id,
            itemKind: .task,
            title: task.title,
            difficulty: classificationKnown ? task.difficulty : nil,
            priority: classificationKnown ? task.priority : nil,
            category: classificationKnown ? task.category : nil,
            estimatedMinutes: classificationKnown ? task.durationMinutes : nil,
            progressBefore: previousProgress,
            progressAfter: 1,
            creditedProgress: 0,
            activeSeconds: nil,
            source: source,
            dedupeKey: dedupeKey ?? "task-completed:\(task.id)",
            completionCorrelationID: completionCorrelationID
        )
        timedCheckpoints.removeValue(forKey: task.id)
        saveCheckpoints()
    }

    func recordQuickTodoCompletion(
        item: QuickTodoItem,
        completed: Bool,
        at date: Date = Date(),
        source: BehaviorEventSource = .app
    ) {
        guard SettingsManager.shared.settings.behaviorTrackingEnabled else { return }
        let type: BehaviorEventType = completed ? .quickTodoCompleted : .quickTodoReopened
        let timestamp = Int64((date.timeIntervalSince1970 * 1000).rounded())
        insertEvent(
            type: type,
            occurredAt: date,
            itemID: item.id.uuidString,
            itemKind: .quickTodo,
            title: item.title,
            difficulty: nil,
            priority: nil,
            category: nil,
            estimatedMinutes: nil,
            progressBefore: completed ? 0 : 1,
            progressAfter: completed ? 1 : 0,
            creditedProgress: 0,
            activeSeconds: nil,
            source: source,
            dedupeKey: "quick:\(item.id.uuidString):\(type.rawValue):\(timestamp)"
        )
    }

    static func creditedProgress(after: Double, previousHigh: Double) -> Double {
        max(0, min(max(after, 0), 1) - min(max(previousHigh, 0), 1))
    }

    static func externalCompletionDedupeKey(itemID: String, completionDate: Date) -> String {
        let timestamp = Int64((completionDate.timeIntervalSince1970 * 1000).rounded())
        return "task-completed:\(itemID):\(timestamp)"
    }

    func backfillExistingQuickTodosIfNeeded(
        now: Date = Date(),
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) {
        guard SettingsManager.shared.settings.behaviorTrackingEnabled else { return }
        guard !defaults.bool(forKey: backfillKey) else { return }
        let end = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -7, to: end)
            ?? end.addingTimeInterval(-7 * 86_400)
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(
            format: "completedAt >= %@ AND completedAt < %@",
            start as NSDate,
            end as NSDate
        )
        if let entities = try? CoreDataStack.shared.viewContext.fetch(request) {
            for entity in entities {
                guard let id = entity.value(forKey: "id") as? UUID,
                      let title = entity.value(forKey: "title") as? String,
                      let createdAt = entity.value(forKey: "createdAt") as? Date,
                      let completedAt = entity.value(forKey: "completedAt") as? Date else { continue }
                let item = QuickTodoItem(
                    id: id,
                    title: title,
                    createdAt: createdAt,
                    completedAt: completedAt,
                    archivedAt: entity.value(forKey: "archivedAt") as? Date
                )
                recordQuickTodoCompletion(item: item, completed: true, at: completedAt, source: .backfill)
            }
        }
        defaults.set(true, forKey: backfillKey)
    }

    func clearHistory(defaults: UserDefaults = .standard) {
        let request = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        do {
            let events = try CoreDataStack.shared.viewContext.fetch(request)
            events.forEach(CoreDataStack.shared.viewContext.delete)
            guard CoreDataStack.shared.saveContextReportingFailure() else { return }
        } catch {
            CoreDataStack.shared.viewContext.rollback()
            RuntimeStorageFailureReporter.report(error)
            return
        }
        timedCheckpoints.removeAll()
        defaults.removeObject(forKey: checkpointKey)
        defaults.removeObject(forKey: backfillKey)
        revision += 1
    }

    func fetchAllEvents() -> [BehaviorEvent] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        request.sortDescriptors = [NSSortDescriptor(key: "occurredAt", ascending: true)]
        guard let results = try? CoreDataStack.shared.viewContext.fetch(request) else { return [] }
        return results.compactMap(mapEvent)
    }

    func completionEvent(correlationID: UUID) -> BehaviorEvent? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        request.predicate = NSPredicate(
            format: "typeRaw == %@ AND completionCorrelationID == %@",
            BehaviorEventType.taskCompleted.rawValue,
            correlationID as CVarArg
        )
        request.fetchLimit = 1
        return (try? CoreDataStack.shared.viewContext.fetch(request).first).flatMap(mapEvent)
    }

    /// Associates a later Apple Reminders completion observation with the already-recorded
    /// local completion. Returning true tells an importer that it must not insert another event.
    @discardableResult
    func recognizeExternalCompletion(
        correlationID: UUID,
        dedupeKey: String
    ) throws -> Bool {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        request.predicate = NSPredicate(
            format: "typeRaw == %@ AND completionCorrelationID == %@",
            BehaviorEventType.taskCompleted.rawValue,
            correlationID as CVarArg
        )
        request.fetchLimit = 1

        if let event = try context.fetch(request).first {
            if event.value(forKey: "dedupeKey") as? String != dedupeKey {
                event.setValue(dedupeKey, forKey: "dedupeKey")
                try CoreDataStack.shared.saveContextThrowing()
                revision += 1
            }
            return true
        }
        return eventExists(dedupeKey: dedupeKey, context: context)
    }

    private func highestRecordedProgress(for taskID: String) -> Double {
        let request = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        request.predicate = NSPredicate(
            format: "itemID == %@ AND itemKindRaw == %@ AND progressAfter != nil",
            taskID,
            BehaviorItemKind.task.rawValue
        )
        guard let results = try? CoreDataStack.shared.viewContext.fetch(request) else { return 0 }
        return results.compactMap { ($0.value(forKey: "progressAfter") as? NSNumber)?.doubleValue }.max() ?? 0
    }

    private func insertEvent(
        type: BehaviorEventType,
        occurredAt: Date,
        itemID: String,
        itemKind: BehaviorItemKind,
        title: String,
        difficulty: Int?,
        priority: TaskPriority?,
        category: TaskCategory?,
        estimatedMinutes: Int?,
        progressBefore: Double?,
        progressAfter: Double?,
        creditedProgress: Double,
        activeSeconds: TimeInterval?,
        source: BehaviorEventSource,
        dedupeKey: String?,
        completionCorrelationID: UUID? = nil,
        reminderListIdentifier: String? = nil,
        reminderListName: String? = nil
    ) {
        let context = CoreDataStack.shared.viewContext
        if let dedupeKey, eventExists(dedupeKey: dedupeKey, context: context) { return }
        guard let description = NSEntityDescription.entity(forEntityName: "BehaviorEventEntity", in: context) else { return }
        let entity = NSManagedObject(entity: description, insertInto: context)
        entity.setValue(UUID(), forKey: "id")
        entity.setValue(type.rawValue, forKey: "typeRaw")
        entity.setValue(occurredAt, forKey: "occurredAt")
        entity.setValue(itemID, forKey: "itemID")
        entity.setValue(itemKind.rawValue, forKey: "itemKindRaw")
        entity.setValue(title, forKey: "title")
        entity.setValue(difficulty, forKey: "difficulty")
        entity.setValue(priority?.rawValue, forKey: "priorityRaw")
        entity.setValue(category?.rawValue, forKey: "categoryRaw")
        entity.setValue(estimatedMinutes, forKey: "estimatedMinutes")
        entity.setValue(progressBefore, forKey: "progressBefore")
        entity.setValue(progressAfter, forKey: "progressAfter")
        entity.setValue(creditedProgress, forKey: "creditedProgress")
        entity.setValue(activeSeconds, forKey: "activeSeconds")
        entity.setValue(source.rawValue, forKey: "sourceRaw")
        entity.setValue(dedupeKey, forKey: "dedupeKey")
        entity.setValue(completionCorrelationID, forKey: "completionCorrelationID")
        entity.setValue(reminderListIdentifier, forKey: "reminderListIdentifier")
        entity.setValue(reminderListName, forKey: "reminderListName")
        guard CoreDataStack.shared.saveContextReportingFailure() else { return }
        revision += 1
    }

    private func eventExists(dedupeKey: String, context: NSManagedObjectContext) -> Bool {
        let request = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        request.predicate = NSPredicate(format: "dedupeKey == %@", dedupeKey)
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    private func mapEvent(_ entity: NSManagedObject) -> BehaviorEvent? {
        guard let id = entity.value(forKey: "id") as? UUID,
              let typeRaw = entity.value(forKey: "typeRaw") as? String,
              let type = BehaviorEventType(rawValue: typeRaw),
              let occurredAt = entity.value(forKey: "occurredAt") as? Date,
              let itemID = entity.value(forKey: "itemID") as? String,
              let kindRaw = entity.value(forKey: "itemKindRaw") as? String,
              let itemKind = BehaviorItemKind(rawValue: kindRaw),
              let sourceRaw = entity.value(forKey: "sourceRaw") as? String,
              let source = BehaviorEventSource(rawValue: sourceRaw) else { return nil }
        return BehaviorEvent(
            id: id,
            type: type,
            occurredAt: occurredAt,
            itemID: itemID,
            itemKind: itemKind,
            title: entity.value(forKey: "title") as? String ?? "",
            difficulty: (entity.value(forKey: "difficulty") as? NSNumber)?.intValue,
            priority: (entity.value(forKey: "priorityRaw") as? String).flatMap(TaskPriority.init(rawValue:)),
            category: (entity.value(forKey: "categoryRaw") as? String).flatMap(TaskCategory.init(rawValue:)),
            estimatedMinutes: (entity.value(forKey: "estimatedMinutes") as? NSNumber)?.intValue,
            progressBefore: (entity.value(forKey: "progressBefore") as? NSNumber)?.doubleValue,
            progressAfter: (entity.value(forKey: "progressAfter") as? NSNumber)?.doubleValue,
            creditedProgress: (entity.value(forKey: "creditedProgress") as? NSNumber)?.doubleValue ?? 0,
            activeSeconds: (entity.value(forKey: "activeSeconds") as? NSNumber)?.doubleValue,
            source: source,
            dedupeKey: entity.value(forKey: "dedupeKey") as? String,
            completionCorrelationID: entity.value(forKey: "completionCorrelationID") as? UUID,
            reminderListIdentifier: entity.value(forKey: "reminderListIdentifier") as? String,
            reminderListName: entity.value(forKey: "reminderListName") as? String
        )
    }

    private func saveCheckpoints(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(timedCheckpoints) {
            defaults.set(data, forKey: checkpointKey)
        }
    }
}
