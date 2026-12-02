import Foundation
import CoreData
import Combine

enum ReminderSyncReason: String, Sendable {
    case initial
    case manual
    case periodic
    case eventStoreChanged
    case wake
    case taskMutation
    case unspecified
}

enum ReminderSyncOutcome: Equatable, Sendable {
    case succeeded
    case authorizationDenied
    case failed(String)

    var hasUsableSnapshot: Bool {
        if case .succeeded = self { return true }
        return false
    }
}

enum ReminderSyncPersistenceError: LocalizedError {
    case missingReminderMetadataEntity

    var errorDescription: String? {
        "TaskReminder could not access its Reminder metadata store."
    }
}

struct CoalescingReminderSyncGate {
    private(set) var isRunning = false
    private var followUpRequested = false

    /// Returns true only for the caller that owns the sync loop. Requests arriving while that
    /// loop is active are remembered and force one additional pass instead of being discarded.
    mutating func requestRun() -> Bool {
        guard !isRunning else {
            followUpRequested = true
            return false
        }
        isRunning = true
        return true
    }

    /// Returns true when the current owner should immediately perform another pass.
    mutating func finishPass() -> Bool {
        guard followUpRequested else {
            isRunning = false
            return false
        }
        followUpRequested = false
        return true
    }
}

@MainActor
final class ReminderChangeDebouncer {
    typealias Sleeper = @Sendable (UInt64) async throws -> Void

    private let delayNanoseconds: UInt64
    private let sleeper: Sleeper
    private var generation: UInt = 0
    private var pendingTask: Task<Void, Never>?

    init(
        delayNanoseconds: UInt64 = 500_000_000,
        sleeper: @escaping Sleeper = { try await Task.sleep(nanoseconds: $0) }
    ) {
        self.delayNanoseconds = delayNanoseconds
        self.sleeper = sleeper
    }

    /// Coalesces an EventKit burst but always performs one trailing operation for its last event.
    func schedule(_ operation: @escaping @MainActor () async -> Void) {
        generation &+= 1
        let scheduledGeneration = generation
        pendingTask?.cancel()
        pendingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await sleeper(delayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, generation == scheduledGeneration else { return }
            await operation()
            if generation == scheduledGeneration {
                pendingTask = nil
            }
        }
    }

    func cancel() {
        generation &+= 1
        pendingTask?.cancel()
        pendingTask = nil
    }
}

@MainActor
class ReminderSyncEngine: ObservableObject {
    static let shared = ReminderSyncEngine(recurringTasks: .shared, ideasStore: .shared)
    
    @Published var allTasks: [TaskItem] = []
    /// Read-only history for analytics and the edge panel, including completions waiting to sync.
    /// Completed reminders never re-enter the active task queue.
    @Published private(set) var recentlyCompletedTasks: [TaskItem] = []
    @Published private(set) var completedHierarchyTasks: [TaskItem] = []
    /// Reminders in the Ideas list. They never appear in `allTasks`.
    @Published private(set) var ideas: [Idea] = []
    var topLevelTasks: [TaskItem] { TaskHierarchyRules.grouped(allTasks, completed: completedHierarchyTasks) }
    var automaticTasks: [TaskItem] { TaskHierarchyRules.automaticRoots(allTasks, completed: completedHierarchyTasks) }
    var planningTasks: [TaskItem] {
        topLevelTasks.flatMap { [$0] + $0.steps.filter { !$0.isCompleted } }
    }

    func task(withID id: String) -> TaskItem? {
        planningTasks.first { $0.id == id }
    }

    func groupTask(for task: TaskItem) -> TaskItem {
        topLevelTasks.first { $0.id == task.id || $0.steps.contains { $0.id == task.id } } ?? task
    }
    func groupID(for taskID: String) -> String {
        topLevelTasks.first { $0.id == taskID || $0.steps.contains { $0.id == taskID } }?.id ?? taskID
    }
    @Published var isSyncing: Bool = false
    @Published private(set) var lastSyncTime: Date?
    @Published private(set) var lastSyncError: String?
    @Published private(set) var initialSyncOutcome: ReminderSyncOutcome?
    private(set) var phoneTaskReferences: [String: PhoneTaskReference] = [:]
    @Published private(set) var lastSyncOutcome: ReminderSyncOutcome?
    
    var onNewReminderDetected: ((TaskItem) -> Void)?
    /// Called after a complete, usable Reminder snapshot has been published. This lets background
    /// EventKit and periodic syncs trigger scheduling without relying on an AppKit activation event.
    var onSnapshotUpdated: (() -> Void)?
    
    private var autoSyncTimer: Timer?
    private(set) var isAutoSyncRunning = false
    private(set) var knownReminderIDs: Set<String> = []
    private var syncRequested = false
    private var syncLoopTask: Task<ReminderSyncOutcome, Never>?
    private var shadowWriteTail: Task<Void, Never>?
    private let reminderChangeDebouncer = ReminderChangeDebouncer()

    private let reminderService: ReminderServicing
    private let listAppearanceService: (any ReminderListAppearanceServicing)?
    private let recurringTasks: RecurringTaskStore?
    private let ideasStore: IdeasStore?
    /// Keeps syncs and idea changes from overlapping, so a moved idea never looks like a new task.
    private let syncGate = ReminderStoreAsyncSerialGate()
    private let listThemes: ListThemeStore
    private let dueDateWriter: ReminderDueDateWriting
    private let reminderDeleter: ReminderDeleting
    private let transferredQuickTodoLookup: @MainActor (String) -> QuickTodoItem?
    private let transferredQuickTodoProvider: @MainActor () -> [QuickTodoItem]
    private let pendingTransferredQuickTodoProvider: @MainActor () -> [QuickTodoItem]
    private let transferredQuickTodoCleanupCompleter: @MainActor (QuickTodoItem) throws -> Void
    private let transferredQuickTodoCalendarSync: @MainActor (QuickTodoItem, Date) -> Void
    private let transferredQuickTodoOperationEnsurer: @MainActor (QuickTodoItem, Date) throws -> Void
    private let transferInFlightLookup: (String) -> Bool
    private let transferReservationBegin: (String) -> Bool
    private let transferReservationEnd: (String) -> Void
    private let transferredTaskMetadataRemover: ((String) -> Void)?
    private let dailyPlanTaskRemover: (String) -> Void
    private let injectedPersistenceContext: NSManagedObjectContext?
    private let reminderSyncModeProvider: () -> ExternalSyncExecutionMode
    private let calendarSyncModeProvider: () -> ExternalSyncExecutionMode
    private let reconcilerProvider: @MainActor () -> ExternalSyncReconciler
    private lazy var syncOperationStore = SyncOperationStore(context: persistenceContext)

