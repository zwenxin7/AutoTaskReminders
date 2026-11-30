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
