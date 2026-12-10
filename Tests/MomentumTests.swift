import XCTest
@testable import TaskReminder

final class MomentumTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func block(_ taskID: String, start: Date, minutes: Int = 30,
                       state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
        var value = DailyPlanBlock(task: TaskItem(id: taskID, title: taskID.capitalized, reminderID: taskID),
                                   startDate: start, durationMinutes: minutes)
        value.state = state
        return value
    }

    // MARK: Hand-off

    func testNextUpPrefersTodaysPlannedSessionsThenRanking() {
        let now = at(14)
        let sessions = PlanSessionReader.sessions(blocks: [
            block("done", start: at(9), state: .completed),
            block("essay", start: at(16)),
            block("deck", start: at(15)),
            block("tomorrow", start: at(9, day: 10)),
            block("finished", start: at(14, 30))
        ], anchors: [], now: now)
        let ranked = [TaskItem(id: "ranked", title: "Ranked")]
        let open: Set<String> = ["essay", "deck", "tomorrow", "finished", "ranked"]
        let next = MomentumRules.nextUp(excluding: ["finished"], sessions: sessions, ranked: ranked, openTaskIDs: open,
                                        now: now, calendar: calendar)
        XCTAssertEqual(next?.taskID, "deck")
        XCTAssertEqual(next?.detail, "Planned 3:00\u{202F}PM · 30m")
        XCTAssertNotNil(next?.session)

        let running = PlanSessionReader.sessions(blocks: [block("deck", start: at(13, 50), minutes: 30)], anchors: [], now: now)
        XCTAssertEqual(MomentumRules.nextUp(excluding: [], sessions: running, ranked: [], openTaskIDs: ["deck"], now: now,
                                            calendar: calendar)?.detail, "Planned now · 30m")

        let none = MomentumRules.nextUp(excluding: ["finished"], sessions: [], ranked: ranked, openTaskIDs: open,
                                        now: now, calendar: calendar)
        XCTAssertEqual(none?.taskID, "ranked")
        XCTAssertNil(none?.session)
        XCTAssertNil(MomentumRules.nextUp(excluding: ["ranked"], sessions: [], ranked: ranked, openTaskIDs: open,
                                          now: now, calendar: calendar))
        // A session for a task that's no longer open is skipped.
        XCTAssertEqual(MomentumRules.nextUp(excluding: [], sessions: sessions, ranked: ranked, openTaskIDs: ["ranked"],
                                            now: now, calendar: calendar)?.taskID, "ranked")
    }

    func testPillPickerListsTodaysPlannedTasksFirst() {
        let tasks = ["a", "b", "c", "d"].map { TaskItem(id: $0, title: $0) }
        let planned = MomentumRules.todaysPlanned(PlanSessionReader.sessions(blocks: [
            block("c", start: at(15)), block("d", start: at(10)), block("b", start: at(16))
        ], anchors: [], now: at(11)), now: at(11), calendar: calendar)
        let ordered = MomentumRules.orderedNextTasks([tasks[0], tasks[1]], planned: planned, open: tasks,
                                                     excluding: ["b"])
        XCTAssertEqual(ordered.map(\.id), ["c", "a"], "d's session has passed; b is excluded.")
    }

    // MARK: Nudges

    func testFinishedNudgeAsksAfterTheBreakThenOnceMore() {
        var nudge = Nudge.finished(taskID: "essay", at: at(10), breakMinutes: 5)
        XCTAssertFalse(nudge.isDue(at: at(10, 4)))
        XCTAssertTrue(nudge.isDue(at: at(10, 5)))
        nudge.didAsk(at: at(10, 5))
        XCTAssertFalse(nudge.isDue(at: at(10, 9)))
        XCTAssertTrue(nudge.isDue(at: at(10, 10)))
        nudge.didAsk(at: at(10, 10))
        XCTAssertTrue(nudge.isFinished)
        XCTAssertFalse(nudge.isDue(at: at(12)))
    }

    func testBreakEndNudgeIsOneFollowUpAndSnoozeOnce() {
        var nudge = Nudge.breakEnded(taskID: "essay", at: at(10))
        XCTAssertFalse(nudge.isDue(at: at(10, 4)))
        XCTAssertTrue(nudge.isDue(at: at(10, 5)))
        XCTAssertTrue(nudge.snooze(at: at(10, 5)))
        XCTAssertFalse(nudge.canSnooze)
        XCTAssertFalse(nudge.snooze(at: at(10, 6)), "Only one snooze.")
        XCTAssertFalse(nudge.isDue(at: at(10, 14)))
        XCTAssertTrue(nudge.isDue(at: at(10, 15)))
        nudge.didAsk(at: at(10, 15))
        XCTAssertTrue(nudge.isFinished, "After a snooze, the next ask is the last.")
    }

    func testSnoozeAfterTheFirstAskStillEndsAfterOneMore() {
        var nudge = Nudge(reason: .idle, firstAt: at(10))
        nudge.didAsk(at: at(10))
        XCTAssertTrue(nudge.snooze(at: at(10, 1)))
        XCTAssertTrue(nudge.isDue(at: at(10, 11)))
        nudge.didAsk(at: at(10, 11))
        XCTAssertTrue(nudge.isFinished)
        var stopped = Nudge(reason: .idle, firstAt: at(10))
        stopped.stop()
        XCTAssertFalse(stopped.isDue(at: at(11)))
    }

    // MARK: Idle

    func testIdleNudgeWaitsTwentyMinutesAndStaysInsideScheduleHours() {
        let hours = [DateInterval(start: at(9), end: at(18))]
        XCTAssertFalse(IdleRules.shouldStartNudge(now: at(10, 19), lastActivity: at(10), isRunning: false, hours: hours))
        XCTAssertTrue(IdleRules.shouldStartNudge(now: at(10, 20), lastActivity: at(10), isRunning: false, hours: hours))
        XCTAssertFalse(IdleRules.shouldStartNudge(now: at(10, 30), lastActivity: at(10), isRunning: true, hours: hours))
        XCTAssertFalse(IdleRules.shouldStartNudge(now: at(18), lastActivity: at(10), isRunning: false, hours: hours),
                       "The end of the hours is outside.")
        XCTAssertFalse(IdleRules.shouldStartNudge(now: at(8, 50), lastActivity: at(7), isRunning: false, hours: hours))
    }

    func testScheduleHoursGateUsesActiveHoursAndDoNotDisturb() {
        var settings = SettingsModel()
        settings.activeTimeStartMinutes = 9 * 60
        settings.activeTimeEndMinutes = 17 * 60 - 1
        settings.dndSlots = [DNDSlot(startMinutes: 12 * 60, endMinutes: 13 * 60 - 1)]
        let hours = SmartLaterRules.reminderHours(settings: settings, from: at(8), calendar: calendar, days: 1)
        XCTAssertFalse(IdleRules.isWithin(at(8, 30), hours))
        XCTAssertTrue(IdleRules.isWithin(at(10), hours))
        XCTAssertFalse(IdleRules.isWithin(at(12, 30), hours), "Do Not Disturb is outside the hours.")
        XCTAssertTrue(IdleRules.isWithin(at(16, 59), hours))
        XCTAssertFalse(IdleRules.isWithin(at(17, 30), hours))
    }
}
