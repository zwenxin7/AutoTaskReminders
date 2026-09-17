import Foundation
import CoreData
import Combine

@MainActor
final class QuickTodoStore: ObservableObject {
    static let shared = QuickTodoStore()

    typealias CalendarUpsert = (QuickTodoItem, Date) async throws -> String
    typealias CalendarDelete = (QuickTodoItem, Date) async throws -> Void
    typealias CompletionRecorder = (QuickTodoItem, Bool, Date) -> Void
    typealias ContextSaver = (NSManagedObjectContext) throws -> Void
    typealias EntityFetcher = (
        NSManagedObjectContext,
        NSFetchRequest<NSManagedObject>
    ) throws -> NSManagedObject?
    typealias OperationRecorded = @MainActor () -> Void

    @Published private(set) var items: [QuickTodoItem] = []
    @Published private(set) var calendarSyncStatus: QuickTodoCalendarSyncStatus = .idle

    var incompleteItems: [QuickTodoItem] {
        items.filter { !$0.isCompleted }
    }

    var completedTodayItems: [QuickTodoItem] {
        items.filter(\.isCompleted)
    }

    var hasIncompleteItems: Bool {
        items.contains { !$0.isCompleted }
    }

    private let coreDataStack: CoreDataStack
    private let calendarMode: ExternalSyncExecutionMode
    private let calendarUpsert: CalendarUpsert
    private let calendarDelete: CalendarDelete
    private let completionRecorder: CompletionRecorder
    private let contextSaver: ContextSaver?
    private let entityFetcher: EntityFetcher
    private let operationRecorded: OperationRecorded
    private let reminderOperationRecorded: OperationRecorded

    init(
        coreDataStack: CoreDataStack = .shared,
        calendarMode: ExternalSyncExecutionMode = ReliabilityFeatureFlags.shared.calendarSyncMode,
        calendarUpsert: @escaping CalendarUpsert = { item, now in
            try await QuickTodoCalendarSyncService.shared.upsertEvent(for: item, now: now)
        },
        calendarDelete: @escaping CalendarDelete = { item, now in
            try await QuickTodoCalendarSyncService.shared.deleteEvent(for: item, now: now)
        },
        completionRecorder: @escaping CompletionRecorder = { item, completed, now in
            BehaviorAnalyticsStore.shared.recordQuickTodoCompletion(
                item: item,
                completed: completed,
                at: now
            )
        },
        contextSaver: ContextSaver? = nil,
        entityFetcher: @escaping EntityFetcher = { context, request in
            try context.fetch(request).first
        },
        operationRecorded: @escaping OperationRecorded = {
            ExternalSyncReconciler.shared.calendarOperationRecorded()
        },
        reminderOperationRecorded: @escaping OperationRecorded = {
            ExternalSyncReconciler.shared.reminderOperationRecorded()
        }
    ) {
        self.coreDataStack = coreDataStack
        self.calendarMode = calendarMode
        self.calendarUpsert = calendarUpsert
        self.calendarDelete = calendarDelete
        self.completionRecorder = completionRecorder
        self.contextSaver = contextSaver
        self.entityFetcher = entityFetcher
        self.operationRecorded = operationRecorded
        self.reminderOperationRecorded = reminderOperationRecorded
    }

    func prepareForToday(
        now: Date = Date(),
        calendar: Calendar = .current,
        syncCalendar: Bool = true
    ) {
        let startOfToday = calendar.startOfDay(for: now)
        let context = coreDataStack.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(
            format: "archivedAt == nil AND completedAt != nil AND completedAt < %@",
            startOfToday as NSDate
        )

        do {
            let completedBeforeToday = try context.fetch(request)
            completedBeforeToday.forEach { $0.setValue(now, forKey: "archivedAt") }
            guard coreDataStack.saveContextReportingFailure() else {
                reload()
                return
            }
        } catch {
            context.rollback()
            RuntimeStorageFailureReporter.report(error)
            reload()
            return
        }
        reload()
        if syncCalendar {
            syncAllWithCalendar(now: now)
        }
    }

    @discardableResult
    func add(
        title: String,
        now: Date = Date(),
        syncCalendar: Bool = true
    ) -> QuickTodoItem? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        let context = coreDataStack.viewContext
        guard let description = NSEntityDescription.entity(forEntityName: "QuickTodoEntity", in: context) else {
            return nil
        }

