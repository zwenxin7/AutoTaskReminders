import XCTest
import CoreData
@testable import TaskReminder

final class TaskReminderLogicTests: XCTestCase {
    func testTaskRanker() {
        let result = TaskRankerTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }
    
    func testCalendarDetector() {
        let result = CalendarDetectorTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }
    
    func testSettingsManager() {
        let result = SettingsManagerTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }
    
    func testHabitEntity() {
        let result = HabitEntityTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }

    func testQuickTodos() {
        let result = QuickTodoTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }

    @MainActor
    func testReminderSyncEngine() {
        let result = ReminderSyncEngineTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }

    func testNewTaskClassificationQueueDeduplicatesByTaskID() {
        var queue = NewTaskClassificationQueue()
        let original = TaskItem(
            id: "classification-duplicate",
            title: "Original title",
            reminderID: "apple-reminder-original"
        )
        let duplicate = TaskItem(
            id: original.id,
            title: "Updated title",
            reminderID: "apple-reminder-updated"
        )

        XCTAssertTrue(queue.enqueue(original))
        XCTAssertFalse(queue.enqueue(duplicate))
        XCTAssertEqual(queue.tasks, [original])
        XCTAssertEqual(queue.first, original)
        XCTAssertFalse(queue.isEmpty)
    }

    func testNewTaskClassificationQueueRemovesExactIDAndPreservesOrder() {
        var queue = NewTaskClassificationQueue()
        let first = TaskItem(id: "classification-first", title: "First")
        let middle = TaskItem(id: "classification-middle", title: "Middle")
        let last = TaskItem(id: "classification-last", title: "Last")
        [first, middle, last].forEach { XCTAssertTrue(queue.enqueue($0)) }

        queue.remove(taskID: middle.id)

        XCTAssertEqual(queue.tasks, [first, last])
        XCTAssertEqual(queue.first, first)
        queue.remove(taskID: "classification-missing")
        XCTAssertEqual(queue.tasks, [first, last])
        queue.remove(taskID: first.id)
        XCTAssertEqual(queue.tasks, [last])
        XCTAssertEqual(queue.first, last)
    }

    func testNewTaskClassificationQueuePreventsConcurrentTransfers() {
        var queue = NewTaskClassificationQueue()
        let task = TaskItem(id: "classification-in-flight", title: "In flight")
        XCTAssertTrue(queue.enqueue(task))

        XCTAssertTrue(queue.beginTransfer(taskID: task.id))
        XCTAssertFalse(queue.beginTransfer(taskID: task.id))
        XCTAssertTrue(queue.isTransferInFlight(taskID: task.id))

        queue.endTransfer(taskID: task.id)
        XCTAssertFalse(queue.isTransferInFlight(taskID: task.id))
        XCTAssertTrue(queue.beginTransfer(taskID: task.id))
    }

    @MainActor
    func testTaskMoveStagesDeletesAndCommitsInOrder() async throws {
        let operations = TransferOperationRecorder()
        let quickTodos = QuickTodoTransferStoreSpy(operations: operations)
        let reminders = ReminderDeletingSpy(operations: operations)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let task = TaskItem(
            id: "move-success",
            title: "Buy printer paper",
            reminderID: "apple-reminder-success"
        )
        let now = Date(timeIntervalSince1970: 1_900_000_000)

        let item = try await service.move(task, now: now)

        XCTAssertEqual(item.title, task.title)
        XCTAssertEqual(item.createdAt, now)
        XCTAssertEqual(item.sourceReminderID, task.reminderID)
        XCTAssertEqual(item.sourceReminderCleanupPending, true)
        XCTAssertEqual(quickTodos.stageRequests.map(\.sourceReminderID), [task.reminderID])
        XCTAssertEqual(quickTodos.stagedStages.map(\.item), [item])
        XCTAssertEqual(quickTodos.committedStages.map(\.item), [item])
        XCTAssertTrue(quickTodos.rolledBackStages.isEmpty)
        XCTAssertEqual(operations.snapshot(), [
            "stage:\(task.reminderID)",
            "delete:\(task.reminderID)",
            "commit:\(task.reminderID)"
        ])
        let deletedIDs = await reminders.deletedIDs
        XCTAssertEqual(deletedIDs, [task.reminderID])
    }