    init(
        reminderService: ReminderServicing = ReminderStore.shared,
        listAppearanceService: (any ReminderListAppearanceServicing)? = nil,
        recurringTasks: RecurringTaskStore? = nil,
        ideasStore: IdeasStore? = nil,
        listThemes: ListThemeStore? = nil,
        dueDateWriter: ReminderDueDateWriting? = nil,
        reminderDeleter: ReminderDeleting? = nil,
        transferredQuickTodoLookup: @escaping @MainActor (String) -> QuickTodoItem? = {
            QuickTodoStore.shared.transferredItem(sourceReminderID: $0)
        },
        transferredQuickTodoProvider: @escaping @MainActor () -> [QuickTodoItem] = {
            QuickTodoStore.shared.transferredItems()
        },
        pendingTransferredQuickTodoProvider: @escaping @MainActor () -> [QuickTodoItem] = {
            QuickTodoStore.shared.pendingTransferredItems()
        },
        transferredQuickTodoCleanupCompleter: @escaping @MainActor (QuickTodoItem) throws -> Void = {
            try QuickTodoStore.shared.markTransferredReminderCleanupComplete($0)
        },
        transferredQuickTodoCalendarSync: @escaping @MainActor (QuickTodoItem, Date) -> Void = {
            QuickTodoStore.shared.syncWithCalendar($0, now: $1)
        },
        transferredQuickTodoOperationEnsurer: @escaping @MainActor (QuickTodoItem, Date) throws -> Void = {
            guard let sourceReminderID = $0.sourceReminderID else { return }
            _ = try QuickTodoStore.shared.stageTransferredReminder(
                title: $0.title,
                sourceReminderID: sourceReminderID,
                now: $1
            )
        },
        transferInFlightLookup: @escaping (String) -> Bool = {
            ReminderTransferInFlightRegistry.shared.contains(sourceReminderID: $0)
        },
        transferReservationBegin: @escaping (String) -> Bool = {
            ReminderTransferInFlightRegistry.shared.begin(sourceReminderID: $0)
        },
        transferReservationEnd: @escaping (String) -> Void = {
            ReminderTransferInFlightRegistry.shared.end(sourceReminderID: $0)
        },
        transferredTaskMetadataRemover: ((String) -> Void)? = nil,
        dailyPlanTaskRemover: @escaping (String) -> Void = {
            DailyPlanManager.shared.removeTaskID($0)
            let id = $0
            MainActor.assumeIsolated { FocusStore.shared.forgetTask(id) }
        },
        persistenceContext: NSManagedObjectContext? = nil,
        reminderSyncModeProvider: @escaping () -> ExternalSyncExecutionMode = {
            ReliabilityFeatureFlags.shared.reminderSyncMode
        },
        calendarSyncModeProvider: @escaping () -> ExternalSyncExecutionMode = {
            ReliabilityFeatureFlags.shared.calendarSyncMode
        },
        reconcilerProvider: @escaping @MainActor () -> ExternalSyncReconciler = {
            ExternalSyncReconciler.shared
        }
    ) {
        self.reminderService = reminderService
        self.listAppearanceService = listAppearanceService ?? (reminderService as? any ReminderListAppearanceServicing)
        self.recurringTasks = recurringTasks
        self.ideasStore = ideasStore
        self.listThemes = listThemes ?? .shared
        self.dueDateWriter = dueDateWriter ?? reminderService
        self.reminderDeleter = reminderDeleter ?? reminderService
        self.transferredQuickTodoLookup = transferredQuickTodoLookup
        self.transferredQuickTodoProvider = transferredQuickTodoProvider
        self.pendingTransferredQuickTodoProvider = pendingTransferredQuickTodoProvider
        self.transferredQuickTodoCleanupCompleter = transferredQuickTodoCleanupCompleter
        self.transferredQuickTodoCalendarSync = transferredQuickTodoCalendarSync
        self.transferredQuickTodoOperationEnsurer = transferredQuickTodoOperationEnsurer
        self.transferInFlightLookup = transferInFlightLookup
        self.transferReservationBegin = transferReservationBegin
        self.transferReservationEnd = transferReservationEnd
        self.transferredTaskMetadataRemover = transferredTaskMetadataRemover
        self.dailyPlanTaskRemover = dailyPlanTaskRemover
        self.injectedPersistenceContext = persistenceContext
        self.reminderSyncModeProvider = reminderSyncModeProvider
        self.calendarSyncModeProvider = calendarSyncModeProvider
        self.reconcilerProvider = reconcilerProvider
    }

    private var persistenceContext: NSManagedObjectContext {
        injectedPersistenceContext ?? CoreDataStack.shared.viewContext
    }

    /// Queues a reconciliation request and returns immediately. Requests made while a pass is
    /// suspended are represented by one dirty bit and force a trailing pass.
    func requestSync(reason: ReminderSyncReason = .unspecified) {
        syncRequested = true
        guard syncLoopTask == nil else { return }

        syncLoopTask = Task { @MainActor [weak self] in
            guard let self else {
                return .failed("Reminder synchronization was cancelled.")
            }
            return await self.runSyncLoop()
        }
    }

    /// Awaitable synchronization entry point used by startup coordination. A caller that joins an
    /// active pass waits for the shared loop, including any trailing pass its request schedules.
    func requestSyncAndWait(
        reason: ReminderSyncReason = .unspecified
    ) async -> ReminderSyncOutcome {
        requestSync(reason: reason)
        guard let syncLoopTask else {
            return .failed("Reminder synchronization could not be started.")
        }
        return await syncLoopTask.value
    }

    /// Compatibility entry point retained for existing awaited call sites.
    @discardableResult
    func sync() async -> ReminderSyncOutcome {
        await requestSyncAndWait(reason: .unspecified)
    }

    private func runSyncLoop() async -> ReminderSyncOutcome {
        isSyncing = true
        var outcome: ReminderSyncOutcome = .failed("Reminder synchronization did not run.")

        repeat {
            syncRequested = false
            outcome = (try? await syncGate.run { [self] in await performSyncPass() })
                ?? .failed("Reminder synchronization was cancelled.")
            lastSyncOutcome = outcome
        } while syncRequested

        isSyncing = false
        syncLoopTask = nil
        if initialSyncOutcome == nil {
            initialSyncOutcome = outcome
        }
        return outcome
    }

    private func performSyncPass() async -> ReminderSyncOutcome {
        // Shadow mode uses the same pull checkpoint for read-only validation. It never applies or
        // retries writes, but can acknowledge a matching durable operation after a relaunch.
        await reconcilerProvider().reconcileRemindersAndWait()
        purgeTransferredLocalState()

        let hasAccess: Bool
        do {
            hasAccess = try await reminderService.requestAccess()
        } catch {
            lastSyncError = error.localizedDescription
            print("Reminder access request failed: \(error)")
            return .failed(error.localizedDescription)
        }
        guard hasAccess else {
            lastSyncError = "Reminders access is not granted."
            print("Reminder access not granted")
            return .authorizationDenied
        }
        if let listAppearanceService {
            // List appearance is independent of task retrieval. A transient color read failure
            // must not break reminder sync or erase the last successful palette.
            do { try await listThemes.refresh(using: listAppearanceService) }
            catch { print("Reminder list appearance refresh failed: \(error)") }
        }
        
        var syncErrors = await recoverPendingTransferredReminders()
        if let recurringTasks, let writer = reminderService as? any RecurringReminderWriting {
            syncErrors.append(contentsOf: await recurringTasks.reconcile(using: writer) { reminder, classification in
                try prepareRecurringTaskMetadata(for: reminder.id, classification: classification)
            })
        }
        do {
            let reminders = try await reminderService.fetchIncompleteReminders()
            let unpreparedRecurringIDs = recurringTasks?.unpreparedReminderIDs ?? []
            let ideaListID = await refreshIdeaList(&syncErrors)
            let ideaListIsMissing = ideasStore?.isListMissing == true
            recoverIdeaMove(in: reminders, &syncErrors)
            // While the list is missing, the ideas already known stay out of the task lists.
            let hidden = ideaListID.map { IdeaRules.ideaIDs(in: reminders, listID: $0) }
                ?? (ideaListIsMissing ? Set(ideas.map(\.id)) : [], [])
            
            var tasks: [TaskItem] = []
            var newTasks: [TaskItem] = []
            for fetchedReminder in reminders where !hidden.0.contains(fetchedReminder.id) && !hidden.1.contains(fetchedReminder.id) {
                let reminder = overlayPendingState(on: fetchedReminder)
                let reminderID = reminder.id
                if reminder.isCompleted {
                    knownReminderIDs.insert(reminderID)
                    continue
                }
                guard !unpreparedRecurringIDs.contains(reminderID) else { continue }
                let recovery = await recoverTransferredReminderIfNeeded(
                    sourceReminderID: reminderID
                )
                if recovery.shouldSuppressTask {
                    if let message = recovery.errorMessage {
                        syncErrors.append(message)
                    }
                    continue
                }

                let task = mapToTaskItem(reminder)
                tasks.append(task)
                
                // Until the Ideas list is found, a new reminder could be an idea, so don't send it to review.
                if ideaListIsMissing, !knownReminderIDs.contains(task.id), !hasTaskMetadata(for: task.id) {
                    continue
                }
                if !knownReminderIDs.contains(task.id), !hasTaskMetadata(for: task.id) {
                    knownReminderIDs.insert(task.id)
                    newTasks.append(task)
                } else {
                    knownReminderIDs.insert(task.id)
                }
            }
            
            // A move can begin while EventKit is producing this sync snapshot. Recheck
            // immediately before publication so an in-flight or newly staged transfer
            // cannot be reintroduced into the main task list or classification queue.
            tasks.removeAll { task in
                transferInFlightLookup(task.reminderID) ||
                    transferredQuickTodoLookup(task.reminderID) != nil
            }
            let visibleTaskIDs = Set(tasks.map(\.id))
            newTasks.removeAll { !visibleTaskIDs.contains($0.id) }
            allTasks = tasks
            if !ideaListIsMissing {
                let latest = reminders.filter { hidden.0.contains($0.id) && !overlayPendingState(on: $0).isCompleted }
                    .map(Idea.init)
                if latest != ideas { ideas = latest }
                // A task moved into Ideas can be reviewed again if it's moved back out.
                knownReminderIDs.subtract(hidden.0.union(hidden.1))
            }
            phoneTaskReferences = reminders.reduce(into: [:]) { result, snapshot in
                if visibleTaskIDs.contains(snapshot.id) { result[snapshot.id] = snapshot.phoneReference }
            }
            if let hierarchyService = reminderService as? any ReminderHierarchyServicing {
                do {
                    let completed = try await hierarchyService.fetchCompletedHierarchyReminders()
                        .filter { !IdeaRules.isIdea($0, listID: ideaListID) }
                        .map { mapToTaskItem($0) }.filter(\.isCompleted)
                    let pending = completedHierarchyTasks.filter { task in
                        hasPendingCompletion(task.reminderID) && !completed.contains { $0.id == task.id }
                    }
                    completedHierarchyTasks = completed + pending
                } catch {
                    syncErrors.append("Completed steps could not be refreshed: \(error.localizedDescription)")
                }
            }
            MiniProgressController.shared.updateListAssociations(from: tasks)
            if try LongTermStore.refreshPlanTaskTypes(
                in: persistenceContext,
                tasks: tasks
            ) {
                try savePersistenceContext()
                if persistenceContext === CoreDataStack.shared.viewContext {
                    LongTermStore.shared.didCommitStagedChanges()
                }
            }

            syncErrors.append(contentsOf:
                await importRecentlyCompletedReminders()
            )
            
            for newTask in newTasks {
                // An attachment may be accepted while a completed-history pull is suspended.
                guard let latest = task(withID: newTask.id), latest.hierarchy?.parentID == nil else { continue }
                onNewReminderDetected?(latest)
            }
            
            let currentIDs = Set(reminders.map(\.id))
            let deletedIDs = knownReminderIDs.subtracting(currentIDs)
            for deletedID in deletedIDs {
                knownReminderIDs.remove(deletedID)
            }
            
            lastSyncTime = Date()
            if let reconciliationError = reconcilerProvider().lastError,
               !reconciliationError.isEmpty {
                syncErrors.append(reconciliationError)
            }
            lastSyncError = syncErrors.isEmpty
                ? nil
                : syncErrors.joined(separator: "\n")
            onSnapshotUpdated?()
            return .succeeded
        } catch {
            syncErrors.append(error.localizedDescription)
            lastSyncError = syncErrors.joined(separator: "\n")
            print("Sync failed: \(error)")
            return .failed(error.localizedDescription)
        }
    }
    
