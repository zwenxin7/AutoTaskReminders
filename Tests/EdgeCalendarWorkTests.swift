import XCTest
@testable import TaskReminder

/// Finished and worked tasks on the sidebar Calendar, and the limits for editing plans there.
final class EdgeCalendarWorkRulesTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func run(_ start: Date, _ end: Date?, task: String = "ps9") -> WorkRun {
        WorkRun(taskID: task, title: "Problem set 9", listID: "list", start: start, end: end, lastSeen: end ?? start)
    }
    private func done(_ id: String = "ps9", at date: Date, due: Date? = nil) -> TaskItem {
        var task = TaskItem(id: id, title: "Problem set 9", dueDate: due, isCompleted: true, reminderListIdentifier: "list")
        task.completedAt = date
        return task
    }
    private func entries(tasks: [TaskItem] = [], blocks: [DailyPlanBlock] = [], work: EdgeCalendarWork) -> [EdgeCalendarEntry] {
        EdgeCalendarRules.entries(on: at(0), tasks: tasks, blocks: blocks, events: [], exceptions: [], external: [],
                                  colors: ["list": "#E8605F"], work: work, calendar: calendar)
    }
    private func work(_ entries: [EdgeCalendarEntry]) -> [EdgeCalendarEntry] { entries.filter(\.isWork) }

    func testShortBreaksStayInOneBlockAndTheCheckGoesWhereTheTaskWasFinished() throws {
        var result = work(entries(work: .init(runs: [run(at(12, 42), at(13, 10)), run(at(13, 14), at(13, 36))],
                                              completed: [done(at: at(13, 36))], now: at(16))))
        XCTAssertEqual(result.count, 1)
        let block = try XCTUnwrap(result.first)
        XCTAssertEqual(block.status, .done)
        XCTAssertEqual(DateInterval(start: block.start, end: block.end), DateInterval(start: at(12, 42), end: at(13, 36)))
        XCTAssertEqual(block.focus, 50 * 60, "The 4-minute break isn't focus")
        XCTAssertEqual(block.runs.count, 2)
        XCTAssertEqual(block.colorHex, "#E8605F")

        result = work(entries(work: .init(runs: [run(at(12, 30), at(13, 5)), run(at(14, 30), at(15, 20))],
                                          completed: [done(at: at(15, 20))], now: at(16))))
        XCTAssertEqual(result.map(\.status), [.worked, .done], "A long break starts another block, with one check")
    }

    func testFinishingLongAfterWorkGetsItsOwnMarker() {
        let result = work(entries(work: .init(runs: [run(at(12, 42), at(13, 12))], completed: [done(at: at(14, 12))], now: at(16))))
        XCTAssertEqual(result.map(\.status), [.worked, .finished])
        XCTAssertEqual(result.last?.start, at(14, 12))
        XCTAssertEqual(result.last?.start, result.last?.end, "A finish is a moment, not time spent")
    }

    func testWithoutTheTimerOnlyTheFinishShowsAndAnAddedStartIsNeverFocus() throws {
        let completed = [done(at: at(13, 50))]
        var result = work(entries(work: .init(completed: completed, now: at(16))))
        XCTAssertEqual(result.map(\.status), [.finished])
        XCTAssertNil(result.first?.focus)
        result = work(entries(work: .init(completed: completed, addedStarts: ["ps9": at(12, 35)], now: at(16))))
        let block = try XCTUnwrap(result.first)
        XCTAssertEqual(block.status, .done)
        XCTAssertEqual(block.start, at(12, 35))
        XCTAssertNil(block.focus)
        let summary = EdgeCalendarRules.summary(on: at(0), work: .init(completed: completed, addedStarts: ["ps9": at(12, 35)], now: at(16)),
                                                calendar: calendar)
        XCTAssertEqual(summary.done, 1)
        XCTAssertEqual(summary.focus, 0)
    }

    func testAnOpenSessionReplacesItsPlanAndKeepsThePlannedLength() throws {
        let task = TaskItem(id: "ps9", title: "Problem set 9", reminderListIdentifier: "list")
        var late = DailyPlanBlock(task: task, startDate: at(12, 30), durationMinutes: 90)
        late.state = .started
        var result = entries(tasks: [task], blocks: [late],
                             work: .init(runs: [run(at(12, 42), nil)], sessions: ["ps9": true], now: at(12, 57)))
        XCTAssertFalse(result.contains { if case .planned = $0.source { return true }; return false })
        var live = try XCTUnwrap(work(result).first)
        XCTAssertEqual(live.status, .live(running: true))
        XCTAssertEqual(live.end, at(12, 57))
        XCTAssertEqual(live.plannedEnd, at(14), "Starting late keeps the planned end")
        XCTAssertEqual(live.focus, 15 * 60)

        var early = DailyPlanBlock(task: task, startDate: at(15), durationMinutes: 90)
        early.state = .started
        result = entries(tasks: [task], blocks: [early], work: .init(runs: [run(at(14, 40), at(14, 50))], sessions: ["ps9": false], now: at(14, 55)))
        live = try XCTUnwrap(work(result).first)
        XCTAssertEqual(live.status, .live(running: false))
        XCTAssertEqual(live.plannedEnd, at(16, 10), "Starting early keeps the planned length")
    }

    func testMissedPlansCanMoveButPlansThatWereWorkedOrFinishedDisappear() throws {
        let task = TaskItem(id: "ps9", title: "Problem set 9", dueDate: at(23, 59), reminderListIdentifier: "list")
        var missed = DailyPlanBlock(task: task, startDate: at(12, 30), durationMinutes: 90)
        missed.state = .needsReplan
        let planned = DailyPlanBlock(task: task, startDate: at(17), durationMinutes: 30)
        var result = entries(tasks: [task], blocks: [missed, planned], work: .init(now: at(14, 20)))
        let replan = try XCTUnwrap(result.first { $0.id == "block:\(missed.id)" })
        XCTAssertEqual(replan.status, .missed)
        XCTAssertEqual(replan.kind, "Needs replan")
        XCTAssertTrue(replan.editable)
        XCTAssertFalse(replan.canStart)
        XCTAssertNotNil(replan.deadline)
        XCTAssertTrue(try XCTUnwrap(result.first { $0.id == "block:\(planned.id)" }).editable)

        // Ended after some work: the work shows, not a second, missed copy.
        result = entries(tasks: [task], blocks: [missed], work: .init(runs: [run(at(13), at(13, 30))], now: at(14, 20)))
        XCTAssertNil(result.first { $0.id == "block:\(missed.id)" })
        XCTAssertEqual(work(result).map(\.status), [.worked])

        // A finished task's remaining plans aren't shown, but its finished deadline is, with a check.
        result = entries(blocks: [planned], work: .init(completed: [done(at: at(13), due: at(0))], now: at(14, 20)))
        XCTAssertNil(result.first { $0.id == "block:\(planned.id)" })
        let deadline = try XCTUnwrap(result.first(where: \.isDeadline))
        XCTAssertEqual(deadline.status, .done)
        XCTAssertTrue(deadline.allDay)
        XCTAssertEqual(deadline.kind, "Deadline, done")
        XCTAssertFalse(deadline.canStart)
    }

    func testAReopenedTaskLosesItsCheckButKeepsItsWork() {
        let reopened = TaskItem(id: "ps9", title: "Problem set 9", reminderListIdentifier: "list")
        let result = work(entries(tasks: [reopened], work: .init(runs: [run(at(12, 42), at(13, 32))],
                                                                  completed: [done(at: at(13, 32))], now: at(16))))
        XCTAssertEqual(result.map(\.status), [.worked])
    }

    func testDaySummaryCountsEachFinishedTaskOnceAndOnlyThatDaysFocus() {
        let runs = [run(at(23, 30), nil, task: "other"), run(at(9), at(10), task: "a")]
        let summary = EdgeCalendarRules.summary(on: at(0), work: .init(runs: runs, completed: [done("a", at: at(10)), done("a", at: at(10)),
                                                                                              done("b", at: at(8, day: 2))], now: at(23, 45)), calendar: calendar)
        XCTAssertEqual(summary.done, 1)
        XCTAssertEqual(summary.focus, 75 * 60)
    }
}

final class EdgeCalendarEditRulesTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func span(_ start: Date, _ end: Date) -> DateInterval { DateInterval(start: start, end: end) }

    func testMovesKeepTheirLengthAndNeverGoIntoThePast() {
        let session = span(at(12, 30), at(14))
        XCTAssertEqual(EdgeCalendarEditRules.moved(session, toStart: at(13), on: at(0), now: at(14, 20), calendar: calendar),
                       span(at(14, 30), at(16)))
        XCTAssertEqual(EdgeCalendarEditRules.moved(session, toStart: at(23, day: 2), on: at(0, day: 2), now: at(14, 20), calendar: calendar),
                       span(at(22, 30, day: 2), at(0, day: 3)), "It stays within the day")
        XCTAssertNil(EdgeCalendarEditRules.moved(session, toStart: at(13, day: 0), on: at(0, day: 0), now: at(14, 20), calendar: calendar))
        XCTAssertNil(EdgeCalendarEditRules.moved(session, toStart: at(23), on: at(0), now: at(23, 1), calendar: calendar),
                     "No room is left today")
    }

    func testResizingKeepsAPassedStartAndCantEndInThePast() {
        let now = at(14, 20)
        let current = span(at(14), at(15))
        XCTAssertEqual(EdgeCalendarEditRules.resized(current, top: true, minutes: -60, minimum: 15, maximum: 240, now: now, calendar: calendar), current)
        XCTAssertEqual(EdgeCalendarEditRules.resized(current, top: false, minutes: -60, minimum: 15, maximum: 240, now: now, calendar: calendar),
                       span(at(14), at(14, 25)), "Resizing uses 5-minute steps, so it can end at the next one after now")
        let later = span(at(15), at(16, 30))
        XCTAssertEqual(EdgeCalendarEditRules.resized(later, top: true, minutes: -180, minimum: 15, maximum: 240, now: now, calendar: calendar),
                       span(at(14, 25), at(16, 30)))
        XCTAssertEqual(EdgeCalendarEditRules.resized(later, top: false, minutes: 600, minimum: 15, maximum: 240, now: now, calendar: calendar),
                       span(at(15), at(19)), "A maximum still applies when one is given")
        XCTAssertEqual(EdgeCalendarEditRules.resized(later, top: false, minutes: -600, minimum: 25, maximum: 1_440, now: now, calendar: calendar).duration,
                       25 * 60, "Long-term sessions stay at least 25 minutes")
    }

    func testProblemsBlockSavingAndConflictsAreNamed() {
        let now = at(14, 20)
        let current = span(at(14), at(15))
        XCTAssertEqual(EdgeCalendarEditRules.problem(span(at(13, 45), at(15)), original: current, minimum: 15, maximum: 240, now: now, calendar: calendar),
                       "It can't start in the past.")
        XCTAssertNil(EdgeCalendarEditRules.problem(span(at(14), at(16)), original: current, minimum: 15, maximum: 240, now: now, calendar: calendar))
        XCTAssertEqual(EdgeCalendarEditRules.problem(span(at(23, 30), at(0, 30, day: 2)), original: current,
                                                     minimum: 15, maximum: 240, now: now, calendar: calendar), "Choose a time that ends the same day.")
        XCTAssertEqual(EdgeCalendarEditRules.problem(span(at(16), at(21)), original: current, minimum: 15, maximum: 240, now: now, calendar: calendar),
                       "Choose 15 minutes to 4 hours.")
        let entries = [EdgeCalendarEntry(id: "ethics", title: "Ethics seminar", start: at(17), end: at(18, 15), allDay: false, colorHex: "#000000", source: .event),
                       EdgeCalendarEntry(id: "lab", title: "Lab", start: at(17, 30), end: at(18), allDay: false, colorHex: "#000000", source: .event),
                       EdgeCalendarEntry(id: "due", title: "Due", start: at(17), end: at(17), allDay: false, colorHex: "#000000", source: .deadline(taskID: "x"))]
        XCTAssertEqual(EdgeCalendarEditRules.conflict(span(at(16, 15), at(17, 45)), in: entries, excluding: "ps9"), "Overlaps Ethics seminar + 1 more")
        XCTAssertNil(EdgeCalendarEditRules.conflict(span(at(15, 45), at(16, 15)), in: entries, excluding: "ps9"))
        XCTAssertEqual(EdgeCalendarEditRules.lengthOptions(minimum: 25, maximum: 60), [25, 30, 45, 60])
    }
}

