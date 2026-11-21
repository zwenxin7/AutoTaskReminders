import Foundation
import CoreData

enum SyncOperationStoreError: LocalizedError {
    case missingEntity
    case malformedRecord(String)
    case payloadKindMismatch(stored: SyncOperationKind, payload: SyncOperationKind)

    var errorDescription: String? {
        switch self {
        case .missingEntity:
            return "SyncOperationEntity is not present in the active Core Data model."
        case .malformedRecord(let field):
            return "A durable sync operation has an invalid or missing \(field)."
        case .payloadKindMismatch(let stored, let payload):
            return "The stored sync kind \(stored.rawValue) does not match payload kind \(payload.rawValue)."
        }
    }
}

/// A context-bound outbox store. Methods mutate only the supplied context and never save it,
/// allowing callers to persist local state and external intent in one Core Data transaction.
final class SyncOperationStore {
    static let entityName = "SyncOperationEntity"

    let context: NSManagedObjectContext
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(
        context: NSManagedObjectContext,
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder()
    ) {
        self.context = context
        self.encoder = encoder
        self.decoder = decoder
    }

    @discardableResult
    func enqueue(
        coalescingKey: String,
        targetID: String,
        payload: SyncOperationPayload,
        now: Date = Date()
    ) throws -> SyncOperationRecord {
        if let existing = try fetchEntity(coalescingKey: coalescingKey) {
            if try shouldKeepExistingDelete(existing, insteadOf: payload) {
                return try map(existing)
            }

            let generation = try requiredInt64(existing, key: "generation")
            let payloadData = try encoder.encode(payload)
            apply(
                payload: payload,
                payloadData: payloadData,
                coalescingKey: coalescingKey,
                targetID: targetID,
                generation: generation + 1,
                createdAt: existing.value(forKey: "createdAt") as? Date ?? now,
                now: now,
                to: existing
            )
            return try map(existing)
        }

        let payloadData = try encoder.encode(payload)
        guard let description = NSEntityDescription.entity(
            forEntityName: Self.entityName,
            in: context
        ) else {
            throw SyncOperationStoreError.missingEntity
        }
        let entity = NSManagedObject(entity: description, insertInto: context)
        entity.setValue(UUID(), forKey: "id")
        apply(
            payload: payload,
            payloadData: payloadData,
            coalescingKey: coalescingKey,
            targetID: targetID,
            generation: 1,
            createdAt: now,
            now: now,
            to: entity
        )
        return try map(entity)
    }

    func fetchAll() throws -> [SyncOperationRecord] {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        request.sortDescriptors = [
            NSSortDescriptor(key: "createdAt", ascending: true),
            NSSortDescriptor(key: "id", ascending: true)
        ]
        return try context.fetch(request).map(map)
    }

    func fetch(id: UUID) throws -> SyncOperationRecord? {
        try fetchEntity(id: id).map(map)
    }

    func fetch(coalescingKey: String) throws -> SyncOperationRecord? {
        try fetchEntity(coalescingKey: coalescingKey).map(map)
    }

