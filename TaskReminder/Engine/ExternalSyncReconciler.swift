import Foundation
import Combine
import CoreData

@MainActor
final class ExternalSyncReconciler: ObservableObject {
    static let shared = ExternalSyncReconciler(
        operationStoreProvider: {
            SyncOperationStore(context: CoreDataStack.shared.viewContext)
        },
        reminderService: ReminderStore.shared,
        reminderDeleter: ReminderStore.shared,
        calendarService: QuickTodoCalendarSyncService.shared
    )

    typealias NowProvider = () -> Date
    typealias JitterProvider = () -> Double
    typealias RetryTimerFactory = (
        _ fireDate: Date,
        _ action: @escaping @MainActor () -> Void
    ) -> Timer

    private enum ReconcileDomain: Hashable {
        case reminders
        case calendar

        static let all: Set<Self> = [.reminders, .calendar]
    }

    @Published private(set) var isReconciling = false
    @Published private(set) var pendingOperationCount = 0
    @Published private(set) var blockedOperationCount = 0
    @Published private(set) var lastError: String?

    var onReminderStateChanged: (() -> Void)?

    private let operationStoreProvider: () -> SyncOperationStore
    private let reminderService: ReminderStateApplying & ReminderServicing
    private let reminderDeleter: ReminderDeleting
    private let calendarService: QuickTodoCalendarOperationServicing
    private let retryPolicy: SyncRetryPolicy
    private let nowProvider: NowProvider
    private let jitterProvider: JitterProvider
    private let reminderModeProvider: () -> ExternalSyncExecutionMode
    private let calendarModeProvider: () -> ExternalSyncExecutionMode
    private let longTermCalendarModeProvider: () -> ExternalSyncExecutionMode
    private let completionRecognizer: (UUID, String) throws -> Bool
    private let retryTimerFactory: RetryTimerFactory

    private lazy var operationStore = operationStoreProvider()
    private var requestedDomains: Set<ReconcileDomain> = []
    private var forceBlockedRetryDomains: Set<ReconcileDomain> = []
    private var reconcileTask: Task<Void, Never>?
    private var retryTimer: Timer?
    private var automaticReconciliationEnabled = false
    /// Stops stale timer callbacks and operation notifications from restarting work after sleep.
    private var lifecycleEpoch: UInt = 0
    /// While true, explicit requests are ignored until the prior execution has fully quiesced and
    /// persisted in-flight state has been recovered.
    private var reconciliationSuspended = false

    init(
        operationStoreProvider: @escaping () -> SyncOperationStore,
        reminderService: ReminderStateApplying & ReminderServicing,
        reminderDeleter: ReminderDeleting,
        calendarService: QuickTodoCalendarOperationServicing = QuickTodoCalendarSyncService.shared,
        retryPolicy: SyncRetryPolicy = SyncRetryPolicy(),
        nowProvider: @escaping NowProvider = { Date() },
        jitterProvider: @escaping JitterProvider = { Double.random(in: 0...0.2) },
        reminderModeProvider: @escaping () -> ExternalSyncExecutionMode = {
            ReliabilityFeatureFlags.shared.reminderSyncMode
        },
        calendarModeProvider: @escaping () -> ExternalSyncExecutionMode = {
            ReliabilityFeatureFlags.shared.calendarSyncMode
        },
        longTermCalendarModeProvider: @escaping () -> ExternalSyncExecutionMode = {
            ReliabilityFeatureFlags.shared.longTermCalendarSyncMode
        },
        completionRecognizer: @escaping (UUID, String) throws -> Bool = {
            try BehaviorAnalyticsStore.shared.recognizeExternalCompletion(
                correlationID: $0,
                dedupeKey: $1
            )
        },
        retryTimerFactory: @escaping RetryTimerFactory = { fireDate, action in
            Timer(fire: fireDate, interval: 0, repeats: false) { _ in
                Task { @MainActor in action() }
            }
        }
    ) {
        self.operationStoreProvider = operationStoreProvider
        self.reminderService = reminderService
        self.reminderDeleter = reminderDeleter
        self.calendarService = calendarService
        self.retryPolicy = retryPolicy
        self.nowProvider = nowProvider
        self.jitterProvider = jitterProvider
        self.reminderModeProvider = reminderModeProvider
        self.calendarModeProvider = calendarModeProvider
        self.longTermCalendarModeProvider = longTermCalendarModeProvider
        self.completionRecognizer = completionRecognizer
        self.retryTimerFactory = retryTimerFactory
    }

    func prepareForLaunch() async throws {
        reconciliationSuspended = true
        automaticReconciliationEnabled = false
        lifecycleEpoch &+= 1
        retryTimer?.invalidate()
        retryTimer = nil

        // `stop()` deliberately retains this handle. EventKit APIs are not cancellation-aware, so
        // recovering `inFlight` before the old await returns would allow a second executor to run
        // the same generation concurrently.
        reconcileTask?.cancel()
        if let reconcileTask {
            await reconcileTask.value
        }
        requestedDomains.removeAll()
        forceBlockedRetryDomains.removeAll()

        _ = try operationStore.recoverInFlight(now: nowProvider())
        try saveContext()
        // Launch and wake are explicit permission-recovery checkpoints. Blocked operations do
        // not use timers, but they become eligible for one fresh attempt at these checkpoints.
        try unblockExternalOperations(domains: ReconcileDomain.all)
        try refreshStatusAndRetryTimer()
        reconciliationSuspended = false
    }

