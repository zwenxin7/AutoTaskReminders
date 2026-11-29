import CoreData
import XCTest
@testable import TaskReminder

@MainActor
final class SmartLaterCoordinatorTests: XCTestCase {
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Real plan storage, Core Data and sync engine, isolated from the app's own data.
    @MainActor private final class Fixture {
        let suite = "SmartLaterCoordinatorTests.\(UUID().uuidString)"
        let defaults: UserDefaults
        let context: SwitchableContext
        let stack: CoreDataStack
        let plan: DailyPlanManager
        let sync: ReminderSyncEngine
        let reconciler: ExternalSyncReconciler
        var now: Date
        var events: [CalendarEventSnapshot] = []
        var loadError: Error?
        var running: [MiniProgressItem] = []
        private(set) var loads = 0
        lazy var later = SmartLaterCoordinator(
            plan: plan, sync: sync, store: LongTermStore(coreDataStack: stack),
            loadEvents: { [unowned self] _ in
                loads += 1
                if let loadError { throw loadError }
                return events
            }, runningTasks: { [unowned self] in running }, nowProvider: { [unowned self] in now }, calendar: calendar)
        private let calendar: Calendar

        init(now: Date, calendar: Calendar) async throws {
            self.now = now
            self.calendar = calendar
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            stack = CoreDataStack(configuration: .inMemory())
            try await stack.prepare()
            let context = SwitchableContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = stack.persistentContainer.persistentStoreCoordinator
            self.context = context
            let service = LaterReminderService()
            let reconciler = ExternalSyncReconciler(
                operationStoreProvider: { SyncOperationStore(context: context) },
                reminderService: service, reminderDeleter: service,
                reminderModeProvider: { .shadow }, calendarModeProvider: { .legacy },
                completionRecognizer: { _, _ in false })
            self.reconciler = reconciler
            sync = ReminderSyncEngine(reminderService: service, persistenceContext: context,
                                      reminderSyncModeProvider: { .active }, reconcilerProvider: { reconciler })
            var clock: () -> Date = { now }
            plan = DailyPlanManager(defaults: defaults, nowProvider: { clock() }, calendar: calendar)
            clock = { [unowned self] in self.now }
        }
        func close() {
            reconciler.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        func savedProgress(_ id: String) throws -> Double? {
            let request = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
            request.predicate = NSPredicate(format: "reminderID == %@", id)
            let reader = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            reader.persistentStoreCoordinator = stack.persistentContainer.persistentStoreCoordinator
            return try reader.fetch(request).first?.value(forKey: "progress") as? Double
        }
    }

    private func withFixture(_ body: @MainActor (Fixture) async throws -> Void) async throws {
        let fixture = try await Fixture(now: at(14, 40), calendar: calendar)
        defer { fixture.close() }
        try await body(fixture)
    }
    private func task(_ id: String = "task", minutes: Int = 45) -> TaskItem {
        TaskItem(id: id, title: id, reminderID: id, dueDate: at(0, day: 2), durationMinutes: minutes)
    }
    private func event(_ start: Date, _ end: Date, allDay: Bool = false, free: Bool = false) -> CalendarEventSnapshot {
        CalendarEventSnapshot(eventID: UUID().uuidString, calendarID: "c", calendarTitle: "Work", calendarColorHex: "#000000",
            title: "Team sync", location: nil, notes: nil, startDate: start, endDate: end, isAllDay: allDay, isFree: free,
            isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
    }
    private func success(_ result: Result<LaterChange, LaterError>, file: StaticString = #filePath, line: UInt = #line) throws -> LaterChange {
        switch result {
        case .success(let change): return change
        case .failure(let error): XCTFail(error.message, file: file, line: line); throw error
        }
    }

    func testLaterAddsASessionSavesEditsAndUndoKeepsThem() async throws {
        try await withFixture { f in
            var edited = task(); f.sync.allTasks = [edited]
            edited.progress = 0.6
            let request = f.later.request(for: edited, moving: nil)
            let slot = try XCTUnwrap(f.later.suggestions(for: request, events: [event(at(15), at(16))]).slots.first)
            XCTAssertEqual(slot, DateInterval(start: at(16, 15), end: at(17)))

            var change = try success(f.later.schedule(slot, for: request, edits: [edited]))
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(16, 15)])
            XCTAssertEqual(try f.savedProgress("task"), 0.6)
            XCTAssertEqual(f.sync.allTasks.first?.dueDate, task().dueDate, "Later never changes the deadline")
            XCTAssertEqual(f.plan.automaticReminderTasks(from: f.sync.allTasks, at: f.now), [], "The task stays quiet")

            change = try success(f.later.change(change, to: DateInterval(start: at(18, 15), end: at(19))))
            XCTAssertEqual(f.plan.plannedCalendarBlocks.map(\.startDate), [at(18, 15)], "Change must not add a session")
            XCTAssertNil(f.later.undo(change))
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
            XCTAssertEqual(f.sync.allTasks.first?.progress, 0.6)
        }
    }