    @MainActor
    func testTaskMoveRollsBackWhenSourceReminderCannotBeDeleted() async {
        let operations = TransferOperationRecorder()
        let quickTodos = QuickTodoTransferStoreSpy(operations: operations)
        let reminders = ReminderDeletingSpy(shouldFail: true, operations: operations)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let task = TaskItem(
            id: "move-failure",
            title: "Return a package",
            reminderID: "apple-reminder-failure"
        )

        do {
            _ = try await service.move(task)
            XCTFail("A failed Apple Reminder deletion should fail the move")
        } catch let error as TaskToQuickTodoTransferError {
            guard case .couldNotRemoveAppleReminder = error else {
                return XCTFail("Expected an Apple Reminder deletion error")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(quickTodos.stagedStages.count, 1)
        XCTAssertEqual(quickTodos.rolledBackStages, quickTodos.stagedStages)
        XCTAssertTrue(quickTodos.committedStages.isEmpty)
        XCTAssertTrue(quickTodos.persistedItemsBySourceID.isEmpty)
        XCTAssertEqual(operations.snapshot(), [
            "stage:\(task.reminderID)",
            "delete:\(task.reminderID)",
            "rollback:\(task.reminderID)"
        ])
        let deletedIDs = await reminders.deletedIDs
        XCTAssertEqual(deletedIDs, [task.reminderID])
    }

    @MainActor
    func testTaskMoveDoesNotDeleteSourceWhenSmallTodoCannotBeStaged() async {
        let operations = TransferOperationRecorder()
        let quickTodos = QuickTodoTransferStoreSpy(
            shouldFailStage: true,
            operations: operations
        )
        let reminders = ReminderDeletingSpy(operations: operations)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let task = TaskItem(
            id: "move-stage-failure",
            title: "Call the dentist",
            reminderID: "apple-reminder-stage-failure"
        )

        do {
            _ = try await service.move(task)
            XCTFail("An unstaged Small To-Do should fail the move")
        } catch {
            XCTAssertEqual(error as? TaskToQuickTodoTransferError, .couldNotCreateSmallTodo)
        }

        XCTAssertEqual(quickTodos.stageRequests.map(\.sourceReminderID), [task.reminderID])
        XCTAssertTrue(quickTodos.stagedStages.isEmpty)
        XCTAssertTrue(quickTodos.rolledBackStages.isEmpty)
        XCTAssertTrue(quickTodos.committedStages.isEmpty)
        XCTAssertEqual(operations.snapshot(), ["stage:\(task.reminderID)"])
        let deletedIDs = await reminders.deletedIDs
        XCTAssertTrue(deletedIDs.isEmpty)
    }

    @MainActor
    func testTaskMoveReportsCleanupFailureWithoutCommitting() async {
        let operations = TransferOperationRecorder()
        let quickTodos = QuickTodoTransferStoreSpy(
            shouldFailRollback: true,
            operations: operations
        )
        let reminders = ReminderDeletingSpy(shouldFail: true, operations: operations)
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let task = TaskItem(
            id: "move-rollback-failure",
            title: "Schedule annual checkup",
            reminderID: "apple-reminder-rollback-failure"
        )

        do {
            _ = try await service.move(task)
            XCTFail("A failed rollback should be reported explicitly")
        } catch let error as TaskToQuickTodoTransferError {
            guard case .couldNotRestoreAfterFailedRemoval = error else {
                return XCTFail("Expected a staged Small To-Do cleanup error")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(quickTodos.stagedStages.count, 1)
        XCTAssertEqual(quickTodos.rolledBackStages, quickTodos.stagedStages)
        XCTAssertTrue(quickTodos.committedStages.isEmpty)
        XCTAssertEqual(
            quickTodos.persistedItemsBySourceID[task.reminderID]?.sourceReminderID,
            task.reminderID,
            "A failed rollback should leave the durable source link available for sync recovery"
        )
        XCTAssertEqual(operations.snapshot(), [
            "stage:\(task.reminderID)",
            "delete:\(task.reminderID)",
            "rollback:\(task.reminderID)"
        ])
    }

    @MainActor
    func testRepeatedMoveOfSameSourceReminderIsIdempotent() async throws {
        let quickTodos = QuickTodoTransferStoreSpy()
        let reminders = ReminderDeletingSpy()
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let task = TaskItem(
            id: "move-idempotently",
            title: "Refill prescription",
            reminderID: "apple-reminder-idempotent"
        )

        let first = try await service.move(task)
        let second = try await service.move(task)

        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.sourceReminderID, task.reminderID)
        XCTAssertEqual(second.sourceReminderID, task.reminderID)
        XCTAssertEqual(quickTodos.persistedItemsBySourceID.count, 1)
        XCTAssertEqual(quickTodos.stagedStages.map(\.wasCreated), [true, false])
        XCTAssertEqual(quickTodos.committedStages.map(\.item.id), [first.id, first.id])
        XCTAssertTrue(quickTodos.rolledBackStages.isEmpty)
        let deletedIDs = await reminders.deletedIDs
        XCTAssertEqual(deletedIDs, [task.reminderID, task.reminderID])
    }

    @MainActor
    func testConcurrentMovesOfSameSourceAreSerialized() async throws {
        let quickTodos = QuickTodoTransferStoreSpy()
        let reminders = BlockingReminderDeletingSpy()
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let task = TaskItem(
            id: "move-concurrently",
            title: "Pay electricity bill",
            reminderID: "apple-reminder-concurrent"
        )

        let firstMove = Task { try await service.move(task) }
        await reminders.waitUntilDeletionBegins()

        do {
            _ = try await service.move(task)
            XCTFail("A second move should not overlap the first move")
        } catch {
            XCTAssertEqual(
                error as? TaskToQuickTodoTransferError,
                .moveAlreadyInProgress
            )
        }

        await reminders.allowDeletion()
        let movedItem = try await firstMove.value
        XCTAssertEqual(movedItem.sourceReminderID, task.reminderID)
        XCTAssertEqual(quickTodos.stagedStages.count, 1)
        XCTAssertEqual(quickTodos.committedStages.count, 1)
        let deletedIDs = await reminders.deletedIDs
        XCTAssertEqual(deletedIDs, [task.reminderID])
    }

    @MainActor
    func testIdenticalTitlesFromDifferentReminderSourcesRemainDistinct() async throws {
        let quickTodos = QuickTodoTransferStoreSpy()
        let reminders = ReminderDeletingSpy()
        let service = TaskToQuickTodoTransferService(
            quickTodoStore: quickTodos,
            reminderDeleter: reminders
        )
        let firstTask = TaskItem(
            id: "same-title-one",
            title: "Send follow-up",
            reminderID: "apple-reminder-one"
        )
        let secondTask = TaskItem(
            id: "same-title-two",
            title: "Send follow-up",
            reminderID: "apple-reminder-two"
        )

        let first = try await service.move(firstTask)
        let second = try await service.move(secondTask)

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.title, second.title)
        XCTAssertEqual(first.sourceReminderID, firstTask.reminderID)
        XCTAssertEqual(second.sourceReminderID, secondTask.reminderID)
        XCTAssertEqual(Set(quickTodos.persistedItemsBySourceID.keys), [
            firstTask.reminderID,
            secondTask.reminderID
        ])
    }

    @MainActor
    func testBehaviorAnalytics() {
        let result = BehaviorAnalyticsTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }

    @MainActor
    func testEveryTextInputAcceptsKeyboardTyping() {
        let result = TextInputTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }

    @MainActor
    func testQuickTodosDoNotActivateApplicationOnShowOrRaise() async throws {
        _ = NSApplication.shared
        NSApp.deactivate()
        try await Task.sleep(nanoseconds: 50_000_000)
        // NSApp.isActive can become true when a nonactivating panel takes keyboard focus.
        // The system's frontmost process is the actual application activation boundary.
        let frontmostPID = try XCTUnwrap(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        XCTAssertNotEqual(frontmostPID, ProcessInfo.processInfo.processIdentifier)

        for manual in [false, true] {
            let controller = AlertWindowController()
            defer { controller.quickTodoPanel?.close() }
            XCTAssertTrue(controller.showQuickTodoList(manual: manual, onClose: {}))
            let panel = try XCTUnwrap(controller.quickTodoPanel)
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.canBecomeKey)
            XCTAssertFalse(panel.canBecomeMain)
            XCTAssertTrue(panel.isVisible)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(
                NSWorkspace.shared.frontmostApplication?.processIdentifier, frontmostPID,
                "Showing Small To-Dos and its deferred focus retry must preserve the foreground app"
            )

            XCTAssertFalse(controller.showQuickTodoList(manual: manual, onClose: {}))
            XCTAssertTrue(panel.isVisible)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(
                NSWorkspace.shared.frontmostApplication?.processIdentifier, frontmostPID,
                "Raising an existing Small To-Dos panel must preserve the foreground app"
            )
        }
    }

    @MainActor
    func testTaskReminderWindowsAreRaisedAboveNormalAppWindows() {
        let panel = InteractivePanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        WindowPresenter.bringToFront(panel, level: .modalPanel)
        XCTAssertEqual(panel.level, .modalPanel)
        XCTAssertTrue(panel.isVisible)
        panel.close()
    }

    @MainActor
    func testCelebrationPanelIsConnectedAndVisible() {
        AlertWindowController.shared.showCelebration()
        XCTAssertTrue(AlertWindowController.shared.isCelebrationVisible)
        AlertWindowController.shared.closePopup(for: "celebration")
        XCTAssertFalse(AlertWindowController.shared.isCelebrationVisible)
    }

    @MainActor
    func testDelayedCelebrationAppearsAfterCompletionWindowCloses() async throws {
        AlertWindowController.shared.showCelebration(after: 0.05)
        XCTAssertFalse(AlertWindowController.shared.isCelebrationVisible)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(AlertWindowController.shared.isCelebrationVisible)
        AlertWindowController.shared.closePopup(for: "celebration")
    }

    @MainActor
    func testManualQuickTodosAndDailyPlanPresentImmediately() {
        let controller = AlertWindowController.shared
        controller.closeAllPopups()
        controller.showCelebration()

        let quickTodoStart = Date()
        let didShowQuickTodos = controller.showQuickTodoList(manual: true, onClose: {})
        XCTAssertTrue(didShowQuickTodos)
        XCTAssertTrue(controller.isQuickTodoVisible)
        XCTAssertLessThan(Date().timeIntervalSince(quickTodoStart), 1.0)

        let dailyPlanStart = Date()
        controller.showDailyPlan(today: [], later: [], onConfirm: { _ in })
        XCTAssertTrue(controller.isDailyPlanVisible)
        XCTAssertLessThan(Date().timeIntervalSince(dailyPlanStart), 1.0)

        controller.closePopup(for: "quick_todos")
        controller.closePopup(for: "daily_plan")
        controller.closePopup(for: "celebration")
    }

    @MainActor
    func testNativeCloseDoesNotPreventQuickTodoFromReopening() throws {
        let controller = AlertWindowController.shared
        controller.closeAllPopups()

        XCTAssertTrue(controller.showQuickTodoList(manual: true, onClose: {}))
        XCTAssertTrue(controller.isQuickTodoVisible)
        let firstPanel = try XCTUnwrap(controller.quickTodoPanel)
        firstPanel.close()

        XCTAssertFalse(controller.isQuickTodoVisible)
        XCTAssertTrue(controller.showQuickTodoList(manual: true, onClose: {}))
        XCTAssertTrue(controller.isQuickTodoVisible)
        controller.closePopup(for: "quick_todos")
    }

    @MainActor
    func testEveryQuickTodoDismissalPathNotifiesExactlyOnce() throws {
        let controller = AlertWindowController.shared
        controller.closeAllPopups()

        var programmaticCount = 0
        XCTAssertTrue(controller.showQuickTodoList(manual: true) { programmaticCount += 1 })
        controller.closePopup(for: "quick_todos")
        controller.closePopup(for: "quick_todos")
        XCTAssertEqual(programmaticCount, 1)

        var nativeCount = 0
        XCTAssertTrue(controller.showQuickTodoList(manual: true) { nativeCount += 1 })
        try XCTUnwrap(controller.quickTodoPanel).close()
        XCTAssertEqual(nativeCount, 1)

        var closeAllCount = 0
        XCTAssertTrue(controller.showQuickTodoList(manual: true) { closeAllCount += 1 })
        controller.closeAllPopups()
        XCTAssertEqual(closeAllCount, 1)
    }

    @MainActor
    func testMiniProgressRegressionCoverage() {
        let result = MiniProgressTests.runAll()
        XCTAssertEqual(result.failed, 0)
    }

    func testProgressNotesMigrateAndPersistWithoutLosingMetadata() throws {
        let newModel = CoreDataStack.shared.createManagedObjectModel()
        guard let oldModel = newModel.copy() as? NSManagedObjectModel,
              let oldMetadata = oldModel.entitiesByName["ReminderMetadata"] else {
            return XCTFail("Could not create old Core Data model")
        }
        oldMetadata.properties = oldMetadata.properties.filter { $0.name != "progressSegmentsData" }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskReminderNotesMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("TaskReminder.sqlite")

        let oldCoordinator = NSPersistentStoreCoordinator(managedObjectModel: oldModel)
        let oldStore = try oldCoordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL
        )
        let oldContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        oldContext.persistentStoreCoordinator = oldCoordinator
        let metadata = NSEntityDescription.insertNewObject(forEntityName: "ReminderMetadata", into: oldContext)
        metadata.setValue("migration-task", forKey: "reminderID")
        metadata.setValue(30, forKey: "durationMinutes")
        metadata.setValue(5, forKey: "difficulty")
        metadata.setValue(0.4, forKey: "progress")
        metadata.setValue("pending", forKey: "status")
        metadata.setValue(Date(timeIntervalSince1970: 100), forKey: "createdAt")
        metadata.setValue(Date(timeIntervalSince1970: 200), forKey: "lastModifiedAt")
        try oldContext.save()
        try oldCoordinator.remove(oldStore)

        let newCoordinator = NSPersistentStoreCoordinator(managedObjectModel: newModel)
        let migrationOptions: [AnyHashable: Any] = [
            NSMigratePersistentStoresAutomaticallyOption: true,
            NSInferMappingModelAutomaticallyOption: true
        ]
        let migratedStore = try newCoordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL,
            options: migrationOptions
        )
        let newContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        newContext.persistentStoreCoordinator = newCoordinator
        let request = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
        request.predicate = NSPredicate(format: "reminderID == %@", "migration-task")
        request.fetchLimit = 1
        let migratedMetadata = try XCTUnwrap(newContext.fetch(request).first)
        XCTAssertEqual(migratedMetadata.value(forKey: "progress") as? Double, 0.4)
        XCTAssertNil(migratedMetadata.value(forKey: "progressSegmentsData"))

        let savedNote = ProgressSegment(
            timestamp: Date(timeIntervalSince1970: 300),
            progress: 0.4,
            note: "Persisted after migration"
        )
        migratedMetadata.setValue(try JSONEncoder().encode([savedNote]), forKey: "progressSegmentsData")
        try newContext.save()
        try newCoordinator.remove(migratedStore)

        let reopenedCoordinator = NSPersistentStoreCoordinator(managedObjectModel: newModel)
        _ = try reopenedCoordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL,
            options: migrationOptions
        )
        let reopenedContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        reopenedContext.persistentStoreCoordinator = reopenedCoordinator
        let reopenedMetadata = try XCTUnwrap(reopenedContext.fetch(request).first)
        let noteData = try XCTUnwrap(reopenedMetadata.value(forKey: "progressSegmentsData") as? Data)
        let reopenedNotes = try JSONDecoder().decode([ProgressSegment].self, from: noteData)
        XCTAssertEqual(reopenedNotes, [savedNote])
    }

    func testTransferredSmallTodoFieldMigratesWithoutLosingLegacyItems() throws {
        let newModel = CoreDataStack.shared.createManagedObjectModel()
        guard let oldModel = newModel.copy() as? NSManagedObjectModel,
              let oldQuickTodo = oldModel.entitiesByName["QuickTodoEntity"] else {
            return XCTFail("Could not create the legacy Small To-Do model")
        }
        oldQuickTodo.properties = oldQuickTodo.properties.filter {
            $0.name != "sourceReminderID" &&
                $0.name != "sourceReminderCleanupPending"
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskReminderQuickTodoMigration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("TaskReminder.sqlite")
        let legacyID = UUID(uuidString: "B688CB4B-7C3D-4C01-A95B-B5E73602BA9A")!
        let legacyCreatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let oldCoordinator = NSPersistentStoreCoordinator(managedObjectModel: oldModel)
        let oldStore = try oldCoordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL
        )
        let oldContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        oldContext.persistentStoreCoordinator = oldCoordinator
        let legacyItem = NSEntityDescription.insertNewObject(
            forEntityName: "QuickTodoEntity",
            into: oldContext
        )
        legacyItem.setValue(legacyID, forKey: "id")
        legacyItem.setValue("Legacy Small To-Do", forKey: "title")
        legacyItem.setValue(legacyCreatedAt, forKey: "createdAt")
        try oldContext.save()
        try oldCoordinator.remove(oldStore)

        let migrationOptions: [AnyHashable: Any] = [
            NSMigratePersistentStoresAutomaticallyOption: true,
            NSInferMappingModelAutomaticallyOption: true
        ]
        let migratedCoordinator = NSPersistentStoreCoordinator(managedObjectModel: newModel)
        let migratedStore = try migratedCoordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL,
            options: migrationOptions
        )
        let migratedContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        migratedContext.persistentStoreCoordinator = migratedCoordinator
        let request = NSFetchRequest<NSManagedObject>(entityName: "QuickTodoEntity")
        request.predicate = NSPredicate(format: "id == %@", legacyID as CVarArg)
        request.fetchLimit = 1
        let migratedItem = try XCTUnwrap(migratedContext.fetch(request).first)
        XCTAssertEqual(migratedItem.value(forKey: "title") as? String, "Legacy Small To-Do")
        XCTAssertEqual(migratedItem.value(forKey: "createdAt") as? Date, legacyCreatedAt)
        XCTAssertNil(migratedItem.value(forKey: "sourceReminderID"))
        XCTAssertNil(migratedItem.value(forKey: "sourceReminderCleanupPending"))

        migratedItem.setValue("apple-reminder-after-migration", forKey: "sourceReminderID")
        migratedItem.setValue(true, forKey: "sourceReminderCleanupPending")
        try migratedContext.save()
        try migratedCoordinator.remove(migratedStore)

        let reopenedCoordinator = NSPersistentStoreCoordinator(managedObjectModel: newModel)
        _ = try reopenedCoordinator.addPersistentStore(
            ofType: NSSQLiteStoreType,
            configurationName: nil,
            at: storeURL,
            options: migrationOptions
        )
        let reopenedContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        reopenedContext.persistentStoreCoordinator = reopenedCoordinator
        let reopenedItem = try XCTUnwrap(reopenedContext.fetch(request).first)
        XCTAssertEqual(
            reopenedItem.value(forKey: "sourceReminderID") as? String,
            "apple-reminder-after-migration"
        )
        XCTAssertEqual(
            (reopenedItem.value(forKey: "sourceReminderCleanupPending") as? NSNumber)?.boolValue,
            true
        )
    }

    @MainActor
    func testEditedDueDateUsesInjectedReminderWriter() async throws {
        let writer = ReminderDueDateWriterSpy()
        let engine = ReminderSyncEngine(dueDateWriter: writer)
        let dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let task = TaskItem(
            id: "due-date-task",
            title: "Due date task",
            reminderID: "apple-reminder-id",
            dueDate: dueDate
        )

        try await engine.persistDueDate(for: task)
        let firstWrite = await writer.lastWrite
        XCTAssertEqual(firstWrite?.reminderID, "apple-reminder-id")
        XCTAssertEqual(firstWrite?.dueDate, dueDate)

        var clearedTask = task
        clearedTask.dueDate = nil
        try await engine.persistDueDate(for: clearedTask)
        let clearedWrite = await writer.lastWrite
        XCTAssertEqual(clearedWrite?.reminderID, "apple-reminder-id")
        XCTAssertNil(clearedWrite?.dueDate)
    }
}