final class WorkHistoryStoreTests: XCTestCase {
    func testRunsFollowTheTimerAndAQuitKeepsOnlyTheTimeSeen() throws {
        let suite = "WorkHistoryStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date()
        let store = WorkHistoryStore(defaults: defaults)
        store.update(taskID: "a", title: "A", listID: nil, working: true, at: start)
        store.update(taskID: "a", title: "A", listID: nil, working: true, at: start.addingTimeInterval(30))
        XCTAssertTrue(store.isWorking(on: "a"))
        store.update(taskID: "a", title: "A", listID: nil, working: true, at: start.addingTimeInterval(90))
        // The app quits without stopping the timer.
        let reopened = WorkHistoryStore(defaults: defaults)
        XCTAssertEqual(reopened.runs.count, 1)
        XCTAssertEqual(reopened.runs.first?.end, start.addingTimeInterval(90))
        reopened.update(taskID: "a", title: "A", listID: nil, working: true, at: start.addingTimeInterval(200))
        reopened.update(taskID: "a", title: "A", listID: nil, working: false, at: start.addingTimeInterval(260))
        reopened.addStart(start.addingTimeInterval(-600), for: "b")
        let again = WorkHistoryStore(defaults: defaults)
        XCTAssertEqual(again.runs.map(\.end), [start.addingTimeInterval(90), start.addingTimeInterval(260)])
        XCTAssertEqual(again.addedStarts["b"], start.addingTimeInterval(-600))
        XCTAssertFalse(again.isWorking(on: "a"))
    }
}