    func testSuggestionsWaitForALateTaskToFinish() async throws {
        try await withFixture { f in
            let late = task("late", minutes: 60), next = task("next", minutes: 30)
            f.sync.allTasks = [late, next]
            f.now = at(16)
            let block = DailyPlanBlock(task: next, startDate: at(17), durationMinutes: 30)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [late, next]))
            // Planned for 4:30 to 5:30, but started at 4:50.
            f.now = at(17)
            let request = f.later.request(for: next, moving: block)
            XCTAssertEqual(f.later.suggestions(for: request, events: []).slots.first?.start, at(17, 30))
            f.running = [MiniProgressItem(id: late.id, title: late.title, progress: 0, elapsedTime: 10 * 60 + 1,
                                          isPaused: false, estimatedMinutes: 60, notes: "", sessions: [], type: .task)]
            let slot = try XCTUnwrap(f.later.suggestions(for: request, events: []).slots.first)
            XCTAssertEqual(slot.start, at(18), "The late task should end at 5:50, followed by the usual buffer")
            XCTAssertTrue(f.later.isStillFree(slot, for: request, events: []))
            let early = DateInterval(start: at(17, 30), duration: 30 * 60)
            XCTAssertFalse(f.later.isStillFree(early, for: request, events: []))
            let review = f.later.review(early, for: request, events: [])
            XCTAssertNil(review.error, "You can still choose an overlapping time")
            XCTAssertEqual(review.warning?.contains("Overlaps late."), true)

