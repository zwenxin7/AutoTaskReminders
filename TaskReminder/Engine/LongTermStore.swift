import Foundation
import Combine
import CoreData

struct LongTermPlanDraft: Equatable, Sendable {
    var horizonKind: LongTermHorizonKind = .reviewDate
    var horizonDate: Date
    var desiredAnchorsPerWeek: Int = 2
    var minimumFocusMinutes: Int = 25
    var outcomeMode: LongTermOutcomeMode = .milestone
}

enum LongTermStoreError: LocalizedError {
    case missingEntity(String)
    case malformedEntity(String)
    case duplicateAnchorDay
    case missingOccurrence

    var errorDescription: String? {
        switch self {
        case .missingEntity(let name): return "The \(name) storage entity is unavailable."
        case .malformedEntity(let name): return "Stored \(name) data is incomplete."
        case .duplicateAnchorDay: return "Only one Long-Term Anchor can occupy a day."
        case .missingOccurrence: return "Select the occurrence again before editing this recurring event."
        }
    }
}

@MainActor
final class LongTermStore: ObservableObject {
    static let shared = LongTermStore()

    @Published private(set) var scheduleEvents: [ScheduleEvent] = []
    @Published private(set) var scheduleExceptions: [ScheduleEventException] = []
    @Published private(set) var availabilityBlocks: [AvailabilityBlock] = []
    @Published private(set) var plans: [LongTermPlan] = []
    @Published private(set) var weeks: [LongTermWeekCommitment] = []
    @Published private(set) var anchors: [LongTermAnchor] = []
    @Published private(set) var externalCalendarEvents: [CalendarEventSnapshot] = []
    @Published private(set) var calendarError: String?

    private let coreDataStack: CoreDataStack
    private let context: NSManagedObjectContext
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let selectedCalendarsKey = "weeklyCalendar.selectedCalendarIDs"

    init(coreDataStack: CoreDataStack = .shared) {
        self.coreDataStack = coreDataStack
        self.context = coreDataStack.viewContext
    }