    func syncNow() {
        // Manual Sync is the explicit permission-recovery checkpoint for both EventKit domains,
        // including read-only shadow validation.
        reconcilerProvider().requestReconcile(forceBlockedRetry: true)
        // Shadow mode ordinarily verifies without retrying writes. An explicit user Sync also
        // retries this feature's durable linkage writes through the existing serial write gate.
        if reminderSyncModeProvider() == .shadow,
           let records = try? syncOperationStore.fetchAll() {
            for operation in records {
                guard case .reminderState(let payload) = operation.payload, payload.hierarchy != nil else { continue }
                let task = allTasks.first { $0.reminderID == payload.reminderID }
                    ?? completedHierarchyTasks.first { $0.reminderID == payload.reminderID }
                    ?? TaskItem(id: payload.reminderID, reminderID: payload.reminderID)
                enqueueShadowWrite(operation: operation, task: task)
            }
        }
        requestSync(reason: .manual)
    }
    
    func startAutoSync() {
        guard !isAutoSyncRunning else { return }
        isAutoSyncRunning = true
        reminderService.startObserving { [weak self] in
            Task { @MainActor in
                self?.scheduleSyncAfterReminderChange()
            }
        }
        
        autoSyncTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.requestSync(reason: .periodic)
            }
        }
    }
    
    func stopAutoSync() {
        guard isAutoSyncRunning else { return }
        isAutoSyncRunning = false
        reminderService.stopObserving()
        reminderChangeDebouncer.cancel()
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
    }

    private func scheduleSyncAfterReminderChange() {
        reminderChangeDebouncer.schedule { [weak self] in
            guard let self else { return }
            self.reconcilerProvider().requestReminderReconcile(
                forceBlockedRetry: true
            )
            self.requestSync(reason: .eventStoreChanged)
        }
    }
    
    func mapToTaskItem(_ reminder: ReminderSnapshot) -> TaskItem {
        let reminder = overlayPendingState(on: reminder)
        let context = persistenceContext
        let fetchRequest: NSFetchRequest<NSManagedObject> = NSFetchRequest(entityName: "ReminderMetadata")
        fetchRequest.predicate = NSPredicate(format: "reminderID == %@", reminder.id)
        fetchRequest.fetchLimit = 1
        
        let metadata = try? context.fetch(fetchRequest).first
        
        var priority: TaskPriority
        if let priorityStr = metadata?.value(forKey: "customPriority") as? String {
            priority = TaskPriority(rawValue: priorityStr) ?? .medium
        } else {
            priority = .medium
        }
        
        let category: TaskCategory
        if let categoryStr = metadata?.value(forKey: "category") as? String {
            category = TaskCategory(rawValue: categoryStr) ?? .mustDo
        } else {
            category = .mustDo
        }
        let assessment = (metadata?.value(forKey: "priorityAssessmentData") as? Data)
            .flatMap { try? JSONDecoder().decode(PriorityAssessment.self, from: $0) }
        if assessment == nil && category == .mustDo && priority == .low {
            priority = .medium
            updateTaskMetadata(
                for: reminder.id,
                priority: priority,
                category: category,
                durationMinutes: nil,
                difficulty: nil,
                progress: nil,
                status: nil
            )
        }
        
        let duration = metadata?.value(forKey: "durationMinutes") as? Int ?? 30
        let difficulty = metadata?.value(forKey: "difficulty") as? Int ?? 5
        let progress = metadata?.value(forKey: "progress") as? Double ?? 0.0
        let progressSegments: [ProgressSegment]
        if let data = metadata?.value(forKey: "progressSegmentsData") as? Data,
           let decoded = try? JSONDecoder().decode([ProgressSegment].self, from: data) {
            progressSegments = decoded
        } else {
            progressSegments = []
        }
        let statusStr = metadata?.value(forKey: "status") as? String ?? "pending"
        let status = TaskStatus(rawValue: statusStr) ?? .pending
        
        return TaskItem(
            id: reminder.id,
            title: reminder.title,
            reminderID: reminder.id,
            dueDate: reminder.dueDate,
            dueDateHasTime: reminder.dueDateHasTime,
            reminderMinutesPrior: reminder.reminderMinutesPrior,
            isCompleted: reminder.isCompleted,
            priority: priority,
            category: category,
            priorityAssessment: assessment,
            durationMinutes: duration,
            difficulty: difficulty,
            progress: progress,
            status: status,
            createdAt: metadata?.value(forKey: "createdAt") as? Date ?? Date(),
            lastModifiedAt: metadata?.value(forKey: "lastModifiedAt") as? Date ?? Date(),
            reminderListIdentifier: reminder.listIdentifier,
            reminderListName: reminder.listName,
            timeSegments: progressSegments,
            hierarchy: reminder.hierarchy
        )
    }
    
    @discardableResult
    func updateTaskMetadata(for reminderID: String,
                            priority: TaskPriority?,
                            category: TaskCategory?,
                            durationMinutes: Int?,
                            difficulty: Int?,
                            progress: Double?,
                            status: TaskStatus?,
                            progressSegments: [ProgressSegment]? = nil) -> Bool {
        do {
            try stageTaskMetadata(
                for: reminderID,
                priority: priority,
                category: category,
                durationMinutes: durationMinutes,
                difficulty: difficulty,
                progress: progress,
                status: status,
                progressSegments: progressSegments
            )
            try savePersistenceContext()
            return true
        } catch {
            persistenceContext.rollback()
            lastSyncError = "Task metadata could not be saved: \(error.localizedDescription)"
            return false
        }
    }

    private func stageTaskMetadata(
        for reminderID: String,
        priority: TaskPriority?,
        category: TaskCategory?,
        durationMinutes: Int?,
        difficulty: Int?,
        progress: Double?,
        status: TaskStatus?,
        progressSegments: [ProgressSegment]? = nil,
        priorityAssessment: PriorityAssessment? = nil,
        writesPriorityAssessment: Bool = false
    ) throws {
        let context = persistenceContext
        let fetchRequest: NSFetchRequest<NSManagedObject> = NSFetchRequest(entityName: "ReminderMetadata")
        fetchRequest.predicate = NSPredicate(format: "reminderID == %@", reminderID)
        fetchRequest.fetchLimit = 1
        
        let metadata: NSManagedObject
        if let existing = try context.fetch(fetchRequest).first {
            metadata = existing
        } else {
            guard let entity = NSEntityDescription.entity(
                forEntityName: "ReminderMetadata",
                in: context
            ) else {
                throw ReminderSyncPersistenceError.missingReminderMetadataEntity
            }
            metadata = NSManagedObject(entity: entity, insertInto: context)
            metadata.setValue(reminderID, forKey: "reminderID")
            metadata.setValue(Date(), forKey: "createdAt")
        }
        
        let normalizedPriority: TaskPriority?
        let hasAssessment = priorityAssessment != nil ||
            (!writesPriorityAssessment && metadata.value(forKey: "priorityAssessmentData") != nil)
        if !hasAssessment && category == .mustDo && priority == .low {
            normalizedPriority = .medium
        } else {
            normalizedPriority = priority
        }
        
        if let priority = normalizedPriority { metadata.setValue(priority.rawValue, forKey: "customPriority") }
        if let category = category { metadata.setValue(category.rawValue, forKey: "category") }
        if let duration = durationMinutes { metadata.setValue(duration, forKey: "durationMinutes") }
        if let difficulty = difficulty { metadata.setValue(min(max(difficulty, 1), 10), forKey: "difficulty") }
        if let progress = progress { metadata.setValue(progress, forKey: "progress") }
        if let progressSegments {
            let data = try JSONEncoder().encode(progressSegments)
            metadata.setValue(data, forKey: "progressSegmentsData")
        }
        if writesPriorityAssessment {
            let data = try priorityAssessment.map { try JSONEncoder().encode($0) }
            metadata.setValue(data, forKey: "priorityAssessmentData")
        }
        if let status = status { metadata.setValue(status.rawValue, forKey: "status") }
        metadata.setValue(Date(), forKey: "lastModifiedAt")
        
    }
    
    @discardableResult
    func completeTask(
        _ task: TaskItem,
        completionCorrelationID: UUID? = nil
    ) -> Bool {
        guard self.task(withID: task.id)?.steps.contains(where: { !$0.isCompleted }) != true else {
            lastSyncError = TaskHierarchyError.unfinishedSteps.localizedDescription
            return false
        }
        return acceptTaskMutation(
            task,
            status: .completed,
            isCompleted: true,
            completionCorrelationID: completionCorrelationID
        )
    }
    
    @discardableResult
    func updateTask(_ task: TaskItem, status: TaskStatus = .inProgress) -> Bool {
        acceptTaskMutation(
            task,
            status: status,
            isCompleted: false,
            completionCorrelationID: nil,
            longTermDraft: nil
        )
    }

    /// Accepts several edits, such as a step and its parent, in one save. Either all are kept or none.
    func updateTasksTogether(_ tasks: [TaskItem]) -> Bool {
        guard !tasks.isEmpty else { return true }
        let accepted: [(task: TaskItem, operation: SyncOperationRecord)]
        do {
            accepted = try tasks.map { try stageTaskMutation($0, status: $0.status, isCompleted: false) }
            try savePersistenceContext()
        } catch {
            persistenceContext.rollback()
            lastSyncError = "Task changes could not be saved locally: \(error.localizedDescription)"
            return false
        }
        accepted.forEach { publishPreparedTask($0.task) }
        accepted.forEach { sendTaskMutation($0.operation, task: $0.task) }
        return true
    }

    /// Classification-only durable draft boundary. Reminder metadata, Long-Term Plan, and the
    /// Reminder outbox intent are committed by the same Core Data save before the form closes.
    @discardableResult
    func updateTask(
        _ task: TaskItem,
        status: TaskStatus = .inProgress,
        longTermDraft: LongTermPlanDraft?
    ) -> Bool {
        acceptTaskMutation(
            task,
            status: status,
            isCompleted: false,
            completionCorrelationID: nil,
            longTermDraft: longTermDraft,
            updatesLongTermClassification: true
        )
    }

    private func acceptTaskMutation(
        _ task: TaskItem,
        status: TaskStatus,
        isCompleted: Bool,
        completionCorrelationID: UUID?,
        longTermDraft: LongTermPlanDraft? = nil,
        updatesLongTermClassification: Bool = false
    ) -> Bool {
        let updatedTask: TaskItem
        let operation: SyncOperationRecord
        do {
            (updatedTask, operation) = try stageTaskMutation(
                task,
                status: status,
                isCompleted: isCompleted,
                completionCorrelationID: completionCorrelationID
            )
            if updatesLongTermClassification {
                _ = try LongTermStore.stagePlan(
                    in: persistenceContext,
                    reminderID: updatedTask.reminderID,
                    title: updatedTask.title,
                    taskTypeListIdentifier: updatedTask.reminderListIdentifier,
                    taskTypeListName: updatedTask.reminderListName,
                    draft: longTermDraft
                )
            }
            try savePersistenceContext()
        } catch {
            persistenceContext.rollback()
            lastSyncError = "Task changes could not be saved locally: \(error.localizedDescription)"
            return false
        }

        publishPreparedTask(updatedTask)
        if updatesLongTermClassification,
           persistenceContext === CoreDataStack.shared.viewContext {
            LongTermStore.shared.didCommitStagedChanges()
        }
        sendTaskMutation(operation, task: updatedTask)
        return true
    }

    private func stageTaskMutation(
        _ task: TaskItem,
        status: TaskStatus,
        isCompleted: Bool,
        completionCorrelationID: UUID? = nil
    ) throws -> (task: TaskItem, operation: SyncOperationRecord) {
        var current = task
        // A stale editor or running focus session must never undo a later reparent/reorder.
        if let latest = allTasks.first(where: { $0.id == task.id }) { current.hierarchy = latest.hierarchy }
        current.steps = self.task(withID: task.id)?.steps ?? []
        let updatedTask = preparedTask(current, status: status, isCompleted: isCompleted)
        try stageTaskMetadata(
            for: updatedTask.reminderID,
            priority: updatedTask.priority,
            category: updatedTask.category,
            durationMinutes: updatedTask.steps.isEmpty ? updatedTask.durationMinutes : nil,
            difficulty: updatedTask.difficulty,
            progress: updatedTask.progress,
            status: updatedTask.status,
            progressSegments: updatedTask.timeSegments,
            priorityAssessment: updatedTask.priorityAssessment,
            writesPriorityAssessment: true
        )
        let operation = try enqueueReminderState(
            for: updatedTask,
            isCompleted: isCompleted,
            completionCorrelationID: completionCorrelationID
        )
        return (updatedTask, operation)
    }

    private func sendTaskMutation(_ operation: SyncOperationRecord, task: TaskItem) {
        let reconciler = reconcilerProvider()
        reconciler.reminderOperationRecorded()
        switch reminderSyncModeProvider() {
        case .legacy, .active:
            reconciler.requestReminderReconcile()
        case .shadow:
            enqueueShadowWrite(operation: operation, task: task)
        }
    }

    private func enqueueReminderState(
        for task: TaskItem,
        isCompleted: Bool,
        completionCorrelationID: UUID?
    ) throws -> SyncOperationRecord {
        let key = SyncOperationKey.reminderState(task.reminderID)
        let previous: ReminderStateSyncPayload?
        if let record = try syncOperationStore.fetch(coalescingKey: key),
           case .reminderState(let payload) = record.payload {
            previous = payload
        } else {
            previous = nil
        }
        var completion: ReminderCompletionIntent = isCompleted
            ? .set(isCompleted: true, completionDate: nil)
            : .unchanged
        var correlationID = completionCorrelationID
        let existingTask = allTasks.first { $0.reminderID == task.reminderID }
        let changesDeadline = existingTask == nil || existingTask?.dueDate != task.dueDate ||
            existingTask?.dueDateHasTime != task.dueDateHasTime
        let changesAlarm = changesDeadline || existingTask?.reminderMinutesPrior != task.reminderMinutesPrior
        let alarm = changesAlarm
            ? task.reminderMinutesPrior.map(ReminderAlarmIntent.set(minutesPrior:)) ?? .clear
            : previous?.alarm

        // A later metadata/progress edit must not erase a completion that is still pending.
        if !isCompleted, let previous, case .set = previous.completion {
            completion = previous.completion
            correlationID = previous.completionCorrelationID
        }

        let dueDateIntent: ReminderDueDateIntent = changesDeadline
            ? task.dueDate.map(ReminderDueDateIntent.set) ?? .clear
            : previous?.dueDate ?? .unchanged
        let payload = ReminderStateSyncPayload(
            reminderID: task.reminderID,
            dueDate: dueDateIntent,
            dueDateHasTime: changesDeadline ? task.dueDate != nil && task.dueDateHasTime : previous?.dueDateHasTime,
            alarm: alarm,
            completion: completion,
            completionCorrelationID: correlationID,
            hierarchy: task.hierarchy
        )
        return try syncOperationStore.enqueue(
            coalescingKey: key,
            targetID: task.reminderID,
            payload: .reminderState(payload)
        )
    }

    private func enqueueShadowWrite(
        operation: SyncOperationRecord,
        task: TaskItem
    ) {
        let previous = shadowWriteTail
        let write = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            // Coalescing may replace this generation while it is waiting behind another direct
            // shadow write. Never execute that stale intent.
            guard isCurrentShadowOperation(operation), case .reminderState(let payload) = operation.payload else { return }
            do {
                if payload.hierarchy != nil || (payload.dueDate == .unchanged && payload.alarm != nil) {
                    guard let writer = reminderService as? any ReminderStateApplying else { throw TaskHierarchyError.unavailable }
                    _ = try await writer.applyReminderState(payload)
                } else {
                    if payload.dueDate != .unchanged { try await persistDueDate(for: task) }
                    if case .set(isCompleted: true, _) = payload.completion {
                        try await reminderService.completeReminder(withID: task.reminderID)
                    }
                }
                await reconcilerProvider().verifyLegacyReminderOperation(operation)
            } catch {
                reconcilerProvider().recordLegacyFailure(operation, error: error)
                lastSyncError = "Task changes are saved locally and waiting to sync: \(error.localizedDescription)"
            }
            _ = await requestSyncAndWait(reason: .taskMutation)
        }
        shadowWriteTail = write
    }

    private func isCurrentShadowOperation(_ operation: SyncOperationRecord) -> Bool {
        do {
            guard let current = try syncOperationStore.fetch(id: operation.id) else {
                return false
            }
            return current.generation == operation.generation
        } catch {
            lastSyncError = "Task changes are saved locally but could not be checked for sync: \(error.localizedDescription)"
            return false
        }
    }

    func persistDueDate(for task: TaskItem) async throws {
        try await dueDateWriter.updateReminderSchedule(
            withID: task.reminderID,
            dueDate: task.dueDate,
            hasTime: task.dueDateHasTime,
            minutesPrior: task.reminderMinutesPrior
        )
    }

    @discardableResult
    func applyTaskToInMemoryStore(
        _ task: TaskItem,
        status: TaskStatus,
        isCompleted: Bool
    ) -> TaskItem {
        let updatedTask = preparedTask(task, status: status, isCompleted: isCompleted)
        publishPreparedTask(updatedTask)
        return updatedTask
    }

    private func preparedTask(
        _ task: TaskItem,
        status: TaskStatus,
        isCompleted: Bool
    ) -> TaskItem {
        var updatedTask = TaskRanker.shared.normalizedTask(task)
        updatedTask.progress = isCompleted ? 1.0 : min(max(task.progress, 0), 1)
        updatedTask.status = status
        updatedTask.isCompleted = isCompleted
        updatedTask.lastModifiedAt = Date()
        return updatedTask
    }

    private func publishPreparedTask(_ updatedTask: TaskItem) {
        // Keep the store flat; grouped steps are rebuilt from current relationships.
        var updatedTask = updatedTask
        updatedTask.steps = []
        updateRecentCompletion(for: updatedTask)
        var updatedTasks = allTasks.filter { $0.id != updatedTask.id }
        if !updatedTask.isCompleted {
            updatedTasks.append(updatedTask)
        }
        allTasks = updatedTasks
        completedHierarchyTasks.removeAll { $0.id == updatedTask.id }
        if updatedTask.isCompleted && updatedTask.hierarchy != nil { completedHierarchyTasks.append(updatedTask) }
    }

    /// Call before updating `allTasks`. Reordering also publishes finished steps, so only a task
    /// that was unfinished gets a new completion date.
    private func updateRecentCompletion(for task: TaskItem) {
        guard task.isCompleted else {
            if recentlyCompletedTasks.contains(where: { $0.id == task.id }) {
                recentlyCompletedTasks.removeAll { $0.id == task.id }
            }
            return
        }
        guard allTasks.contains(where: { $0.id == task.id }) else { return }
        var completed = task
        completed.completedAt = task.lastModifiedAt
        recentlyCompletedTasks = recentlyCompletedTasks.filter { $0.id != task.id } + [completed]
    }

    private func hasPendingCompletion(_ reminderID: String) -> Bool {
        guard let record = try? syncOperationStore.fetch(coalescingKey: SyncOperationKey.reminderState(reminderID)),
              case .reminderState(let payload) = record.payload,
              case .set(isCompleted: true, _) = payload.completion else { return false }
        return true
    }

    private func overlayPendingState(on snapshot: ReminderSnapshot) -> ReminderSnapshot {
        guard let record = try? syncOperationStore.fetch(
            coalescingKey: SyncOperationKey.reminderState(snapshot.id)
        ),
        case .reminderState(let payload) = record.payload else {
            return snapshot
        }

        let dueDate: Date?
        switch payload.dueDate {
        case .unchanged: dueDate = snapshot.dueDate
        case .clear: dueDate = nil
        case .set(let date): dueDate = date
        }
        let completed: Bool
        switch payload.completion {
        case .unchanged: completed = snapshot.isCompleted
        case .set(let isCompleted, _): completed = isCompleted
        }
        return ReminderSnapshot(
            id: snapshot.id,
            title: snapshot.title,
            dueDate: dueDate,
            dueDateHasTime: payload.dueDate == .unchanged
                ? snapshot.dueDateHasTime
                : dueDate != nil && payload.dueDateHasTime == true,
            reminderMinutesPrior: overlayMinutesPrior(
                payload.alarm,
                snapshot: snapshot,
                dueDate: dueDate,
                hasTime: payload.dueDate == .unchanged
                    ? snapshot.dueDateHasTime
                    : dueDate != nil && payload.dueDateHasTime == true
            ),
            isCompleted: completed,
            completionDate: snapshot.completionDate,
            listIdentifier: snapshot.listIdentifier,
            listName: snapshot.listName,
            hierarchy: payload.hierarchy ?? snapshot.hierarchy
        )
    }

    private func overlayMinutesPrior(
        _ intent: ReminderAlarmIntent?,
        snapshot: ReminderSnapshot,
        dueDate: Date?,
        hasTime: Bool
    ) -> Int? {
        guard dueDate != nil, hasTime else { return nil }
        switch intent {
        case nil:
            return snapshot.reminderMinutesPrior
        case .clear:
            return nil
        case .set(let minutesPrior):
            return TaskItem.normalizedMinutesPrior(
                minutesPrior,
                hasDueDateAndTime: true
            )
        }
    }

    private func savePersistenceContext() throws {
        guard persistenceContext.hasChanges else { return }
        if injectedPersistenceContext != nil {
            try persistenceContext.save()
        } else {
            try CoreDataStack.shared.saveContextThrowing()
        }
    }
    
    func deleteTaskMetadata(for reminderID: String) {
        let context = persistenceContext
        let fetchRequest: NSFetchRequest<NSManagedObject> = NSFetchRequest(entityName: "ReminderMetadata")
        fetchRequest.predicate = NSPredicate(format: "reminderID == %@", reminderID)
        
        if let results = try? context.fetch(fetchRequest) {
            for obj in results {
                context.delete(obj)
            }
            do {
                try savePersistenceContext()
            } catch {
                context.rollback()
                lastSyncError = "Task metadata cleanup failed: \(error.localizedDescription)"
            }
        }
    }

    func removeTransferredTask(_ task: TaskItem) {
        allTasks.removeAll { $0.id == task.id }
        MiniProgressController.shared.clearListAssociation(id: task.id)
        removeTransferredTaskMetadata(for: task.reminderID)
        dailyPlanTaskRemover(task.id)
    }

    func purgeTransferredLocalState() {
        let sourceReminderIDs = Set(
            transferredQuickTodoProvider().compactMap(\.sourceReminderID)
        )
        guard !sourceReminderIDs.isEmpty else { return }
        allTasks.removeAll { sourceReminderIDs.contains($0.reminderID) }
        for sourceReminderID in sourceReminderIDs {
            MiniProgressController.shared.clearListAssociation(id: sourceReminderID)
            removeTransferredTaskMetadata(for: sourceReminderID)
            dailyPlanTaskRemover(sourceReminderID)
        }
    }

    private func removeTransferredTaskMetadata(for reminderID: String) {
        if let transferredTaskMetadataRemover {
            transferredTaskMetadataRemover(reminderID)
        } else {
            deleteTaskMetadata(for: reminderID)
        }
    }

    /// A linked Small To-Do is authoritative once its Core Data save succeeds. If EventKit still
    /// returns the source reminder (for example after a crash or an EventKit propagation delay),
    /// suppress it from the main task pipeline and keep retrying the idempotent source deletion.
    @discardableResult
    func recoverTransferredReminderIfNeeded(
        sourceReminderID: String,
        now: Date = Date()
    ) async -> TransferredReminderRecoveryOutcome {
        guard let item = transferredQuickTodoLookup(sourceReminderID) else {
            return .notTransferred
        }

        knownReminderIDs.insert(sourceReminderID)
        guard !transferInFlightLookup(sourceReminderID) else {
            return .inProgress
        }
        guard transferReservationBegin(sourceReminderID) else {
            return .inProgress
        }
        defer { transferReservationEnd(sourceReminderID) }

        if reminderSyncModeProvider() != .shadow {
            do {
                try transferredQuickTodoOperationEnsurer(item, now)
            } catch {
                let message = "Small To-Do “\(item.title)” is saved, but its durable Reminder cleanup could not be recorded yet. TaskReminder will retry automatically: \(error.localizedDescription)"
                lastSyncError = message
                return .deferred(message)
            }

            await reconcilerProvider().reconcileRemindersAndWait()
            if let current = transferredQuickTodoLookup(sourceReminderID) {
                guard !current.needsSourceReminderCleanup else {
                    let detail = reconcilerProvider().lastError ??
                        "Apple Reminders has not acknowledged the cleanup operation yet."
                    let message = "Small To-Do “\(item.title)” is saved, but its original Apple Reminder could not be removed yet. TaskReminder will retry automatically: \(detail)"
                    lastSyncError = message
                    return .deferred(message)
                }
                transferredQuickTodoCalendarSync(current, now)
            }
            return .recovered
        }

        do {
            try await reminderDeleter.deleteReminder(withID: sourceReminderID)
        } catch {
            let message = "Small To-Do “\(item.title)” is saved, but its original Apple Reminder could not be removed yet. TaskReminder will retry automatically: \(error.localizedDescription)"
            lastSyncError = message
            return .deferred(message)
        }

        do {
            try transferredQuickTodoCleanupCompleter(item)
        } catch {
            let message = "Small To-Do “\(item.title)” is saved and its Apple Reminder was removed, but cleanup state could not be saved yet. TaskReminder will retry automatically: \(error.localizedDescription)"
            lastSyncError = message
            return .deferred(message)
        }

        transferredQuickTodoCalendarSync(item, now)
        return .recovered
    }

    func recoverPendingTransferredReminders(now: Date = Date()) async -> [String] {
        var errors: [String] = []
        for item in pendingTransferredQuickTodoProvider() {
            guard let sourceReminderID = item.sourceReminderID else { continue }
            let outcome = await recoverTransferredReminderIfNeeded(
                sourceReminderID: sourceReminderID,
                now: now
            )
            if let message = outcome.errorMessage {
                errors.append(message)
            }
        }
        return errors
    }

    func completedReminderImportDecision(
        sourceReminderID: String,
        now: Date = Date()
    ) async -> CompletedReminderImportDecision {
        let recovery = await recoverTransferredReminderIfNeeded(
            sourceReminderID: sourceReminderID,
            now: now
        )
        return CompletedReminderImportDecision(
            shouldImportAnalytics: !recovery.shouldSuppressTask,
            recoveryErrorMessage: recovery.errorMessage
        )
    }
    
    private func deleteMetadata(for reminderID: String) {
        deleteTaskMetadata(for: reminderID)
    }
    
    private func hasTaskMetadata(for reminderID: String) -> Bool {
        (try? taskMetadataExists(for: reminderID)) ?? false
    }

    private func taskMetadataExists(for reminderID: String) throws -> Bool {
        let context = persistenceContext
        let fetchRequest: NSFetchRequest<NSManagedObject> = NSFetchRequest(entityName: "ReminderMetadata")
        fetchRequest.predicate = NSPredicate(format: "reminderID == %@", reminderID)
        fetchRequest.fetchLimit = 1
        return try context.count(for: fetchRequest) > 0
    }

    private func prepareRecurringTaskMetadata(for reminderID: String, classification: RecurringTaskClassification) throws {
        guard try !taskMetadataExists(for: reminderID) else { return }
        do {
            try stageTaskMetadata(for: reminderID, priority: classification.priority, category: classification.category,
                                  durationMinutes: classification.durationMinutes, difficulty: nil,
                                  progress: nil, status: nil)
            try savePersistenceContext()
        } catch {
            persistenceContext.rollback()
            throw error
        }
    }

    private func importRecentlyCompletedReminders() async -> [String] {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
        let start = calendar.date(byAdding: .day, value: -8, to: end) ?? Date().addingTimeInterval(-8 * 86400)
        let reminders: [ReminderSnapshot]
        do {
            // Checking off an idea isn't finishing a task.
            let ideaListID = ideasStore?.list?.id
            reminders = try await reminderService.fetchCompletedReminders(starting: start, ending: end)
                .filter { !IdeaRules.isIdea($0, listID: ideaListID) }
        } catch {
            return ["Recently completed tasks could not be refreshed: \(error.localizedDescription)"]
        }

        // Keep changes that haven't reached Apple Reminders: hide reopened tasks and keep completed ones.
        let fetched = reminders.filter { overlayPendingState(on: $0).isCompleted }.map {
            var task = TaskItem(
                id: $0.id, title: $0.title, reminderID: $0.id,
                // Kept so the sidebar Calendar can show a finished deadline on its day.
                dueDate: $0.dueDate, dueDateHasTime: $0.dueDateHasTime, isCompleted: true,
                reminderListIdentifier: $0.listIdentifier, reminderListName: $0.listName,
                hierarchy: $0.hierarchy
            )
            task.completedAt = $0.completionDate
            return task
        }
        let fetchedIDs = Set(fetched.map(\.id))
        recentlyCompletedTasks = fetched + recentlyCompletedTasks.filter {
            !fetchedIDs.contains($0.id) && hasPendingCompletion($0.reminderID)
        }

        var transferRecoveryErrors: [String] = []
        for reminder in reminders {
            let reminderID = reminder.id
            let importDecision = await completedReminderImportDecision(
                sourceReminderID: reminderID
            )
            guard importDecision.shouldImportAnalytics else {
                if let message = importDecision.recoveryErrorMessage {
                    transferRecoveryErrors.append(message)
                }
                continue
            }

            let classificationKnown = hasTaskMetadata(for: reminder.id)
            let task = mapToTaskItem(reminder)
            let completionDate = reminder.completionDate ?? Date()
            BehaviorAnalyticsStore.shared.recordTaskCompletion(
                task: task,
                previousProgress: task.progress,
                at: completionDate,
                source: .appleReminders,
                classificationKnown: classificationKnown,
                dedupeKey: BehaviorAnalyticsStore.externalCompletionDedupeKey(
                    itemID: task.id,
                    completionDate: completionDate
                )
            )
            if injectedPersistenceContext == nil {
                _ = LongTermStore.shared.markPlanCompleted(
                    reminderID: task.reminderID,
                    now: completionDate
                )
                _ = AchievementStore.shared.evaluate(
                    now: completionDate,
                    completingTaskID: task.id
                )
            }
        }
        return transferRecoveryErrors
    }
}