    /// Enables retry timers only after startup has completed the initial Reminder pass. This keeps
    /// Calendar authorization from racing the Reminders permission sheet during launch.
    func startAutomaticReconciliation() {
        guard !automaticReconciliationEnabled else { return }
        automaticReconciliationEnabled = true
        do {
            try refreshStatusAndRetryTimer()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        lifecycleEpoch &+= 1
        reconciliationSuspended = true
        automaticReconciliationEnabled = false
        retryTimer?.invalidate()
        retryTimer = nil
        reconcileTask?.cancel()
        requestedDomains.removeAll()
        forceBlockedRetryDomains.removeAll()
        if reconcileTask == nil {
            isReconciling = false
        }
    }

    func reminderOperationRecorded() {
        operationStateChanged(
            domain: .reminders,
            shouldRequestReconcile: reminderModeProvider() != .shadow
        )
    }

    func calendarOperationRecorded() {
        operationStateChanged(
            domain: .calendar,
            shouldRequestReconcile: calendarModeProvider() != .shadow
        )
    }

    private func operationStateChanged(
        domain: ReconcileDomain,
        shouldRequestReconcile: Bool
    ) {
        do {
            try refreshStatusAndRetryTimer()
        } catch {
            lastError = error.localizedDescription
        }
        if automaticReconciliationEnabled && shouldRequestReconcile {
            requestReconcile(domains: [domain])
        }
    }

    func requestReconcile(forceBlockedRetry: Bool = false) {
        requestReconcile(
            domains: ReconcileDomain.all,
            forceBlockedRetry: forceBlockedRetry
        )
    }

    func requestReminderReconcile(forceBlockedRetry: Bool = false) {
        requestReconcile(
            domains: [.reminders],
            forceBlockedRetry: forceBlockedRetry
        )
    }

    func requestCalendarReconcile(forceBlockedRetry: Bool = false) {
        requestReconcile(
            domains: [.calendar],
            forceBlockedRetry: forceBlockedRetry
        )
    }

    private func requestReconcile(
        domains: Set<ReconcileDomain>,
        forceBlockedRetry: Bool = false
    ) {
        guard !reconciliationSuspended else { return }
        requestedDomains.formUnion(domains)
        if forceBlockedRetry {
            forceBlockedRetryDomains.formUnion(domains)
        }
        guard reconcileTask == nil else { return }
        reconcileTask = Task { @MainActor [weak self] in
            await self?.runReconcileLoop()
        }
    }

    func reconcileAndWait(forceBlockedRetry: Bool = false) async {
        requestReconcile(forceBlockedRetry: forceBlockedRetry)
        await reconcileTask?.value
    }

    func reconcileRemindersAndWait(forceBlockedRetry: Bool = false) async {
        requestReconcile(domains: [.reminders], forceBlockedRetry: forceBlockedRetry)
        await reconcileTask?.value
    }

    func reconcileCalendarAndWait(forceBlockedRetry: Bool = false) async {
        requestReconcile(domains: [.calendar], forceBlockedRetry: forceBlockedRetry)
        await reconcileTask?.value
    }

    /// Verifies a legacy/shadow write and acknowledges only the generation that was observed.
    func verifyLegacyReminderOperation(_ operation: SyncOperationRecord) async {
        guard case .reminderState(let payload) = operation.payload else { return }
        do {
            let observation = try await reminderService.fetchReminder(withID: payload.reminderID)
            try Task.checkCancellation()
            guard let observation else {
                _ = try acknowledge(operation)
                return
            }
            if reminderState(payload, matches: observation) {
                let acknowledged = try acknowledge(operation)
                if acknowledged {
                    recordCompletionCorrelation(
                        for: payload,
                        observation: observation
                    )
                }
            } else {
                let message = "Apple Reminders has not confirmed the saved state yet."
                if reminderModeProvider() == .shadow {
                    try recordShadowDiscrepancy(operation, message: message)
                } else {
                    try scheduleRetry(operation, message: message)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if reminderModeProvider() == .shadow {
                try? recordShadowDiscrepancy(operation, message: error.localizedDescription)
            } else {
                try? scheduleRetry(operation, message: error.localizedDescription)
            }
        }
        do {
            try refreshStatusAndRetryTimer()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func recordLegacyFailure(_ operation: SyncOperationRecord, error: Error) {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        do {
            if isMissingReminder(error) {
                // External deletion is authoritative; TaskReminder never recreates Reminders.
                try acknowledge(operation)
            } else if reminderModeProvider() == .shadow {
                try recordShadowDiscrepancy(
                    operation,
                    message: error.localizedDescription
                )
            } else {
                try scheduleRetry(operation, message: error.localizedDescription)
            }
            try refreshStatusAndRetryTimer()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func pendingReminderPayload(for reminderID: String) -> ReminderStateSyncPayload? {
        guard let record = try? operationStore.fetch(
            coalescingKey: SyncOperationKey.reminderState(reminderID)
        ),
        case .reminderState(let payload) = record.payload else {
            return nil
        }
        return payload
    }

    func calendarReconciliationStatus() -> QuickTodoCalendarSyncStatus {
        do {
            let operations = try operationStore.fetchAll().filter {
                $0.kind == .quickTodoCalendarProjection ||
                    $0.kind == .quickTodoCalendarDelete
            }
            if let blocked = operations.first(where: { $0.state == .blocked }) {
                return .failed(
                    blocked.lastError ?? QuickTodoCalendarSyncError.accessDenied.localizedDescription
                )
            }
            if let discrepancy = operations.compactMap(\.lastError).first {
                return .failed(discrepancy)
            }
            return operations.isEmpty ? .synced : .syncing
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func overlayPendingState(on snapshot: ReminderSnapshot) -> ReminderSnapshot {
        guard let payload = pendingReminderPayload(for: snapshot.id) else { return snapshot }
        let dueDate: Date?
        switch payload.dueDate {
        case .unchanged:
            dueDate = snapshot.dueDate
        case .clear:
            dueDate = nil
        case .set(let desiredDate):
            dueDate = desiredDate
        }

        let isCompleted: Bool
        switch payload.completion {
        case .unchanged:
            isCompleted = snapshot.isCompleted
        case .set(let desiredCompletion, _):
            isCompleted = desiredCompletion
        }
        return ReminderSnapshot(
            id: snapshot.id,
            title: snapshot.title,
            dueDate: dueDate,
            dueDateHasTime: pendingDueDateHasTime(
                payload: payload,
                snapshot: snapshot,
                dueDate: dueDate
            ),
            reminderMinutesPrior: pendingMinutesPrior(
                payload: payload,
                snapshot: snapshot,
                dueDate: dueDate
            ),
            isCompleted: isCompleted,
            completionDate: snapshot.completionDate,
            listIdentifier: snapshot.listIdentifier,
            listName: snapshot.listName,
            hierarchy: payload.hierarchy ?? snapshot.hierarchy
        )
    }

    private func pendingDueDateHasTime(
        payload: ReminderStateSyncPayload,
        snapshot: ReminderSnapshot,
        dueDate: Date?
    ) -> Bool {
        guard dueDate != nil else { return false }
        if case .unchanged = payload.dueDate {
            return snapshot.dueDateHasTime
        }
        return payload.dueDateHasTime == true
    }

    private func pendingMinutesPrior(
        payload: ReminderStateSyncPayload,
        snapshot: ReminderSnapshot,
        dueDate: Date?
    ) -> Int? {
        let hasTime = pendingDueDateHasTime(
            payload: payload,
            snapshot: snapshot,
            dueDate: dueDate
        )
        guard dueDate != nil, hasTime else { return nil }
        switch payload.alarm {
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

    private func runReconcileLoop() async {
        isReconciling = true
        defer {
            isReconciling = false
            reconcileTask = nil
        }

        while !requestedDomains.isEmpty, !Task.isCancelled {
            let domains = requestedDomains
            requestedDomains.removeAll()
            let forceDomains = forceBlockedRetryDomains.intersection(domains)
            forceBlockedRetryDomains.subtract(domains)
            if !forceDomains.isEmpty {
                do {
                    try unblockExternalOperations(domains: forceDomains)
                } catch {
                    lastError = error.localizedDescription
                }
            }
            if domains.contains(.reminders) {
                do {
                    if reminderModeProvider() == .shadow {
                        try await validateShadowReminderOperations()
                    } else {
                        try await drainDueReminderOperations()
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    lastError = error.localizedDescription
                }
            }
            if domains.contains(.calendar) {
                do {
                    try await validateShadowCalendarOperations()
                    try await drainDueCalendarOperations()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    lastError = error.localizedDescription
                }
            }
            guard !Task.isCancelled else { return }
            do {
                try refreshStatusAndRetryTimer()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func validateShadowReminderOperations() async throws {
        let now = nowProvider()
        let due = try operationStore.fetchDue(now: now).filter {
            $0.kind == .reminderState || $0.kind == .transferredReminderDelete
        }
        guard !due.isEmpty else { return }

        let hasAccess: Bool
        do {
            hasAccess = try await reminderService.requestAccess()
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            try block(due, error: error.localizedDescription, now: now)
            return
        }
        guard hasAccess else {
            try block(
                due,
                error: ReminderStoreError.accessDenied.localizedDescription,
                now: now
            )
            return
        }

        for operation in due where !Task.isCancelled {
            do {
                switch operation.payload {
                case .reminderState(let payload):
                    guard let observed = try await reminderService.fetchReminder(
                        withID: payload.reminderID
                    ) else {
                        try Task.checkCancellation()
                        // TaskReminder never recreates an externally removed Reminder.
                        _ = try acknowledge(operation)
                        continue
                    }
                    try Task.checkCancellation()
                    guard reminderState(payload, matches: observed) else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found a different Apple Reminder state."
                        )
                        continue
                    }
                    let acknowledged = try acknowledge(operation)
                    if acknowledged {
                        recordCompletionCorrelation(
                            for: payload,
                            observation: observed
                        )
                    }

                case .transferredReminderDelete(let payload):
                    let observed = try await reminderService.fetchReminder(
                        withID: payload.reminderID
                    )
                    try Task.checkCancellation()
                    if observed == nil {
                        _ = try acknowledge(operation)
                    } else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found the transferred Apple Reminder still present."
                        )
                    }

                case .quickTodoCalendarProjection, .quickTodoCalendarDelete,
                        .scheduleEventProjection, .scheduleEventDelete,
                        .longTermAnchorProjection, .longTermAnchorDelete:
                    continue
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if isPermissionError(error) {
                    try block([operation], error: error.localizedDescription, now: now)
                } else {
                    try recordShadowDiscrepancy(
                        operation,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func validateShadowCalendarOperations() async throws {
        let now = nowProvider()
        let due = try operationStore.fetchDue(now: now).filter { operation in
            guard Self.calendarKinds.contains(operation.kind) else {
                return false
            }
            guard calendarExecutionMode(for: operation.kind) == .shadow else { return false }
            return try calendarOperationIsEligible(operation)
        }

        for operation in due where !Task.isCancelled {
            do {
                switch operation.payload {
                case .quickTodoCalendarProjection(let payload):
                    guard let observed = try await calendarService.observeCalendarEvent(
                        eventID: payload.calendarEventID,
                        stableIdentity: payload.stableIdentity,
                        now: now
                    ) else {
                        try Task.checkCancellation()
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation could not find the projected Calendar event."
                        )
                        continue
                    }
                    try Task.checkCancellation()
                    guard calendarProjection(payload, matches: observed, now: now) else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found a different Calendar projection."
                        )
                        continue
                    }
                    try acknowledgeCalendarProjection(
                        operation,
                        quickTodoID: payload.quickTodoID,
                        eventID: observed.eventID
                    )

                case .quickTodoCalendarDelete(let payload):
                    let observed = try await calendarService.observeCalendarEvent(
                        eventID: payload.calendarEventID,
                        stableIdentity: payload.stableIdentity,
                        now: now
                    )
                    try Task.checkCancellation()
                    if observed == nil {
                        try acknowledge(operation)
                    } else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found the Calendar event still present."
                        )
                    }

                case .scheduleEventProjection(let payload):
                    guard let service = calendarService as? any ScheduleCalendarServicing,
                          let observed = try await observeScheduleProjection(
                            using: service, payload: payload, eventID: payload.event.calendarEventID, now: now
                          ) else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation could not find the schedule event."
                        )
                        continue
                    }
                    guard scheduleProjection(payload.event, matches: observed) else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found a different schedule event."
                        )
                        continue
                    }
                    try acknowledgeScheduleProjection(operation, payload: payload, eventID: observed.eventID)

                case .scheduleEventDelete(let payload):
                    guard let service = calendarService as? any ScheduleCalendarServicing else {
                        throw QuickTodoCalendarSyncError.noWritableCalendar
                    }
                    let observed = try await service.observeScheduleEvent(
                        eventID: payload.calendarEventID,
                        stableIdentity: payload.stableIdentity,
                        occurrence: operation.payload.scheduleOccurrence,
                        projectedStart: nil,
                        now: now
                    )
                    if observed == nil {
                        _ = try acknowledge(operation)
                    } else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found the deleted schedule event."
                        )
                    }

                case .longTermAnchorProjection(let payload):
                    guard let service = calendarService as? any LongTermAnchorCalendarServicing,
                          let observed = try await service.observeLongTermAnchor(
                            eventID: payload.anchor.calendarEventID,
                            stableIdentity: payload.anchor.stableIdentity,
                            now: now
                          ) else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation could not find the Long-Term Anchor."
                        )
                        continue
                    }
                    guard anchorProjection(payload.anchor, matches: observed) else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found a different Long-Term Anchor."
                        )
                        continue
                    }
                    try acknowledgeOwnedCalendarProjection(
                        operation,
                        entityName: "LongTermAnchorEntity",
                        id: payload.anchor.id,
                        eventID: observed.eventID
                    )

                case .longTermAnchorDelete(let payload):
                    guard let service = calendarService as? any LongTermAnchorCalendarServicing else {
                        throw QuickTodoCalendarSyncError.noWritableCalendar
                    }
                    let observed = try await service.observeLongTermAnchor(
                        eventID: payload.calendarEventID,
                        stableIdentity: payload.stableIdentity,
                        now: now
                    )
                    if observed == nil {
                        _ = try acknowledge(operation)
                    } else {
                        try recordShadowDiscrepancy(
                            operation,
                            message: "Shadow validation found the deleted Long-Term Anchor."
                        )
                    }

                case .reminderState, .transferredReminderDelete:
                    continue
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if isCalendarPermissionError(error) {
                    try block([operation], error: error.localizedDescription, now: now)
                } else {
                    try recordShadowDiscrepancy(
                        operation,
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func drainDueReminderOperations() async throws {
        let now = nowProvider()
        let due = try operationStore.fetchDue(now: now).filter {
            $0.kind == .reminderState || $0.kind == .transferredReminderDelete
        }
        guard !due.isEmpty else { return }

        let hasAccess: Bool
        do {
            hasAccess = try await reminderService.requestAccess()
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            for operation in due {
                let marked = try operationStore.markBlocked(
                    id: operation.id,
                    generation: operation.generation,
                    error: error.localizedDescription,
                    now: now
                )
                if marked == nil {
                    try requestPassForNewerGeneration(than: operation)
                }
            }
            try saveContext()
            throw error
        }
        guard hasAccess else {
            for operation in due {
                let marked = try operationStore.markBlocked(
                    id: operation.id,
                    generation: operation.generation,
                    error: ReminderStoreError.accessDenied.localizedDescription,
                    now: now
                )
                if marked == nil {
                    try requestPassForNewerGeneration(than: operation)
                }
            }
            try saveContext()
            lastError = ReminderStoreError.accessDenied.localizedDescription
            return
        }

        for operation in due where !Task.isCancelled {
            try await execute(operation)
        }
    }

    private func drainDueCalendarOperations() async throws {
        let due = try operationStore.fetchDue(now: nowProvider()).filter {
            Self.calendarKinds.contains($0.kind) && calendarExecutionMode(for: $0.kind) != .shadow
        }
        for operation in due where !Task.isCancelled {
            guard try calendarOperationIsEligible(operation) else { continue }
            try await executeCalendar(operation)
        }
    }

    private func execute(_ operation: SyncOperationRecord) async throws {
        guard try operationStore.markInFlight(
            id: operation.id,
            expectedGeneration: operation.generation,
            now: nowProvider()
        ) != nil else { return }
        try saveContext()

        do {
            try Task.checkCancellation()
            var verifiedCompletion: (ReminderStateSyncPayload, ReminderSnapshot)?
            switch operation.payload {
            case .reminderState(let payload):
                if reminderModeProvider() == .legacy {
                    try await applyLegacyReminderState(payload)
                } else {
                    _ = try await reminderService.applyReminderState(payload)
                }
                try Task.checkCancellation()
                guard let observation = try await reminderService.fetchReminder(
                    withID: payload.reminderID
                ) else {
                    try Task.checkCancellation()
                    // An external deletion wins over pending edits because TaskReminder does not
                    // own creation of Apple Reminders.
                    try acknowledge(operation)
                    return
                }
                try Task.checkCancellation()
                guard reminderState(payload, matches: observation) else {
                    try scheduleRetry(
                        operation,
                        message: "Apple Reminders returned a different state after saving."
                    )
                    return
                }
                verifiedCompletion = (payload, observation)
            case .transferredReminderDelete(let payload):
                try await reminderDeleter.deleteReminder(withID: payload.reminderID)
                try Task.checkCancellation()
            case .quickTodoCalendarProjection, .quickTodoCalendarDelete,
                    .scheduleEventProjection, .scheduleEventDelete,
                    .longTermAnchorProjection, .longTermAnchorDelete:
                return
            }
            let acknowledged = try acknowledge(operation)
            if acknowledged, let (payload, observation) = verifiedCompletion {
                recordCompletionCorrelation(for: payload, observation: observation)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if isMissingReminder(error) {
                // TaskReminder does not recreate externally deleted Reminders. A missing
                // target therefore makes an absolute update obsolete and a delete complete.
                try acknowledge(operation)
            } else if isPermissionError(error) {
                let marked = try operationStore.markBlocked(
                    id: operation.id,
                    generation: operation.generation,
                    error: error.localizedDescription,
                    now: nowProvider()
                )
                try saveContext()
                if marked == nil {
                    try requestPassForNewerGeneration(than: operation)
                }
                lastError = error.localizedDescription
            } else {
                try scheduleRetry(operation, message: error.localizedDescription)
            }
        }
    }

    private func applyLegacyReminderState(
        _ payload: ReminderStateSyncPayload
    ) async throws {
        if payload.dueDateHasTime != nil || payload.alarm != nil || payload.hierarchy != nil {
            _ = try await reminderService.applyReminderState(payload)
            try Task.checkCancellation()
            return
        }

        switch payload.dueDate {
        case .unchanged:
            break
        case .clear:
            try await reminderService.updateReminderDueDate(
                withID: payload.reminderID,
                dueDate: nil
            )
            try Task.checkCancellation()
        case .set(let date):
            try await reminderService.updateReminderDueDate(
                withID: payload.reminderID,
                dueDate: date
            )
            try Task.checkCancellation()
        }

        switch payload.completion {
        case .unchanged:
            break
        case .set(let isCompleted, _) where isCompleted:
            try await reminderService.completeReminder(withID: payload.reminderID)
            try Task.checkCancellation()
        case .set:
            // The historic adapter had no reopen primitive. Keep the operation serialized while
            // using the absolute setter only for this otherwise-unrepresentable intent.
            _ = try await reminderService.applyReminderState(
                ReminderStateSyncPayload(
                    reminderID: payload.reminderID,
                    completion: payload.completion,
                    completionCorrelationID: payload.completionCorrelationID
                )
            )
            try Task.checkCancellation()
        }
    }

    private func executeCalendar(_ operation: SyncOperationRecord) async throws {
        guard try operationStore.markInFlight(
            id: operation.id,
            expectedGeneration: operation.generation,
            now: nowProvider()
        ) != nil else { return }
        try saveContext()

        do {
            try Task.checkCancellation()
            switch operation.payload {
            case .quickTodoCalendarProjection(let payload):
                let eventID = try await calendarService.applyCalendarProjection(
                    payload,
                    now: nowProvider()
                )
                try Task.checkCancellation()
                try acknowledgeCalendarProjection(
                    operation,
                    quickTodoID: payload.quickTodoID,
                    eventID: eventID
                )
            case .quickTodoCalendarDelete(let payload):
                try await calendarService.applyCalendarDelete(payload, now: nowProvider())
                try Task.checkCancellation()
                let observed = try await calendarService.observeCalendarEvent(
                    eventID: payload.calendarEventID,
                    stableIdentity: payload.stableIdentity,
                    now: nowProvider()
                )
                try Task.checkCancellation()
                guard observed == nil else {
                    try scheduleRetry(
                        operation,
                        message: "Apple Calendar still contains the event after deletion."
                    )
                    return
                }
                try acknowledge(operation)
            case .scheduleEventProjection(let payload):
                guard let service = calendarService as? any ScheduleCalendarServicing else {
                    throw QuickTodoCalendarSyncError.noWritableCalendar
                }
                let eventID = try await service.applyScheduleProjection(payload, now: nowProvider())
                try Task.checkCancellation()
                guard let observed = try await observeScheduleProjection(
                    using: service, payload: payload, eventID: eventID, now: nowProvider()
                ), scheduleProjection(payload.event, matches: observed) else {
                    try scheduleRetry(operation, message: "Apple Calendar returned a different schedule event after saving.")
                    return
                }
                try acknowledgeScheduleProjection(operation, payload: payload, eventID: eventID)
            case .scheduleEventDelete(let payload):
                guard let service = calendarService as? any ScheduleCalendarServicing else {
                    throw QuickTodoCalendarSyncError.noWritableCalendar
                }
                try await service.applyScheduleDelete(payload, now: nowProvider())
                let observed = try await service.observeScheduleEvent(
                    eventID: payload.calendarEventID,
                    stableIdentity: payload.stableIdentity,
                    occurrence: operation.payload.scheduleOccurrence,
                    projectedStart: nil,
                    now: nowProvider()
                )
                guard observed == nil else {
                    try scheduleRetry(operation, message: "Apple Calendar still contains the schedule event after deletion.")
                    return
                }
                _ = try acknowledge(operation)
            case .longTermAnchorProjection(let payload):
                guard let service = calendarService as? any LongTermAnchorCalendarServicing else {
                    throw QuickTodoCalendarSyncError.noWritableCalendar
                }
                let eventID = try await service.applyLongTermAnchorProjection(payload, now: nowProvider())
                try Task.checkCancellation()
                guard let observed = try await service.observeLongTermAnchor(
                    eventID: eventID,
                    stableIdentity: payload.anchor.stableIdentity,
                    now: nowProvider()
                ), anchorProjection(payload.anchor, matches: observed) else {
                    try scheduleRetry(operation, message: "Apple Calendar returned a different Long-Term Anchor after saving.")
                    return
                }
                try acknowledgeOwnedCalendarProjection(
                    operation,
                    entityName: "LongTermAnchorEntity",
                    id: payload.anchor.id,
                    eventID: eventID
                )
            case .longTermAnchorDelete(let payload):
                guard let service = calendarService as? any LongTermAnchorCalendarServicing else {
                    throw QuickTodoCalendarSyncError.noWritableCalendar
                }
                try await service.applyLongTermAnchorDelete(payload, now: nowProvider())
                let observed = try await service.observeLongTermAnchor(
                    eventID: payload.calendarEventID,
                    stableIdentity: payload.stableIdentity,
                    now: nowProvider()
                )
                guard observed == nil else {
                    try scheduleRetry(operation, message: "Apple Calendar still contains the Long-Term Anchor after deletion.")
                    return
                }
                _ = try acknowledge(operation)
            case .reminderState, .transferredReminderDelete:
                return
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if isCalendarPermissionError(error) {
                let marked = try operationStore.markBlocked(
                    id: operation.id,
                    generation: operation.generation,
                    error: error.localizedDescription,
                    now: nowProvider()
                )
                try saveContext()
                if marked == nil {
                    try requestPassForNewerGeneration(than: operation)
                }
                lastError = error.localizedDescription
            } else {
                try scheduleRetry(operation, message: error.localizedDescription)
            }
        }
    }

    private func acknowledgeCalendarProjection(
        _ operation: SyncOperationRecord,
        quickTodoID: UUID,
        eventID: String
    ) throws {
        guard try operationStore.acknowledge(
            id: operation.id,
            generation: operation.generation
        ) else {
            try requestPassForNewerGeneration(than: operation)
            return
        }

        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "id == %@", quickTodoID as CVarArg)
        request.fetchLimit = 1
        if let entity = try operationStore.context.fetch(request).first {
            entity.setValue(eventID, forKey: "calendarEventID")
        }
        try saveContext()
        lastError = nil
    }

    private func observeScheduleProjection(
        using service: any ScheduleCalendarServicing,
        payload: ScheduleEventProjectionSyncPayload,
        eventID: String?,
        now: Date
    ) async throws -> CalendarEventSnapshot? {
        try await service.observeScheduleEvent(
            eventID: eventID,
            stableIdentity: payload.event.stableIdentity,
            occurrence: payload.editScope == .thisEvent ? payload.occurrenceStartDate : nil,
            projectedStart: payload.editScope == .allEvents ? nil : payload.event.startDate,
            now: now
        )
    }

    private func acknowledgeScheduleProjection(
        _ operation: SyncOperationRecord, payload: ScheduleEventProjectionSyncPayload, eventID: String
    ) throws {
        if payload.editScope == .allEvents {
            try acknowledgeOwnedCalendarProjection(operation, entityName: "ScheduleEventEntity",
                                                    id: payload.event.id, eventID: eventID)
        } else {
            // A detached occurrence may have a different identifier than the series.
            _ = try acknowledge(operation)
        }
    }

    private func acknowledgeOwnedCalendarProjection(
        _ operation: SyncOperationRecord,
        entityName: String,
        id: UUID,
        eventID: String
    ) throws {
        guard try operationStore.acknowledge(
            id: operation.id,
            generation: operation.generation
        ) else {
            try requestPassForNewerGeneration(than: operation)
            return
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        if let entity = try operationStore.context.fetch(request).first {
            entity.setValue(eventID, forKey: "calendarEventID")
            entity.setValue(nowProvider(), forKey: "updatedAt")
        }
        try saveContext()
        lastError = nil
    }

    @discardableResult
    private func acknowledge(_ operation: SyncOperationRecord) throws -> Bool {
        if try operationStore.acknowledge(
            id: operation.id,
            generation: operation.generation
        ) {
            var shouldReleaseTransferredCalendar = false
            // A transfer-delete acknowledgment and its local cleanup marker form one durable
            // result. This prevents ReminderSyncEngine's legacy recovery adapter from issuing a
            // second EventKit delete after the active executor has already succeeded.
            if case .transferredReminderDelete(let payload) = operation.payload {
                let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
                request.predicate = NSPredicate(
                    format: "sourceReminderID == %@",
                    payload.reminderID
                )
                request.fetchLimit = 1
                if let item = try operationStore.context.fetch(request).first {
                    item.setValue(false, forKey: "sourceReminderCleanupPending")
                    shouldReleaseTransferredCalendar = true
                }
            }
            try saveContext()
            if shouldReleaseTransferredCalendar,
               calendarModeProvider() != .shadow {
                // A Calendar projection gated by the transfer marker has no retry date of its own.
                // Make it eligible immediately after the source deletion and marker commit.
                requestedDomains.insert(.calendar)
            }
            lastError = nil
            if operation.kind == .reminderState || operation.kind == .transferredReminderDelete {
                onReminderStateChanged?()
            }
            return true
        } else {
            try requestPassForNewerGeneration(than: operation)
            return false
        }
    }

    /// Completion correlation is post-ack bookkeeping. Exact-generation acknowledgement is the
    /// gate, so stale work cannot affect analytics and a bookkeeping failure cannot requeue an
    /// EventKit mutation that already succeeded.
    private func recordCompletionCorrelation(
        for payload: ReminderStateSyncPayload,
        observation: ReminderSnapshot
    ) {
        guard let correlationID = payload.completionCorrelationID,
              let completionDate = observation.completionDate else { return }
        do {
            _ = try completionRecognizer(
                correlationID,
                BehaviorAnalyticsStore.externalCompletionDedupeKey(
                    itemID: payload.reminderID,
                    completionDate: completionDate
                )
            )
        } catch {
            lastError = "Completion bookkeeping failed after sync acknowledgement: \(error.localizedDescription)"
        }
    }

    private func scheduleRetry(
        _ operation: SyncOperationRecord,
        message: String
    ) throws {
        let now = nowProvider()
        let retryAt = retryPolicy.nextAttemptDate(
            afterAttempt: operation.attemptCount + 1,
            now: now,
            jitterFraction: jitterProvider()
        )
        let marked = try operationStore.markRetry(
            id: operation.id,
            generation: operation.generation,
            error: message,
            nextAttemptAt: retryAt,
            now: now
        )
        try saveContext()
        if marked == nil {
            try requestPassForNewerGeneration(than: operation)
        }
        lastError = message
    }

    private func recordShadowDiscrepancy(
        _ operation: SyncOperationRecord,
        message: String
    ) throws {
        let recorded = try operationStore.recordDiscrepancy(
            id: operation.id,
            generation: operation.generation,
            error: message,
            now: nowProvider()
        )
        try saveContext()
        if recorded == nil {
            try requestPassForNewerGeneration(than: operation)
        }
        lastError = message
    }

    private func block(
        _ operations: [SyncOperationRecord],
        error: String,
        now: Date
    ) throws {
        for operation in operations {
            let marked = try operationStore.markBlocked(
                id: operation.id,
                generation: operation.generation,
                error: error,
                now: now
            )
            if marked == nil {
                try requestPassForNewerGeneration(than: operation)
            }
        }
        try saveContext()
        lastError = error
    }

    private func requestPassForNewerGeneration(
        than operation: SyncOperationRecord
    ) throws {
        guard let current = try operationStore.fetch(id: operation.id),
              current.generation != operation.generation else { return }
        // enqueue() already reset the newer generation to pending. Keeping the dirty bit here
        // guarantees an immediate trailing pass even when the mutation arrived during an await.
        requestedDomains.insert(domain(for: current.kind))
    }

    private func unblockExternalOperations(domains: Set<ReconcileDomain>) throws {
        for operation in try operationStore.fetchAll()
        where operation.state == .blocked && domains.contains(domain(for: operation.kind)) {
            _ = try operationStore.unblock(id: operation.id, now: nowProvider())
        }
        try saveContext()
    }

    private func reminderState(
        _ desired: ReminderStateSyncPayload,
        matches observed: ReminderSnapshot
    ) -> Bool {
        if let hierarchy = desired.hierarchy, observed.hierarchy != hierarchy { return false }
        switch desired.dueDate {
        case .unchanged:
            break
        case .clear:
            guard observed.dueDate == nil else { return false }
        case .set(let date):
            guard let observedDate = observed.dueDate else {
                return false
            }
            if desired.dueDateHasTime == true {
                let desiredParts = Calendar.current.dateComponents(
                    [.year, .month, .day, .hour, .minute],
                    from: date
                )
                let observedParts = Calendar.current.dateComponents(
                    [.year, .month, .day, .hour, .minute],
                    from: observedDate
                )
                guard observed.dueDateHasTime, desiredParts == observedParts else {
                    return false
                }
            } else {
                guard !observed.dueDateHasTime,
                      Calendar.current.isDate(date, inSameDayAs: observedDate) else {
                    return false
                }
            }
        }

        switch desired.alarm {
        case nil:
            break
        case .clear:
            guard observed.reminderMinutesPrior == nil else { return false }
        case .set(let minutesPrior):
            guard observed.reminderMinutesPrior == min(max(minutesPrior, 0), 10_080) else {
                return false
            }
        }

        switch desired.completion {
        case .unchanged:
            return true
        case .set(let isCompleted, _):
            return observed.isCompleted == isCompleted
        }
    }

    private func calendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        matches observed: QuickTodoCalendarEventSnapshot,
        now: Date
    ) -> Bool {
        let item = QuickTodoItem(
            id: payload.quickTodoID,
            title: payload.title,
            createdAt: payload.createdAt,
            completedAt: payload.completedAt,
            calendarEventID: payload.calendarEventID
        )
        let expected = QuickTodoCalendarProjection.make(from: item, now: now)
        return observed.title == expected.title &&
            observed.startDate == expected.startDate &&
            observed.endDate == expected.endDate &&
            observed.isAllDay &&
            observed.notes == expected.notes &&
            observed.stableIdentity == payload.stableIdentity
    }

    private func scheduleProjection(
        _ desired: ScheduleEvent,
        matches observed: CalendarEventSnapshot
    ) -> Bool {
        observed.title == desired.title &&
            observed.startDate == desired.startDate &&
            observed.endDate == desired.endDate &&
            observed.isAllDay == desired.isAllDay &&
            observed.stableIdentity == desired.stableIdentity
    }

    private func anchorProjection(
        _ desired: LongTermAnchor,
        matches observed: CalendarEventSnapshot
    ) -> Bool {
        observed.title == "Long-Term: \(desired.title)" &&
            observed.startDate == desired.startDate &&
            observed.endDate == desired.endDate &&
            !observed.isAllDay &&
            observed.stableIdentity == desired.stableIdentity
    }

    private func refreshStatusAndRetryTimer() throws {
        let operations = try operationStore.fetchAll()
        pendingOperationCount = operations.filter {
            $0.state == .pending || $0.state == .inFlight
        }.count
        blockedOperationCount = operations.filter { $0.state == .blocked }.count

        retryTimer?.invalidate()
        retryTimer = nil
        guard automaticReconciliationEnabled else { return }
        let retryEntries = try operations.compactMap { operation -> (Date?, ReconcileDomain)? in
            guard operation.state == .pending else {
                return nil
            }
            let shouldExecute: Bool
            switch operation.kind {
            case .reminderState, .transferredReminderDelete:
                shouldExecute = reminderModeProvider() != .shadow
            case .quickTodoCalendarProjection, .quickTodoCalendarDelete,
                    .scheduleEventProjection, .scheduleEventDelete,
                    .longTermAnchorProjection, .longTermAnchorDelete:
                shouldExecute = calendarExecutionMode(for: operation.kind) != .shadow
                if shouldExecute {
                    let isEligible = try calendarOperationIsEligible(operation)
                    if !isEligible { return nil }
                }
            }
            guard shouldExecute else { return nil }
            return (operation.nextAttemptAt, domain(for: operation.kind))
        }
        let now = nowProvider()
        let immediatelyDue = retryEntries.filter { entry in
            guard let retryAt = entry.0 else { return true }
            return retryAt <= now
        }
        if !immediatelyDue.isEmpty {
            requestReconcile(domains: Set(immediatelyDue.map(\.1)))
            return
        }
        guard let next = retryEntries.compactMap({ entry -> (Date, ReconcileDomain)? in
            guard let date = entry.0 else { return nil }
            return (date, entry.1)
        }).min(by: { $0.0 < $1.0 }) else { return }
        let epoch = lifecycleEpoch
        let timer = retryTimerFactory(next.0) { [weak self] in
            guard let self,
                  self.lifecycleEpoch == epoch,
                  self.automaticReconciliationEnabled,
                  !self.reconciliationSuspended else { return }
            self.requestReconcile(domains: [next.1])
        }
        retryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func domain(for kind: SyncOperationKind) -> ReconcileDomain {
        switch kind {
        case .reminderState, .transferredReminderDelete:
            return .reminders
        case .quickTodoCalendarProjection, .quickTodoCalendarDelete,
                .scheduleEventProjection, .scheduleEventDelete,
                .longTermAnchorProjection, .longTermAnchorDelete:
            return .calendar
        }
    }

    private static let calendarKinds: Set<SyncOperationKind> = [
        .quickTodoCalendarProjection,
        .quickTodoCalendarDelete,
        .scheduleEventProjection,
        .scheduleEventDelete,
        .longTermAnchorProjection,
        .longTermAnchorDelete
    ]

    private func calendarExecutionMode(for kind: SyncOperationKind) -> ExternalSyncExecutionMode {
        switch kind {
        case .scheduleEventProjection, .scheduleEventDelete,
                .longTermAnchorProjection, .longTermAnchorDelete:
            return longTermCalendarModeProvider()
        case .quickTodoCalendarProjection, .quickTodoCalendarDelete:
            return calendarModeProvider()
        case .reminderState, .transferredReminderDelete:
            return .active
        }
    }

    /// A transferred Small To-Do is not projected until its source Reminder deletion has been
    /// durably acknowledged. Calendar deletes and ordinary projections remain independent.
    private func calendarOperationIsEligible(_ operation: SyncOperationRecord) throws -> Bool {
        if operation.payload.scheduleOccurrence != nil, let id = UUID(uuidString: operation.targetID),
           let series = try operationStore.fetch(coalescingKey: SyncOperationKey.scheduleCalendar(id)),
           series.id != operation.id, series.payload.scheduleOccurrence == nil {
            return false
        }
        guard case .quickTodoCalendarProjection(let payload) = operation.payload else {
            return true
        }
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "id == %@", payload.quickTodoID as CVarArg)
        request.fetchLimit = 1
        guard let item = try operationStore.context.fetch(request).first else {
            return true
        }
        let sourceReminderID = item.value(forKey: "sourceReminderID") as? String
        let cleanupPending = (item.value(
            forKey: "sourceReminderCleanupPending"
        ) as? NSNumber)?.boolValue
        return sourceReminderID == nil || cleanupPending == false
    }

    private func saveContext() throws {
        guard operationStore.context.hasChanges else { return }
        try operationStore.context.save()
    }

    private func isMissingReminder(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "TaskReminder.ReminderStore" && nsError.code == 404
    }

    private func isPermissionError(_ error: Error) -> Bool {
        if error is ReminderStoreError { return true }
        let message = error.localizedDescription.lowercased()
        return message.contains("access") && message.contains("grant")
    }

    private func isCalendarPermissionError(_ error: Error) -> Bool {
        if let calendarError = error as? QuickTodoCalendarSyncError,
           case .accessDenied = calendarError {
            return true
        }
        let message = error.localizedDescription.lowercased()
        return message.contains("calendar") &&
            message.contains("access") &&
            message.contains("grant")
    }
}