private actor ReminderDueDateWriterSpy: ReminderDueDateWriting {
    struct Write: Equatable {
        let reminderID: String
        let dueDate: Date?
    }

    private(set) var writes: [Write] = []

    var lastWrite: Write? {
        writes.last
    }

    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {
        writes.append(Write(reminderID: reminderID, dueDate: dueDate))
    }
}

@MainActor
private final class QuickTodoTransferStoreSpy: QuickTodoTransferStoring {
    struct StageRequest: Equatable {
        let title: String
        let sourceReminderID: String
        let now: Date
    }

    enum TestError: LocalizedError {
        case stageFailed
        case rollbackFailed

        var errorDescription: String? {
            switch self {
            case .stageFailed: return "Test stage failed."
            case .rollbackFailed: return "Test rollback failed."
            }
        }
    }

    let shouldFailStage: Bool
    let shouldFailRollback: Bool
    let operations: TransferOperationRecorder?
    private(set) var stageRequests: [StageRequest] = []
    private(set) var stagedStages: [QuickTodoTransferStage] = []
    private(set) var rolledBackStages: [QuickTodoTransferStage] = []
    private(set) var committedStages: [QuickTodoTransferStage] = []
    private(set) var persistedItemsBySourceID: [String: QuickTodoItem] = [:]