struct CompletedReminderImportDecision: Equatable {
    let shouldImportAnalytics: Bool
    let recoveryErrorMessage: String?
}

extension ReminderSyncEngine {
    /// Attaching and reordering enqueue only the linkage field. Existing date/completion intents
    /// are preserved, and all siblings in a reorder commit in one local transaction.
    @discardableResult
    private func saveHierarchy(_ tasks: [TaskItem], reopening: Set<String> = []) -> Bool {
        var operations: [(TaskItem, SyncOperationRecord)] = []
        do {
            for task in tasks {
                let key = SyncOperationKey.reminderState(task.reminderID)
                let previous = try syncOperationStore.fetch(coalescingKey: key)
                var payload = ReminderStateSyncPayload(reminderID: task.reminderID)
                if let previous, case .reminderState(let pending) = previous.payload { payload = pending }
                payload.hierarchy = task.hierarchy
                if reopening.contains(task.id) {
                    payload.completion = .set(isCompleted: false, completionDate: nil)
                    try stageTaskMetadata(for: task.reminderID, priority: nil, category: nil,
                        durationMinutes: nil, difficulty: nil, progress: task.progress, status: .pending)
                }
                let operation = try syncOperationStore.enqueue(coalescingKey: key, targetID: task.reminderID, payload: .reminderState(payload))
                operations.append((task, operation))
            }
            try savePersistenceContext()
        } catch {
            persistenceContext.rollback()
            lastSyncError = "Step changes could not be saved: \(error.localizedDescription)"
            return false
        }
        for (task, _) in operations { publishPreparedTask(task) }
        reconcilerProvider().reminderOperationRecorded()
        if reminderSyncModeProvider() == .shadow {
            for (task, operation) in operations { enqueueShadowWrite(operation: operation, task: task) }
        } else { reconcilerProvider().requestReminderReconcile() }
        return true
    }