            f.running[0].elapsedTime = 90 * 60
            XCTAssertEqual(f.later.suggestions(for: request, events: []).slots.first?.start, at(17, 30))
        }
    }

    func testMovingOneSessionKeepsOthersAndUndoRestoresAStartedWindowExactly() async throws {
        try await withFixture { f in
            let item = task(); f.sync.allTasks = [item]
            let active = DailyPlanBlock(task: item, startDate: at(14, 30), durationMinutes: 30)
            let other = DailyPlanBlock(task: item, startDate: at(20), durationMinutes: 60)
            f.now = at(14)
            XCTAssertNil(f.plan.saveCalendarPlan([active, other], on: f.now, tasks: [item]))
            f.now = at(14, 40)
            f.plan.markScheduledNotification(active, at: f.now)
            let original = try XCTUnwrap(f.plan.scheduledBlock(id: active.id))

            let request = f.later.request(for: item, moving: active)
            XCTAssertEqual(request.minutes, 30, "A move keeps the session's own length")
            var longer = item; longer.durationMinutes = 60
            XCTAssertEqual(f.later.request(for: longer, moving: active).minutes, 60)

            let change = try success(f.later.schedule(DateInterval(start: at(16, 15), end: at(16, 45)), for: request, edits: [item]))
            XCTAssertEqual(change.saved.id, active.id)
            XCTAssertNil(change.saved.lastNotifiedAt, "The moved session must remind again")
            XCTAssertEqual(f.plan.scheduledBlock(id: other.id), other)
            XCTAssertNil(f.later.undo(change))
            XCTAssertEqual(f.plan.scheduledBlock(id: active.id), original)
            XCTAssertEqual(f.plan.scheduledBlock(id: other.id), other)
        }
    }

    func testFailedSaveRestoresThePlanAndEveryEdit() async throws {
        try await withFixture { f in
            let parent = task("parent"), step = task("step")
            f.sync.allTasks = [parent, step]
            f.now = at(14)
            let active = DailyPlanBlock(task: step, startDate: at(14, 30), durationMinutes: 30)
            XCTAssertNil(f.plan.saveCalendarPlan([active], on: f.now, tasks: f.sync.allTasks))
            f.now = at(14, 40)
            let blocks = f.plan.plannedCalendarBlocks
            var editedParent = parent, editedStep = step
            editedParent.progress = 0.2; editedStep.progress = 0.8

            for moving in [active, nil] {
                let request = f.later.request(for: editedStep, parent: editedParent, moving: moving)
                f.context.failsSaves = true
                guard case .failure(let error) = f.later.schedule(
                    DateInterval(start: at(16, 15), end: at(17)), for: request, edits: [editedParent, editedStep])
                else { return XCTFail("A failed save must not schedule anything") }
                XCTAssertTrue(error.message.contains("nothing moved"))
                XCTAssertEqual(f.plan.plannedCalendarBlocks, blocks)
                XCTAssertEqual(f.sync.allTasks.map(\.progress), [0, 0])
                XCTAssertNil(try f.savedProgress("parent"))
                XCTAssertNil(try f.savedProgress("step"))
            }

            f.context.failsSaves = false
            let request = f.later.request(for: editedStep, parent: editedParent, moving: active)
            _ = try success(f.later.schedule(DateInterval(start: at(16, 15), end: at(17)), for: request, edits: [editedParent, editedStep]))
            XCTAssertEqual(try f.savedProgress("parent"), 0.2)
            XCTAssertEqual(try f.savedProgress("step"), 0.8)
        }
    }

    func testInvalidPlanSavesNoEdits() async throws {
        try await withFixture { f in
            var edited = task(); f.sync.allTasks = [edited]
            edited.progress = 0.5
            let request = f.later.request(for: edited, moving: nil)
            guard case .failure = f.later.schedule(DateInterval(start: at(13), end: at(14)), for: request, edits: [edited])
            else { return XCTFail("A past time must be rejected") }
            XCTAssertNil(try f.savedProgress("task"))
            XCTAssertEqual(f.plan.plannedCalendarBlocks, [])
        }
    }

    func testStaleMoveAndUndoLeaveNewerChangesAlone() async throws {
        try await withFixture { f in
            let item = task(); f.sync.allTasks = [item]
            f.now = at(14)
            let active = DailyPlanBlock(task: item, startDate: at(14, 30), durationMinutes: 30)
            XCTAssertNil(f.plan.saveCalendarPlan([active], on: f.now, tasks: [item]))
            let request = f.later.request(for: item, moving: active)
            f.plan.markScheduledState(blockID: active.id, state: .started)
            guard case .failure = f.later.schedule(DateInterval(start: at(16), end: at(16, 30)), for: request, edits: [])
            else { return XCTFail("A started session must not move") }

            let added = try success(f.later.schedule(DateInterval(start: at(18), end: at(18, 45)),
                                                     for: f.later.request(for: item, moving: nil), edits: []))
            f.plan.markScheduledState(blockID: added.saved.id, state: .started)
            XCTAssertNotNil(f.later.undo(added))
            XCTAssertEqual(f.plan.scheduledBlock(id: added.saved.id)?.state, .started)
        }
    }

    func testMissedSessionMovesAndUndoDoesNotShowItAsNew() async throws {
        try await withFixture { f in
            let item = task(); f.sync.allTasks = [item]
            f.now = at(13)
            let block = DailyPlanBlock(task: item, startDate: at(13, 30), durationMinutes: 45)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            f.now = at(14, 40)
            f.plan.reconcileCalendarPlan(tasks: [item], at: f.now)
            XCTAssertEqual(f.plan.missedBlocks(at: f.now).map(\.id), [block.id])
            XCTAssertEqual(f.plan.missedBlocks(at: at(14, 15, day: 2)), [], "Old sessions don't return after a day")
            f.plan.markMissedReminderShown(blockID: block.id, at: f.now)
            XCTAssertEqual(f.plan.missedBlocks(at: f.now), [])

            let missed = try XCTUnwrap(f.plan.scheduledBlock(id: block.id))
            let change = try success(f.later.schedule(DateInterval(start: at(16, 15), end: at(17)),
                                                      for: f.later.request(for: item, moving: missed), edits: []))
            XCTAssertEqual(change.saved.state, .pending)
            XCTAssertNil(f.later.undo(change))
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id), missed)
            XCTAssertEqual(f.plan.missedBlocks(at: f.now), [])
        }
    }

    func testStoppedSessionIsNotMissed() async throws {
        try await withFixture { f in
            let item = task(); f.sync.allTasks = [item]
            f.now = at(14)
            let block = DailyPlanBlock(task: item, startDate: at(14, 30), durationMinutes: 45)
            XCTAssertNil(f.plan.saveCalendarPlan([block], on: f.now, tasks: [item]))
            f.now = at(14, 40)
            f.plan.markScheduledState(blockID: block.id, state: .started)
            f.plan.releaseStartedBlock(id: block.id)
            XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.state, .needsReplan)
            XCTAssertEqual(f.plan.missedBlocks(at: at(16)), [])
        }
    }

    func testSuggestionsIgnoreAllDayAndFreeEventsAndReviewAllowsOverlaps() async throws {
        try await withFixture { f in
            let item = task(); f.sync.allTasks = [item]
            let request = f.later.request(for: item, moving: nil)
            let harmless = [event(at(0), at(0, day: 2), allDay: true), event(at(15), at(20), free: true)]
            XCTAssertEqual(f.later.suggestions(for: request, events: harmless).slots.first?.start, at(15, 15))

            let meeting = [event(at(15), at(16))]
            let shown = DateInterval(start: at(15, 15), end: at(16))
            XCTAssertTrue(f.later.isStillFree(shown, for: request, events: harmless))
            XCTAssertFalse(f.later.isStillFree(shown, for: request, events: meeting), "A new meeting takes the displayed time")
            let overlap = f.later.review(shown, for: request, events: meeting)
            XCTAssertNil(overlap.error)
            XCTAssertTrue(overlap.warning?.contains("Overlaps Team sync.") == true)
            XCTAssertNotNil(f.later.review(DateInterval(start: at(14), duration: 900), for: request, events: []).error)
            XCTAssertNotNil(f.later.review(DateInterval(start: at(23, 45), duration: 2_700), for: request, events: []).error)
        }
    }

    func testMissedReminderWaitsForEventsButNotForACalendarFailure() async throws {
        try await withFixture { f in
            @MainActor func check() async -> Bool? {
                let done = expectation(description: "Calendar checked")
                XCTAssertNil(f.later.isDuringEvent { done.fulfill() }, "Unknown until the calendar is checked")
                await fulfillment(of: [done], timeout: 2)
                return f.later.isDuringEvent {}
            }
            f.events = [event(at(14), at(15))]
            let during = await check()
            XCTAssertEqual(during, true)
            f.now = at(15, 3)
            let buffer = await check()
            XCTAssertEqual(buffer, true, "The few minutes after an event stay quiet")
            f.now = at(15, 6)
            let after = await check()
            XCTAssertEqual(after, false)
            f.now = at(15, 10); f.events = [event(at(15), at(16))]; f.loadError = CocoaError(.fileReadUnknown)
            let failed = await check()
            XCTAssertEqual(failed, false)
            XCTAssertEqual(f.loads, 4, "Results are reused for a minute")
        }
    }
}

private final class SwitchableContext: NSManagedObjectContext, @unchecked Sendable {
    var failsSaves = false
    override func save() throws {
        if failsSaves { throw CocoaError(.fileWriteUnknown) }
        try super.save()
    }
}

private actor LaterReminderService: ReminderServicing, ReminderStateApplying {
    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] { [] }
    func fetchCompletedReminders(starting startDate: Date, ending endDate: Date) async throws -> [ReminderSnapshot] { [] }
    func fetchReminder(withID reminderID: String) async throws -> ReminderSnapshot? { nil }
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        ReminderSnapshot(id: payload.reminderID, title: payload.reminderID, dueDate: nil, isCompleted: false,
                         completionDate: nil, listIdentifier: nil, listName: nil)
    }
    func completeReminder(withID reminderID: String) async throws {}
    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {}
    func deleteReminder(withID reminderID: String) async throws {}
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}
