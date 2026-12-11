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

/// User action always wins over the timer. Every case runs on a fixed clock.
final class MomentumStateTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: hour, minute: minute))!
    }
    private func next(_ id: String) -> NextUp { NextUp(taskID: id, title: id, session: nil, detail: "") }
    private func live(next: NextUp? = NextUp(taskID: "deck", title: "deck", session: nil, detail: ""),
                      working: Bool = false, starts: [Date] = [], within: Bool = true,
                      canPresent: Bool = true) -> MomentumState.Live {
        MomentumState.Live(isWorking: working, next: next, plannedStarts: starts, isWithinHours: within,
                           canPresent: canPresent)
    }
    private func shown(_ decision: MomentumState.Decision) -> String? {
        if case .present(let next, _, _) = decision { return next.taskID }
        return nil
    }

    func testFinishedNudgeUsesTheLiveNextAtFireTime() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        XCTAssertNil(shown(state.decide(at: at(10, 4), live: live())))
        // The planned session was moved to another day: today's next is now a different task.
        XCTAssertEqual(shown(state.decide(at: at(10, 5), live: live(next: next("errand")))), "errand")
    }

    func testNothingLeftToSuggestCancelsInsteadOfNudging() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        XCTAssertNil(shown(state.decide(at: at(10, 5), live: live(next: nil))), "Moved away, done or deleted.")
        XCTAssertNil(state.nudge)
    }

    func testCompletingSomethingInBetweenReplacesThePendingNudge() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        state.didFinish(taskID: "deck", at: at(10, 3), breakMinutes: 5)
        XCTAssertNil(shown(state.decide(at: at(10, 5), live: live())), "The old 10:05 nudge is gone.")
        XCTAssertEqual(shown(state.decide(at: at(10, 8), live: live(next: next("tax")))), "tax")
    }

    func testStartingAnotherTaskCancelsAndRestartsTheIdleClock() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        XCTAssertNil(shown(state.decide(at: at(10, 2), live: live(working: true))))
        XCTAssertNil(state.nudge)
        XCTAssertEqual(state.lastAction, at(10, 2))
        XCTAssertNil(shown(state.decide(at: at(10, 5), live: live())), "Nothing waits from before.")
    }

    func testEditingThePlanCancelsAndIdleCountsFromTheEdit() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        state.userActed(at: at(10, 3)) // A session moved, added or removed.
        XCTAssertNil(shown(state.decide(at: at(10, 5), live: live())))
        XCTAssertNil(shown(state.decide(at: at(10, 22), live: live())), "Idle waits 20 minutes from the edit.")
        XCTAssertEqual(shown(state.decide(at: at(10, 23), live: live())), "deck")
    }

    func testNotNowStaysQuietUntilTheUserActsAgain() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        XCTAssertNotNil(shown(state.decide(at: at(10, 5), live: live())))
        state.notNow(at: at(10, 6))
        for minute in stride(from: 10, through: 59, by: 7) {
            XCTAssertNil(shown(state.decide(at: at(10, minute), live: live())), "No timer re-fires at 10:\(minute).")
        }
        XCTAssertNil(shown(state.decide(at: at(14), live: live())), "Still quiet hours later with nothing planned.")
        // Finishing something new ends the quiet time.
        state.didFinish(taskID: "deck", at: at(14, 10), breakMinutes: 5)
        XCTAssertEqual(shown(state.decide(at: at(14, 15), live: live(next: next("tax")))), "tax")
    }

    func testNotNowLiftsWhenTheNextPlannedSessionStarts() {
        var state = MomentumState(now: at(9))
        state.notNow(at: at(10))
        let starts = [at(9), at(11)]
        XCTAssertNil(shown(state.decide(at: at(10, 59), live: live(starts: starts))))
        XCTAssertNil(shown(state.decide(at: at(11), live: live(starts: starts))), "Idle counts again from 11:00.")
        XCTAssertFalse(state.isQuiet)
        XCTAssertNil(shown(state.decide(at: at(11, 19), live: live(starts: starts))))
        XCTAssertNotNil(shown(state.decide(at: at(11, 20), live: live(starts: starts))))
    }

    func testSnoozeIsCancelledByAnyAction() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        XCTAssertNotNil(shown(state.decide(at: at(10, 5), live: live())))
        state.snooze(at: at(10, 6))
        state.userActed(at: at(10, 8))
        XCTAssertNil(shown(state.decide(at: at(10, 16), live: live())), "The 10:16 snooze is gone.")
        XCTAssertNil(state.nudge)
    }

    func testSnoozeWithoutActionAsksOnceMore() {
        var state = MomentumState(now: at(9))
        state.didFinish(taskID: "essay", at: at(10), breakMinutes: 5)
        _ = state.decide(at: at(10, 5), live: live())
        state.snooze(at: at(10, 6))
        XCTAssertNil(shown(state.decide(at: at(10, 15), live: live())))
        XCTAssertNotNil(shown(state.decide(at: at(10, 16), live: live())))
    }

    func testUnansweredAsksTurnIntoQuietNotALoop() {
        var state = MomentumState(now: at(9))
        XCTAssertNotNil(shown(state.decide(at: at(9, 20), live: live())), "Idle after 20 minutes.")
        XCTAssertNotNil(shown(state.decide(at: at(9, 25), live: live())), "One follow-up.")
        for minute in stride(from: 26, through: 59, by: 3) {
            XCTAssertNil(shown(state.decide(at: at(9, minute), live: live())))
        }
        XCTAssertTrue(state.isQuiet)
    }

    func testIdleStaysInsideScheduleHoursAndWaitsForOtherPopups() {
        var state = MomentumState(now: at(9))
        XCTAssertNil(shown(state.decide(at: at(9, 30), live: live(within: false))))
        XCTAssertNil(shown(state.decide(at: at(9, 31), live: live(canPresent: false))), "Waits while a popup is open.")
        XCTAssertNotNil(shown(state.decide(at: at(9, 32), live: live())))
    }

    func testBreakEndIsIgnoredDuringQuiet() {
        var state = MomentumState(now: at(9))
        state.notNow(at: at(10))
        state.breakEnded(taskID: "essay", at: at(10, 5))
        XCTAssertNil(state.nudge)
        state.userActed(at: at(10, 6))
        state.breakEnded(taskID: "essay", at: at(10, 7))
        XCTAssertNotNil(state.nudge)
    }
}