    init(
        shouldFailStage: Bool = false,
        shouldFailRollback: Bool = false,
        operations: TransferOperationRecorder? = nil
    ) {
        self.shouldFailStage = shouldFailStage
        self.shouldFailRollback = shouldFailRollback
        self.operations = operations
    }

    func stageTransferredTask(
        title: String,
        sourceReminderID: String,
        now: Date
    ) throws -> QuickTodoTransferStage {
        stageRequests.append(StageRequest(
            title: title,
            sourceReminderID: sourceReminderID,
            now: now
        ))
        operations?.append("stage:\(sourceReminderID)")
        if shouldFailStage { throw TestError.stageFailed }

        let stage: QuickTodoTransferStage
        if let existing = persistedItemsBySourceID[sourceReminderID] {
            stage = QuickTodoTransferStage(item: existing, wasCreated: false)
        } else {
            let item = QuickTodoItem(
                title: title,
                createdAt: now,
                sourceReminderID: sourceReminderID,
                sourceReminderCleanupPending: true
            )
            persistedItemsBySourceID[sourceReminderID] = item
            stage = QuickTodoTransferStage(item: item, wasCreated: true)
        }
        stagedStages.append(stage)
        return stage
    }

    func rollbackTransferredTask(_ stage: QuickTodoTransferStage) throws {
        rolledBackStages.append(stage)
        operations?.append("rollback:\(stage.item.sourceReminderID ?? "missing-source")")
        if shouldFailRollback { throw TestError.rollbackFailed }
        if stage.wasCreated, let sourceReminderID = stage.item.sourceReminderID {
            persistedItemsBySourceID.removeValue(forKey: sourceReminderID)
        }
    }