    var selectedCalendarIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: selectedCalendarsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: selectedCalendarsKey) }
    }

    func reload() throws {
        scheduleEvents = try fetchEntities("ScheduleEventEntity").map(mapScheduleEvent)
            .sorted { $0.startDate < $1.startDate }
        scheduleExceptions = try fetchEntities("ScheduleEventExceptionEntity")
            .map(mapScheduleException)
            .sorted { $0.originalStartDate < $1.originalStartDate }
        availabilityBlocks = hasEntity("AvailabilityBlockEntity")
            ? try fetchEntities("AvailabilityBlockEntity").map(mapAvailabilityBlock)
                .sorted { $0.startDate < $1.startDate }
            : []
        plans = try fetchEntities("LongTermPlanEntity").map(mapPlan)
            .sorted { $0.waitingSince < $1.waitingSince }
        weeks = try fetchEntities("LongTermWeekEntity").map(mapWeek)
            .sorted { $0.weekStart < $1.weekStart }
        anchors = try fetchEntities("LongTermAnchorEntity").map(mapAnchor)
            .sorted { $0.startDate < $1.startDate }
    }

    @discardableResult
    func stagePlan(
        reminderID: String,
        title: String,
        taskTypeListIdentifier: String? = nil,
        taskTypeListName: String? = nil,
        draft: LongTermPlanDraft?,
        now: Date = Date()
    ) throws -> LongTermPlan? {
        try Self.stagePlan(
            in: context,
            reminderID: reminderID,
            title: title,
            taskTypeListIdentifier: taskTypeListIdentifier,
            taskTypeListName: taskTypeListName,
            draft: draft,
            now: now
        )
    }

    static func stagePlan(
        in context: NSManagedObjectContext,
        reminderID: String,
        title: String,
        taskTypeListIdentifier: String? = nil,
        taskTypeListName: String? = nil,
        draft: LongTermPlanDraft?,
        now: Date = Date()
    ) throws -> LongTermPlan? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "LongTermPlanEntity")
        request.predicate = NSPredicate(format: "reminderID == %@", reminderID)
        request.fetchLimit = 1
        let existing = try context.fetch(request).first
        guard let draft else {
            if let existing { context.delete(existing) }
            return nil
        }
        let value = LongTermPlan(
            id: existing?.value(forKey: "id") as? UUID ?? UUID(),
            reminderID: reminderID,
            title: title,
            taskTypeListIdentifier: taskTypeListIdentifier,
            taskTypeListName: taskTypeListName,
            state: (existing?.value(forKey: "stateRaw") as? String)
                .flatMap(LongTermPlanState.init(rawValue:)) ?? .backlog,
            horizonKind: draft.horizonKind,
            horizonDate: draft.horizonDate,
            desiredAnchorsPerWeek: draft.desiredAnchorsPerWeek,
            minimumFocusMinutes: draft.minimumFocusMinutes,
            outcomeMode: draft.outcomeMode,
            lastActiveWeekStart: existing?.value(forKey: "lastActiveWeekStart") as? Date,
            lastValidProgressAt: existing?.value(forKey: "lastValidProgressAt") as? Date,
            waitingSince: existing?.value(forKey: "waitingSince") as? Date ?? now,
            createdAt: existing?.value(forKey: "createdAt") as? Date ?? now,
            updatedAt: now,
            // The draft has no effort field; an edit of the plan keeps the stored estimate.
            effortMinutes: existing.flatMap(Self.storedEffortMinutes)
        )
        let entity: NSManagedObject
        if let existing {
            entity = existing
        } else {
            guard let description = NSEntityDescription.entity(
                forEntityName: "LongTermPlanEntity",
                in: context
            ) else { throw LongTermStoreError.missingEntity("LongTermPlanEntity") }
            entity = NSManagedObject(entity: description, insertInto: context)
        }
        entity.setValue(value.id, forKey: "id")
        entity.setValue(value.reminderID, forKey: "reminderID")
        entity.setValue(value.title, forKey: "title")
        if entity.entity.attributesByName["taskTypeListIdentifier"] != nil {
            entity.setValue(value.taskTypeListIdentifier, forKey: "taskTypeListIdentifier")
            entity.setValue(value.taskTypeListName, forKey: "taskTypeListName")
        }
        entity.setValue(value.state.rawValue, forKey: "stateRaw")
        entity.setValue(value.horizonKind.rawValue, forKey: "horizonKindRaw")
        entity.setValue(value.horizonDate, forKey: "horizonDate")
        entity.setValue(value.desiredAnchorsPerWeek, forKey: "desiredAnchorsPerWeek")
        entity.setValue(value.minimumFocusMinutes, forKey: "minimumFocusMinutes")
        entity.setValue(value.outcomeMode.rawValue, forKey: "outcomeModeRaw")
        entity.setValue(value.lastActiveWeekStart, forKey: "lastActiveWeekStart")
        entity.setValue(value.lastValidProgressAt, forKey: "lastValidProgressAt")
        entity.setValue(value.waitingSince, forKey: "waitingSince")
        entity.setValue(value.createdAt, forKey: "createdAt")
        entity.setValue(value.updatedAt, forKey: "updatedAt")
        return value
    }

    static func storedEffortMinutes(_ entity: NSManagedObject) -> Int? {
        guard entity.entity.attributesByName["effortMinutes"] != nil else { return nil }
        return (entity.value(forKey: "effortMinutes") as? NSNumber)?.intValue
    }

    /// Makes a task a must-be-done-by commitment: a target-date plan with its own effort. An
    /// existing plan keeps its weekly settings. Only TaskReminder's own data changes.
    @discardableResult
    func saveTargetPlan(for task: TaskItem, by date: Date, effortMinutes: Int?, now: Date = Date()) -> LongTermPlan? {
        let existing = plans.first { $0.reminderID == task.reminderID }
        let draft = LongTermPlanDraft(
            horizonKind: .targetDate, horizonDate: date,
            desiredAnchorsPerWeek: existing?.desiredAnchorsPerWeek ?? 2,
            minimumFocusMinutes: existing?.minimumFocusMinutes ?? 25,
            outcomeMode: existing?.outcomeMode ?? .milestone)
        do {
            guard let staged = try stagePlan(reminderID: task.reminderID, title: task.title,
                                             taskTypeListIdentifier: task.reminderListIdentifier,
                                             taskTypeListName: task.reminderListName, draft: draft, now: now) else {
                return nil
            }
            try coreDataStack.saveContextThrowing()
            try reload()
            guard setPlanEffort(planID: staged.id, minutes: effortMinutes, now: now) else {
                return plans.first { $0.id == staged.id }
            }
            return plans.first { $0.id == staged.id }
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return nil
        }
    }

    /// Puts a plan's own settings back as they were, for Undo after an edit.
    @discardableResult
    func restorePlan(_ plan: LongTermPlan, now: Date = Date()) -> Bool {
        let draft = LongTermPlanDraft(horizonKind: plan.horizonKind, horizonDate: plan.horizonDate,
                                      desiredAnchorsPerWeek: plan.desiredAnchorsPerWeek,
                                      minimumFocusMinutes: plan.minimumFocusMinutes, outcomeMode: plan.outcomeMode)
        do {
            guard let staged = try stagePlan(reminderID: plan.reminderID, title: plan.title,
                                             taskTypeListIdentifier: plan.taskTypeListIdentifier,
                                             taskTypeListName: plan.taskTypeListName, draft: draft, now: now) else {
                return false
            }
            try coreDataStack.saveContextThrowing()
            try reload()
            return setPlanEffort(planID: staged.id, minutes: plan.effortMinutes, now: now)
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    /// Removes a plan that has no focus blocks, such as one the Plan window just made. Plans with
    /// blocks are left alone.
    @discardableResult
    func deletePlanWithoutAnchors(id: UUID) -> Bool {
        guard !anchors.contains(where: { $0.planID == id }) else { return false }
        do {
            guard let entity = try findEntity("LongTermPlanEntity", id: id) else { return false }
            context.delete(entity)
            try coreDataStack.saveContextThrowing()
            try reload()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    /// Sets or clears a commitment's own effort estimate. Returns false when the plan is missing
    /// or the store predates the field. Nothing is written to Reminders.
    @discardableResult
    func setPlanEffort(planID: UUID, minutes: Int?, now: Date = Date()) -> Bool {
        do {
            guard let entity = try findEntity("LongTermPlanEntity", id: planID),
                  entity.entity.attributesByName["effortMinutes"] != nil else { return false }
            entity.setValue(minutes.map { NSNumber(value: max($0, 0)) }, forKey: "effortMinutes")
            entity.setValue(now, forKey: "updatedAt")
            try coreDataStack.saveContextThrowing()
            try reload()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    func didCommitStagedChanges() {
        do {
            try reload()
            markAnchorsNeedingReplan()
        } catch {
            calendarError = error.localizedDescription
        }
    }

    static func refreshPlanTaskTypes(
        in context: NSManagedObjectContext,
        tasks: [TaskItem]
    ) throws -> Bool {
        guard context.persistentStoreCoordinator?.managedObjectModel
            .entitiesByName["LongTermPlanEntity"]?
            .attributesByName["taskTypeListIdentifier"] != nil else {
            return false
        }
        let tasksByReminderID = Dictionary(
            uniqueKeysWithValues: tasks.map { ($0.reminderID, $0) }
        )
        let request = NSFetchRequest<NSManagedObject>(entityName: "LongTermPlanEntity")
        var changed = false
        for entity in try context.fetch(request) {
            guard let reminderID = entity.value(forKey: "reminderID") as? String,
                  let task = tasksByReminderID[reminderID] else { continue }
            let oldID = entity.value(forKey: "taskTypeListIdentifier") as? String
            let oldName = entity.value(forKey: "taskTypeListName") as? String
            guard oldID != task.reminderListIdentifier ||
                    oldName != task.reminderListName ||
                    entity.value(forKey: "title") as? String != task.title else {
                continue
            }
            entity.setValue(task.reminderListIdentifier, forKey: "taskTypeListIdentifier")
            entity.setValue(task.reminderListName, forKey: "taskTypeListName")
            entity.setValue(task.title, forKey: "title")
            entity.setValue(Date(), forKey: "updatedAt")
            changed = true
        }
        return changed
    }

    @discardableResult
    func markPlanCompleted(reminderID: String, now: Date = Date()) -> Bool {
        do {
            let request = NSFetchRequest<NSManagedObject>(entityName: "LongTermPlanEntity")
            request.predicate = NSPredicate(format: "reminderID == %@", reminderID)
            request.fetchLimit = 1
            guard let entity = try context.fetch(request).first else { return false }
            if entity.value(forKey: "stateRaw") as? String == LongTermPlanState.completed.rawValue {
                return false
            }
            entity.setValue(LongTermPlanState.completed.rawValue, forKey: "stateRaw")
            entity.setValue(now, forKey: "updatedAt")
            try coreDataStack.saveContextThrowing()
            try reload()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func saveAvailabilityBlock(_ block: AvailabilityBlock) -> Bool {
        guard !block.taskTypeListIDs.isEmpty else {
            calendarError = "Choose at least one Task Type."
            return false
        }
        do {
            let entity = try findEntity("AvailabilityBlockEntity", id: block.id)
                ?? insertEntity("AvailabilityBlockEntity")
            var value = block
            value.updatedAt = Date()
            apply(value, to: entity)
            try coreDataStack.saveContextThrowing()
            try reload()
            markAnchorsNeedingReplan()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func deleteAvailabilityBlock(id: UUID) -> Bool {
        do {
            if let entity = try findEntity("AvailabilityBlockEntity", id: id) {
                context.delete(entity)
                try coreDataStack.saveContextThrowing()
            }
            try reload()
            markAnchorsNeedingReplan()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func saveScheduleEvent(
        _ event: ScheduleEvent,
        scope: RecurringEditScope = .allEvents,
        occurrenceStartDate: Date? = nil
    ) -> Bool {
        do {
            let existing = try findEntity("ScheduleEventEntity", id: event.id)
            let entity = try existing ?? insertEntity("ScheduleEventEntity")
            var desired = event
            desired.updatedAt = Date()
            let occurrence: Date?
            if let existing,
               (try mapScheduleEvent(existing)).recurrence == .weekly,
               scope != .allEvents {
                guard let occurrenceStartDate else { throw LongTermStoreError.missingOccurrence }
                occurrence = occurrenceStartDate
                for prior in try fetchEntities("ScheduleEventExceptionEntity") where
                    prior.value(forKey: "scheduleEventID") as? UUID == event.id &&
                    prior.value(forKey: "originalStartDate") as? Date == occurrenceStartDate {
                    context.delete(prior)
                }
                let exception = ScheduleEventException(
                    id: UUID(),
                    scheduleEventID: event.id,
                    originalStartDate: occurrenceStartDate,
                    kind: scope == .thisEvent ? .override : .futureSeriesSplit,
                    replacementStartDate: desired.startDate,
                    replacementEndDate: desired.endDate,
                    replacementTitle: desired.title,
                    createdAt: Date()
                )
                apply(exception, to: try insertEntity("ScheduleEventExceptionEntity"))
            } else {
                occurrence = nil
                apply(desired, to: entity)
            }
            _ = try SyncOperationStore(context: context).enqueue(
                coalescingKey: SyncOperationKey.scheduleCalendar(event.id, occurrence: occurrence),
                targetID: event.id.uuidString,
                payload: .scheduleEventProjection(
                    ScheduleEventProjectionSyncPayload(
                        event: desired,
                        editScope: occurrence == nil ? .allEvents : scope,
                        occurrenceStartDate: occurrence
                    )
                )
            )
            try coreDataStack.saveContextThrowing()
            try reload()
            ExternalSyncReconciler.shared.calendarOperationRecorded()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func deleteScheduleEvent(
        id: UUID,
        scope: RecurringEditScope = .allEvents,
        occurrenceStartDate: Date? = nil
    ) -> Bool {
        do {
            guard let entity = try findEntity("ScheduleEventEntity", id: id) else { return true }
            let event = try mapScheduleEvent(entity)
            let occurrence: Date?
            if scope != .allEvents && event.recurrence == .weekly {
                guard let occurrenceStartDate else { throw LongTermStoreError.missingOccurrence }
                occurrence = occurrenceStartDate
            } else {
                occurrence = nil
            }
            let operations = SyncOperationStore(context: context)
            if occurrence == nil { try operations.discardScheduleOccurrenceOperations(for: id) }
            _ = try operations.enqueue(
                coalescingKey: SyncOperationKey.scheduleCalendar(id, occurrence: occurrence),
                targetID: id.uuidString,
                payload: .scheduleEventDelete(
                    ScheduleEventDeleteSyncPayload(
                        scheduleEventID: id,
                        calendarEventID: event.calendarEventID,
                        stableIdentity: event.stableIdentity,
                        editScope: occurrence == nil ? .allEvents : scope,
                        occurrenceStartDate: occurrence
                    )
                )
            )
            if let originalStart = occurrence {
                for prior in try fetchEntities("ScheduleEventExceptionEntity") where
                    prior.value(forKey: "scheduleEventID") as? UUID == id &&
                    prior.value(forKey: "originalStartDate") as? Date == originalStart {
                    context.delete(prior)
                }
                let exception = ScheduleEventException(
                    id: UUID(),
                    scheduleEventID: id,
                    originalStartDate: originalStart,
                    kind: scope == .thisEvent ? .cancelled : .cancelledFuture,
                    createdAt: Date()
                )
                apply(exception, to: try insertEntity("ScheduleEventExceptionEntity"))
            } else {
                context.delete(entity)
                for exceptionEntity in try fetchEntities("ScheduleEventExceptionEntity") where
                    exceptionEntity.value(forKey: "scheduleEventID") as? UUID == id {
                    context.delete(exceptionEntity)
                }
            }
            try coreDataStack.saveContextThrowing()
            try reload()
            ExternalSyncReconciler.shared.calendarOperationRecorded()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func saveWeek(
        commitments: [LongTermWeekCommitment],
        anchors newAnchors: [LongTermAnchor],
        updateActivePool: Bool = true
    ) -> Bool {
        do {
            let dates = newAnchors.map { Calendar.current.startOfDay(for: $0.startDate) }
            guard Set(dates).count == dates.count else { throw LongTermStoreError.duplicateAnchorDay }
            // Applying a week again would add a second set of sessions or reset existing ones.
            let savedWeeks = try fetchEntities("LongTermWeekEntity").map(mapWeek)
            guard !commitments.contains(where: {
                LongTermPlanningRules.isWeekPlanned(starting: $0.weekStart, in: savedWeeks)
            }) else { throw LongTermPlanningError.weekAlreadyPlanned }
            let selectedPlanIDs = Set(commitments.filter(\.isActive).map(\.planID))
            let planEntities = try fetchEntities("LongTermPlanEntity")
            for entity in updateActivePool ? planEntities : [] {
                guard let planID = entity.value(forKey: "id") as? UUID,
                      let stateRaw = entity.value(forKey: "stateRaw") as? String,
                      stateRaw != LongTermPlanState.completed.rawValue,
                      stateRaw != LongTermPlanState.paused.rawValue else { continue }
                if selectedPlanIDs.contains(planID) {
                    entity.setValue(LongTermPlanState.active.rawValue, forKey: "stateRaw")
                    entity.setValue(commitments.first(where: { $0.planID == planID })?.weekStart, forKey: "lastActiveWeekStart")
                    entity.setValue(Date(), forKey: "waitingSince")
                } else {
                    entity.setValue(LongTermPlanState.backlog.rawValue, forKey: "stateRaw")
                }
                entity.setValue(Date(), forKey: "updatedAt")
            }
            for commitment in commitments {
                let entity = try findEntity("LongTermWeekEntity", id: commitment.id)
                    ?? insertEntity("LongTermWeekEntity")
                apply(commitment, to: entity)
            }
            for anchor in newAnchors {
                let entity = try findEntity("LongTermAnchorEntity", id: anchor.id)
                    ?? insertEntity("LongTermAnchorEntity")
                apply(anchor, to: entity)
                _ = try SyncOperationStore(context: context).enqueue(
                    coalescingKey: SyncOperationKey.longTermAnchorCalendar(anchor.id),
                    targetID: anchor.id.uuidString,
                    payload: .longTermAnchorProjection(
                        LongTermAnchorProjectionSyncPayload(anchor: anchor)
                    )
                )
            }
            try coreDataStack.saveContextThrowing()
            try reload()
            ExternalSyncReconciler.shared.calendarOperationRecorded()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func saveAnchor(_ anchor: LongTermAnchor, projectToCalendar: Bool = true) -> Bool {
        do {
            let entity = try findEntity("LongTermAnchorEntity", id: anchor.id)
                ?? insertEntity("LongTermAnchorEntity")
            apply(anchor, to: entity)
            if projectToCalendar {
                _ = try SyncOperationStore(context: context).enqueue(
                    coalescingKey: SyncOperationKey.longTermAnchorCalendar(anchor.id),
                    targetID: anchor.id.uuidString,
                    payload: .longTermAnchorProjection(
                        LongTermAnchorProjectionSyncPayload(anchor: anchor)
                    )
                )
            }
            try coreDataStack.saveContextThrowing()
            try reload()
            if projectToCalendar { ExternalSyncReconciler.shared.calendarOperationRecorded() }
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    /// Deletes one focus block and its calendar event. Week commitments are left as they are.
    @discardableResult
    func deleteAnchor(_ anchor: LongTermAnchor) -> Bool {
        do {
            guard let entity = try findEntity("LongTermAnchorEntity", id: anchor.id) else { return false }
            context.delete(entity)
            _ = try SyncOperationStore(context: context).enqueue(
                coalescingKey: SyncOperationKey.longTermAnchorCalendar(anchor.id),
                targetID: anchor.id.uuidString,
                payload: .longTermAnchorDelete(LongTermAnchorDeleteSyncPayload(
                    anchorID: anchor.id, calendarEventID: anchor.calendarEventID, stableIdentity: anchor.stableIdentity)))
            try coreDataStack.saveContextThrowing()
            try reload()
            ExternalSyncReconciler.shared.calendarOperationRecorded()
            return true
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
            return false
        }
    }

    func setExternalCalendarEvents(_ events: [CalendarEventSnapshot], error: Error? = nil) {
        externalCalendarEvents = events.filter { !$0.isOwnedSchedule && !$0.isOwnedAnchor }
        calendarError = error?.localizedDescription
    }

    func hasPendingCalendarIntent(coalescingKey: String) -> Bool {
        (try? SyncOperationStore(context: context).fetch(coalescingKey: coalescingKey)) != nil
    }

    func hasPendingScheduleIntent(id: UUID) -> Bool {
        let operations = try? SyncOperationStore(context: context).scheduleOperations(for: id)
        return operations?.isEmpty != true
    }

    func importExternalScheduleChange(id: UUID, snapshot: CalendarEventSnapshot?) {
        do {
            guard !hasPendingScheduleIntent(id: id),
                  let entity = try findEntity("ScheduleEventEntity", id: id) else { return }
            guard let snapshot else {
                // Schedule events are app-owned; an external Calendar deletion is authoritative.
                context.delete(entity)
                try coreDataStack.saveContextThrowing()
                try reload()
                return
            }
            var value = try mapScheduleEvent(entity)
            // A readback of a later occurrence cannot establish a new start for the series.
            if value.recurrence == .weekly && snapshot.startDate != value.startDate { return }
            value.title = snapshot.title
            value.location = snapshot.location ?? ""
            value.notes = Self.userNotes(fromOwnedNotes: snapshot.notes)
            value.startDate = snapshot.startDate
            value.endDate = snapshot.endDate
            value.isAllDay = snapshot.isAllDay
            value.calendarEventID = snapshot.eventID
            value.updatedAt = Date()
            apply(value, to: entity)
            try coreDataStack.saveContextThrowing()
            try reload()
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
        }
    }

    func importExternalAnchorChange(id: UUID, snapshot: CalendarEventSnapshot?) {
        do {
            guard !hasPendingCalendarIntent(coalescingKey: SyncOperationKey.longTermAnchorCalendar(id)),
                  let entity = try findEntity("LongTermAnchorEntity", id: id) else { return }
            var value = try mapAnchor(entity)
            if let snapshot {
                if value.startDate != snapshot.startDate || value.endDate != snapshot.endDate { value.isManuallyScheduled = true }
                value.startDate = snapshot.startDate
                value.endDate = snapshot.endDate
                value.calendarEventID = snapshot.eventID
                if value.state == .needsReplan { value.state = .planned }
            } else {
                // Unlike a class, an Anchor remains a local commitment after external deletion.
                // Deleting an old event must not erase what happened in that session.
                if [.valid, .completed, .missed].contains(value.state) {
                    guard value.calendarEventID != nil else { return }
                } else {
                    value.state = .needsReplan
                }
                value.calendarEventID = nil
            }
            value.updatedAt = Date()
            apply(value, to: entity)
            try coreDataStack.saveContextThrowing()
            try reload()
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
        }
    }

    private func fetchEntities(_ name: String) throws -> [NSManagedObject] {
        try context.fetch(NSFetchRequest<NSManagedObject>(entityName: name))
    }

    private func hasEntity(_ name: String) -> Bool {
        context.persistentStoreCoordinator?.managedObjectModel.entitiesByName[name] != nil
    }

    private func findEntity(_ name: String, id: UUID) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: name)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func insertEntity(_ name: String) throws -> NSManagedObject {
        guard let description = NSEntityDescription.entity(forEntityName: name, in: context) else {
            throw LongTermStoreError.missingEntity(name)
        }
        return NSManagedObject(entity: description, insertInto: context)
    }

    private func apply(_ block: AvailabilityBlock, to entity: NSManagedObject) {
        entity.setValue(block.id, forKey: "id")
        entity.setValue(block.startDate, forKey: "startDate")
        entity.setValue(block.endDate, forKey: "endDate")
        entity.setValue(try? encoder.encode(block.taskTypeListIDs), forKey: "taskTypeListIDsData")
        entity.setValue(block.recurrence.rawValue, forKey: "recurrenceRaw")
        entity.setValue(try? encoder.encode(block.weekdays), forKey: "weekdaysData")
        entity.setValue(block.recurrenceEndDate, forKey: "recurrenceEndDate")
        entity.setValue(block.createdAt, forKey: "createdAt")
        entity.setValue(block.updatedAt, forKey: "updatedAt")
    }

    private func mapAvailabilityBlock(_ entity: NSManagedObject) throws -> AvailabilityBlock {
        guard let id = entity.value(forKey: "id") as? UUID,
              let startDate = entity.value(forKey: "startDate") as? Date,
              let endDate = entity.value(forKey: "endDate") as? Date,
              let listData = entity.value(forKey: "taskTypeListIDsData") as? Data,
              let listIDs = try? decoder.decode(Set<String>.self, from: listData) else {
            throw LongTermStoreError.malformedEntity("AvailabilityBlock")
        }
        let weekdayData = entity.value(forKey: "weekdaysData") as? Data
        return AvailabilityBlock(
            id: id,
            startDate: startDate,
            endDate: endDate,
            taskTypeListIDs: listIDs,
            recurrence: (entity.value(forKey: "recurrenceRaw") as? String)
                .flatMap(AvailabilityRecurrence.init(rawValue:)) ?? .oneDate,
            weekdays: weekdayData.flatMap {
                try? decoder.decode(Set<Weekday>.self, from: $0)
            } ?? [],
            recurrenceEndDate: entity.value(forKey: "recurrenceEndDate") as? Date,
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date(),
            updatedAt: entity.value(forKey: "updatedAt") as? Date ?? Date()
        )
    }

    private func apply(_ event: ScheduleEvent, to entity: NSManagedObject) {
        entity.setValue(event.id, forKey: "id")
        entity.setValue(event.title, forKey: "title")
        entity.setValue(event.location, forKey: "location")
        entity.setValue(event.notes, forKey: "notes")
        entity.setValue(event.colorHex, forKey: "colorHex")
        entity.setValue(event.startDate, forKey: "startDate")
        entity.setValue(event.endDate, forKey: "endDate")
        entity.setValue(event.isAllDay, forKey: "isAllDay")
        entity.setValue(event.recurrence.rawValue, forKey: "recurrenceRaw")
        entity.setValue(try? encoder.encode(event.weekdays), forKey: "weekdaysData")
        entity.setValue(event.recurrenceEndDate, forKey: "recurrenceEndDate")
        entity.setValue(event.alertOffsetMinutes, forKey: "alertOffsetMinutes")
        entity.setValue(event.calendarEventID, forKey: "calendarEventID")
        entity.setValue(event.stableIdentity, forKey: "stableIdentity")
        entity.setValue(event.createdAt, forKey: "createdAt")
        entity.setValue(event.updatedAt, forKey: "updatedAt")
    }

    private func mapScheduleEvent(_ entity: NSManagedObject) throws -> ScheduleEvent {
        guard let id = entity.value(forKey: "id") as? UUID,
              let title = entity.value(forKey: "title") as? String,
              let start = entity.value(forKey: "startDate") as? Date,
              let end = entity.value(forKey: "endDate") as? Date else {
            throw LongTermStoreError.malformedEntity("ScheduleEvent")
        }
        let weekdayData = entity.value(forKey: "weekdaysData") as? Data
        return ScheduleEvent(
            id: id,
            title: title,
            location: entity.value(forKey: "location") as? String ?? "",
            notes: entity.value(forKey: "notes") as? String ?? "",
            colorHex: entity.value(forKey: "colorHex") as? String ?? "#5B8DEF",
            startDate: start,
            endDate: end,
            isAllDay: (entity.value(forKey: "isAllDay") as? NSNumber)?.boolValue ?? false,
            recurrence: (entity.value(forKey: "recurrenceRaw") as? String)
                .flatMap(ScheduleRecurrence.init(rawValue:)) ?? .none,
            weekdays: weekdayData.flatMap { try? decoder.decode(Set<Weekday>.self, from: $0) } ?? [],
            recurrenceEndDate: entity.value(forKey: "recurrenceEndDate") as? Date,
            alertOffsetMinutes: (entity.value(forKey: "alertOffsetMinutes") as? NSNumber)?.intValue,
            calendarEventID: entity.value(forKey: "calendarEventID") as? String,
            stableIdentity: entity.value(forKey: "stableIdentity") as? String,
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date(),
            updatedAt: entity.value(forKey: "updatedAt") as? Date ?? Date()
        )
    }

    private func apply(_ exception: ScheduleEventException, to entity: NSManagedObject) {
        entity.setValue(exception.id, forKey: "id")
        entity.setValue(exception.scheduleEventID, forKey: "scheduleEventID")
        entity.setValue(exception.originalStartDate, forKey: "originalStartDate")
        entity.setValue(exception.kind.rawValue, forKey: "kindRaw")
        entity.setValue(exception.replacementStartDate, forKey: "replacementStartDate")
        entity.setValue(exception.replacementEndDate, forKey: "replacementEndDate")
        entity.setValue(exception.replacementTitle, forKey: "replacementTitle")
        entity.setValue(exception.createdAt, forKey: "createdAt")
    }

    private func mapScheduleException(_ entity: NSManagedObject) throws -> ScheduleEventException {
        guard let id = entity.value(forKey: "id") as? UUID,
              let scheduleEventID = entity.value(forKey: "scheduleEventID") as? UUID,
              let originalStartDate = entity.value(forKey: "originalStartDate") as? Date,
              let kindRaw = entity.value(forKey: "kindRaw") as? String,
              let kind = ScheduleExceptionKind(rawValue: kindRaw) else {
            throw LongTermStoreError.malformedEntity("ScheduleEventException")
        }
        return ScheduleEventException(
            id: id,
            scheduleEventID: scheduleEventID,
            originalStartDate: originalStartDate,
            kind: kind,
            replacementStartDate: entity.value(forKey: "replacementStartDate") as? Date,
            replacementEndDate: entity.value(forKey: "replacementEndDate") as? Date,
            replacementTitle: entity.value(forKey: "replacementTitle") as? String,
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date()
        )
    }

    private func apply(_ plan: LongTermPlan, to entity: NSManagedObject) {
        entity.setValue(plan.id, forKey: "id")
        entity.setValue(plan.reminderID, forKey: "reminderID")
        entity.setValue(plan.title, forKey: "title")
        if entity.entity.attributesByName["taskTypeListIdentifier"] != nil {
            entity.setValue(plan.taskTypeListIdentifier, forKey: "taskTypeListIdentifier")
            entity.setValue(plan.taskTypeListName, forKey: "taskTypeListName")
        }
        entity.setValue(plan.state.rawValue, forKey: "stateRaw")
        entity.setValue(plan.horizonKind.rawValue, forKey: "horizonKindRaw")
        entity.setValue(plan.horizonDate, forKey: "horizonDate")
        entity.setValue(plan.desiredAnchorsPerWeek, forKey: "desiredAnchorsPerWeek")
        entity.setValue(plan.minimumFocusMinutes, forKey: "minimumFocusMinutes")
        entity.setValue(plan.outcomeMode.rawValue, forKey: "outcomeModeRaw")
        entity.setValue(plan.lastActiveWeekStart, forKey: "lastActiveWeekStart")
        entity.setValue(plan.lastValidProgressAt, forKey: "lastValidProgressAt")
        entity.setValue(plan.waitingSince, forKey: "waitingSince")
        entity.setValue(plan.createdAt, forKey: "createdAt")
        entity.setValue(plan.updatedAt, forKey: "updatedAt")
    }

    private func mapPlan(_ entity: NSManagedObject) throws -> LongTermPlan {
        guard let id = entity.value(forKey: "id") as? UUID,
              let reminderID = entity.value(forKey: "reminderID") as? String,
              let title = entity.value(forKey: "title") as? String,
              let horizon = entity.value(forKey: "horizonDate") as? Date else {
            throw LongTermStoreError.malformedEntity("LongTermPlan")
        }
        return LongTermPlan(
            id: id,
            reminderID: reminderID,
            title: title,
            taskTypeListIdentifier: entity.entity.attributesByName["taskTypeListIdentifier"] == nil
                ? nil : entity.value(forKey: "taskTypeListIdentifier") as? String,
            taskTypeListName: entity.entity.attributesByName["taskTypeListName"] == nil
                ? nil : entity.value(forKey: "taskTypeListName") as? String,
            state: (entity.value(forKey: "stateRaw") as? String)
                .flatMap(LongTermPlanState.init(rawValue:)) ?? .backlog,
            horizonKind: (entity.value(forKey: "horizonKindRaw") as? String)
                .flatMap(LongTermHorizonKind.init(rawValue:)) ?? .reviewDate,
            horizonDate: horizon,
            desiredAnchorsPerWeek: (entity.value(forKey: "desiredAnchorsPerWeek") as? NSNumber)?.intValue ?? 2,
            minimumFocusMinutes: (entity.value(forKey: "minimumFocusMinutes") as? NSNumber)?.intValue ?? 25,
            outcomeMode: (entity.value(forKey: "outcomeModeRaw") as? String)
                .flatMap(LongTermOutcomeMode.init(rawValue:)) ?? .milestone,
            lastActiveWeekStart: entity.value(forKey: "lastActiveWeekStart") as? Date,
            lastValidProgressAt: entity.value(forKey: "lastValidProgressAt") as? Date,
            waitingSince: entity.value(forKey: "waitingSince") as? Date ?? Date(),
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date(),
            updatedAt: entity.value(forKey: "updatedAt") as? Date ?? Date(),
            effortMinutes: Self.storedEffortMinutes(entity)
        )
    }

    private func apply(_ week: LongTermWeekCommitment, to entity: NSManagedObject) {
        entity.setValue(week.id, forKey: "id")
        entity.setValue(week.planID, forKey: "planID")
        entity.setValue(week.weekStart, forKey: "weekStart")
        entity.setValue(week.isActive, forKey: "isActive")
        entity.setValue(week.allocatedAnchorCount, forKey: "allocatedAnchorCount")
        entity.setValue(week.progressBaseline, forKey: "progressBaseline")
        entity.setValue(week.outcomeMode.rawValue, forKey: "outcomeModeRaw")
        entity.setValue(week.isConfirmed, forKey: "isConfirmed")
        entity.setValue(week.obstacleNote, forKey: "obstacleNote")
        entity.setValue(week.createdAt, forKey: "createdAt")
        entity.setValue(week.updatedAt, forKey: "updatedAt")
    }

    private func mapWeek(_ entity: NSManagedObject) throws -> LongTermWeekCommitment {
        guard let id = entity.value(forKey: "id") as? UUID,
              let planID = entity.value(forKey: "planID") as? UUID,
              let weekStart = entity.value(forKey: "weekStart") as? Date else {
            throw LongTermStoreError.malformedEntity("LongTermWeek")
        }
        return LongTermWeekCommitment(
            id: id,
            planID: planID,
            weekStart: weekStart,
            isActive: (entity.value(forKey: "isActive") as? NSNumber)?.boolValue ?? true,
            allocatedAnchorCount: (entity.value(forKey: "allocatedAnchorCount") as? NSNumber)?.intValue ?? 0,
            progressBaseline: (entity.value(forKey: "progressBaseline") as? NSNumber)?.doubleValue ?? 0,
            outcomeMode: (entity.value(forKey: "outcomeModeRaw") as? String)
                .flatMap(LongTermOutcomeMode.init(rawValue:)) ?? .milestone,
            isConfirmed: (entity.value(forKey: "isConfirmed") as? NSNumber)?.boolValue ?? false,
            obstacleNote: entity.value(forKey: "obstacleNote") as? String,
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date(),
            updatedAt: entity.value(forKey: "updatedAt") as? Date ?? Date()
        )
    }

    private func apply(_ anchor: LongTermAnchor, to entity: NSManagedObject) {
        entity.setValue(anchor.id, forKey: "id")
        entity.setValue(anchor.planID, forKey: "planID")
        entity.setValue(anchor.weekCommitmentID, forKey: "weekCommitmentID")
        entity.setValue(anchor.reminderID, forKey: "reminderID")
        entity.setValue(anchor.title, forKey: "title")
        entity.setValue(anchor.startDate, forKey: "startDate")
        entity.setValue(anchor.endDate, forKey: "endDate")
        entity.setValue(anchor.state.rawValue, forKey: "stateRaw")
        entity.setValue(anchor.recoveryOfAnchorID, forKey: "recoveryOfAnchorID")
        entity.setValue(anchor.calendarEventID, forKey: "calendarEventID")
        entity.setValue(anchor.stableIdentity, forKey: "stableIdentity")
        entity.setValue(anchor.reminderCount, forKey: "reminderCount")
        entity.setValue(anchor.lastReminderAt, forKey: "lastReminderAt")
        entity.setValue(anchor.activeSeconds, forKey: "activeSeconds")
        entity.setValue(anchor.progressBaseline, forKey: "progressBaseline")
        entity.setValue(anchor.progressAfter, forKey: "progressAfter")
        entity.setValue(anchor.milestoneEvidence, forKey: "milestoneEvidence")
        entity.setValue(try? encoder.encode(anchor.sessionDedupeKeys), forKey: "sessionDedupeKeysData")
        if entity.entity.attributesByName["isManuallyScheduled"] != nil {
            entity.setValue(anchor.isManuallyScheduled, forKey: "isManuallyScheduled")
        }
        entity.setValue(anchor.createdAt, forKey: "createdAt")
        entity.setValue(anchor.updatedAt, forKey: "updatedAt")
    }

    private func mapAnchor(_ entity: NSManagedObject) throws -> LongTermAnchor {
        guard let id = entity.value(forKey: "id") as? UUID,
              let planID = entity.value(forKey: "planID") as? UUID,
              let weekID = entity.value(forKey: "weekCommitmentID") as? UUID,
              let reminderID = entity.value(forKey: "reminderID") as? String,
              let title = entity.value(forKey: "title") as? String,
              let start = entity.value(forKey: "startDate") as? Date,
              let end = entity.value(forKey: "endDate") as? Date else {
            throw LongTermStoreError.malformedEntity("LongTermAnchor")
        }
        let keysData = entity.value(forKey: "sessionDedupeKeysData") as? Data
        return LongTermAnchor(
            id: id,
            planID: planID,
            weekCommitmentID: weekID,
            reminderID: reminderID,
            title: title,
            startDate: start,
            endDate: end,
            state: (entity.value(forKey: "stateRaw") as? String)
                .flatMap(LongTermAnchorState.init(rawValue:)) ?? .planned,
            recoveryOfAnchorID: entity.value(forKey: "recoveryOfAnchorID") as? UUID,
            calendarEventID: entity.value(forKey: "calendarEventID") as? String,
            stableIdentity: entity.value(forKey: "stableIdentity") as? String,
            reminderCount: (entity.value(forKey: "reminderCount") as? NSNumber)?.intValue ?? 0,
            lastReminderAt: entity.value(forKey: "lastReminderAt") as? Date,
            activeSeconds: (entity.value(forKey: "activeSeconds") as? NSNumber)?.doubleValue ?? 0,
            progressBaseline: (entity.value(forKey: "progressBaseline") as? NSNumber)?.doubleValue ?? 0,
            progressAfter: (entity.value(forKey: "progressAfter") as? NSNumber)?.doubleValue,
            milestoneEvidence: entity.value(forKey: "milestoneEvidence") as? String,
            isManuallyScheduled: entity.entity.attributesByName["isManuallyScheduled"] == nil ? nil : entity.value(forKey: "isManuallyScheduled") as? Bool,
            sessionDedupeKeys: keysData.flatMap { try? decoder.decode(Set<String>.self, from: $0) } ?? [],
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date(),
            updatedAt: entity.value(forKey: "updatedAt") as? Date ?? Date()
        )
    }

    private static func userNotes(fromOwnedNotes notes: String?) -> String {
        guard let notes else { return "" }
        let parts = notes.components(separatedBy: "\n\n")
        return parts.count > 1 ? parts.dropFirst().joined(separator: "\n\n") : ""
    }

    private func markAnchorsNeedingReplan(now: Date = Date()) {
        let plansByID = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0) })
        var changed = false
        for anchor in anchors where
            anchor.isManuallyScheduled != true && anchor.startDate > now && (anchor.state == .planned || anchor.state == .started) {
            let remainsCovered = plansByID[anchor.planID]?.taskTypeListIdentifier.map {
                AvailabilityRules.covers(
                    DateInterval(start: anchor.startDate, end: anchor.endDate),
                    taskTypeListID: $0,
                    blocks: availabilityBlocks
                )
            } ?? false
            guard !remainsCovered,
                  let entity = try? findEntity("LongTermAnchorEntity", id: anchor.id) else {
                continue
            }
            entity.setValue(LongTermAnchorState.needsReplan.rawValue, forKey: "stateRaw")
            entity.setValue(now, forKey: "updatedAt")
            changed = true
        }
        guard changed else { return }
        do {
            try coreDataStack.saveContextThrowing()
            try reload()
        } catch {
            context.rollback()
            calendarError = error.localizedDescription
        }
    }
}