    func scheduleOperations(for id: UUID) throws -> [SyncOperationRecord] {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        request.predicate = NSPredicate(
            format: "targetID == %@ AND kindRaw IN %@", id.uuidString,
            [SyncOperationKind.scheduleEventProjection.rawValue, SyncOperationKind.scheduleEventDelete.rawValue]
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "createdAt", ascending: true),
            NSSortDescriptor(key: "id", ascending: true)
        ]
        return try context.fetch(request).map(map)
    }

    func discardScheduleOccurrenceOperations(for id: UUID) throws {
        for operation in try scheduleOperations(for: id) where operation.payload.scheduleOccurrence != nil {
            if let entity = try fetchEntity(id: operation.id) { context.delete(entity) }
        }
    }

    func fetchDue(now: Date = Date(), limit: Int? = nil) throws -> [SyncOperationRecord] {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        request.predicate = NSPredicate(
            format: "stateRaw == %@ AND (nextAttemptAt == nil OR nextAttemptAt <= %@)",
            SyncOperationState.pending.rawValue,
            now as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "nextAttemptAt", ascending: true),
            NSSortDescriptor(key: "createdAt", ascending: true)
        ]
        if let limit { request.fetchLimit = limit }
        return try context.fetch(request).map(map)
    }

    @discardableResult
    func markInFlight(
        id: UUID,
        expectedGeneration: Int64,
        now: Date = Date()
    ) throws -> SyncOperationRecord? {
        guard let entity = try fetchEntity(id: id) else {
            return nil
        }
        guard try requiredInt64(entity, key: "generation") == expectedGeneration else { return nil }
        entity.setValue(SyncOperationState.inFlight.rawValue, forKey: "stateRaw")
        entity.setValue(now, forKey: "inFlightAt")
        entity.setValue(now, forKey: "updatedAt")
        entity.setValue(nil, forKey: "nextAttemptAt")
        return try map(entity)
    }

    /// Deletes only the generation that was actually verified. A newer desired state is kept.
    @discardableResult
    func acknowledge(id: UUID, generation: Int64) throws -> Bool {
        guard let entity = try fetchEntity(id: id) else {
            return false
        }
        guard try requiredInt64(entity, key: "generation") == generation else { return false }
        context.delete(entity)
        return true
    }

    @discardableResult
    func markRetry(
        id: UUID,
        generation: Int64,
        error: String,
        nextAttemptAt: Date,
        now: Date = Date()
    ) throws -> SyncOperationRecord? {
        guard let entity = try fetchEntity(id: id) else {
            return nil
        }
        guard try requiredInt64(entity, key: "generation") == generation else { return nil }
        let attempts = try requiredInt64(entity, key: "attemptCount")
        entity.setValue(SyncOperationState.pending.rawValue, forKey: "stateRaw")
        entity.setValue(attempts + 1, forKey: "attemptCount")
        entity.setValue(nextAttemptAt, forKey: "nextAttemptAt")
        entity.setValue(nil, forKey: "inFlightAt")
        entity.setValue(error, forKey: "lastError")
        entity.setValue(now, forKey: "updatedAt")
        return try map(entity)
    }

    @discardableResult
    func markBlocked(
        id: UUID,
        generation: Int64,
        error: String,
        now: Date = Date()
    ) throws -> SyncOperationRecord? {
        guard let entity = try fetchEntity(id: id) else {
            return nil
        }
        guard try requiredInt64(entity, key: "generation") == generation else { return nil }
        entity.setValue(SyncOperationState.blocked.rawValue, forKey: "stateRaw")
        entity.setValue(nil, forKey: "nextAttemptAt")
        entity.setValue(nil, forKey: "inFlightAt")
        entity.setValue(error, forKey: "lastError")
        entity.setValue(now, forKey: "updatedAt")
        return try map(entity)
    }

    /// Records a read-only shadow validation mismatch without scheduling execution or changing
    /// retry accounting. The operation remains pending for a later launch, pull, or manual check.
    @discardableResult
    func recordDiscrepancy(
        id: UUID,
        generation: Int64,
        error: String,
        now: Date = Date()
    ) throws -> SyncOperationRecord? {
        guard let entity = try fetchEntity(id: id) else { return nil }
        guard try requiredInt64(entity, key: "generation") == generation else { return nil }
        entity.setValue(SyncOperationState.pending.rawValue, forKey: "stateRaw")
        entity.setValue(nil, forKey: "nextAttemptAt")
        entity.setValue(nil, forKey: "inFlightAt")
        entity.setValue(error, forKey: "lastError")
        entity.setValue(now, forKey: "updatedAt")
        return try map(entity)
    }

    @discardableResult
    func unblock(id: UUID, now: Date = Date()) throws -> SyncOperationRecord? {
        guard let entity = try fetchEntity(id: id) else { return nil }
        entity.setValue(SyncOperationState.pending.rawValue, forKey: "stateRaw")
        entity.setValue(nil, forKey: "nextAttemptAt")
        entity.setValue(nil, forKey: "inFlightAt")
        entity.setValue(nil, forKey: "lastError")
        entity.setValue(now, forKey: "updatedAt")
        return try map(entity)
    }

    /// Makes operations interrupted by process termination immediately eligible for replay.
    @discardableResult
    func recoverInFlight(now: Date = Date()) throws -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        request.predicate = NSPredicate(
            format: "stateRaw == %@",
            SyncOperationState.inFlight.rawValue
        )
        let entities = try context.fetch(request)
        for entity in entities {
            entity.setValue(SyncOperationState.pending.rawValue, forKey: "stateRaw")
            entity.setValue(nil, forKey: "nextAttemptAt")
            entity.setValue(nil, forKey: "inFlightAt")
            entity.setValue(now, forKey: "updatedAt")
        }
        return entities.count
    }

    func count(states: Set<SyncOperationState>? = nil) throws -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        if let states {
            request.predicate = NSPredicate(
                format: "stateRaw IN %@",
                states.map(\.rawValue)
            )
        }
        return try context.count(for: request)
    }

    private func apply(
        payload: SyncOperationPayload,
        payloadData: Data,
        coalescingKey: String,
        targetID: String,
        generation: Int64,
        createdAt: Date,
        now: Date,
        to entity: NSManagedObject
    ) {
        entity.setValue(coalescingKey, forKey: "coalescingKey")
        entity.setValue(targetID, forKey: "targetID")
        entity.setValue(payload.kind.rawValue, forKey: "kindRaw")
        entity.setValue(payloadData, forKey: "payloadData")
        entity.setValue(generation, forKey: "generation")
        entity.setValue(SyncOperationState.pending.rawValue, forKey: "stateRaw")
        entity.setValue(0, forKey: "attemptCount")
        entity.setValue(createdAt, forKey: "createdAt")
        entity.setValue(now, forKey: "updatedAt")
        entity.setValue(nil, forKey: "nextAttemptAt")
        entity.setValue(nil, forKey: "inFlightAt")
        entity.setValue(nil, forKey: "lastError")
    }

    private func shouldKeepExistingDelete(
        _ entity: NSManagedObject,
        insteadOf newPayload: SyncOperationPayload
    ) throws -> Bool {
        if case .scheduleEventProjection = newPayload,
           case .scheduleEventDelete(let deletion) = try map(entity).payload {
            return deletion.editScope == .allEvents
        }
        let dominancePairs: [SyncOperationKind: SyncOperationKind] = [
            .quickTodoCalendarProjection: .quickTodoCalendarDelete,
            .longTermAnchorProjection: .longTermAnchorDelete
        ]
        guard let dominantDelete = dominancePairs[newPayload.kind] else { return false }
        return try map(entity).kind == dominantDelete
    }

    private func fetchEntity(id: UUID) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func fetchEntity(coalescingKey: String) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: Self.entityName)
        request.predicate = NSPredicate(format: "coalescingKey == %@", coalescingKey)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func map(_ entity: NSManagedObject) throws -> SyncOperationRecord {
        guard let id = entity.value(forKey: "id") as? UUID else {
            throw SyncOperationStoreError.malformedRecord("id")
        }
        guard let coalescingKey = entity.value(forKey: "coalescingKey") as? String else {
            throw SyncOperationStoreError.malformedRecord("coalescingKey")
        }
        guard let targetID = entity.value(forKey: "targetID") as? String else {
            throw SyncOperationStoreError.malformedRecord("targetID")
        }
        guard let kindRaw = entity.value(forKey: "kindRaw") as? String,
              let kind = SyncOperationKind(rawValue: kindRaw) else {
            throw SyncOperationStoreError.malformedRecord("kindRaw")
        }
        guard let payloadData = entity.value(forKey: "payloadData") as? Data else {
            throw SyncOperationStoreError.malformedRecord("payloadData")
        }
        let payload = try decoder.decode(SyncOperationPayload.self, from: payloadData)
        guard payload.kind == kind else {
            throw SyncOperationStoreError.payloadKindMismatch(stored: kind, payload: payload.kind)
        }
        guard let stateRaw = entity.value(forKey: "stateRaw") as? String,
              let state = SyncOperationState(rawValue: stateRaw) else {
            throw SyncOperationStoreError.malformedRecord("stateRaw")
        }
        guard let createdAt = entity.value(forKey: "createdAt") as? Date else {
            throw SyncOperationStoreError.malformedRecord("createdAt")
        }
        guard let updatedAt = entity.value(forKey: "updatedAt") as? Date else {
            throw SyncOperationStoreError.malformedRecord("updatedAt")
        }

        let generation = try requiredInt64(entity, key: "generation")
        let attemptCount = try requiredInt64(entity, key: "attemptCount")
        return SyncOperationRecord(
            id: id,
            coalescingKey: coalescingKey,
            targetID: targetID,
            kind: kind,
            payload: payload,
            generation: generation,
            state: state,
            attemptCount: attemptCount,
            createdAt: createdAt,
            updatedAt: updatedAt,
            nextAttemptAt: entity.value(forKey: "nextAttemptAt") as? Date,
            inFlightAt: entity.value(forKey: "inFlightAt") as? Date,
            lastError: entity.value(forKey: "lastError") as? String
        )
    }

    private func number(_ entity: NSManagedObject, key: String) -> NSNumber? {
        entity.value(forKey: key) as? NSNumber
    }

    private func requiredInt64(_ entity: NSManagedObject, key: String) throws -> Int64 {
        guard let value = number(entity, key: key) else {
            throw SyncOperationStoreError.malformedRecord(key)
        }
        return value.int64Value
    }
}