    @discardableResult
    func reopenStep(_ id: String) -> Bool {
        guard var step = completedHierarchyTasks.first(where: { $0.id == id }), step.hierarchy?.parentID != nil else { return false }
        step.isCompleted = false; step.status = .pending; step.progress = 0
        return saveHierarchy([step], reopening: [id])
    }

    @discardableResult
    func attachStep(_ childID: String, to parentID: String) -> Bool {
        guard childID != parentID,
              var parent = task(withID: parentID), parent.hierarchy?.parentID == nil,
              var child = allTasks.first(where: { $0.id == childID }), !child.isCompleted else {
            lastSyncError = TaskHierarchyError.invalidRelationship.localizedDescription; return false
        }
        guard task(withID: childID)?.steps.isEmpty != false,
              !LongTermStore.shared.plans.contains(where: { $0.reminderID == child.reminderID && $0.state != .completed }) else {
            lastSyncError = TaskHierarchyError.parentHasSteps.localizedDescription; return false
        }
        guard parent.hierarchy.map({ identity in allTasks.filter { $0.hierarchy?.id == identity.id }.count == 1 }) ?? true else {
            lastSyncError = TaskHierarchyError.invalidRelationship.localizedDescription; return false
        }
        if child.hierarchy?.parentID == parent.hierarchy?.id, parent.hierarchy != nil { return true }
        parent.steps = []
        parent.hierarchy = parent.hierarchy ?? TaskHierarchyMetadata()
        let siblings = task(withID: parentID)?.steps ?? []
        var linkage = child.hierarchy ?? TaskHierarchyMetadata()
        linkage.parentID = parent.hierarchy!.id
        linkage.parentTitle = parent.title
        linkage.order = (siblings.map { $0.hierarchy?.order ?? 0 }.max() ?? 0) + 1024
        child.hierarchy = linkage
        return saveHierarchy([parent, child])
    }