        let item = QuickTodoItem(title: trimmedTitle, createdAt: now)
        let entity = NSManagedObject(entity: description, insertInto: context)
        entity.setValue(item.id, forKey: "id")
        entity.setValue(item.title, forKey: "title")
        entity.setValue(item.createdAt, forKey: "createdAt")
        entity.setValue(nil, forKey: "completedAt")
        entity.setValue(nil, forKey: "archivedAt")
        entity.setValue(nil, forKey: "calendarEventID")
        entity.setValue(nil, forKey: "sourceReminderID")
        entity.setValue(nil, forKey: "sourceReminderCleanupPending")
        do {
            let operation = try enqueueCalendarProjection(for: item, now: now)
            try saveContextThrowing(context)
            reload()
            operationRecorded()
            executeCalendarOperationIfNeeded(
                operation,
                fallbackItem: item,
                now: now,
                immediateExecutionRequested: syncCalendar
            )
            return item
        } catch {
            context.rollback()
            reload()
            RuntimeStorageFailureReporter.report(error)
            print("Could not save Small To-Do: \(error.localizedDescription)")
            return nil
        }
    }

    func rename(_ item: QuickTodoItem, to title: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        let now = Date()
        do {
            guard let entity = try fetchEntity(id: item.id) else { return }
            entity.setValue(trimmedTitle, forKey: "title")
            guard let updatedItem = mapEntity(entity) else {
                throw QuickTodoTransferStorageError.invalidPersistedItem
            }
            let operation = try enqueueCalendarProjection(for: updatedItem, now: now)
            try saveContextThrowing(coreDataStack.viewContext)
            reload()
            operationRecorded()
            executeCalendarOperationIfNeeded(
                operation,
                fallbackItem: updatedItem,
                now: now,
                immediateExecutionRequested: true
            )
        } catch {
            coreDataStack.viewContext.rollback()
            reload()
            RuntimeStorageFailureReporter.report(error)
            print("Could not rename Small To-Do: \(error.localizedDescription)")
        }
    }

    func setCompleted(_ item: QuickTodoItem, completed: Bool, now: Date = Date()) {
        do {
            guard let entity = try fetchEntity(id: item.id) else { return }
            entity.setValue(completed ? now : nil, forKey: "completedAt")
            guard let updatedItem = mapEntity(entity) else {
                throw QuickTodoTransferStorageError.invalidPersistedItem
            }
            let operation = try enqueueCalendarProjection(for: updatedItem, now: now)
            try saveContextThrowing(coreDataStack.viewContext)
            reload()
            operationRecorded()
            completionRecorder(updatedItem, completed, now)
            if completed, coreDataStack === CoreDataStack.shared {
                _ = AchievementStore.shared.evaluate(
                    now: now,
                    smallTodosCleared: !hasIncompleteItems
                )
            }
            executeCalendarOperationIfNeeded(
                operation,
                fallbackItem: updatedItem,
                now: now,
                immediateExecutionRequested: true
            )
        } catch {
            coreDataStack.viewContext.rollback()
            reload()
            RuntimeStorageFailureReporter.report(error)
            print("Could not update Small To-Do completion: \(error.localizedDescription)")
        }
    }

    func delete(_ item: QuickTodoItem, syncCalendar: Bool = true) {
        let now = Date()
        let context = coreDataStack.viewContext
        do {
            guard let entity = try fetchEntity(id: item.id) else { return }
            guard let linkedItem = mapEntity(entity) else {
                throw QuickTodoTransferStorageError.invalidPersistedItem
            }
            context.delete(entity)
            let operation = try enqueueCalendarDelete(for: linkedItem, now: now)
            try saveContextThrowing(context)
            reload()
            operationRecorded()
            executeCalendarOperationIfNeeded(
                operation,
                fallbackItem: linkedItem,
                now: now,
                immediateExecutionRequested: syncCalendar
            )
        } catch {
            context.rollback()
            reload()
            RuntimeStorageFailureReporter.report(error)
            print("Could not delete Small To-Do: \(error.localizedDescription)")
        }
    }

    func reload() {
        let context = coreDataStack.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "archivedAt == nil")

        let results: [NSManagedObject]
        do {
            results = try context.fetch(request)
        } catch {
            RuntimeStorageFailureReporter.report(error)
            return
        }

        let mapped = results.compactMap(mapEntity)

        items = mapped.sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted {
                return !lhs.isCompleted
            }
            if lhs.isCompleted {
                return (lhs.completedAt ?? .distantPast) > (rhs.completedAt ?? .distantPast)
            }
            return lhs.createdAt < rhs.createdAt
        }
    }

    private func fetchEntity(id: UUID) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try entityFetcher(coreDataStack.viewContext, request)
    }

    private func fetchEntity(sourceReminderID: String) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "sourceReminderID == %@", sourceReminderID)
        request.fetchLimit = 1
        return try entityFetcher(coreDataStack.viewContext, request)
    }

    private func mapEntity(_ entity: NSManagedObject) -> QuickTodoItem? {
        guard let id = entity.value(forKey: "id") as? UUID,
              let title = entity.value(forKey: "title") as? String,
              let createdAt = entity.value(forKey: "createdAt") as? Date else {
            return nil
        }
        return QuickTodoItem(
            id: id,
            title: title,
            createdAt: createdAt,
            completedAt: entity.value(forKey: "completedAt") as? Date,
            archivedAt: entity.value(forKey: "archivedAt") as? Date,
            calendarEventID: entity.value(forKey: "calendarEventID") as? String,
            sourceReminderID: entity.value(forKey: "sourceReminderID") as? String,
            sourceReminderCleanupPending: (entity.value(
                forKey: "sourceReminderCleanupPending"
            ) as? NSNumber)?.boolValue
        )
    }

    func transferredItem(sourceReminderID: String) -> QuickTodoItem? {
        guard !sourceReminderID.isEmpty else { return nil }
        do {
            return try fetchEntity(sourceReminderID: sourceReminderID).flatMap(mapEntity)
        } catch {
            RuntimeStorageFailureReporter.report(error)
            return items.first { $0.sourceReminderID == sourceReminderID }
        }
    }

    func transferredItems() -> [QuickTodoItem] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "sourceReminderID != nil")
        let entities: [NSManagedObject]
        do {
            entities = try coreDataStack.viewContext.fetch(request)
        } catch {
            RuntimeStorageFailureReporter.report(error)
            return items.filter { $0.sourceReminderID != nil }
        }
        return entities.compactMap(mapEntity)
    }

    func pendingTransferredItems() -> [QuickTodoItem] {
        transferredItems().filter(\.needsSourceReminderCleanup)
    }

    func stageTransferredReminder(
        title: String,
        sourceReminderID: String,
        now: Date
    ) throws -> QuickTodoTransferStage {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !sourceReminderID.isEmpty else {
            throw QuickTodoTransferStorageError.invalidSource
        }

        let context = coreDataStack.viewContext
        let operationStore = SyncOperationStore(context: context)
        let coalescingKey = SyncOperationKey.transferredReminderDelete(sourceReminderID)
        let existingOperation = try operationStore.fetch(coalescingKey: coalescingKey)

        if let existingEntity = try fetchEntity(sourceReminderID: sourceReminderID),
           let existing = mapEntity(existingEntity) {
            let existingCalendarOperation = try operationStore.fetch(
                coalescingKey: SyncOperationKey.quickTodoCalendar(existing.id)
            )
            existingEntity.setValue(true, forKey: "sourceReminderCleanupPending")
            let operation = try existingOperation ?? operationStore.enqueue(
                coalescingKey: coalescingKey,
                targetID: sourceReminderID,
                payload: .transferredReminderDelete(
                    TransferredReminderDeleteSyncPayload(reminderID: sourceReminderID)
                ),
                now: now
            )
            let calendarOperation = try existingCalendarOperation ?? enqueueCalendarProjection(
                for: existing,
                now: now
            )
            do {
                try saveContextThrowing(context)
            } catch {
                context.rollback()
                throw error
            }
            reminderOperationRecorded()
            return QuickTodoTransferStage(
                item: existing,
                wasCreated: false,
                deleteOperation: operation,
                calendarOperation: calendarOperation,
                didCreateDeleteOperation: existingOperation == nil,
                didCreateCalendarOperation: existingCalendarOperation == nil,
                previousCleanupPending: existing.sourceReminderCleanupPending
            )
        }

        guard let description = NSEntityDescription.entity(
            forEntityName: "QuickTodoEntity",
            in: context
        ) else {
            throw QuickTodoTransferStorageError.missingEntity
        }

        let item = QuickTodoItem(
            title: trimmedTitle,
            createdAt: now,
            sourceReminderID: sourceReminderID,
            sourceReminderCleanupPending: true
        )
        let entity = NSManagedObject(entity: description, insertInto: context)
        entity.setValue(item.id, forKey: "id")
        entity.setValue(item.title, forKey: "title")
        entity.setValue(item.createdAt, forKey: "createdAt")
        entity.setValue(nil, forKey: "completedAt")
        entity.setValue(nil, forKey: "archivedAt")
        entity.setValue(nil, forKey: "calendarEventID")
        entity.setValue(sourceReminderID, forKey: "sourceReminderID")
        entity.setValue(true, forKey: "sourceReminderCleanupPending")

        do {
            let operation = try operationStore.enqueue(
                coalescingKey: coalescingKey,
                targetID: sourceReminderID,
                payload: .transferredReminderDelete(
                    TransferredReminderDeleteSyncPayload(reminderID: sourceReminderID)
                ),
                now: now
            )
            let calendarOperation = try enqueueCalendarProjection(for: item, now: now)
            try saveContextThrowing(context)
            reminderOperationRecorded()
            return QuickTodoTransferStage(
                item: item,
                wasCreated: true,
                deleteOperation: operation,
                calendarOperation: calendarOperation,
                didCreateDeleteOperation: existingOperation == nil,
                didCreateCalendarOperation: true,
                previousCleanupPending: nil
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    func rollbackTransferredReminder(_ stage: QuickTodoTransferStage) throws {
        let context = coreDataStack.viewContext
        let operationStore = SyncOperationStore(context: context)
        if let entity = try fetchEntity(id: stage.item.id) {
            if stage.wasCreated {
                context.delete(entity)
            } else {
                entity.setValue(stage.previousCleanupPending, forKey: "sourceReminderCleanupPending")
            }
        }
        if stage.didCreateDeleteOperation, let operation = stage.deleteOperation {
            _ = try operationStore.acknowledge(
                id: operation.id,
                generation: operation.generation
            )
        }
        // Remove only the Calendar intent introduced by this transfer attempt. An earlier pending
        // projection for an existing linked Small To-Do remains recoverable.
        if stage.didCreateCalendarOperation,
           let calendarOperation = stage.calendarOperation {
            _ = try operationStore.acknowledge(
                id: calendarOperation.id,
                generation: calendarOperation.generation
            )
        }
        do {
            try saveContextThrowing(context)
            reload()
            reminderOperationRecorded()
            operationRecorded()
        } catch {
            // The staged record was already durable. Restore it in this context so
            // sync recovery can still recognize the source Reminder on a retry.
            context.rollback()
            reload()
            throw error
        }
    }

    func commitTransferredReminder(_ stage: QuickTodoTransferStage, now: Date) {
        let context = coreDataStack.viewContext
        let operationStore = SyncOperationStore(context: context)
        do {
            guard let entity = try fetchEntity(id: stage.item.id) else { return }
            if let expected = stage.deleteOperation,
               let current = try operationStore.fetch(
                   coalescingKey: SyncOperationKey.transferredReminderDelete(
                       stage.item.sourceReminderID ?? ""
                   )
               ) {
                guard current.id == expected.id,
                      current.generation == expected.generation else {
                    context.rollback()
                    reload()
                    return
                }
                _ = try operationStore.acknowledge(
                    id: expected.id,
                    generation: expected.generation
                )
            }
            entity.setValue(false, forKey: "sourceReminderCleanupPending")
            try saveContextThrowing(context)
            reminderOperationRecorded()
        } catch {
            context.rollback()
            reload()
            // The Small To-Do and source deletion are already durable. Keeping the
            // pending marker lets the next sync safely retry this final bookkeeping.
            RuntimeStorageFailureReporter.report(error)
            print("Could not finalize transferred Reminder cleanup: \(error.localizedDescription)")
            return
        }
        reload()
        guard let current = items.first(where: { $0.id == stage.item.id }) ??
                transferredItem(sourceReminderID: stage.item.sourceReminderID ?? "") else {
            return
        }
        syncWithCalendar(current, now: now)
    }

    func markTransferredReminderCleanupComplete(_ item: QuickTodoItem) throws {
        let context = coreDataStack.viewContext
        let operationStore = SyncOperationStore(context: context)
        do {
            guard let entity = try fetchEntity(id: item.id) else { return }
            entity.setValue(false, forKey: "sourceReminderCleanupPending")
            if let sourceReminderID = item.sourceReminderID,
               let operation = try operationStore.fetch(
                   coalescingKey: SyncOperationKey.transferredReminderDelete(sourceReminderID)
               ) {
                _ = try operationStore.acknowledge(
                    id: operation.id,
                    generation: operation.generation
                )
            }
            try saveContextThrowing(context)
            reminderOperationRecorded()
        } catch {
            context.rollback()
            throw error
        }
    }

    func hasPendingTransferredReminderOperation(
        _ stage: QuickTodoTransferStage
    ) throws -> Bool {
        guard let sourceReminderID = stage.item.sourceReminderID else { return false }
        return try SyncOperationStore(context: coreDataStack.viewContext).fetch(
            coalescingKey: SyncOperationKey.transferredReminderDelete(sourceReminderID)
        ) != nil
    }

    func syncAllWithCalendar(now: Date = Date()) {
        Task { @MainActor [weak self] in
            _ = await self?.syncAllWithCalendarAndWait(now: now)
        }
    }

    /// Awaitable launch/wake entry point so lifecycle readiness reflects the completed Calendar
    /// attempt rather than merely the creation of a fire-and-forget task.
    @MainActor
    @discardableResult
    func syncAllWithCalendarAndWait(
        now: Date = Date()
    ) async -> QuickTodoCalendarSyncStatus {
        // A transferred Small To-Do is projected only after its source Reminder deletion has
        // committed. This mirrors the active reconciler gate for the legacy direct executor.
        let activeItems = items.filter { !$0.needsSourceReminderCleanup }
        guard !activeItems.isEmpty else {
            let status: QuickTodoCalendarSyncStatus = items.isEmpty ? .idle : .syncing
            calendarSyncStatus = status
            return status
        }

        calendarSyncStatus = .syncing
        var allOperationsAcknowledged = true
        do {
            for item in activeItems {
                let operation = try enqueueCalendarProjection(for: item, now: now)
                try saveContextThrowing(coreDataStack.viewContext)
                operationRecorded()
                if calendarMode == .shadow {
                    let acknowledged = try await executeCalendarOperationAndWait(
                        operation,
                        fallbackItem: item,
                        now: now
                    )
                    allOperationsAcknowledged = allOperationsAcknowledged && acknowledged
                }
            }
            reload()
            if calendarMode != .shadow || !allOperationsAcknowledged {
                return .syncing
            }
            calendarSyncStatus = .synced
            return .synced
        } catch {
            coreDataStack.viewContext.rollback()
            reload()
            let status = QuickTodoCalendarSyncStatus.failed(error.localizedDescription)
            calendarSyncStatus = status
            print("Small To-Do Calendar sync failed: \(error.localizedDescription)")
            return status
        }
    }

    func syncWithCalendar(_ item: QuickTodoItem, now: Date = Date()) {
        do {
            guard let currentItem = try fetchEntity(id: item.id).flatMap(mapEntity),
                  !currentItem.needsSourceReminderCleanup else { return }
            let operation = try enqueueCalendarProjection(for: currentItem, now: now)
            try saveContextThrowing(coreDataStack.viewContext)
            operationRecorded()
            executeCalendarOperationIfNeeded(
                operation,
                fallbackItem: currentItem,
                now: now,
                immediateExecutionRequested: true
            )
        } catch {
            coreDataStack.viewContext.rollback()
            reload()
            RuntimeStorageFailureReporter.report(error)
            updateCalendarSyncStatus(.failed(error.localizedDescription))
            print("Could not record Small To-Do Calendar sync: \(error.localizedDescription)")
        }
    }

    private func enqueueCalendarProjection(
        for item: QuickTodoItem,
        now: Date
    ) throws -> SyncOperationRecord {
        try SyncOperationStore(context: coreDataStack.viewContext).enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(item.id),
            targetID: item.id.uuidString,
            payload: .quickTodoCalendarProjection(
                QuickTodoCalendarProjectionSyncPayload(
                    quickTodoID: item.id,
                    title: item.title,
                    createdAt: item.createdAt,
                    completedAt: item.completedAt,
                    calendarEventID: item.calendarEventID,
                    stableIdentity: stableCalendarIdentity(for: item.id)
                )
            ),
            now: now
        )
    }

    private func enqueueCalendarDelete(
        for item: QuickTodoItem,
        now: Date
    ) throws -> SyncOperationRecord {
        try SyncOperationStore(context: coreDataStack.viewContext).enqueue(
            coalescingKey: SyncOperationKey.quickTodoCalendar(item.id),
            targetID: item.id.uuidString,
            payload: .quickTodoCalendarDelete(
                QuickTodoCalendarDeleteSyncPayload(
                    quickTodoID: item.id,
                    calendarEventID: item.calendarEventID,
                    stableIdentity: stableCalendarIdentity(for: item.id)
                )
            ),
            now: now
        )
    }

    private func stableCalendarIdentity(for id: UUID) -> String {
        "taskreminder://small-todo/\(id.uuidString)"
    }

    private func saveContextThrowing(_ context: NSManagedObjectContext) throws {
        if let contextSaver {
            try contextSaver(context)
        } else {
            try coreDataStack.saveContextThrowing()
        }
    }

    private func executeCalendarOperationIfNeeded(
        _ operation: SyncOperationRecord,
        fallbackItem: QuickTodoItem,
        now: Date,
        immediateExecutionRequested: Bool
    ) {
        guard immediateExecutionRequested else { return }
        guard calendarMode == .shadow else {
            updateCalendarSyncStatus(.syncing)
            return
        }
        updateCalendarSyncStatus(.syncing)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let acknowledged = try await executeCalendarOperationAndWait(
                    operation,
                    fallbackItem: fallbackItem,
                    now: now
                )
                calendarSyncStatus = acknowledged ? .synced : .syncing
            } catch {
                calendarSyncStatus = .failed(error.localizedDescription)
                print("Small To-Do Calendar sync failed: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func executeCalendarOperationAndWait(
        _ operation: SyncOperationRecord,
        fallbackItem: QuickTodoItem,
        now: Date
    ) async throws -> Bool {
        switch operation.payload {
        case .quickTodoCalendarProjection(let payload):
            let desiredItem = QuickTodoItem(
                id: payload.quickTodoID,
                title: payload.title,
                createdAt: payload.createdAt,
                completedAt: payload.completedAt,
                calendarEventID: payload.calendarEventID
            )
            let eventID = try await calendarUpsert(desiredItem, now)
            return try acknowledgeCalendarOperation(
                operation,
                updatedEventID: eventID,
                quickTodoID: desiredItem.id
            )

        case .quickTodoCalendarDelete(let payload):
            var desiredItem: QuickTodoItem
            if fallbackItem.id == payload.quickTodoID {
                desiredItem = fallbackItem
                desiredItem.calendarEventID = payload.calendarEventID
                    ?? fallbackItem.calendarEventID
            } else {
                desiredItem = QuickTodoItem(
                    id: payload.quickTodoID,
                    title: "",
                    createdAt: now,
                    calendarEventID: payload.calendarEventID
                )
            }
            try await calendarDelete(desiredItem, now)
            return try acknowledgeCalendarOperation(operation)

        case .reminderState, .transferredReminderDelete,
                .scheduleEventProjection, .scheduleEventDelete,
                .longTermAnchorProjection, .longTermAnchorDelete:
            return false
        }
    }

    @MainActor
    private func acknowledgeCalendarOperation(
        _ operation: SyncOperationRecord,
        updatedEventID: String? = nil,
        quickTodoID: UUID? = nil
    ) throws -> Bool {
        let context = coreDataStack.viewContext
        let operationStore = SyncOperationStore(context: context)
        do {
            let acknowledged = try operationStore.acknowledge(
                id: operation.id,
                generation: operation.generation
            )
            if acknowledged,
               let updatedEventID,
               let quickTodoID,
               let entity = try fetchEntity(id: quickTodoID) {
                entity.setValue(updatedEventID, forKey: "calendarEventID")
            }
            try saveContextThrowing(context)
            operationRecorded()

            if acknowledged, let updatedEventID, let quickTodoID,
               let index = items.firstIndex(where: { $0.id == quickTodoID }) {
                items[index].calendarEventID = updatedEventID
            }
            return acknowledged
        } catch {
            context.rollback()
            reload()
            throw error
        }
    }

    private func updateCalendarSyncStatus(_ status: QuickTodoCalendarSyncStatus) {
        DispatchQueue.main.async {
            self.calendarSyncStatus = status
        }
    }
}
