import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class NewTaskTests: XCTestCase {
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    /// Tuesday, December 1, 2026.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 14))! }
    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    // MARK: Rules

    func testRatingSetsTheDueDateFromUrgencyUntilTheUserPicksOne() {
        var draft = NewTaskDraft(title: "Essay")
        for (urgency, offset) in [(0.9, 0), (0.7, 1), (0.4, 3), (0.1, 7)] {
            draft = NewTaskRules.rating(draft, as: PriorityAssessment(importance: 0.8, urgency: urgency), now: now, calendar: calendar)
            XCTAssertEqual(draft.dueDate, day(offset))
        }
        draft = NewTaskRules.steppingDueDate(draft, by: 2, now: now, calendar: calendar)
        XCTAssertEqual(draft.dueDate, day(9))
        XCTAssertFalse(draft.dueDateIsAutomatic)
        draft = NewTaskRules.rating(draft, as: PriorityAssessment(importance: 0.8, urgency: 0.95), now: now, calendar: calendar)
        XCTAssertEqual(draft.dueDate, day(9), "A chosen date is never moved by a later rating")
    }

    func testOnlyAnUnratedTaskCanHaveNoDueDate() {
        var draft = NewTaskDraft(title: "Errand")
        XCTAssertNil(draft.dueDate)
        draft = NewTaskRules.steppingDueDate(draft, by: 1, now: now, calendar: calendar)
        XCTAssertEqual(draft.dueDate, day(0))
        draft = NewTaskRules.steppingDueDate(draft, by: -1, now: now, calendar: calendar)
        XCTAssertNil(draft.dueDate)
        XCTAssertTrue(draft.dueDateIsAutomatic)

        draft = NewTaskRules.rating(draft, as: PriorityAssessment(importance: 0.2, urgency: 0.9), now: now, calendar: calendar)
        draft = NewTaskRules.steppingDueDate(draft, by: -3, now: now, calendar: calendar)
        XCTAssertEqual(draft.dueDate, day(0))
        XCTAssertNil(NewTaskRules.settingDueDate(draft, to: nil, now: now, calendar: calendar))
        XCTAssertNil(NewTaskRules.settingDueDate(draft, to: day(-1), now: now, calendar: calendar), "Never in the past")
    }

    func testDueDateTitles() {
        XCTAssertEqual(NewTaskRules.dueDateTitle(nil, now: now, calendar: calendar), "None")
        XCTAssertEqual(NewTaskRules.dueDateTitle(day(0), now: now, calendar: calendar), "Today")
        XCTAssertEqual(NewTaskRules.dueDateTitle(day(1), now: now, calendar: calendar), "Tomorrow")
        XCTAssertTrue(NewTaskRules.dueDateTitle(day(40), now: now, calendar: calendar).contains("2027"))
        XCTAssertFalse(NewTaskRules.dueDateTitle(day(3), now: now, calendar: calendar).contains("2026"))
    }

    func testAClearedDraftIsEmptyButKeepsItsList() {
        XCTAssertTrue(NewTaskDraft(listID: "inbox").isEmpty)
        XCTAssertFalse(NewTaskDraft(listID: "inbox", difficulty: 6).isEmpty)
        XCTAssertFalse(NewTaskDraft(title: "x").isEmpty)
    }

    // MARK: Saving

    func testListsLeaveOutIdeasAndReadOnlyListsAndStartOnTheDefault() async throws {
        try await withFixture { f in
            let (lists, defaultID) = try await f.engine.newTaskLists()
            let ids = lists.map(\.calendarIdentifier)
            XCTAssertFalse(ids.contains("ideas"))
            XCTAssertFalse(ids.contains("locked"))
            XCTAssertTrue(ids.contains("inbox"))
            XCTAssertEqual(defaultID, "inbox")
        }
    }

    func testARatedTaskIsSavedWithItsDetailsAndNeverReviewed() async throws {
        try await withFixture { f in
            let assessment = PriorityAssessment(importance: 0.9, urgency: 0.7)
            let draft = NewTaskRules.rating(NewTaskDraft(title: "  Ethics essay  ", listID: "projects", durationMinutes: 90, difficulty: 7),
                                            as: assessment, now: Date(), calendar: .autoupdatingCurrent)
            let result = try await f.engine.addTask(draft)
            XCTAssertTrue(result.detailsSaved)
            XCTAssertEqual(result.task.title, "Ethics essay")
            XCTAssertTrue(f.taskIDs.contains(result.task.id), "Shown right away, before a sync")
            let saved = await f.service.reminders[result.task.id]
            XCTAssertEqual(saved?.title, "Ethics essay")
            XCTAssertEqual(saved?.listIdentifier, "projects")
            XCTAssertEqual(saved?.dueDate, draft.dueDate)

            await f.sync()
            f.restart()
            await f.sync()
            XCTAssertEqual(f.reviewed, [], "Neither a sync nor a restart asks to review it")
            let task = try XCTUnwrap(f.engine.allTasks.first { $0.id == result.task.id })
            XCTAssertEqual(task.priorityAssessment?.importance, assessment.importance)
            XCTAssertEqual(task.priority, .high)
            XCTAssertEqual(task.durationMinutes, 90)
            XCTAssertEqual(task.difficulty, 7)
        }
    }

    func testAnUnratedTaskIsNeverReviewed() async throws {
        try await withFixture { f in
            let result = try await f.engine.addTask(NewTaskDraft(title: "Call home", listID: "inbox"))
            XCTAssertTrue(result.detailsSaved)
            XCTAssertNil(result.task.dueDate)
            await f.sync()
            f.restart()
            await f.sync()
            XCTAssertEqual(f.reviewed, [], "Neither a sync nor a restart asks to review it")
            let task = try XCTUnwrap(f.engine.allTasks.first { $0.id == result.task.id })
            XCTAssertNil(task.priorityAssessment)
        }
    }

    /// Tasks drawn in the sidebar calendar still wait an hour for their review.
    func testADelayedReviewWaitsAnHour() async throws {
        try await withFixture { f in
            let result = try await f.engine.addTask(NewTaskDraft(title: "Call home", listID: "inbox"))
            var clock = Date()
            let scheduler = TaskScheduler(stateStore: UserDefaultsSchedulerStateStore(), stateMode: .memoryOnly,
                                          nowProvider: { clock })
            scheduler.enqueueNewTask(result.task, reviewAfter: TaskScheduler.classificationSkipInterval)
            XCTAssertTrue(scheduler.isAwaitingReview(result.task.id))
            XCTAssertEqual(scheduler.eligibleClassificationTaskIDs(at: clock), [])
            clock.addTimeInterval(TaskScheduler.classificationSkipInterval)
            XCTAssertEqual(scheduler.eligibleClassificationTaskIDs(at: clock), [result.task.id])

            // Queueing it again, as a sync might, doesn't push the review back.
            scheduler.enqueueNewTask(result.task, reviewAfter: TaskScheduler.classificationSkipInterval)
            XCTAssertEqual(scheduler.eligibleClassificationTaskIDs(at: clock), [result.task.id])
            scheduler.removeFromReview(taskID: result.task.id)
            XCTAssertFalse(scheduler.isAwaitingReview(result.task.id))
        }
    }

    func testAFailedSaveAddsNothing() async throws {
        try await withFixture { f in
            await f.service.fail(.createReminder)
            let before = f.taskIDs
            do { _ = try await f.engine.addTask(NewTaskDraft(title: "Pay rent")); XCTFail("Expected an error") }
            catch {}
            XCTAssertEqual(f.taskIDs, before)
            do { _ = try await f.engine.addTask(NewTaskDraft(title: "   ")); XCTFail("Expected an error") }
            catch { XCTAssertEqual(error as? NewTaskError, .emptyTitle) }
        }
    }

    func testUndoRemovesTheTaskOnlyWhileItIsUnchanged() async throws {
        try await withFixture { f in
            let first = try await f.engine.addTask(NewTaskDraft(title: "Book dentist", listID: "inbox")).task
            try await f.engine.removeAddedTask(first)
            let gone = await f.service.reminders[first.id]
            XCTAssertNil(gone)
            XCTAssertFalse(f.taskIDs.contains(first.id))
            XCTAssertFalse(try f.hasDetails(first.id))
            await f.sync()
            XCTAssertFalse(f.taskIDs.contains(first.id))

            let second = try await f.engine.addTask(NewTaskDraft(title: "Buy stamps", listID: "inbox")).task
            var changed = second
            changed.progress = 0.3
            XCTAssertTrue(f.engine.updateTask(changed, status: .inProgress))
            do { try await f.engine.removeAddedTask(second); XCTFail("Expected an error") }
            catch { XCTAssertEqual(error as? NewTaskError, .changedSinceAdded) }
            let kept = await f.service.reminders[second.id]
            XCTAssertNotNil(kept)
        }
    }

    // MARK: Pill

    func testThePillKeepsItsSizeWithTheIconAndPlus() throws {
        for showsTimer in [false, true] {
            let view = DesktopCompanionPill(showsTimer: showsTimer, onOpenDashboard: {}) {
                Color.clear.frame(width: 70, height: 56)
            }
            let size = NSHostingView(rootView: view).fittingSize
            XCTAssertEqual(size.width, MiniProgressLayout.dashboardButtonWidth + (showsTimer ? 70 + MiniProgressLayout.companionDivider : 0),
                           accuracy: 0.5)
            XCTAssertEqual(size.height, MiniProgressLayout.companionHeight, accuracy: 0.5)
        }
    }

    func testTheAddWindowFitsAboveThePillInBothThemes() throws {
        let controller = AddTaskController()
        controller.draft = NewTaskRules.rating(NewTaskDraft(title: String(repeating: "Long task name ", count: 8)),
                                               as: PriorityAssessment(importance: 0.9, urgency: 0.9),
                                               now: Date(), calendar: .autoupdatingCurrent)
        controller.errorMessage = "Couldn't add this to Apple Reminders. Nothing was lost. (The operation couldn't be completed.)"
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: AddTaskWindowView(controller: controller).environment(\.colorScheme, scheme))
            let size = host.fittingSize
            XCTAssertEqual(size.width, AddTaskWindowView.width + 2 * MiniProgressLayout.companionInset, accuracy: 0.5)
            XCTAssertGreaterThan(size.height, 200)
            XCTAssertLessThan(size.height, 340)
        }
    }

    // MARK: Fixture

    private func withFixture(_ body: @MainActor (IdeasTests.Fixture) async throws -> Void) async throws {
        let fixture = try await IdeasTests.Fixture()
        defer { fixture.close() }
        try await fixture.seed()
        try await body(fixture)
    }
}
