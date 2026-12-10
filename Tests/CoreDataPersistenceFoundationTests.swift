import XCTest
import CoreData
@testable import TaskReminder

@MainActor
final class CoreDataPersistenceFoundationTests: XCTestCase {
    func testSharedStackCannotUseProductionStorageInsideTests() {
        XCTAssertNotEqual(CoreDataStack.shared.configuration.storeLocation, .production)
        XCTAssertNil(CoreDataStack.shared.configuredStoreURL)
    }

    func testProductionV1SchemaExactlyMatchesFrozenTextFixture() throws {
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: FrozenV1ModelFixture.sourceFileURL.path),
            "The checked-in V1 fixture must remain available independently of production code."
        )
        let frozen = try FrozenV1ModelFixture.makeManagedObjectModel()
        let production = CoreDataStack.makeManagedObjectModel(version: .v1)

        XCTAssertEqual(
            CoreDataSchemaDescriptor.make(from: production),
            CoreDataSchemaDescriptor.make(from: frozen),
            "V1 is immutable. Add schema changes only to a newer model version."
        )
        XCTAssertEqual(
            production.entityVersionHashesByName,
            frozen.entityVersionHashesByName,
            "The frozen fixture must retain the exact Core Data V1 entity hashes."
        )
    }

    func testModelVersionsAreAdditiveAndCurrentBuilderReturnsV8() throws {
        let stack = CoreDataStack(configuration: .inMemory())
        let v1 = stack.createV1ManagedObjectModel()
        let v2 = stack.createManagedObjectModel(version: .v2)
        let v3 = stack.createManagedObjectModel(version: .v3)
        let v4 = stack.createManagedObjectModel(version: .v4)
        let v5 = stack.createManagedObjectModel(version: .v5)
        let current = stack.createManagedObjectModel()

        XCTAssertEqual(v1.versionIdentifiers, [CoreDataStack.ModelVersion.v1.rawValue])
        XCTAssertEqual(v2.versionIdentifiers, [CoreDataStack.ModelVersion.v2.rawValue])
        XCTAssertEqual(v3.versionIdentifiers, [CoreDataStack.ModelVersion.v3.rawValue])
        XCTAssertEqual(v4.versionIdentifiers, [CoreDataStack.ModelVersion.v4.rawValue])
        XCTAssertEqual(v5.versionIdentifiers, [CoreDataStack.ModelVersion.v5.rawValue])
        XCTAssertEqual(current.versionIdentifiers, [CoreDataStack.ModelVersion.v8.rawValue])
        for field in ["reminderListIdentifier", "reminderListName"] {
            XCTAssertNil(v5.entitiesByName["BehaviorEventEntity"]?.attributesByName[field])
            XCTAssertEqual(current.entitiesByName["BehaviorEventEntity"]?.attributesByName[field]?.isOptional, true)
        }
        XCTAssertNil(v4.entitiesByName["ReminderMetadata"]?.attributesByName["priorityAssessmentData"])
        XCTAssertNotNil(current.entitiesByName["ReminderMetadata"]?.attributesByName["priorityAssessmentData"])
        XCTAssertNil(v1.entitiesByName[SyncOperationStore.entityName])
        XCTAssertNotNil(v2.entitiesByName[SyncOperationStore.entityName])
        XCTAssertNotNil(v3.entitiesByName[SyncOperationStore.entityName])
        XCTAssertNotNil(v4.entitiesByName[SyncOperationStore.entityName])
        for name in [
            "ScheduleEventEntity", "ScheduleEventExceptionEntity", "LongTermPlanEntity",
            "LongTermWeekEntity", "LongTermAnchorEntity"
        ] {
            XCTAssertNil(v2.entitiesByName[name])
            XCTAssertNotNil(v3.entitiesByName[name])
            XCTAssertNotNil(v4.entitiesByName[name])
        }
        XCTAssertNil(v3.entitiesByName["AvailabilityBlockEntity"])
        XCTAssertNotNil(v4.entitiesByName["AvailabilityBlockEntity"])
        XCTAssertNil(
            v3.entitiesByName["LongTermPlanEntity"]?
                .attributesByName["taskTypeListIdentifier"]
        )
        XCTAssertNotNil(
            v4.entitiesByName["LongTermPlanEntity"]?
                .attributesByName["taskTypeListIdentifier"]
        )
        XCTAssertNil(
            v1.entitiesByName["BehaviorEventEntity"]?
                .attributesByName["completionCorrelationID"]
        )
        let correlation = try XCTUnwrap(
            v2.entitiesByName["BehaviorEventEntity"]?
                .attributesByName["completionCorrelationID"]
        )
        XCTAssertEqual(correlation.attributeType, .UUIDAttributeType)
        XCTAssertTrue(correlation.isOptional)

        let outboxAttributes = try XCTUnwrap(
            v2.entitiesByName[SyncOperationStore.entityName]?.attributesByName
        )
        XCTAssertEqual(
            Set(outboxAttributes.keys),
            Set([
                "id", "coalescingKey", "targetID", "kindRaw", "payloadData",
                "generation", "stateRaw", "attemptCount", "createdAt", "updatedAt",
                "nextAttemptAt", "inFlightAt", "lastError"
            ])
        )
    }

    func testPrepareIsIdempotentForConcurrentCallersAndSaveFailureIsReturned() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<10 {
                group.addTask { try await stack.prepare() }
            }
            try await group.waitForAll()
        }

        XCTAssertTrue(stack.isPrepared)
        XCTAssertNil(stack.preparationFailure)
        XCTAssertEqual(stack.persistentContainer.persistentStoreCoordinator.persistentStores.count, 1)

        _ = NSEntityDescription.insertNewObject(
            forEntityName: "BehaviorEventEntity",
            into: stack.viewContext
        )
        switch stack.saveContext() {
        case .success:
            XCTFail("A required-field validation error must not be swallowed")
        case .failure:
            break
        }
        stack.viewContext.rollback()
    }

    func testPrepareFailureIsStableAndDoesNotDeleteTheStoreTarget() async throws {
        let directory = try makeTemporaryDirectory(prefix: "CoreDataLoadFailure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let invalidStoreURL = directory.appendingPathComponent("directory-not-sqlite")
        try FileManager.default.createDirectory(
            at: invalidStoreURL,
            withIntermediateDirectories: true
        )
        let stack = CoreDataStack(configuration: .sqlite(at: invalidStoreURL))

        await XCTAssertThrowsErrorAsync(try await stack.prepare())
        XCTAssertFalse(stack.isPrepared)
        XCTAssertNotNil(stack.preparationFailure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalidStoreURL.path))
        await XCTAssertThrowsErrorAsync(try await stack.prepare())
        XCTAssertTrue(FileManager.default.fileExists(atPath: invalidStoreURL.path))
    }

    func testBackupManagerCreatesVerifiedReadableV1SnapshotAndPreservesSource() async throws {
        let directory = try makeTemporaryDirectory(prefix: "PreV2Backup")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("TaskReminder.sqlite")
        let backupDate = Date(timeIntervalSince1970: 1_800_000_000)
        try createV1ReminderStore(
            at: sourceURL,
            reminderID: "source-survives-backup",
            timestamp: backupDate
        )

        let manager = PersistentStoreBackupManager()
        let backupURL = try XCTUnwrap(
            manager.createVerifiedPreV2BackupIfNeeded(
                sourceURL: sourceURL,
                now: backupDate
            )
        )

        XCTAssertEqual(
            backupURL.lastPathComponent,
            "TaskReminder-pre-v2-20270115-080000.sqlite"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertEqual(
            try reminderIDs(inFrozenV1Store: backupURL),
            ["source-survives-backup"]
        )
        XCTAssertEqual(
            try reminderIDs(inFrozenV1Store: sourceURL),
            ["source-survives-backup"]
        )
        let backupMetadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: backupURL,
            options: [NSReadOnlyPersistentStoreOption: true]
        )
        XCTAssertTrue(
            CoreDataStack.makeManagedObjectModel(version: .v1)
                .isConfiguration(withName: nil, compatibleWithStoreMetadata: backupMetadata)
        )
    }

    func testPreTransferStoreBacksUpAndMigratesToV4WithoutLosingSmallTodos() async throws {
        let directory = try makeTemporaryDirectory(prefix: "PreTransferV1Migration")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("TaskReminder.sqlite")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let legacyModel = CoreDataStack.makeLegacyPreTransferManagedObjectModel()
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: legacyModel)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: sourceURL
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let todo = NSEntityDescription.insertNewObject(
            forEntityName: "QuickTodoEntity",
            into: context
        )
        todo.setValue(UUID(), forKey: "id")
        todo.setValue("Legacy Small To-Do", forKey: "title")
        todo.setValue(timestamp, forKey: "createdAt")
        todo.setValue("legacy-calendar-event", forKey: "calendarEventID")
        try context.save()
        try coordinator.remove(store)

        let backupURL = try XCTUnwrap(
            PersistentStoreBackupManager().createVerifiedPreV4BackupIfNeeded(
                sourceURL: sourceURL,
                now: timestamp
            )
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        let stack = CoreDataStack(configuration: .sqlite(at: sourceURL, modelVersion: .v4))
        try await stack.prepare()
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        let migrated = try XCTUnwrap(stack.viewContext.fetch(request).first)
        XCTAssertEqual(migrated.value(forKey: "title") as? String, "Legacy Small To-Do")
        XCTAssertEqual(migrated.value(forKey: "createdAt") as? Date, timestamp)
        XCTAssertEqual(
            migrated.value(forKey: "calendarEventID") as? String,
            "legacy-calendar-event"
        )
        XCTAssertNil(migrated.value(forKey: "sourceReminderID"))
        XCTAssertNil(migrated.value(forKey: "sourceReminderCleanupPending"))
        try close(stack)
    }

    func testBackupManagerNoOpsForAbsentAndAlreadyV2Stores() async throws {
        let directory = try makeTemporaryDirectory(prefix: "PreV2BackupNoop")
        defer { try? FileManager.default.removeItem(at: directory) }
        let absentURL = directory.appendingPathComponent("Absent.sqlite")
        let manager = PersistentStoreBackupManager()
        XCTAssertNil(
            try manager.createVerifiedPreV2BackupIfNeeded(sourceURL: absentURL)
        )

        let v2URL = directory.appendingPathComponent("TaskReminder.sqlite")
        let stack = CoreDataStack(configuration: .sqlite(at: v2URL, modelVersion: .v2))
        try await stack.prepare()
        let operationStore = SyncOperationStore(context: stack.viewContext)
        let operation = try operationStore.enqueue(
            coalescingKey: SyncOperationKey.reminderState("already-v2"),
            targetID: "already-v2",
            payload: .reminderState(
                ReminderStateSyncPayload(reminderID: "already-v2", dueDate: .clear)
            )
        )
        try stack.saveContextThrowing()
        try close(stack)

        XCTAssertNil(
            try manager.createVerifiedPreV2BackupIfNeeded(sourceURL: v2URL)
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("Backups").path
            )
        )
        let reopened = CoreDataStack(configuration: .sqlite(at: v2URL, modelVersion: .v2))
        try await reopened.prepare()
        XCTAssertEqual(
            try SyncOperationStore(context: reopened.viewContext).fetch(id: operation.id),
            operation
        )
        try close(reopened)
    }

    func testBackupManagerRejectsIncompatibleStoreWithoutChangingSource() throws {
        let directory = try makeTemporaryDirectory(prefix: "PreV2BackupIncompatible")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("TaskReminder.sqlite")
        let foreignModel = makeForeignModel()
        try writeForeignStore(model: foreignModel, at: sourceURL, value: "keep-source")
        let bytesBefore = try Data(contentsOf: sourceURL)

        XCTAssertThrowsError(
            try PersistentStoreBackupManager()
                .createVerifiedPreV2BackupIfNeeded(sourceURL: sourceURL)
        ) { error in
            guard case PersistentStoreBackupError.incompatibleStore = error else {
                return XCTFail("Expected incompatibleStore, received \(error)")
            }
        }

        XCTAssertEqual(try Data(contentsOf: sourceURL), bytesBefore)
        XCTAssertEqual(try foreignValues(model: foreignModel, at: sourceURL), ["keep-source"])
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("Backups").path
            )
        )
    }

    func testBackupCreationFailureLeavesV1SourceReadableAndUnchanged() async throws {
        let directory = try makeTemporaryDirectory(prefix: "PreV2BackupFailure")
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("TaskReminder.sqlite")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        try createV1ReminderStore(
            at: sourceURL,
            reminderID: "source-survives-failure",
            timestamp: timestamp
        )
        let bytesBefore = try Data(contentsOf: sourceURL)
        try Data("not-a-directory".utf8).write(
            to: directory.appendingPathComponent("Backups")
        )

        XCTAssertThrowsError(
            try PersistentStoreBackupManager()
                .createVerifiedPreV2BackupIfNeeded(sourceURL: sourceURL, now: timestamp)
        )

        XCTAssertEqual(try Data(contentsOf: sourceURL), bytesBefore)
        XCTAssertEqual(
            try reminderIDs(inFrozenV1Store: sourceURL),
            ["source-survives-failure"]
        )
    }

    func testReminderUpdateDurablySavesMetadataAndOperationBeforePublishing() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let service = DurableAcceptanceReminderService()
        let reconciler = ExternalSyncReconciler(
            operationStoreProvider: {
                SyncOperationStore(context: stack.viewContext)
            },
            reminderService: service,
            reminderDeleter: service,
            calendarService: DurableAcceptanceCalendarService(),
            reminderModeProvider: { .shadow },
            calendarModeProvider: { .legacy },
            completionRecognizer: { _, _ in false }
        )
        defer { reconciler.stop() }
        let engine = ReminderSyncEngine(
            reminderService: service,
            persistenceContext: stack.viewContext,
            reminderSyncModeProvider: { .active },
            reconcilerProvider: { reconciler }
        )
        let original = TaskItem(
            id: "durable-update",
            title: "Original",
            reminderID: "durable-update"
        )
        engine.allTasks = [original]
        let dueDate = Date(timeIntervalSince1970: 1_900_000_000)
        var edited = original
        edited.title = "Accepted only after save"
        edited.dueDate = dueDate
        edited.priority = .high
        edited.category = .wantTo
        edited.priorityAssessment = PriorityAssessment(importance: 0.85, urgency: 0.2, assessedAt: dueDate)
        edited.durationMinutes = 75
        edited.difficulty = 8
        edited.progress = 0.4
        edited.timeSegments = [
            ProgressSegment(timestamp: dueDate, progress: 0.4, note: "Durable note")
        ]

        XCTAssertTrue(engine.updateTask(edited))

        let verificationContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        verificationContext.persistentStoreCoordinator =
            stack.persistentContainer.persistentStoreCoordinator
        let metadataRequest = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
        metadataRequest.predicate = NSPredicate(format: "reminderID == %@", edited.reminderID)
        let metadata = try XCTUnwrap(verificationContext.fetch(metadataRequest).first)
        XCTAssertEqual(metadata.value(forKey: "customPriority") as? String, TaskPriority.high.rawValue)
        XCTAssertEqual(metadata.value(forKey: "category") as? String, TaskCategory.wantTo.rawValue)
        let storedAssessment = try JSONDecoder().decode(PriorityAssessment.self, from: XCTUnwrap(metadata.value(forKey: "priorityAssessmentData") as? Data))
        XCTAssertEqual(storedAssessment, edited.priorityAssessment)
        XCTAssertEqual(engine.allTasks.first?.priorityAssessment, edited.priorityAssessment)
        XCTAssertEqual((metadata.value(forKey: "durationMinutes") as? NSNumber)?.intValue, 75)
        XCTAssertEqual((metadata.value(forKey: "difficulty") as? NSNumber)?.intValue, 8)
        XCTAssertEqual((metadata.value(forKey: "progress") as? NSNumber)?.doubleValue, 0.4)
        XCTAssertEqual(metadata.value(forKey: "status") as? String, TaskStatus.inProgress.rawValue)
        let storedSegments = try JSONDecoder().decode(
            [ProgressSegment].self,
            from: try XCTUnwrap(metadata.value(forKey: "progressSegmentsData") as? Data)
        )
        XCTAssertEqual(storedSegments, edited.timeSegments)

        let operation = try XCTUnwrap(
            SyncOperationStore(context: verificationContext).fetch(
                coalescingKey: SyncOperationKey.reminderState(edited.reminderID)
            )
        )
        XCTAssertEqual(operation.state, .pending)
        guard case .reminderState(let payload) = operation.payload else {
            return XCTFail("Expected a durable Reminder desired-state operation")
        }
        XCTAssertEqual(payload.reminderID, edited.reminderID)
        XCTAssertEqual(payload.dueDate, .set(dueDate))
        XCTAssertEqual(payload.completion, .unchanged)
        XCTAssertEqual(engine.allTasks.count, 1)
        XCTAssertEqual(engine.allTasks.first?.title, edited.title)
        XCTAssertEqual(engine.allTasks.first?.status, .inProgress)
        XCTAssertEqual(engine.allTasks.first?.progress, 0.4)
    }

    func testReminderCompletionSaveFailureRollsBackMetadataAndOperationWithoutPublication() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let failingContext = FailingSaveManagedObjectContext(
            concurrencyType: .mainQueueConcurrencyType
        )
        failingContext.persistentStoreCoordinator =
            stack.persistentContainer.persistentStoreCoordinator
        let service = DurableAcceptanceReminderService()
        var reconcilerWasRequested = false
        let engine = ReminderSyncEngine(
            reminderService: service,
            persistenceContext: failingContext,
            reminderSyncModeProvider: { .active },
            reconcilerProvider: {
                reconcilerWasRequested = true
                return ExternalSyncReconciler.shared
            }
        )
        let original = TaskItem(
            id: "failed-completion",
            title: "Must remain visible",
            reminderID: "failed-completion",
            progress: 0.35
        )
        engine.allTasks = [original]

        XCTAssertFalse(
            engine.completeTask(
                original,
                completionCorrelationID: UUID()
            )
        )

        XCTAssertEqual(engine.allTasks, [original])
        XCTAssertFalse(reconcilerWasRequested)
        XCTAssertNotNil(engine.lastSyncError)
        XCTAssertFalse(failingContext.hasChanges)
        XCTAssertEqual(try count("ReminderMetadata", in: failingContext), 0)
        XCTAssertEqual(try SyncOperationStore(context: failingContext).count(), 0)
        XCTAssertEqual(try count("ReminderMetadata", in: stack.viewContext), 0)
        XCTAssertEqual(try SyncOperationStore(context: stack.viewContext).count(), 0)
    }

    func testReminderMetadataFetchFailureCannotInsertDuplicateOrPublishMutation() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let failingContext = FailingFetchManagedObjectContext(
            concurrencyType: .mainQueueConcurrencyType
        )
        failingContext.persistentStoreCoordinator =
            stack.persistentContainer.persistentStoreCoordinator
        let service = DurableAcceptanceReminderService()
        let original = TaskItem(
            id: "failed-fetch",
            title: "Keep original",
            reminderID: "failed-fetch",
            progress: 0.2
        )
        let engine = ReminderSyncEngine(
            reminderService: service,
            persistenceContext: failingContext,
            reminderSyncModeProvider: { .active }
        )
        engine.allTasks = [original]
        var edited = original
        edited.title = "Must not publish"
        edited.progress = 0.8

        XCTAssertFalse(engine.updateTask(edited))
        XCTAssertEqual(engine.allTasks, [original])
        XCTAssertFalse(failingContext.hasChanges)

        let verification = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        verification.persistentStoreCoordinator =
            stack.persistentContainer.persistentStoreCoordinator
        XCTAssertEqual(try count("ReminderMetadata", in: verification), 0)
        XCTAssertEqual(try SyncOperationStore(context: verification).count(), 0)
    }

    func testV1StoreMigratesToV2AndReopensWithoutLosingAnyEntity() async throws {
        let directory = try makeTemporaryDirectory(prefix: "CoreDataV1V2Migration")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("TaskReminder.sqlite")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)

        let frozenV1Model = try FrozenV1ModelFixture.makeManagedObjectModel()
        let v1Coordinator = NSPersistentStoreCoordinator(
            managedObjectModel: frozenV1Model
        )
        let v1Store = try v1Coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL
        )
        let v1Context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        v1Context.persistentStoreCoordinator = v1Coordinator
        try insertCompleteV1Fixture(into: v1Context, at: timestamp)
        try v1Context.save()
        try v1Coordinator.remove(v1Store)

        var v2Stack: CoreDataStack? = CoreDataStack(
            configuration: .sqlite(at: storeURL, modelVersion: .v2)
        )
        try await v2Stack?.prepare()
        let migratedContext = try XCTUnwrap(v2Stack).viewContext
        XCTAssertEqual(try count("ReminderMetadata", in: migratedContext), 1)
        XCTAssertEqual(try count("HabitEntity", in: migratedContext), 1)
        XCTAssertEqual(try count("QuickTodoEntity", in: migratedContext), 1)
        XCTAssertEqual(try count("BehaviorEventEntity", in: migratedContext), 1)
        XCTAssertEqual(try count(SyncOperationStore.entityName, in: migratedContext), 0)
        try assertCompleteV1Fixture(
            in: migratedContext,
            at: timestamp,
            completionCorrelationID: nil
        )

        let behaviorRequest = NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")
        let migratedBehavior = try XCTUnwrap(migratedContext.fetch(behaviorRequest).first)
        XCTAssertNil(migratedBehavior.value(forKey: "completionCorrelationID"))

        let operationStore = SyncOperationStore(context: migratedContext)
        let correlationID = UUID()
        let operation = try operationStore.enqueue(
            coalescingKey: "reminder:migration-reminder",
            targetID: "migration-reminder",
            payload: .reminderState(
                ReminderStateSyncPayload(
                    reminderID: "migration-reminder",
                    dueDate: .clear,
                    completion: .set(isCompleted: true, completionDate: timestamp),
                    completionCorrelationID: correlationID
                )
            ),
            now: timestamp
        )
        migratedBehavior.setValue(correlationID, forKey: "completionCorrelationID")
        try v2Stack?.saveContextThrowing()
        try close(try XCTUnwrap(v2Stack))
        v2Stack = nil

        let reopened = CoreDataStack(configuration: .sqlite(at: storeURL, modelVersion: .v2))
        try await reopened.prepare()
        let reopenedStore = SyncOperationStore(context: reopened.viewContext)
        XCTAssertEqual(try reopenedStore.fetch(id: operation.id), operation)
        let reopenedBehaviorRequest = NSFetchRequest<NSManagedObject>(
            entityName: "BehaviorEventEntity"
        )
        let reopenedBehavior = try XCTUnwrap(
            reopened.viewContext.fetch(reopenedBehaviorRequest).first
        )
        XCTAssertEqual(
            reopenedBehavior.value(forKey: "completionCorrelationID") as? UUID,
            correlationID
        )
        try assertCompleteV1Fixture(
            in: reopened.viewContext,
            at: timestamp,
            completionCorrelationID: correlationID
        )
        try close(reopened)
    }

    func testOutboxCoalescesLatestGenerationAndRejectsStaleAcknowledgement() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = SyncOperationStore(context: stack.viewContext)
        let firstDate = Date(timeIntervalSince1970: 100)
        let first = try store.enqueue(
            coalescingKey: "reminder:one",
            targetID: "one",
            payload: .reminderState(
                ReminderStateSyncPayload(reminderID: "one", dueDate: .set(firstDate))
            ),
            now: firstDate
        )
        let cleared = try store.enqueue(
            coalescingKey: "reminder:one",
            targetID: "one",
            payload: .reminderState(
                ReminderStateSyncPayload(reminderID: "one", dueDate: .clear)
            ),
            now: firstDate.addingTimeInterval(1)
        )

        XCTAssertEqual(cleared.id, first.id)
        XCTAssertEqual(cleared.generation, 2)
        guard case .reminderState(let clearedPayload) = cleared.payload else {
            return XCTFail("Expected a Reminder desired-state payload")
        }
        XCTAssertEqual(clearedPayload.dueDate, .clear)

        let inFlight = try XCTUnwrap(
            store.markInFlight(id: cleared.id, expectedGeneration: cleared.generation)
        )
        let latest = try store.enqueue(
            coalescingKey: "reminder:one",
            targetID: "one",
            payload: .reminderState(
                ReminderStateSyncPayload(
                    reminderID: "one",
                    completion: .set(isCompleted: true, completionDate: firstDate)
                )
            )
        )
        XCTAssertEqual(latest.generation, 3)
        XCTAssertEqual(latest.state, .pending)
        XCTAssertFalse(try store.acknowledge(id: inFlight.id, generation: inFlight.generation))
        XCTAssertEqual(try store.fetch(id: latest.id)?.generation, 3)
        XCTAssertTrue(try store.acknowledge(id: latest.id, generation: latest.generation))
        XCTAssertNil(try store.fetch(id: latest.id))
    }

    func testCalendarDeleteAlwaysSupersedesPendingProjection() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = SyncOperationStore(context: stack.viewContext)
        let todoID = UUID()
        let key = "calendar:\(todoID.uuidString)"
        let identity = "taskreminder://quick-todo/\(todoID.uuidString)"

        _ = try store.enqueue(
            coalescingKey: key,
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarProjection(
                QuickTodoCalendarProjectionSyncPayload(
                    quickTodoID: todoID,
                    title: "Before delete",
                    createdAt: Date(timeIntervalSince1970: 1),
                    completedAt: nil,
                    calendarEventID: "event-1",
                    stableIdentity: identity
                )
            )
        )
        let deletion = try store.enqueue(
            coalescingKey: key,
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarDelete(
                QuickTodoCalendarDeleteSyncPayload(
                    quickTodoID: todoID,
                    calendarEventID: "event-1",
                    stableIdentity: identity
                )
            )
        )
        let attemptedProjection = try store.enqueue(
            coalescingKey: key,
            targetID: todoID.uuidString,
            payload: .quickTodoCalendarProjection(
                QuickTodoCalendarProjectionSyncPayload(
                    quickTodoID: todoID,
                    title: "Must not resurrect",
                    createdAt: Date(timeIntervalSince1970: 2),
                    completedAt: nil,
                    calendarEventID: nil,
                    stableIdentity: identity
                )
            )
        )

        XCTAssertEqual(attemptedProjection, deletion)
        XCTAssertEqual(attemptedProjection.kind, .quickTodoCalendarDelete)
    }

    func testLocalMutationAndOutboxShareRollbackBoundary() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let context = stack.viewContext
        let store = SyncOperationStore(context: context)

        insertReminderMetadata(id: "rolled-back", into: context, at: Date())
        _ = try store.enqueue(
            coalescingKey: "reminder:rolled-back",
            targetID: "rolled-back",
            payload: .reminderState(
                ReminderStateSyncPayload(reminderID: "rolled-back", dueDate: .clear)
            )
        )
        context.rollback()
        XCTAssertEqual(try count("ReminderMetadata", in: context), 0)
        XCTAssertEqual(try store.count(), 0)

        insertReminderMetadata(id: "committed", into: context, at: Date())
        _ = try store.enqueue(
            coalescingKey: "reminder:committed",
            targetID: "committed",
            payload: .reminderState(
                ReminderStateSyncPayload(reminderID: "committed", dueDate: .clear)
            )
        )
        try stack.saveContextThrowing()
        XCTAssertEqual(try count("ReminderMetadata", in: context), 1)
        XCTAssertEqual(try store.count(), 1)
    }

    func testInFlightOperationRecoversAfterSQLiteReopen() async throws {
        let directory = try makeTemporaryDirectory(prefix: "OutboxCrashRecovery")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("TaskReminder.sqlite")

        var firstStack: CoreDataStack? = CoreDataStack(configuration: .sqlite(at: storeURL))
        try await firstStack?.prepare()
        var operationStore = SyncOperationStore(context: try XCTUnwrap(firstStack).viewContext)
        let operation = try operationStore.enqueue(
            coalescingKey: "delete:source-reminder",
            targetID: "source-reminder",
            payload: .transferredReminderDelete(
                TransferredReminderDeleteSyncPayload(reminderID: "source-reminder")
            )
        )
        _ = try operationStore.markInFlight(
            id: operation.id,
            expectedGeneration: operation.generation
        )
        try firstStack?.saveContextThrowing()
        try close(try XCTUnwrap(firstStack))
        firstStack = nil

        let reopened = CoreDataStack(configuration: .sqlite(at: storeURL))
        try await reopened.prepare()
        operationStore = SyncOperationStore(context: reopened.viewContext)
        XCTAssertEqual(try operationStore.fetch(id: operation.id)?.state, .inFlight)
        XCTAssertEqual(try operationStore.recoverInFlight(), 1)
        try reopened.saveContextThrowing()
        XCTAssertEqual(try operationStore.fetchDue().map(\.id), [operation.id])
        try close(reopened)
    }

    func testRetryPolicyUsesCappedExponentialBackoffAndBoundedJitter() {
        let policy = SyncRetryPolicy()
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(
            policy.nextAttemptDate(afterAttempt: 1, now: now, jitterFraction: 0),
            now.addingTimeInterval(5)
        )
        XCTAssertEqual(
            policy.nextAttemptDate(afterAttempt: 2, now: now, jitterFraction: 0.2),
            now.addingTimeInterval(12)
        )
        XCTAssertEqual(
            policy.nextAttemptDate(afterAttempt: 100, now: now, jitterFraction: 1),
            now.addingTimeInterval(900)
        )
    }

    private func createV1ReminderStore(
        at url: URL,
        reminderID: String,
        timestamp: Date
    ) throws {
        let coordinator = NSPersistentStoreCoordinator(
            managedObjectModel: try FrozenV1ModelFixture.makeManagedObjectModel()
        )
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: url
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        insertReminderMetadata(
            id: reminderID,
            into: context,
            at: timestamp
        )
        try context.save()
        try coordinator.remove(store)
    }

    private func reminderIDs(inFrozenV1Store url: URL) throws -> [String] {
        let coordinator = NSPersistentStoreCoordinator(
            managedObjectModel: try FrozenV1ModelFixture.makeManagedObjectModel()
        )
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: url,
            options: [NSReadOnlyPersistentStoreOption: true]
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let request = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
        return try context.fetch(request)
            .compactMap { $0.value(forKey: "reminderID") as? String }
            .sorted()
    }

    private func makeForeignModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "ForeignEntity"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let value = NSAttributeDescription()
        value.name = "value"
        value.attributeType = .stringAttributeType
        value.isOptional = false
        entity.properties = [value]
        model.entities = [entity]
        model.versionIdentifiers = ["ForeignModelV1"]
        return model
    }

    private func writeForeignStore(
        model: NSManagedObjectModel,
        at url: URL,
        value: String
    ) throws {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: url
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let object = NSEntityDescription.insertNewObject(
            forEntityName: "ForeignEntity",
            into: context
        )
        object.setValue(value, forKey: "value")
        try context.save()
        try coordinator.remove(store)
    }

    private func foreignValues(
        model: NSManagedObjectModel,
        at url: URL
    ) throws -> [String] {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: url,
            options: [NSReadOnlyPersistentStoreOption: true]
        )
        defer { try? coordinator.remove(store) }
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.fetch(
            NSFetchRequest<NSManagedObject>(entityName: "ForeignEntity")
        )
        .compactMap { $0.value(forKey: "value") as? String }
        .sorted()
    }

    private func insertCompleteV1Fixture(
        into context: NSManagedObjectContext,
        at date: Date
    ) throws {
        insertReminderMetadata(id: "migration-reminder", into: context, at: date)

        let habit = NSEntityDescription.insertNewObject(forEntityName: "HabitEntity", into: context)
        habit.setValue(UUID(), forKey: "id")
        habit.setValue("Migration habit", forKey: "name")
        habit.setValue("health", forKey: "categoryRaw")
        habit.setValue(Data([0x01]), forKey: "frequencyData")
        habit.setValue(480, forKey: "preferredTimeStartMinutes")
        habit.setValue(540, forKey: "preferredTimeEndMinutes")
        habit.setValue(30, forKey: "durationMinutes")
        habit.setValue(2, forKey: "currentStreak")
        habit.setValue(4, forKey: "longestStreak")
        habit.setValue(8, forKey: "totalCompletions")
        habit.setValue(date, forKey: "lastCompletedDate")
        habit.setValue(Data([0x02]), forKey: "completions")
        habit.setValue(false, forKey: "isArchived")
        habit.setValue(date, forKey: "createdAt")

        let todo = NSEntityDescription.insertNewObject(forEntityName: "QuickTodoEntity", into: context)
        todo.setValue(UUID(), forKey: "id")
        todo.setValue("Migration todo", forKey: "title")
        todo.setValue(date, forKey: "createdAt")
        todo.setValue(nil, forKey: "completedAt")
        todo.setValue(nil, forKey: "archivedAt")
        todo.setValue("calendar-event", forKey: "calendarEventID")
        todo.setValue("source-reminder", forKey: "sourceReminderID")
        todo.setValue(true, forKey: "sourceReminderCleanupPending")

        let behavior = NSEntityDescription.insertNewObject(
            forEntityName: "BehaviorEventEntity",
            into: context
        )
        behavior.setValue(UUID(), forKey: "id")
        behavior.setValue(BehaviorEventType.taskCompleted.rawValue, forKey: "typeRaw")
        behavior.setValue(date, forKey: "occurredAt")
        behavior.setValue("migration-reminder", forKey: "itemID")
        behavior.setValue(BehaviorItemKind.task.rawValue, forKey: "itemKindRaw")
        behavior.setValue("Migration task", forKey: "title")
        behavior.setValue(7, forKey: "difficulty")
        behavior.setValue(TaskPriority.high.rawValue, forKey: "priorityRaw")
        behavior.setValue(TaskCategory.wantTo.rawValue, forKey: "categoryRaw")
        behavior.setValue(45, forKey: "estimatedMinutes")
        behavior.setValue(0.25, forKey: "progressBefore")
        behavior.setValue(1.0, forKey: "progressAfter")
        behavior.setValue(0.75, forKey: "creditedProgress")
        behavior.setValue(600.0, forKey: "activeSeconds")
        behavior.setValue(BehaviorEventSource.app.rawValue, forKey: "sourceRaw")
        behavior.setValue("legacy-dedupe", forKey: "dedupeKey")
    }

    private func assertCompleteV1Fixture(
        in context: NSManagedObjectContext,
        at date: Date,
        completionCorrelationID: UUID?
    ) throws {
        let metadata = try XCTUnwrap(
            context.fetch(NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")).first
        )
        XCTAssertEqual(metadata.value(forKey: "reminderID") as? String, "migration-reminder")
        XCTAssertEqual(metadata.value(forKey: "customPriority") as? String, "medium")
        XCTAssertEqual(metadata.value(forKey: "category") as? String, "mustDo")
        XCTAssertEqual((metadata.value(forKey: "durationMinutes") as? NSNumber)?.intValue, 30)
        XCTAssertEqual((metadata.value(forKey: "difficulty") as? NSNumber)?.intValue, 5)
        XCTAssertEqual((metadata.value(forKey: "progress") as? NSNumber)?.doubleValue, 0.5)
        XCTAssertEqual(metadata.value(forKey: "progressSegmentsData") as? Data, Data([0x03]))
        XCTAssertEqual(metadata.value(forKey: "status") as? String, "pending")
        XCTAssertEqual(metadata.value(forKey: "createdAt") as? Date, date)
        XCTAssertEqual(metadata.value(forKey: "lastModifiedAt") as? Date, date)

        let habit = try XCTUnwrap(
            context.fetch(NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")).first
        )
        XCTAssertNotNil(habit.value(forKey: "id") as? UUID)
        XCTAssertEqual(habit.value(forKey: "name") as? String, "Migration habit")
        XCTAssertEqual(habit.value(forKey: "categoryRaw") as? String, "health")
        XCTAssertEqual(habit.value(forKey: "frequencyData") as? Data, Data([0x01]))
        XCTAssertEqual((habit.value(forKey: "preferredTimeStartMinutes") as? NSNumber)?.intValue, 480)
        XCTAssertEqual((habit.value(forKey: "preferredTimeEndMinutes") as? NSNumber)?.intValue, 540)
        XCTAssertEqual((habit.value(forKey: "durationMinutes") as? NSNumber)?.intValue, 30)
        XCTAssertEqual((habit.value(forKey: "currentStreak") as? NSNumber)?.intValue, 2)
        XCTAssertEqual((habit.value(forKey: "longestStreak") as? NSNumber)?.intValue, 4)
        XCTAssertEqual((habit.value(forKey: "totalCompletions") as? NSNumber)?.intValue, 8)
        XCTAssertEqual(habit.value(forKey: "lastCompletedDate") as? Date, date)
        XCTAssertEqual(habit.value(forKey: "completions") as? Data, Data([0x02]))
        XCTAssertEqual((habit.value(forKey: "isArchived") as? NSNumber)?.boolValue, false)
        XCTAssertEqual(habit.value(forKey: "createdAt") as? Date, date)

        let todo = try XCTUnwrap(
            context.fetch(NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")).first
        )
        XCTAssertNotNil(todo.value(forKey: "id") as? UUID)
        XCTAssertEqual(todo.value(forKey: "title") as? String, "Migration todo")
        XCTAssertEqual(todo.value(forKey: "createdAt") as? Date, date)
        XCTAssertNil(todo.value(forKey: "completedAt"))
        XCTAssertNil(todo.value(forKey: "archivedAt"))
        XCTAssertEqual(todo.value(forKey: "calendarEventID") as? String, "calendar-event")
        XCTAssertEqual(todo.value(forKey: "sourceReminderID") as? String, "source-reminder")
        XCTAssertEqual(
            (todo.value(forKey: "sourceReminderCleanupPending") as? NSNumber)?.boolValue,
            true
        )

        let behavior = try XCTUnwrap(
            context.fetch(NSFetchRequest<NSManagedObject>(entityName: "BehaviorEventEntity")).first
        )
        XCTAssertNotNil(behavior.value(forKey: "id") as? UUID)
        XCTAssertEqual(behavior.value(forKey: "typeRaw") as? String, BehaviorEventType.taskCompleted.rawValue)
        XCTAssertEqual(behavior.value(forKey: "occurredAt") as? Date, date)
        XCTAssertEqual(behavior.value(forKey: "itemID") as? String, "migration-reminder")
        XCTAssertEqual(behavior.value(forKey: "itemKindRaw") as? String, BehaviorItemKind.task.rawValue)
        XCTAssertEqual(behavior.value(forKey: "title") as? String, "Migration task")
        XCTAssertEqual((behavior.value(forKey: "difficulty") as? NSNumber)?.intValue, 7)
        XCTAssertEqual(behavior.value(forKey: "priorityRaw") as? String, TaskPriority.high.rawValue)
        XCTAssertEqual(behavior.value(forKey: "categoryRaw") as? String, TaskCategory.wantTo.rawValue)
        XCTAssertEqual((behavior.value(forKey: "estimatedMinutes") as? NSNumber)?.intValue, 45)
        XCTAssertEqual((behavior.value(forKey: "progressBefore") as? NSNumber)?.doubleValue, 0.25)
        XCTAssertEqual((behavior.value(forKey: "progressAfter") as? NSNumber)?.doubleValue, 1.0)
        XCTAssertEqual((behavior.value(forKey: "creditedProgress") as? NSNumber)?.doubleValue, 0.75)
        XCTAssertEqual((behavior.value(forKey: "activeSeconds") as? NSNumber)?.doubleValue, 600)
        XCTAssertEqual(behavior.value(forKey: "sourceRaw") as? String, BehaviorEventSource.app.rawValue)
        XCTAssertEqual(behavior.value(forKey: "dedupeKey") as? String, "legacy-dedupe")
        XCTAssertEqual(
            behavior.value(forKey: "completionCorrelationID") as? UUID,
            completionCorrelationID
        )
    }

    private func insertReminderMetadata(
        id: String,
        into context: NSManagedObjectContext,
        at date: Date
    ) {
        let metadata = NSEntityDescription.insertNewObject(
            forEntityName: "ReminderMetadata",
            into: context
        )
        metadata.setValue(id, forKey: "reminderID")
        metadata.setValue("medium", forKey: "customPriority")
        metadata.setValue("mustDo", forKey: "category")
        metadata.setValue(30, forKey: "durationMinutes")
        metadata.setValue(5, forKey: "difficulty")
        metadata.setValue(0.5, forKey: "progress")
        metadata.setValue(Data([0x03]), forKey: "progressSegmentsData")
        metadata.setValue("pending", forKey: "status")
        metadata.setValue(date, forKey: "createdAt")
        metadata.setValue(date, forKey: "lastModifiedAt")
    }

    private func count(
        _ entityName: String,
        in context: NSManagedObjectContext
    ) throws -> Int {
        try context.count(for: NSFetchRequest<NSManagedObject>(entityName: entityName))
    }

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func close(_ stack: CoreDataStack) throws {
        let coordinator = stack.persistentContainer.persistentStoreCoordinator
        for store in coordinator.persistentStores {
            try coordinator.remove(store)
        }
    }
}

private final class FailingSaveManagedObjectContext: NSManagedObjectContext, @unchecked Sendable {
    struct InjectedSaveFailure: LocalizedError {
        var errorDescription: String? { "Injected Core Data save failure" }
    }

    override func save() throws {
        throw InjectedSaveFailure()
    }
}

private final class FailingFetchManagedObjectContext: NSManagedObjectContext, @unchecked Sendable {
    override func execute(
        _ request: NSPersistentStoreRequest
    ) throws -> NSPersistentStoreResult {
        if request is NSFetchRequest<NSFetchRequestResult> {
            throw NSError(domain: "TaskReminderTests.ForcedFetchFailure", code: 1)
        }
        return try super.execute(request)
    }
}

private actor DurableAcceptanceReminderService: ReminderServicing, ReminderStateApplying {
    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { [] }
    func fetchCompletedReminders(
        starting startDate: Date,
        ending endDate: Date
    ) async throws -> [ReminderSnapshot] { [] }
    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot? { nil }

    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        let dueDate: Date?
        switch payload.dueDate {
        case .unchanged, .clear: dueDate = nil
        case .set(let date): dueDate = date
        }
        let completed: Bool
        let completionDate: Date?
        switch payload.completion {
        case .unchanged:
            completed = false
            completionDate = nil
        case .set(let value, let date):
            completed = value
            completionDate = date
        }
        return ReminderSnapshot(
            id: payload.reminderID,
            title: payload.reminderID,
            dueDate: dueDate,
            isCompleted: completed,
            completionDate: completionDate,
            listIdentifier: nil,
            listName: nil
        )
    }

    func completeReminder(withID reminderID: String) async throws {}
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {}
    func deleteReminder(withID reminderID: String) async throws {}
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}

private actor DurableAcceptanceCalendarService: QuickTodoCalendarOperationServicing {
    func applyCalendarProjection(
        _ payload: QuickTodoCalendarProjectionSyncPayload,
        now: Date
    ) async throws -> String {
        payload.calendarEventID ?? "unused-calendar-event"
    }

    func applyCalendarDelete(
        _ payload: QuickTodoCalendarDeleteSyncPayload,
        now: Date
    ) async throws {}

    func observeCalendarEvent(
        eventID: String?,
        stableIdentity: String,
        now: Date
    ) async throws -> QuickTodoCalendarEventSnapshot? {
        nil
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected expression to throw", file: file, line: line)
    } catch {
        // Expected.
    }
}
