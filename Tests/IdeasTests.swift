import AppKit
import CoreData
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class IdeasTests: XCTestCase {
    private let week = "week:2026-11-30"
    private let nextWeek = "week:2026-12-07"
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    /// December 2, 2026 is a Wednesday.
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 2) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// A real sync engine, Core Data and settings, with a fake Reminders service.
    @MainActor final class Fixture {
        let service = IdeasReminderService()
        let suite = "IdeasTests.\(UUID().uuidString)"
        let defaults: UserDefaults
        let stack: CoreDataStack
        let context: SwitchableContext
        let reconciler: ExternalSyncReconciler
        private(set) var store: IdeasStore!
        private(set) var engine: ReminderSyncEngine!
        var choices: [String: [String]] = [:]
        var forgotten: [String] = []
        var skipped: [String] = []
        var reviewed: [String] = []
        var recurring: [String: String] = [:]

        init() async throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            stack = CoreDataStack(configuration: .inMemory())
            try await stack.prepare()
            let context = SwitchableContext(concurrencyType: .mainQueueConcurrencyType)
            context.persistentStoreCoordinator = stack.persistentContainer.persistentStoreCoordinator
            self.context = context
            let service = service
            reconciler = ExternalSyncReconciler(
                operationStoreProvider: { SyncOperationStore(context: context) },
                reminderService: service, reminderDeleter: service,
                reminderModeProvider: { .shadow }, calendarModeProvider: { .legacy },
                completionRecognizer: { _, _ in false })
            restart()
        }

        /// Keeps Reminders, settings and task details, but nothing held in memory.
        func restart() {
            store = IdeasStore(defaults: defaults,
                choose: { [unowned self] id, period in
                    if choices[period]?.contains(id) != true { choices[period, default: []].append(id) }
                },
                forget: { [unowned self] id in
                    forgotten.append(id)
                    for key in choices.keys { choices[key]?.removeAll { $0 == id } }
                },
                skipReview: { [unowned self] in skipped.append($0) },
                recurringTitle: { [unowned self] in recurring[$0] })
            let reconciler = reconciler
            engine = ReminderSyncEngine(reminderService: service, ideasStore: store,
                listThemes: ListThemeStore(defaults: defaults),
                transferredQuickTodoLookup: { _ in nil }, transferredQuickTodoProvider: { [] },
                pendingTransferredQuickTodoProvider: { [] }, transferredQuickTodoCleanupCompleter: { _ in },
                transferredQuickTodoCalendarSync: { _, _ in }, transferredTaskMetadataRemover: { _ in },
                dailyPlanTaskRemover: { _ in }, persistenceContext: context,
                reminderSyncModeProvider: { .active }, reconcilerProvider: { reconciler })
            engine.onNewReminderDetected = { [unowned self] in reviewed.append($0.id) }
        }

        /// Sets up Ideas with two ideas and one task that has already been reviewed.
        func seed() async throws {
            await service.put("task", list: "inbox")
            await service.put("idea1", list: "ideas", created: Date(timeIntervalSince1970: 1_000))
            await service.put("idea2", list: "ideas", created: Date(timeIntervalSince1970: 2_000))
            await service.addList("ideas", "Ideas")
            XCTAssertTrue(engine.updateTaskMetadata(for: "task", priority: .medium, category: .mustDo,
                durationMinutes: 30, difficulty: nil, progress: nil, status: .pending))
            try await engine.setUpIdeas(listID: "ideas")
            await sync()
            reviewed = []
        }
        func sync(file: StaticString = #filePath, line: UInt = #line) async {
            let outcome = await engine.sync()
            XCTAssertEqual(outcome, .succeeded, file: file, line: line)
        }
        func hasDetails(_ id: String) throws -> Bool {
            let request = NSFetchRequest<NSManagedObject>(entityName: "ReminderMetadata")
            request.predicate = NSPredicate(format: "reminderID == %@", id)
            return try context.count(for: request) > 0
        }
        var taskIDs: [String] { engine.allTasks.map(\.id).sorted() }
        var ideaIDs: [String] { engine.ideas.map(\.id).sorted() }
        func close() { defaults.removePersistentDomain(forName: suite) }
    }

    private func withFixture(seeded: Bool = true, _ body: @MainActor (Fixture) async throws -> Void) async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        if seeded { try await fixture.seed() }
        try await body(fixture)
        _ = await fixture.engine.sync()
    }
    private func assertThrows(_ expected: IdeaError? = nil, _ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do { try await body(); XCTFail("Expected an error", file: file, line: line) }
        catch { if let expected { XCTAssertEqual(error as? IdeaError, expected, file: file, line: line) } }
    }

    // MARK: Separation

    func testIdeasNeverBecomeTasksOrAskForReviewEvenWithDatesOrAfterARestart() async throws {
        try await withFixture { f in
            await f.service.put("dated", list: "ideas", due: Date(timeIntervalSinceNow: -86_400))
            await f.service.put("new", list: "inbox")
            await f.sync()
            XCTAssertEqual(f.taskIDs, ["new", "task"])
            XCTAssertEqual(f.ideaIDs, ["dated", "idea1", "idea2"])
            XCTAssertEqual(f.reviewed, ["new"], "Ordinary new tasks are still reviewed")
            XCTAssertEqual(f.engine.planningTasks.map(\.id).sorted(), ["new", "task"])
            XCTAssertNil(f.engine.phoneTaskReferences["idea1"])
            f.reviewed = []
            f.restart()
            await f.sync()
            XCTAssertEqual(f.ideaIDs, ["dated", "idea1", "idea2"])
            XCTAssertEqual(f.reviewed, ["new"])
        }
    }

    func testCheckedOffIdeasDoNotCountAndAFailedSyncKeepsTheList() async throws {
        try await withFixture { f in
            await f.service.put("done", list: "ideas", completed: Date())
            await f.service.put("finished", list: "inbox", completed: Date())
            await f.sync()
            XCTAssertEqual(f.engine.recentlyCompletedTasks.map(\.id), ["finished"])
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2"])
            await f.service.fail(.fetch)
            let outcome = await f.engine.sync()
            XCTAssertNotEqual(outcome, .succeeded)
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2"])
            XCTAssertEqual(f.taskIDs, ["task"])
            await f.service.fail(nil)
        }
    }

    func testStepsFollowTheirBigTaskWhicheverListTheyAreIn() {
        let task = TaskHierarchyMetadata(), idea = TaskHierarchyMetadata(), copied = TaskHierarchyMetadata()
        func reminder(_ id: String, _ list: String, _ link: TaskHierarchyMetadata?) -> ReminderSnapshot {
            ReminderSnapshot(id: id, title: id, dueDate: nil, isCompleted: false, completionDate: nil,
                             listIdentifier: list, listName: nil, hierarchy: link)
        }
        let result = IdeaRules.ideaIDs(in: [
            reminder("task", "inbox", task), reminder("taskStep", "ideas", .init(parentID: task.id)),
            reminder("idea", "ideas", idea), reminder("ideaStep", "inbox", .init(parentID: idea.id)),
            reminder("copy", "ideas", copied), reminder("original", "inbox", copied),
            reminder("sharedStep", "inbox", .init(parentID: copied.id)), reminder("orphan", "ideas", .init(parentID: UUID()))
        ], listID: "ideas")
        XCTAssertEqual(result.ideas, ["idea", "copy"])
        XCTAssertEqual(result.steps, ["ideaStep"])
    }

    func testMovingATaskIntoIdeasInRemindersStopsItBeingATask() async throws {
        try await withFixture { f in
            await f.service.relist("task", to: "ideas")
            await f.sync()
            XCTAssertEqual(f.taskIDs, [])
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2", "task"])
            await f.service.relist("idea1", to: "inbox")
            await f.sync()
            XCTAssertEqual(f.reviewed, ["idea1"], "Moving an idea out in Reminders makes it an ordinary new task")
        }
    }

    // MARK: Setup

    func testTheFirstIdeaCreatesAListAndAnExistingOneNeedsAChoice() async throws {
        try await withFixture(seeded: false) { f in
            let first = try await f.engine.addIdea(title: "  Learn pottery ")
            XCTAssertEqual(first, .added)
            XCTAssertEqual(f.engine.ideas.map(\.title), ["Learn pottery"])
            XCTAssertEqual(f.store.list?.title, "Ideas")
            _ = try await f.engine.addIdea(title: "Second")
            let count = await f.service.catalog.lists.count
            XCTAssertEqual(count, 3, "Only one list is created")
            await f.sync()
            XCTAssertEqual(f.reviewed, [])
        }
        try await withFixture(seeded: false) { f in
            await f.service.addList("mine", "ideas")
            await f.service.put("old", list: "mine")
            await f.sync()
            let result = try await f.engine.addIdea(title: "New")
            XCTAssertEqual(result, .needsSetup)
            XCTAssertNil(f.store.list)
            XCTAssertEqual(f.taskIDs, ["old"], "Nothing is hidden without asking")
            XCTAssertEqual(f.store.existingLists.map(\.calendarIdentifier), ["mine"])
            XCTAssertEqual(f.store.newListTitle, "TaskReminder Ideas")
            f.recurring["mine"] = "Laundry"
            await assertThrows(.usedByRecurringTask("Laundry")) { try await f.engine.setUpIdeas(listID: "mine") }
            XCTAssertNil(f.store.list)
            try await f.engine.setUpIdeas(listID: nil)
            XCTAssertEqual(f.store.list?.title, "TaskReminder Ideas")
            await f.sync()
            XCTAssertEqual(f.taskIDs, ["old"])
        }
    }

    func testListCreationAndAccessFailuresAreReportedWithoutSavingSettings() async throws {
        try await withFixture(seeded: false) { f in
            for failure in [IdeasReminderService.Failure.catalog, .createList] {
                await f.service.fail(failure)
                await assertThrows { _ = try await f.engine.addIdea(title: "Keep me") }
                XCTAssertNil(f.store.list)
            }
            await f.service.fail(nil)
            await f.service.addList("shared", "Ideas", writable: false)
            let result = try await f.engine.addIdea(title: "Keep me")
            XCTAssertEqual(result, .added, "A read-only list can't be used, so a new name is")
            XCTAssertEqual(f.store.list?.title, "TaskReminder Ideas")
        }
    }

    func testTheListIsFoundAfterARenameOrNewIDButNeverGuessed() async throws {
        try await withFixture { f in
            await f.service.addList("ideas", "Someday")
            await f.sync()
            XCTAssertEqual(f.store.list?.title, "Someday")

            await f.service.removeList("ideas")
            await f.service.addList("ideas2", "Someday")
            for id in ["idea1", "idea2"] { await f.service.relist(id, to: "ideas2") }
            await f.sync()
            XCTAssertEqual(f.store.list?.id, "ideas2")
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2"])

            await f.service.removeList("ideas2")
            await f.service.addList("a", "Someday")
            await f.service.addList("b", "Someday")
            await f.service.relist("idea1", to: "a")
            await f.sync()
            XCTAssertTrue(f.store.isListMissing)
            XCTAssertEqual(f.reviewed, [], "Possible ideas must not flood review")
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2"], "The last list is kept")
            XCTAssertEqual(f.taskIDs, ["task"], "Known ideas must not become tasks and prompt reminders")
            XCTAssertNotNil(f.engine.lastSyncError)
            let result = try await f.engine.addIdea(title: "x")
            XCTAssertEqual(result, .needsSetup)
            await assertThrows(.listMissing) { _ = try await f.engine.addIdeaToWeek("idea1", periodID: self.week) }

            await f.service.removeList("b")
            await f.sync()
            XCTAssertFalse(f.store.isListMissing)
            XCTAssertEqual(f.ideaIDs, ["idea1"])
        }
    }

    // MARK: Adding to a week

    func testAddingMovesTheSameReminderSkipsReviewAndKeepsItsDate() async throws {
        for changesID in [false, true] {
            try await withFixture { f in
                let due = Date(timeIntervalSince1970: 2_000_000_000)
                await f.service.put("idea1", list: "ideas", due: due, created: Date(timeIntervalSince1970: 1_000))
                await f.sync()
                await f.service.changeIDs(changesID)
                let change = try await f.engine.addIdeaToWeek("idea1", periodID: week)
                XCTAssertEqual(change.taskID, changesID ? "idea1-moved" : "idea1")
                XCTAssertEqual(f.choices, [week: [change.taskID]])
                XCTAssertEqual(f.skipped, [change.taskID])
                XCTAssertNil(f.store.move)
                let task = try XCTUnwrap(f.engine.allTasks.first { $0.id == change.taskID })
                XCTAssertEqual(task.dueDate, due)
                XCTAssertEqual(task.durationMinutes, 30)
                XCTAssertEqual(task.priority, .medium)
                XCTAssertEqual(task.reminderListIdentifier, "inbox")
                await f.sync()
                f.restart()
                await f.sync()
                XCTAssertEqual(f.reviewed, [], "No review after a sync or restart")
                XCTAssertEqual(f.taskIDs, [change.taskID, "task"].sorted())
                XCTAssertEqual(f.ideaIDs, ["idea2"])
                let total = await f.service.reminders.count
                XCTAssertEqual(total, 3, "There is never a second copy")
            }
        }
    }

    func testNextWeekListChoiceAndListsThatCannotBeUsed() async throws {
        try await withFixture { f in
            XCTAssertEqual(f.store.targets.map(\.calendarIdentifier), ["inbox", "projects"],
                           "Only writable lists in the same account")
            XCTAssertEqual(f.store.target?.calendarIdentifier, "inbox")
            let change = try await f.engine.addIdeaToWeek("idea1", periodID: nextWeek, listID: "projects")
            XCTAssertEqual(f.choices, [nextWeek: [change.taskID]])
            XCTAssertEqual(f.store.target?.calendarIdentifier, "projects", "+ uses this list next time")
            await assertThrows(.needsList) {
                _ = try await f.engine.addIdeaToWeek("idea2", periodID: self.week, listID: "other")
            }
            f.restart()
            await f.sync()
            XCTAssertEqual(f.store.target?.calendarIdentifier, "projects")
            await f.service.removeList("projects")
            await f.service.setDefault("ideas")
            await f.sync()
            XCTAssertNil(f.store.target)
            await assertThrows(.needsList) { _ = try await f.engine.addIdeaToWeek("idea2", periodID: self.week) }
            XCTAssertEqual(f.ideaIDs, ["idea2"])
        }
    }

    func testAnIdeaChangedOnAnotherDeviceIsLeftAlone() async throws {
        try await withFixture { f in
            await f.service.relist("idea1", to: "projects")
            await assertThrows(.unavailable) { _ = try await f.engine.addIdeaToWeek("idea1", periodID: self.week) }
            await assertThrows(.unavailable) { try await f.engine.deleteIdea("idea1") }
            let reminder = await f.service.reminders["idea1"]
            XCTAssertEqual(reminder?.listIdentifier, "projects", "It's a task now, so it must not be moved or deleted")
            try await f.engine.deleteIdea("idea2")
            let deleted = await f.service.reminders["idea2"]
            XCTAssertNil(deleted)
            XCTAssertEqual(f.choices, [:])
        }
    }

    func testFailuresLeaveOneIdeaAndNoChoice() async throws {
        try await withFixture { f in
            await f.service.fail(.move)
            await assertThrows { _ = try await f.engine.addIdeaToWeek("idea1", periodID: self.week) }
            XCTAssertNil(f.store.move)
            await f.service.fail(nil)

            f.context.failsSaves = true
            await assertThrows(.detailsNotSaved) { _ = try await f.engine.addIdeaToWeek("idea1", periodID: self.week) }
            f.context.failsSaves = false
            XCTAssertNil(f.store.move)
            let reminder = await f.service.reminders["idea1"]
            XCTAssertEqual(reminder?.listIdentifier, "ideas", "It moves back")
            await f.sync()
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2"])
            XCTAssertEqual(f.taskIDs, ["task"])
            XCTAssertEqual(f.choices, [:])
            XCTAssertFalse(try f.hasDetails("idea1"))
        }
    }

    func testAnUnfinishedMoveIsFinishedLaterWithoutReview() async throws {
        for changesID in [false, true] {
            try await withFixture { f in
                await f.service.changeIDs(changesID)
                await f.service.failMovesAfterFirst()
                f.context.failsSaves = true
                await assertThrows(.moveNotUndone("Inbox")) {
                    _ = try await f.engine.addIdeaToWeek("idea1", periodID: self.week)
                }
                XCTAssertNotNil(f.store.move)
                _ = await f.engine.sync()
                XCTAssertNotNil(f.store.move, "Keep trying while details can't be saved")
                XCTAssertEqual(f.reviewed, [])
                await assertThrows(.moveNotUndone("Inbox")) {
                    _ = try await f.engine.addIdeaToWeek("idea2", periodID: self.week)
                }
                f.context.failsSaves = false
                f.restart()
                await f.sync()
                let id = changesID ? "idea1-moved" : "idea1"
                XCTAssertNil(f.store.move)
                XCTAssertEqual(f.choices, [week: [id]])
                XCTAssertTrue(try f.hasDetails(id))
                XCTAssertEqual(f.reviewed, [])
            }
        }
    }

    func testARestartBeforeTheMoveLeavesTheIdeaAlone() async throws {
        try await withFixture { f in
            f.store.begin(.init(reminderID: "idea1", title: "idea1", createdAt: Date(timeIntervalSince1970: 1_000),
                                targetListID: "inbox", periodID: week))
            f.restart()
            await f.sync()
            XCTAssertNil(f.store.move)
            XCTAssertEqual(f.ideaIDs, ["idea1", "idea2"])
            XCTAssertEqual(f.choices, [:])
        }
    }

    func testASyncDuringAMoveWaitsAndASecondClickDoesNothing() async throws {
        try await withFixture { f in
            await f.service.changeIDs(true)
            await f.service.setDelay(80_000_000)
            async let first = f.engine.addIdeaToWeek("idea1", periodID: week)
            async let outcome = f.engine.sync()
            let change = try await first
            _ = await outcome
            await f.service.setDelay(0)
            XCTAssertEqual(f.reviewed, [])
            await assertThrows(.unavailable) { _ = try await f.engine.addIdeaToWeek("idea1", periodID: self.week) }
            await f.sync()
            XCTAssertEqual(f.choices, [week: [change.taskID]])
            XCTAssertEqual(f.reviewed, [])
        }
    }

    func testUndoMovesItBackAndAFailedUndoKeepsTheTask() async throws {
        for changesID in [false, true] {
            try await withFixture { f in
                await f.service.changeIDs(changesID)
                let change = try await f.engine.addIdeaToWeek("idea1", periodID: week)
                await f.service.fail(.move)
                await assertThrows { try await f.engine.undoIdea(change) }
                XCTAssertTrue(f.taskIDs.contains(change.taskID))
                XCTAssertEqual(f.choices[week], [change.taskID])
                XCTAssertTrue(try f.hasDetails(change.taskID))
                await f.service.fail(nil)

                let idea = try await f.engine.undoIdea(change)
                await f.sync()
                XCTAssertEqual(f.ideaIDs, [idea.id, "idea2"].sorted())
                XCTAssertEqual(f.taskIDs, ["task"])
                XCTAssertEqual(f.choices[week], [])
                XCTAssertFalse(try f.hasDetails(change.taskID))
                XCTAssertEqual(f.reviewed, [])
            }
        }
        try await withFixture { f in
            await f.service.relist("task", to: "ideas")
            await f.sync()
            let change = try await f.engine.addIdeaToWeek("task", periodID: week)
            try await f.engine.undoIdea(change)
            XCTAssertTrue(try f.hasDetails("task"), "Undo keeps details from when it was a task before")
        }
    }

    func testAChoiceIsSavedWhileThatWeeksPlanIsOpenAndSurvivesSkip() throws {
        let suite = "IdeasTests.focus.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = at(9)
        let items = ["idea", "old"].map { TaskItem(id: $0, title: $0, reminderID: $0) }
        let store = FocusStore(defaults: defaults, nowProvider: { now }, calendar: calendar,
            makePlanner: { [calendar] _ in FocusPlanner(roots: items, now: now, calendar: calendar) },
            isReady: { true }, goalsNeedPlanning: { _ in false }, didOfferGoals: {}, didHandleToday: {})
        store.add("old", to: store.period(.week))
        XCTAssertNotNil(store.undo)
        store.openPlan(.thisWeek)
        store.choose("idea", inPeriodID: week)
        XCTAssertNil(store.undo, "An older Undo must not take the idea out")
        XCTAssertTrue(store.contains("idea", in: store.period(.week)), "The open plan shows it")
        store.skipPlan()
        XCTAssertEqual(store.choices(in: store.period(.week)), ["old", "idea"])
        store.choose("idea", inPeriodID: week)
        XCTAssertEqual(store.choices(in: store.period(.week)), ["old", "idea"])
    }

    // MARK: Quiet times

    func testQuietTimesStopAtEachLimit() {
        let now = at(9)
        func planner(_ tasks: [TaskItem], goals: [String] = []) -> FocusPlanner {
            FocusPlanner(roots: tasks, goals: [week: goals], now: now, calendar: calendar)
        }
        func task(_ id: String, due: Date? = nil, done: Bool = false) -> TaskItem {
            TaskItem(id: id, title: id, reminderID: id, dueDate: due, dueDateHasTime: due != nil, isCompleted: done)
        }
        XCTAssertTrue(IdeaRules.isQuiet(planner([]), weekChoices: []))
        XCTAssertFalse(IdeaRules.isQuiet(planner([task("late", due: at(8))]), weekChoices: []))
        XCTAssertFalse(IdeaRules.isQuiet(planner([task("a", due: at(23, 59, day: 4))]), weekChoices: []))
        XCTAssertTrue(IdeaRules.isQuiet(planner([task("a", due: at(0, day: 5))]), weekChoices: []))
        XCTAssertTrue(IdeaRules.isQuiet(planner([task("a", due: at(8), done: true)]), weekChoices: []))
        let open = [task("a"), task("b"), task("c")]
        XCTAssertTrue(IdeaRules.isQuiet(planner(open), weekChoices: ["a", "b"]))
        XCTAssertFalse(IdeaRules.isQuiet(planner(open), weekChoices: ["a", "b", "c"]))
        XCTAssertFalse(IdeaRules.isQuiet(planner(open, goals: ["c"]), weekChoices: ["a", "b"]))
        XCTAssertTrue(IdeaRules.isQuiet(planner(open, goals: ["b"]), weekChoices: ["a", "b"]), "Count a goal once")
        XCTAssertTrue(IdeaRules.isQuiet(planner([task("a"), task("b"), task("c", done: true)]), weekChoices: ["a", "b", "c"]))
    }

    func testPicksStayTheSameAllDayAndReachEveryIdea() {
        let ideas = (0..<7).map { Idea(id: "\($0)", title: "", createdAt: Date(timeIntervalSince1970: Double($0))) }
        XCTAssertEqual(IdeaRules.picks(ideas, on: at(1), calendar: calendar),
                       IdeaRules.picks(ideas.reversed(), on: at(23), calendar: calendar))
        XCTAssertEqual(IdeaRules.picks([], on: at(9), calendar: calendar), [])
        for count in 1...7 {
            let some = Array(ideas.prefix(count))
            var seen = Set<String>()
            for day in 1...count {
                let picks = IdeaRules.picks(some, on: at(9, day: day), calendar: calendar)
                XCTAssertEqual(Set(picks.map(\.id)).count, min(3, count), "No idea appears twice")
                seen.formUnion(picks.map(\.id))
            }
            XCTAssertEqual(seen.count, count, "Older ideas come up too")
        }
    }

    // MARK: Sidebar

    private func wait(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func elements(_ root: Any) -> [AnyObject] {
        let object = root as AnyObject
        return [object] + (object.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }
    private func find(_ id: String, in window: NSWindow) -> AnyObject? {
        elements(window).first { $0.accessibilityIdentifier?() == id }
    }
    private func press(_ id: String, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) async throws {
        let control = try XCTUnwrap(find(id, in: window), "Missing \(id)", file: file, line: line)
        XCTAssertTrue(control.accessibilityPerformPress?() ?? false, id, file: file, line: line)
        try await wait(0.35)
    }
    private func capture(_ window: NSWindow, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] else { return }
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("ideas-\(name).png"))
    }
    private func enableAccessibility() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
    }

    @MainActor private final class Panel {
        let later: SmartLaterCoordinatorTests.Fixture
        let planning: EdgePlanningModel
        let focus: FocusStore
        let ideas: EdgeIdeasModel
        var isReady = true

        init(_ f: Fixture, now: Date, calendar: Calendar) async throws {
            later = try await SmartLaterCoordinatorTests.Fixture(now: now, calendar: calendar)
            planning = EdgePlanningModel(coordinator: later.later, calendarHealth: { .ready(lastSuccess: now) },
                                         isReady: { true }, planDidChange: {})
            let engine = f.engine!
            focus = FocusStore(defaults: f.defaults, nowProvider: { now }, calendar: calendar,
                makePlanner: { _ in FocusPlanner(roots: engine.topLevelTasks, now: now, calendar: calendar) },
                isReady: { true }, goalsNeedPlanning: { _ in false }, didOfferGoals: {}, didHandleToday: {})
            var ready: () -> Bool = { true }
            ideas = EdgeIdeasModel(sync: engine, store: f.store, planning: planning, focus: focus,
                                   nowProvider: { now }, calendar: calendar, isReady: { ready() })
            ready = { [unowned self] in isReady }
        }
        func undo() async throws {
            planning.undo()
            for _ in 0..<100 where planning.checkingTaskID != nil { try await Task.sleep(nanoseconds: 10_000_000) }
        }
    }
    private func withPanel(seeded: Bool = true, _ body: @MainActor (Fixture, Panel) async throws -> Void) async throws {
        try await withFixture(seeded: seeded) { f in
            let panel = try await Panel(f, now: at(9), calendar: calendar)
            defer { panel.later.close() }
            try await body(f, panel)
        }
    }

    func testIdeasAndPlannedTimesShareOneUndoAndRowsStayStill() async throws {
        try await withPanel { f, p in
            p.ideas.panelWillOpen()
            let picks = p.ideas.picks
            XCTAssertEqual(Set(picks.map(\.id)), ["idea1", "idea2"])
            let rows = p.ideas.rows.map(\.id)
            XCTAssertEqual(rows, ["idea2", "idea1"], "Newest first")
            await f.service.changeIDs(true)
            let idea = try XCTUnwrap(picks.first { $0.id == "idea1" })
            await p.ideas.add(idea, to: p.ideas.thisWeek)
            await p.ideas.add(idea, to: p.ideas.thisWeek)
            XCTAssertEqual(f.choices, [week: ["idea1-moved"]], "A second click does nothing")
            XCTAssertEqual(p.ideas.picks, picks)
            XCTAssertEqual(p.ideas.rows.map(\.id), rows)
            XCTAssertEqual(p.ideas.count, 1)
            await f.sync()
            XCTAssertEqual(p.ideas.rows.map(\.id), rows, "A sync doesn't move rows either")

            let item = TaskItem(id: "a", title: "a", reminderID: "a")
            p.later.sync.allTasks = [item]
            let request = try XCTUnwrap(p.planning.coordinator.request(forTaskID: "a"))
            _ = await p.planning.schedule(DateInterval(start: at(18), duration: 1_800), for: request, isSuggested: false)
            try await p.undo()
            XCTAssertEqual(p.later.plan.plannedCalendarBlocks, [])
            XCTAssertEqual(f.choices[week], ["idea1-moved"], "Only the last change is undone")

            let second = try XCTUnwrap(picks.first { $0.id == "idea2" })
            await p.ideas.add(second, to: p.ideas.nextWeek)
            XCTAssertEqual(f.choices[nextWeek], ["idea2-moved"])
            try await p.undo()
            XCTAssertEqual(f.choices[nextWeek], [])
            XCTAssertNil(p.ideas.added["idea2"])
            XCTAssertEqual(Set(p.ideas.picks.map(\.id)), ["idea1", "idea2-moved-moved"], "Its row can be used again")
            XCTAssertEqual(p.planning.message, .notice("Undone."))
            p.ideas.panelDidClose()
            XCTAssertEqual(p.ideas.rows.map(\.id), ["idea2-moved-moved"])
            XCTAssertEqual(p.ideas.picks, [])
        }
    }

    func testFailedUndoShowsAnErrorAndIdeasStayHiddenWhenBusyOrNotReady() async throws {
        try await withPanel { f, p in
            p.ideas.panelWillOpen()
            await p.ideas.add(p.ideas.rows[0], to: p.ideas.thisWeek)
            await f.service.fail(.move)
            try await p.undo()
            guard case .error? = p.planning.message else { return XCTFail("Show why Undo failed") }
            XCTAssertNil(p.planning.checkingTaskID)
            XCTAssertNotNil(p.ideas.added["idea2"])
            await p.ideas.add(p.ideas.rows[1], to: p.ideas.thisWeek)
            guard case .error? = p.planning.message else { return XCTFail("A failed + must show an error") }
            await f.service.fail(nil)
            p.ideas.panelDidClose()

            p.isReady = false
            p.ideas.panelWillOpen()
            XCTAssertEqual(p.ideas.picks, [])
            p.ideas.draft = "Keep"
            await p.ideas.submit()
            XCTAssertEqual(p.ideas.draft, "Keep")
            p.ideas.panelDidClose()
            p.isReady = true
            await f.service.put("late", list: "inbox", due: at(8, day: 1))
            await f.sync()
            p.ideas.panelWillOpen()
            XCTAssertEqual(p.ideas.picks, [], "Late work comes first")
        }
    }

    func testDraftsSetupListChoiceDeleteAndEscape() async throws {
        try await withPanel(seeded: false) { f, p in
            await f.service.addList("mine", "Ideas")
            await f.service.put("old", list: "mine")
            await f.sync()
            p.ideas.draft = "Learn pottery"
            await p.ideas.submit()
            XCTAssertNil(p.ideas.prompt, "A closed panel must not ask a question")
            XCTAssertFalse(p.ideas.holdsOpen)
            p.ideas.panelWillOpen()
            p.ideas.isTyping = true
            await p.ideas.submit()
            XCTAssertEqual(p.ideas.prompt, .setup)
            XCTAssertEqual(p.ideas.taskCount(in: "mine"), 1)
            XCTAssertEqual(p.ideas.draft, "Learn pottery")
            XCTAssertTrue(p.ideas.handleEscape())
            XCTAssertNil(p.ideas.prompt)
            XCTAssertTrue(p.ideas.isTyping, "The question closes first")
            XCTAssertTrue(p.ideas.handleEscape())
            XCTAssertFalse(p.ideas.isTyping)
            XCTAssertFalse(p.ideas.handleEscape(), "Then Escape closes the panel")
            p.ideas.panelDidClose()
            XCTAssertEqual(p.ideas.draft, "Learn pottery", "Closing keeps the draft")

            p.ideas.panelWillOpen()
            await p.ideas.submit()
            f.recurring["mine"] = "Laundry"
            await p.ideas.setUp(listID: "mine")
            XCTAssertNotNil(p.ideas.error)
            XCTAssertEqual(p.ideas.prompt, .setup)
            f.recurring = [:]
            await f.service.fail(.createReminder)
            await p.ideas.setUp(listID: "mine")
            XCTAssertNil(p.ideas.prompt)
            XCTAssertEqual(p.ideas.draft, "Learn pottery", "A failed save keeps the draft")
            await f.service.fail(nil)
            await p.ideas.submit()
            XCTAssertEqual(p.ideas.draft, "")
            await f.sync()
            XCTAssertEqual(Set(p.ideas.rows.map(\.title)), ["Learn pottery", "old"])

            await f.service.setDefault("mine")
            await f.sync()
            let idea = p.ideas.rows[0]
            await p.ideas.add(idea, to: p.ideas.thisWeek)
            XCTAssertEqual(p.ideas.prompt, .lists(idea, p.ideas.thisWeek))
            XCTAssertEqual(f.choices, [:])
            await p.ideas.add(idea, to: p.ideas.thisWeek, listID: "projects")
            XCTAssertNil(p.ideas.prompt)
            XCTAssertEqual(f.choices[week]?.count, 1)

            let old = try XCTUnwrap(p.ideas.rows.first { $0.id == "old" })
            p.ideas.show(.delete(old))
            p.ideas.closePrompt()
            let kept = await f.service.reminders["old"]
            XCTAssertNotNil(kept)
            await p.ideas.delete(old)
            let deleted = await f.service.reminders["old"]
            XCTAssertNil(deleted)
        }
    }

    func testThePanelStaysOpenWhileTypingOrUsingAMenu() async throws {
        let screen = try XCTUnwrap(NSScreen.main)
        try await withPanel { _, p in
            let health = AppHealthState()
            health.setLifecycle(.running)
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            let outside = NSPoint(x: screen.frame.midX + 200, y: screen.frame.midY)
            var pointer = EdgeDeadlinePointer(location: outside)
            let controller = EdgeDeadlinesWindowController(health: health, planning: p.planning, ideas: p.ideas,
                                                           screens: { [screen] }, pointerState: { pointer })
            controller.start()
            defer { controller.stop() }
            try await wait(0.2)
            let handle = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0 is InteractivePanel })
            @MainActor func open() async throws {
                pointer.location = NSPoint(x: handle.frame.minX + 2, y: handle.frame.midY)
                try await wait(0.6)
                XCTAssertTrue(controller.presentation.isPresented)
            }
            let holds: [(String, () -> Void, () -> Void)] = [
                ("typing", { p.ideas.isTyping = true }, { p.ideas.isTyping = false }),
                ("question", { p.ideas.show(.setup) }, { p.ideas.closePrompt() }),
                ("menu", { NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil) },
                 { NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil) })
            ]
            for (name, begin, end) in holds {
                try await open()
                begin()
                pointer.location = outside
                try await wait(0.9)
                XCTAssertTrue(controller.presentation.isPresented, "Stay open: \(name)")
                end()
                try await wait(0.9)
                XCTAssertFalse(controller.presentation.isPresented, "Don't get stuck open: \(name)")
            }
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
            XCTAssertFalse(p.ideas.holdsOpen, "Other menus don't matter while the panel is closed")
        }
    }

    func testThisWeekTasksComeFirstInOtherTasksIncludingChosenSteps() {
        var big = TaskItem(id: "big", title: "big", reminderID: "big")
        big.steps = [TaskItem(id: "step", title: "step", reminderID: "step")]
        let tasks = [TaskItem(id: "a", title: "a", reminderID: "a"), TaskItem(id: "b", title: "b", reminderID: "b"), big]
        let ids = EdgeDeadlineRules.otherTasks(tasks, days: [], now: at(9), thisWeek: ["b", "step"]).map(\.id)
        XCTAssertEqual(Set(ids.prefix(2)), ["b", "big"])
        XCTAssertEqual(ids.last, "a")
    }

    func testNativeControlsAddTypeAndFitInBothThemes() async throws {
        enableAccessibility()
        calendar = .current
        for (width, scheme) in [(CGFloat(248), ColorScheme.light), (280, .dark)] {
            let name = "\(Int(width))-\(scheme == .dark ? "dark" : "light")"
            try await withPanel { f, p in
                await f.service.put("Plan a long weekend trip to the mountains with friends", list: "ideas",
                                    created: Date(timeIntervalSince1970: 3_000))
                await f.sync()
                let window = InteractivePanel(contentRect: NSRect(x: 60, y: 60, width: width, height: 760),
                                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.becomesKeyOnlyIfNeeded = true
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                p.ideas.panelWillOpen()
                let host = EdgeDeadlineHostingView(rootView: IdeasTestPanel(sync: f.engine, panel: p.planning, ideas: p.ideas,
                    now: at(9), week: { Set(f.choices[self.week] ?? []) })
                    .frame(width: width, height: 760).preferredColorScheme(scheme))
                host.sizingOptions = []
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.close() }
                try await wait(0.4)
                XCTAssertFalse(window.isKeyWindow)
                let pick = "edge-idea-pick-idea1-add"
                let frame = try XCTUnwrap(find(pick, in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(frame.maxX, window.frame.maxX)
                XCTAssertTrue((find(pick, in: window)?.accessibilityLabel?() ?? "").contains("to This Week"))
                let ideasToggle = try XCTUnwrap(find("edge-ideas-toggle", in: window)?.accessibilityFrame?())
                let otherToggle = try XCTUnwrap(find("edge-other-toggle", in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(otherToggle.maxX, ideasToggle.minX)
                XCTAssertGreaterThanOrEqual(frame.minY, ideasToggle.maxY - 1, "The bar must not cover an idea")
                try capture(window, "quiet-\(name)")

                try await press(pick, in: window)
                XCTAssertNotNil(find("edge-idea-pick-idea1-added", in: window))
                XCTAssertNotNil(find("edge-plan-undo", in: window))
                XCTAssertNil(find("edge-plan-change", in: window), "Ideas have no planned time to change")
                try capture(window, "added-\(name)")
                try await press("edge-other-toggle", in: window)
                XCTAssertNotNil(find("edge-other-list", in: window))
                try capture(window, "other-\(name)")
                try await press("edge-ideas-toggle", in: window)
                XCTAssertNil(find("edge-other-list", in: window), "Only one list is open")
                XCTAssertNotNil(find(TextInputIdentifier.ideaAdd.rawValue, in: window))
                try capture(window, "list-\(name)")
                try await press("edge-plan-undo", in: window)
                XCTAssertEqual(f.choices[week], [])
                XCTAssertNil(find("edge-idea-idea1-added", in: window))
                XCTAssertNotNil(find("edge-idea-idea1-add", in: window), "Without the pointer, the list stays open after an action")

                for index in 0..<8 { _ = try await f.engine.addIdea(title: "Idea number \(index)") }
                try await wait(0.3)
                try capture(window, "long-\(name)")
                p.ideas.show(.delete(p.ideas.rows[0]))
                try await wait(0.3)
                let delete = try XCTUnwrap(find("edge-idea-delete", in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(delete.maxX, window.frame.maxX - 8)
                try capture(window, "delete-\(name)")
                try await press("edge-idea-cancel", in: window)
                await f.service.fail(.move)
                await p.ideas.add(p.ideas.rows[0], to: p.ideas.thisWeek)
                try await wait(0.3)
                XCTAssertNotNil(find("edge-plan-message", in: window))
                try capture(window, "error-\(name)")
                await f.service.fail(nil)
            }
            try await withPanel(seeded: false) { f, p in
                await f.service.addList("mine", "Ideas")
                await f.service.put("old", list: "mine")
                await f.sync()
                let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: 760),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                p.ideas.panelWillOpen()
                let host = NSHostingView(rootView: IdeasTestPanel(sync: f.engine, panel: p.planning, ideas: p.ideas,
                    now: at(9), week: { [] }).frame(width: width, height: 760).preferredColorScheme(scheme))
                host.sizingOptions = []
                window.contentView = host
                window.orderFrontRegardless()
                defer { window.close() }
                try await wait(0.4)
                try await press("edge-ideas-toggle", in: window)
                try capture(window, "empty-\(name)")
                p.ideas.draft = "Learn pottery"
                await p.ideas.submit()
                try await wait(0.3)
                let use = try XCTUnwrap(find("edge-ideas-use-mine", in: window)?.accessibilityFrame?())
                XCTAssertLessThanOrEqual(use.maxX, window.frame.maxX - 8)
                try capture(window, "setup-\(name)")
                try await press("edge-ideas-create", in: window)
                XCTAssertEqual(p.ideas.rows.map(\.title), ["Learn pottery"])
                XCTAssertEqual(p.ideas.draft, "")
            }
        }
    }

    func testClickingTheFieldTypesAndEnterSavesWhileChoosingCharactersDoesNot() async throws {
        enableAccessibility()
        try await withPanel { f, p in
            let window = InteractivePanel(contentRect: NSRect(x: 60, y: 60, width: 248, height: 760),
                                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.becomesKeyOnlyIfNeeded = true
            p.ideas.panelWillOpen()
            let host = EdgeDeadlineHostingView(rootView: IdeasTestPanel(sync: f.engine, panel: p.planning, ideas: p.ideas,
                now: at(9), week: { [] }).frame(width: 248, height: 760))
            host.sizingOptions = []
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try await wait(0.4)
            try await press("edge-ideas-toggle", in: window)
            XCTAssertFalse(window.isKeyWindow, "Opening Ideas must not take keyboard focus")
            XCTAssertFalse(p.ideas.isTyping)
            // The real panel takes keyboard focus as soon as typing starts.
            p.ideas.isTyping = true
            window.makeKey()
            try await wait(0.4)
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "The field must accept typing")
            editor.insertText("Learn pottery", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await wait(0.2)
            XCTAssertEqual(p.ideas.draft, "Learn pottery")
            editor.insertNewline(nil)
            try await wait(0.4)
            XCTAssertEqual(p.ideas.draft, "")
            XCTAssertTrue(p.ideas.rows.contains { $0.title == "Learn pottery" })
            XCTAssertTrue(p.ideas.isTyping, "Ready for another idea")

            guard window.isKeyWindow, let active = window.firstResponder as? NSTextView else {
                throw XCTSkip("Another app kept keyboard focus, so input methods couldn't be checked")
            }
            p.ideas.draft = "学"
            active.setMarkedText("xi", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(active.hasMarkedText())
            let before = p.ideas.count
            await p.ideas.submit()
            XCTAssertEqual(p.ideas.count, before, "Choosing characters must not save an idea")
        }
    }
}

/// The real sidebar content with isolated reminders and plans.
@MainActor
private struct IdeasTestPanel: View {
    @ObservedObject var sync: ReminderSyncEngine
    @ObservedObject var planning: EdgePlanningModel
    @ObservedObject var ideas: EdgeIdeasModel
    let week: () -> Set<String>
    @StateObject private var presentation: EdgeDeadlinePresentation

    init(sync: ReminderSyncEngine, panel: EdgePlanningModel, ideas: EdgeIdeasModel, now: Date, week: @escaping () -> Set<String>) {
        self.sync = sync; planning = panel; self.ideas = ideas; self.week = week
        let state = EdgeDeadlinePresentation()
        state.now = now; state.isPresented = true
        _presentation = StateObject(wrappedValue: state)
    }

    var body: some View {
        EdgeDeadlinesContent(
            days: EdgeDeadlineRules.days(tasks: sync.planningTasks, now: presentation.now),
            presentation: presentation, planning: planning, ideas: ideas, tasks: sync.planningTasks,
            thisWeek: week(), sessions: [:], colors: [:], onStart: { _ in }
        ) { Text("0 due") }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

actor IdeasReminderService: ReminderServicing, ReminderIdeasServicing {
    enum Failure { case fetch, catalog, createList, createReminder, move }
    private(set) var reminders: [String: ReminderSnapshot] = [:]
    private(set) var catalog = ReminderListCatalog(lists: [
        IdeasReminderService.list("inbox", "Inbox"), IdeasReminderService.list("projects", "Projects")
    ], defaultListID: "inbox")
    private var failure: Failure?
    private var changesIDs = false
    private var failsLaterMoves = false
    private var moves = 0
    private var delay: UInt64 = 0

    private static func list(_ id: String, _ title: String, writable: Bool = true, source: String = "icloud") -> ReminderListSnapshot {
        ReminderListSnapshot(calendarIdentifier: id, title: title, allowsTaskCreation: writable,
                             sourceIdentifier: source, sourceTitle: source == "icloud" ? "iCloud" : "Exchange")
    }
    private func check(_ value: Failure) throws { if failure == value { throw CocoaError(.fileWriteUnknown) } }

    func fail(_ value: Failure?) { failure = value }
    func changeIDs(_ value: Bool) { changesIDs = value }
    func failMovesAfterFirst() { failsLaterMoves = true; moves = 0 }
    func setDelay(_ value: UInt64) { delay = value }
    func setDefault(_ id: String) { catalog.defaultListID = id }
    func removeList(_ id: String) { catalog.lists.removeAll { $0.calendarIdentifier == id } }
    func addList(_ id: String, _ title: String, writable: Bool = true) {
        // Seeding also adds a read-only list and one from another account, which can't be chosen.
        if id == "ideas", !catalog.lists.contains(where: { $0.calendarIdentifier == "locked" }) {
            catalog.lists += [Self.list("locked", "Locked", writable: false), Self.list("other", "Other", source: "exchange")]
        }
        catalog.lists.removeAll { $0.calendarIdentifier == id }
        catalog.lists.append(Self.list(id, title, writable: writable))
    }
    func put(_ id: String, list: String, due: Date? = nil, created: Date = Date(timeIntervalSince1970: 500), completed: Date? = nil) {
        reminders[id] = ReminderSnapshot(id: id, title: id, dueDate: due, isCompleted: completed != nil, completionDate: completed,
            listIdentifier: list, listName: list, creationDate: created)
    }
    func relist(_ id: String, to list: String) {
        guard let value = reminders[id] else { return }
        reminders[id] = copy(value, id: id, list: list)
    }
    private func copy(_ value: ReminderSnapshot, id: String, list: String) -> ReminderSnapshot {
        ReminderSnapshot(id: id, title: value.title, dueDate: value.dueDate, isCompleted: value.isCompleted,
            completionDate: value.completionDate, listIdentifier: list, listName: list,
            hierarchy: value.hierarchy, creationDate: value.creationDate)
    }

    func fetchListCatalog() async throws -> ReminderListCatalog { try check(.catalog); return catalog }
    func createList(named title: String) async throws -> ReminderListSnapshot {
        try check(.createList)
        let list = Self.list(UUID().uuidString, title)
        catalog.lists.append(list)
        return list
    }
    func moveReminder(withID id: String, toList list: String) async throws -> ReminderSnapshot {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        try check(.move)
        moves += 1
        if failsLaterMoves, moves > 1 { throw CocoaError(.fileWriteUnknown) }
        guard let value = reminders.removeValue(forKey: id) else { throw IdeaError.unavailable }
        let moved = copy(value, id: changesIDs ? id + "-moved" : id, list: list)
        reminders[moved.id] = moved
        return moved
    }
    func createReminder(title: String, dueDate: Date?, notes: String?, calendarIdentifier: String?,
                        hierarchy: TaskHierarchyMetadata?) async throws -> ReminderSnapshot {
        try check(.createReminder)
        let id = UUID().uuidString
        let value = ReminderSnapshot(id: id, title: title, dueDate: dueDate, isCompleted: false, completionDate: nil,
            listIdentifier: calendarIdentifier, listName: nil, hierarchy: hierarchy, creationDate: Date())
        reminders[id] = value
        return value
    }
    func requestAccess() async throws -> Bool { true }
    func fetchIncompleteReminders() async throws -> [ReminderSnapshot] {
        try check(.fetch)
        return reminders.values.filter { !$0.isCompleted }.sorted { $0.id < $1.id }
    }
    func fetchCompletedReminders(starting startDate: Date, ending endDate: Date) async throws -> [ReminderSnapshot] {
        reminders.values.filter(\.isCompleted).sorted { $0.id < $1.id }
    }
    func fetchCompletedHierarchyReminders() async throws -> [ReminderSnapshot] {
        reminders.values.filter { $0.isCompleted && $0.hierarchy != nil }
    }
    func fetchReminder(withID id: String) async throws -> ReminderSnapshot? { reminders[id] }
    func applyReminderState(_ payload: ReminderStateSyncPayload) async throws -> ReminderSnapshot {
        guard let value = reminders[payload.reminderID] else { throw IdeaError.unavailable }
        return value
    }
    func completeReminder(withID id: String) async throws {}
    func updateReminderDueDate(withID id: String, dueDate: Date?) async throws {}
    func deleteReminder(withID id: String) async throws { reminders[id] = nil }
    nonisolated func startObserving(onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}