    @discardableResult
    func detachStep(_ id: String) -> Bool {
        guard var child = allTasks.first(where: { $0.id == id }), child.hierarchy?.parentID != nil else { return false }
        child.hierarchy?.parentID = nil
        child.hierarchy?.parentTitle = nil
        child.hierarchy?.order = 0
        return saveHierarchy([child])
    }

    @discardableResult
    func moveStep(_ id: String, before targetID: String) -> Bool {
        guard let parent = topLevelTasks.first(where: { $0.steps.contains { $0.id == id } }),
              let child = parent.steps.first(where: { $0.id == id }),
              let target = parent.steps.first(where: { $0.id == targetID }), child.id != target.id else { return false }
        var steps = parent.steps.filter { $0.id != id }
        guard let index = steps.firstIndex(where: { $0.id == target.id }) else { return false }
        steps.insert(child, at: index)
        return saveHierarchy(steps.enumerated().map { index, step in
            var task = step; task.hierarchy?.order = Double(index + 1) * 1024; return task
        })
    }

    @discardableResult
    func moveStep(_ id: String, by offset: Int) -> Bool {
        guard let parent = topLevelTasks.first(where: { $0.steps.contains { $0.id == id } }),
              let index = parent.steps.firstIndex(where: { $0.id == id }),
              parent.steps.indices.contains(index + offset) else { return false }
        var steps = parent.steps
        steps.swapAt(index, index + offset)
        return saveHierarchy(steps.enumerated().map { index, step in
            var task = step; task.hierarchy?.order = Double(index + 1) * 1024; return task
        })
    }