@MainActor
final class WorkHistoryTimerTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MiniProgressController.addGlobalClickMonitor = { _, _ in nil }
    }

    func testPausesAndEndingASessionCloseTheRunAndNothingIsRecordedForHabits() throws {
        let suite = "WorkHistoryTimerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let history = WorkHistoryStore(defaults: defaults)
        let controller = MiniProgressController(defaults: defaults, workHistory: history)
        controller.onItemUpdated = { _, _ in true }
        controller.onTimerAlert = {}
        defer { controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(controller.show(title: "Problem set 9", id: "ps9", progress: 0, estimatedMinutes: 90, type: .task))
        XCTAssertTrue(history.isWorking(on: "ps9"))
        XCTAssertTrue(controller.togglePause(id: "ps9"))
        XCTAssertFalse(history.isWorking(on: "ps9"))
        XCTAssertTrue(controller.togglePause(id: "ps9"))
        XCTAssertTrue(history.isWorking(on: "ps9"))
        XCTAssertTrue(controller.finishSession(id: "ps9", progress: 0.5))
        XCTAssertFalse(history.isWorking(on: "ps9"))
        XCTAssertEqual(history.runs.filter { $0.taskID == "ps9" }.count, 2)
        XCTAssertTrue(controller.show(title: "Stretch", id: UUID().uuidString, progress: 0, estimatedMinutes: 5, type: .habit))
        XCTAssertEqual(history.runs.count, 2)
    }
}