/// The task popup owns its moment; the nudge never stacks on it.
final class MomentumPopupOwnershipTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: hour, minute: minute))!
    }
    private func live(owns: Bool = false, canPresent: Bool = true) -> MomentumState.Live {
        MomentumState.Live(isWorking: false, next: NextUp(taskID: "apply", title: "apply", session: nil, detail: ""),
                           plannedStarts: [], isWithinHours: true, canPresent: canPresent, taskReminderOwnsNow: owns)
    }
    private func shown(_ decision: MomentumState.Decision) -> Bool {
        if case .present = decision { return true }
        return false
    }

    func testIdleNudgeNeverFiresWhileATaskReminderIsDueOrShowing() {
        var state = MomentumState(now: at(12))
        // 12:20: a session is due and its popup is up (the 12:36 case from the screenshot).
        XCTAssertFalse(shown(state.decide(at: at(12, 20), live: live(owns: true))))
        XCTAssertFalse(shown(state.decide(at: at(12, 36), live: live(owns: true))))
        XCTAssertNil(state.nudge)
        // Once it's over, idle counts 20 minutes from then, not from noon.
        XCTAssertFalse(shown(state.decide(at: at(12, 50), live: live())))
        XCTAssertTrue(shown(state.decide(at: at(12, 56), live: live())))
    }

    func testAHiddenPendingPopupAlsoBlocksTheNudge() {
        var state = MomentumState(now: at(12))
        XCTAssertFalse(shown(state.decide(at: at(12, 25), live: live(canPresent: false))))
        XCTAssertTrue(shown(state.decide(at: at(12, 26), live: live())))
    }

    func testFinishNudgeYieldsToASessionStartingSoon() {
        var state = MomentumState(now: at(12))
        state.didFinish(taskID: "essay", at: at(12), breakMinutes: 5)
        // The next session starts at 12:15: its own popup shows it then.
        XCTAssertFalse(shown(state.decide(at: at(12, 5), live: live(owns: true))))
        XCTAssertNil(state.nudge)
    }

    func testAShowingNudgeStepsAsideForATaskReminder() {
        var state = MomentumState(now: at(12))
        XCTAssertTrue(shown(state.decide(at: at(12, 20), live: live())))
        state.yieldToTaskReminder(at: at(12, 22))
        XCTAssertNil(state.nudge)
        XCTAssertFalse(shown(state.decide(at: at(12, 30), live: live())), "Idle restarts from the reminder.")
    }

    func testSessionSoonCoversRunningAndNextFifteenMinutes() {
        func session(_ hour: Int, _ minute: Int, minutes: Int = 30, state: PlanSession.State = .planned) -> PlanSession {
            let start = at(hour, minute)
            return PlanSession(id: "\(hour)\(minute)", source: .block("\(hour)\(minute)"), taskID: "t", reminderID: nil, planID: nil,
                               title: "t", start: start, minutes: minutes, state: state, dedupeKeys: [])
        }
        let window: TimeInterval = 15 * 60
        XCTAssertTrue(MomentumRules.hasSessionSoon([session(12, 0, minutes: 60)], now: at(12, 36), within: window))
        XCTAssertTrue(MomentumRules.hasSessionSoon([session(12, 45)], now: at(12, 36), within: window))
        XCTAssertFalse(MomentumRules.hasSessionSoon([session(13, 0)], now: at(12, 36), within: window))
        XCTAssertFalse(MomentumRules.hasSessionSoon([session(12, 40, state: .done)], now: at(12, 36), within: window))
        XCTAssertFalse(MomentumRules.hasSessionSoon([session(11, 0)], now: at(12, 36), within: window))
    }
}