    func commitTransferredTask(_ stage: QuickTodoTransferStage, now: Date) {
        committedStages.append(stage)
        operations?.append("commit:\(stage.item.sourceReminderID ?? "missing-source")")
    }
}

private final class TransferOperationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func append(_ event: String) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private actor ReminderDeletingSpy: ReminderDeleting {
    enum TestError: LocalizedError {
        case deletionFailed

        var errorDescription: String? { "Test deletion failed." }
    }

    let shouldFail: Bool
    let operations: TransferOperationRecorder?
    private(set) var deletedIDs: [String] = []

    init(
        shouldFail: Bool = false,
        operations: TransferOperationRecorder? = nil
    ) {
        self.shouldFail = shouldFail
        self.operations = operations
    }

    func deleteReminder(withID reminderID: String) async throws {
        deletedIDs.append(reminderID)
        operations?.append("delete:\(reminderID)")
        if shouldFail { throw TestError.deletionFailed }
    }
}

private actor BlockingReminderDeletingSpy: ReminderDeleting {
    private(set) var deletedIDs: [String] = []
    private var deletionStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var deletionRelease: CheckedContinuation<Void, Never>?

    func deleteReminder(withID reminderID: String) async throws {
        deletedIDs.append(reminderID)
        deletionStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        await withCheckedContinuation { continuation in
            deletionRelease = continuation
        }
    }

    func waitUntilDeletionBegins() async {
        guard !deletionStarted else { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func allowDeletion() {
        deletionRelease?.resume()
        deletionRelease = nil
    }
}