    /// EventKit saves new reminders to its local store, including while iCloud is offline.
    /// The caller retains identity on retry so an ambiguous result cannot create a duplicate.
    func addStep(title: String, to parentID: String, identity: UUID) async throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, var parent = task(withID: parentID), parent.hierarchy?.parentID == nil,
              let service = reminderService as? any ReminderHierarchyServicing else { throw TaskHierarchyError.unavailable }
        if allTasks.contains(where: { $0.hierarchy?.id == identity }) { return }
        if parent.hierarchy == nil {
            parent.hierarchy = TaskHierarchyMetadata()
            guard saveHierarchy([parent]) else { throw TaskHierarchyError.unavailable }
        }
        let linkage = TaskHierarchyMetadata(id: identity, parentID: parent.hierarchy!.id,
            order: (parent.steps.map { $0.hierarchy?.order ?? 0 }.max() ?? 0) + 1024, parentTitle: parent.title)
        let snapshot = try await service.createReminder(title: title, dueDate: nil,
            notes: nil, calendarIdentifier: parent.reminderListIdentifier, hierarchy: linkage)
        var child = TaskHierarchyRules.inheriting(task: mapToTaskItem(snapshot), from: parent)
        child.durationMinutes = 15
        child.steps = []
        // The Reminder service has durably saved the local relationship before returning,
        // even if the optional classification metadata below cannot be saved.
        publishPreparedTask(child)
        _ = updateTaskMetadata(for: child.reminderID, priority: child.priority, category: child.category,
            durationMinutes: child.durationMinutes, difficulty: child.difficulty, progress: nil, status: .pending)
        knownReminderIDs.insert(child.id)
        requestSync(reason: .taskMutation)
    }

    // MARK: New tasks

    /// Lists a new task can be added to: writable, and not the Ideas list.
    func newTaskLists() async throws -> (lists: [ReminderListSnapshot], defaultID: String?) {
        guard let service = reminderService as? any ReminderIdeasServicing else { throw NewTaskError.unavailable }
        let catalog = try await service.fetchListCatalog()
        let lists = NewTaskRules.choosableLists(catalog.lists, ideasListID: ideasStore?.list?.id)
        return (lists, NewTaskRules.defaultListID(in: lists, preferred: catalog.defaultListID))
    }

    /// Creates the reminder and saves its details before another sync can see it, so a rated task
    /// never opens the new-task review. The caller decides when an unrated task is reviewed.
    func addTask(_ draft: NewTaskDraft) async throws -> NewTaskResult {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw NewTaskError.emptyTitle }
        return try await syncGate.run { [self] in try await addTaskNow(draft, title: title) }
    }

    private func addTaskNow(_ draft: NewTaskDraft, title: String) async throws -> NewTaskResult {
        guard let service = reminderService as? any ReminderHierarchyServicing else { throw NewTaskError.unavailable }
        let snapshot = try await service.createReminder(title: title, dueDate: draft.dueDate, notes: nil,
                                                        calendarIdentifier: draft.listID, hierarchy: nil)
        knownReminderIDs.insert(snapshot.id)
        var task = mapToTaskItem(snapshot)
        task.title = title
        task.priorityAssessment = draft.assessment
        if let assessment = draft.assessment { task.priority = assessment.priority }
        task.durationMinutes = draft.durationMinutes
        task.difficulty = min(max(draft.difficulty, 1), 10)
        task = preparedTask(task, status: .pending, isCompleted: false)
        var detailsSaved = true
        do {
            try stageTaskMetadata(for: task.reminderID, priority: task.priority, category: task.category,
                                  durationMinutes: task.durationMinutes, difficulty: task.difficulty,
                                  progress: 0, status: .pending,
                                  priorityAssessment: task.priorityAssessment, writesPriorityAssessment: true)
            try savePersistenceContext()
        } catch {
            // The reminder exists, so never report a failure that would invite a duplicate.
            persistenceContext.rollback()
            detailsSaved = false
            lastSyncError = "The task was added, but its details couldn't be saved: \(error.localizedDescription)"
        }
        publishPreparedTask(task)
        return NewTaskResult(task: task, detailsSaved: detailsSaved)
    }

    /// Undo for `addTask`. Deletes the reminder only while it is still exactly as it was added.
    func removeAddedTask(_ added: TaskItem) async throws {
        try await syncGate.run { [self] in try await removeAddedTaskNow(added) }
        requestSync(reason: .taskMutation)
    }

    private func removeAddedTaskNow(_ added: TaskItem) async throws {
        if let current = allTasks.first(where: { $0.id == added.id }) {
            guard NewTaskRules.isUnchanged(current, since: added) else { throw NewTaskError.changedSinceAdded }
        }
        try await reminderDeleter.deleteReminder(withID: added.reminderID)
        allTasks.removeAll { $0.id == added.id }
        knownReminderIDs.remove(added.id)
        deleteTaskMetadata(for: added.reminderID)
        dailyPlanTaskRemover(added.id)
    }

    // MARK: Ideas

    struct IdeaChange: Equatable {
        let idea: Idea
        let taskID: String
        let periodID: String
        fileprivate let createdDetails: Bool
    }

    enum IdeaAddition: Equatable { case added, needsSetup }

    private func ideaServices() throws -> (IdeasStore, any ReminderIdeasServicing) {
        guard let ideasStore, let service = reminderService as? any ReminderIdeasServicing else { throw IdeaError.unavailable }
        return (ideasStore, service)
    }

    /// Creates the list the first time, unless one with the same name already exists.
    func addIdea(title: String) async throws -> IdeaAddition {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw IdeaError.unavailable }
        return try await syncGate.run { [self] in try await addIdeaNow(title) }
    }

    private func addIdeaNow(_ title: String) async throws -> IdeaAddition {
        let (store, service) = try ideaServices()
        store.receive(try await service.fetchListCatalog())
        guard !store.isListMissing else { return .needsSetup }
        if store.list == nil {
            guard store.existingLists.isEmpty, let name = store.newListTitle else { return .needsSetup }
            try store.use(try await service.createList(named: name))
        }
        guard let list = store.list else { throw IdeaError.listMissing }
        let reminder = try await service.createReminder(title: title, dueDate: nil, notes: nil,
                                                        calendarIdentifier: list.id, hierarchy: nil)
        ideas = ideas.filter { $0.id != reminder.id } + [Idea(reminder)]
        return .added
    }

    /// Uses a list the user chose, or creates one if `listID` is nil.
    func setUpIdeas(listID: String?) async throws {
        try await syncGate.run { [self] in try await setUpIdeasNow(listID) }
        requestSync(reason: .taskMutation)
    }

    private func setUpIdeasNow(_ listID: String?) async throws {
        let (store, service) = try ideaServices()
        store.receive(try await service.fetchListCatalog())
        if let listID {
            guard let list = store.existingLists.first(where: { $0.calendarIdentifier == listID }) else {
                throw ReminderStoreError.listNotFound
            }
            try store.use(list)
        } else {
            guard let name = store.newListTitle else { throw IdeaError.listMissing }
            try store.use(try await service.createList(named: name))
        }
    }

    /// Moves the idea to a normal list and adds it to a week, without review. If that fails, moves it back.
    func addIdeaToWeek(_ id: String, periodID: String, listID: String? = nil) async throws -> IdeaChange {
        let change = try await syncGate.run { [self] in try await addIdeaToWeekNow(id, periodID, listID) }
        requestSync(reason: .taskMutation)
        return change
    }

    private func addIdeaToWeekNow(_ id: String, _ periodID: String, _ listID: String?) async throws -> IdeaChange {
        let (store, service) = try ideaServices()
        let (idea, list) = try await currentIdea(id, store, service)
        let target = listID.map { id in store.targets.first { $0.calendarIdentifier == id } } ?? store.target
        guard let target else { throw IdeaError.needsList }
        // Never replace the record of a move that still needs to be finished.
        guard store.move == nil else { throw IdeaError.moveNotUndone(target.title) }
        store.begin(.init(reminderID: id, title: idea.title, createdAt: idea.createdAt,
                          targetListID: target.calendarIdentifier, periodID: periodID))
        let moved: ReminderSnapshot
        do { moved = try await service.moveReminder(withID: id, toList: target.calendarIdentifier) }
        catch { store.endMove(); throw error }
        let createdDetails: Bool
        do { createdDetails = try adoptIdea(moved, replacing: id, periodID: periodID) }
        catch {
            guard let restored = try? await service.moveReminder(withID: moved.id, toList: list.id) else {
                throw IdeaError.moveNotUndone(target.title)
            }
            store.endMove()
            ideas = ideas.filter { $0.id != id && $0.id != restored.id } + [Idea(restored)]
            throw IdeaError.detailsNotSaved
        }
        store.endMove()
        if let listID { store.rememberTarget(listID) }
        return IdeaChange(idea: idea, taskID: moved.id, periodID: periodID, createdDetails: createdDetails)
    }

    /// Moves it back to Ideas. If that fails, it stays a task in the same week.
    @discardableResult
    func undoIdea(_ change: IdeaChange) async throws -> Idea {
        let idea = try await syncGate.run { [self] in try await undoIdeaNow(change) }
        requestSync(reason: .taskMutation)
        return idea
    }

    private func undoIdeaNow(_ change: IdeaChange) async throws -> Idea {
        let (store, service) = try ideaServices()
        guard allTasks.contains(where: { $0.id == change.taskID }) else { throw IdeaError.unavailable }
        store.receive(try await service.fetchListCatalog())
        guard let list = store.list, !store.isListMissing else { throw IdeaError.listMissing }
        let restored = Idea(try await service.moveReminder(withID: change.taskID, toList: list.id))
        if change.createdDetails { deleteTaskMetadata(for: change.taskID) }
        store.forget(change.taskID)
        allTasks.removeAll { $0.id == change.taskID }
        knownReminderIDs.remove(change.taskID)
        ideas = ideas.filter { $0.id != restored.id } + [restored]
        return restored
    }

    func deleteIdea(_ id: String) async throws {
        try await syncGate.run { [self] in
            let (store, service) = try await ideaServices()
            _ = try await currentIdea(id, store, service)
            try await service.deleteReminder(withID: id)
            await removeDeletedIdea(id)
        }
        requestSync(reason: .taskMutation)
    }

    private func removeDeletedIdea(_ id: String) {
        ideas.removeAll { $0.id == id }
        deleteTaskMetadata(for: id)
    }

    /// Checks Reminders first, because the idea may have been moved or finished on another device.
    private func currentIdea(_ id: String, _ store: IdeasStore,
                             _ service: any ReminderIdeasServicing) async throws -> (Idea, IdeasStore.List) {
        store.receive(try await service.fetchListCatalog())
        guard let list = store.list, !store.isListMissing else { throw IdeaError.listMissing }
        guard let reminder = try await service.fetchReminder(withID: id), !reminder.isCompleted,
              IdeaRules.isIdea(reminder, listID: list.id) else {
            requestSync(reason: .taskMutation)
            throw IdeaError.unavailable
        }
        return (Idea(reminder), list)
    }

    /// Turns a moved idea into a task. Existing details are kept if it was a task before.
    private func adoptIdea(_ reminder: ReminderSnapshot, replacing id: String, periodID: String) throws -> Bool {
        let createsDetails = try !taskMetadataExists(for: reminder.id)
        if createsDetails {
            do {
                try stageTaskMetadata(for: reminder.id, priority: .medium, category: .mustDo, durationMinutes: 30,
                                      difficulty: nil, progress: nil, status: .pending)
                try savePersistenceContext()
            } catch {
                persistenceContext.rollback()
                throw error
            }
        }
        knownReminderIDs.insert(reminder.id)
        publishPreparedTask(mapToTaskItem(reminder))
        ideas.removeAll { $0.id == id || $0.id == reminder.id }
        ideasStore?.skipReview(reminder.id)
        ideasStore?.choose(reminder.id, periodID)
        return createsDetails
    }

    /// Returns the list's ID, or nil if there's no list or it can't be found.
    private func refreshIdeaList(_ errors: inout [String]) async -> String? {
        guard let store = ideasStore, store.list != nil,
              let service = reminderService as? any ReminderIdeasServicing else { return nil }
        do { store.receive(try await service.fetchListCatalog()) }
        catch { errors.append("Your Reminders lists could not be refreshed: \(error.localizedDescription)") }
        guard !store.isListMissing else {
            errors.append(IdeaError.listMissing.localizedDescription)
            return nil
        }
        return store.list?.id
    }

    /// Finishes adding an idea if the app quit or couldn't save after moving it.
    private func recoverIdeaMove(in reminders: [ReminderSnapshot], _ errors: inout [String]) {
        guard let store = ideasStore, let move = store.move else { return }
        // Moving can change the ID, so the title, list and creation date can identify it instead.
        let matches = reminders.filter {
            $0.listIdentifier == move.targetListID && $0.title == move.title &&
                abs(($0.creationDate ?? .distantPast).timeIntervalSince(move.createdAt)) < 1
        }
        guard let reminder = reminders.first(where: { $0.id == move.reminderID }) ?? (matches.count == 1 ? matches[0] : nil),
              !IdeaRules.isIdea(reminder, listID: store.list?.id) else {
            store.endMove()
            return
        }
        do {
            _ = try adoptIdea(reminder, replacing: move.reminderID, periodID: move.periodID)
            store.endMove()
        } catch {
            knownReminderIDs.insert(reminder.id)
            errors.append(IdeaError.moveNotUndone(reminder.listName ?? "").localizedDescription)
        }
    }
}

enum TransferredReminderRecoveryOutcome: Equatable {
    case notTransferred
    case inProgress
    case recovered
    case deferred(String)

    var shouldSuppressTask: Bool {
        switch self {
        case .notTransferred:
            return false
        case .inProgress, .recovered, .deferred:
            return true
        }
    }

    var errorMessage: String? {
        guard case .deferred(let message) = self else { return nil }
        return message
    }
}
