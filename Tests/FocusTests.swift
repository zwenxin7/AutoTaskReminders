import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

@MainActor
final class FocusTests: XCTestCase {
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private var now = Date()
    private var roots: [TaskItem] = []
    private var completed: [TaskItem] = []
    private var sessions: [FocusSession] = []
    private var goals: [String: [String]] = [:]
    private var delays: [String: Date] = [:]
    private var usual: Int? = 180
    private var goalsNeedPlanning = false
    private var isReady = true
    private var goalOffers = 0
    private var handledDays = 0
    private var defaults: UserDefaults!
    private let suite = "FocusTests.\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        now = at(9)
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// December 2, 2026 is a Wednesday.
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 2, month: Int = 12, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    private func task(_ id: String, _ minutes: Int = 30, due: Date? = nil, timed: Bool = false) -> TaskItem {
        TaskItem(id: id, title: id, reminderID: id, dueDate: due, dueDateHasTime: timed, durationMinutes: minutes)
    }
    private func session(_ taskID: String, _ start: Date, minutes: Int = 60, status: FocusSession.Status = .live,
                         missed: Bool = false) -> FocusSession {
        FocusSession(id: "\(taskID)-\(start)", taskID: taskID, title: taskID, start: start,
                     end: start.addingTimeInterval(Double(minutes) * 60), status: status, isMissed: missed)
    }
    private func planner(_ history: FocusHistory? = nil) -> FocusPlanner {
        FocusPlanner(roots: roots, completed: completed, sessions: sessions, goals: goals, delays: delays,
                     history: history ?? FocusHistory(usualMinutes: usual), now: now, calendar: calendar)
    }
    private func makeStore() -> FocusStore {
        FocusStore(defaults: defaults, nowProvider: { [unowned self] in now }, calendar: calendar,
                   makePlanner: { [unowned self] _ in planner() }, isReady: { [unowned self] in isReady },
                   goalsNeedPlanning: { [unowned self] _ in goalsNeedPlanning },
                   didOfferGoals: { [unowned self] in goalOffers += 1 },
                   didHandleToday: { [unowned self] in handledDays += 1 })
    }
    private func period(_ kind: FocusPeriod.Kind, _ date: Date) -> FocusPeriod {
        FocusPeriod(kind, containing: date, calendar: calendar)
    }
    /// Confirms a week with these tasks through the same steps as the user.
    private func planWeek(_ ids: [String], in store: FocusStore) {
        store.openPlan(.thisWeek)
        for item in store.draft?.items ?? [] where item.isOn != ids.contains(item.id) { store.togglePick(item.id) }
        store.usePlan()
        store.dismissUndo()
    }
    private func selected(_ draft: FocusDraft) -> [String] { draft.items.filter(\.isOn).map(\.id) }

    // MARK: Periods and totals

    func testWeeksStartOnMondayAndPeriodsKeepTheirDateAcrossTimeZonesAndYears() {
        XCTAssertEqual(period(.week, at(9)).id, "week:2026-11-30")
        XCTAssertEqual(period(.week, at(23, 59, day: 6)).id, "week:2026-11-30")
        XCTAssertEqual(period(.week, at(0, day: 7)).id, "week:2026-12-07")
        XCTAssertEqual(period(.week, at(9, day: 1, month: 1, year: 2027)).id, "week:2026-12-28")
        XCTAssertEqual(period(.day, at(9, day: 31)).moved(by: 1, calendar: calendar).id, "day:2027-01-01")
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let tokyoDate = tokyo.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 1))!
        XCTAssertEqual(FocusPeriod(.day, containing: tokyoDate, calendar: tokyo).id, period(.day, at(9)).id)
        // Clocks change on November 1, 2026.
        XCTAssertEqual(period(.day, at(0, 30, day: 1, month: 11)).moved(by: 1, calendar: calendar).id, "day:2026-11-02")
    }

    func testTotalCountsEachTaskOnceWithItsSessionsAndRecordedFocus() {
        var big = task("big")
        big.steps = [task("step", 40), task("other", 20)]
        roots = [big, task("a", 60), task("b", 45)]
        sessions = [session("a", at(14), minutes: 30), session("b", at(16), minutes: 45),
                    session("a", at(14, day: 3), minutes: 200)]
        XCTAssertEqual(planner().plannedMinutes(for: ["a", "big", "step"]), 30 + 60 + 45,
                       "Use a's session, count the step only within its big task, and include b's session")
        let worked = FocusHistory(minutesToday: 25, minutesTodayByTask: ["step": 25], usualMinutes: 180)
        XCTAssertEqual(planner(worked).plannedMinutes(for: ["step"]), 25 + 15 + 30 + 45)
        delays = ["big": at(9, day: 3)]
        XCTAssertEqual(planner().plannedMinutes(for: ["step"]), 75, "A task delayed until tomorrow isn't today's work")
    }

    func testProgressAndRecordedTimeAreNotSubtractedTwice() {
        var half = task("half", 60)
        half.progress = 0.5
        let history = FocusHistory(minutesTodayByTask: ["half": 30])
        XCTAssertEqual(planner(history).remainingMinutes(half), 30)
    }

    func testUsualFocusNeedsFiveEarlierDaysAndUsesTheMiddleOne() {
        func event(_ day: Int, _ minutes: Int, _ id: String = "a") -> BehaviorEvent {
            BehaviorEvent(id: UUID(), type: .progress, occurredAt: at(8, day: day), itemID: id, itemKind: .task, title: id,
                          creditedProgress: 0, activeSeconds: Double(minutes * 60), source: .app)
        }
        now = at(9, day: 20)
        let four = [event(10, 60), event(11, 90), event(12, 120), event(13, 600)]
        XCTAssertNil(FocusHistory.make(events: four + [event(20, 30)], now: now, calendar: calendar).usualMinutes)
        let history = FocusHistory.make(events: four + [event(14, 30), event(20, 25, "b")], now: now, calendar: calendar)
        XCTAssertEqual(history.usualMinutes, 90)
        XCTAssertEqual(history.minutesToday, 25)
        XCTAssertEqual(history.minutesTodayByTask, ["b": 25])
    }

    func testTimersAtOnceCountOnceTodayButKeepEachTasksMinutes() {
        func event(_ id: String) -> BehaviorEvent {
            BehaviorEvent(id: UUID(), type: .progress, occurredAt: at(8, day: 20), itemID: id, itemKind: .task, title: id,
                          creditedProgress: 0, activeSeconds: 3_600, source: .app)
        }
        now = at(9, day: 20)
        let history = FocusHistory.make(events: [event("a"), event("b"), event("c")], now: now, calendar: calendar)
        XCTAssertEqual(history.minutesToday, 60)
        XCTAssertEqual(history.minutesTodayByTask, ["a": 60, "b": 60, "c": 60])
    }

    // MARK: Suggestions

    func testUrgentWorkAndOneWeeklyPriorityStartSelectedAndTheRestOnlyIfItFits() {
        roots = [task("due", 150, due: at(0)), task("week1", 60), task("week2", 30), task("late", 30, due: at(0, day: 1)),
                 task("tomorrow", 20, due: at(0, day: 3)), task("unrelated")]
        let ids = ["week1", "week2", "due", "late", "tomorrow"]
        let state = FocusSelections(choices: [period(.week, now).id: ids])
        let draft = planner().draft(.today, state: state)
        XCTAssertEqual(draft.items.map(\.id), ids)
        XCTAssertEqual(selected(draft), ["week2", "due"], "The due task is the weekly priority. Only week2 still fits")
        XCTAssertEqual(draft.items.filter(\.isMore).map(\.id), ["week1"], "The week's late and due-soon tasks always stay visible")
        usual = 15
        XCTAssertEqual(selected(planner().draft(.today, state: state)), ["due"], "Work due today stays selected above the usual time")
        let undated = FocusSelections(choices: [period(.week, now).id: ["week1", "week2"]])
        XCTAssertEqual(selected(planner().draft(.today, state: undated)), ["week1"], "One weekly priority always starts selected")
        usual = 600
        XCTAssertEqual(selected(planner().draft(.today, state: state)), ids)
    }

    func testScheduledPrioritiesAndDuplicatesAreHandled() {
        var big = task("proposal", due: at(0))
        big.steps = [task("outline", 25), task("write", 40)]
        roots = [big, task("later"), task("now")]
        sessions = [session("later", at(14, day: 4)), session("now", at(15))]
        let week = period(.week, now)
        let draft = planner().draft(.today, state: FocusSelections(choices: [
            week.id: ["proposal", "later", "now"], period(.day, at(9, day: 1)).id: ["outline", "now"]]))
        XCTAssertEqual(draft.items.map(\.id), ["outline", "later"], "Today's session already covers now")
        XCTAssertEqual(draft.items[0].reason, "proposal")
        XCTAssertEqual(draft.items[0].dueTaskID, "proposal")
        XCTAssertEqual(selected(draft), ["outline"], "A task scheduled later this week isn't selected")
    }

    func testOneStepDoesNotHideAnotherStepThatIsDue() {
        var big = task("big")
        big.steps = [task("first"), task("second", due: at(0))]
        roots = [big]
        let state = FocusSelections(choices: [period(.day, now).id: ["first"], period(.week, now).id: ["big"]])
        XCTAssertEqual(planner().draft(.today, state: state).items.map(\.id), ["first", "second"])
    }

    func testCarryoverUsesTheLastPlannedDayAndRecentMissedSessions() {
        roots = [task("old"), task("recent"), task("missed"), task("moved"), task("asked"), task("left"),
                 task("outside")]
        sessions = [session("missed", at(15, day: 1), status: .unfinished, missed: true),
                    session("moved", at(15, day: 1), status: .unfinished, missed: true), session("moved", at(15, day: 4)),
                    session("asked", at(15, day: 1), status: .unfinished)]
        let today = period(.day, now)
        let state = FocusSelections(choices: ["day:2026-11-28": ["old"], "day:2026-11-30": ["recent", "left", "outside"],
                                              period(.week, now).id: ["old", "recent", "missed", "moved", "asked", "left"]],
                                    leftOut: [today.id: ["left"]])
        let items = planner().carryover(to: today, state: state)
        XCTAssertEqual(items.map(\.id), ["recent", "missed"])
        XCTAssertEqual(items.map(\.reason), ["Unfinished Monday", "Missed session"])
    }

    func testDeadlineTimeDecidesWhetherASessionCoversIt() {
        roots = [task("early", due: at(17), timed: true), task("after", due: at(12), timed: true)]
        sessions = [session("early", at(14)), session("after", at(14))]
        // Today's session already covers a weekly priority, so only the unmet deadline brings one back.
        XCTAssertEqual(planner().draft(.today, state: FocusSelections(choices: [
            period(.week, now).id: ["early", "after"]])).items.map(\.id), ["after"])
    }

    func testNowPrefersTheSessionThatIsDueThenTasksWithoutATimeToday() {
        roots = [task("scheduled"), task("delayed"), task("free")]
        sessions = [session("scheduled", at(14))]
        delays = ["delayed": at(11)]
        XCTAssertNil(planner().sessionDueNow())
        XCTAssertEqual(planner().firstUnscheduled(in: ["scheduled", "delayed", "free"])?.id, "free")
        now = at(14, 10)
        XCTAssertEqual(planner().sessionDueNow()?.taskID, "scheduled")
        sessions[0].snoozedUntil = at(14, 20)
        XCTAssertNil(planner().sessionDueNow())
    }

    // MARK: Store

    func testUsingAPlanSavesTogetherKeepsFinishedWorkAndUndoReopensIt() throws {
        roots = [task("keep"), task("carry"), task("drop")]
        var done = task("done"); done.isCompleted = true
        completed = [done]
        let store = makeStore()
        let today = period(.day, now), yesterday = period(.day, at(9, day: 1))
        planWeek(["keep", "carry", "drop"], in: store)
        ["carry", "drop"].forEach { store.add($0, to: yesterday) }
        ["done", "keep", "missing"].forEach { store.add($0, to: today) }
        store.offerPlan()
        XCTAssertEqual(store.draft?.items.map(\.id), ["keep", "carry", "drop"])
        XCTAssertTrue(store.showsToday)
        store.togglePick("drop")
        XCTAssertEqual(store.choices(in: today), ["done", "keep", "missing"], "Selecting doesn't save")
        let before = store.state
        store.usePlan()
        XCTAssertNil(store.draft)
        XCTAssertEqual(store.choices(in: today), ["keep", "carry", "done", "missing"], "A missing task isn't proof of deletion")
        XCTAssertEqual(planner().carryover(to: today, state: store.state), [])
        XCTAssertEqual(handledDays, 1)
        XCTAssertEqual(makeStore().state, store.state, "Choices survive a restart")
        store.offerPlan()
        XCTAssertNil(store.draft, "The plan opens once a day")
        store.undoLast()
        XCTAssertEqual(store.state, before)
        XCTAssertEqual(store.draft.map(selected), ["keep", "carry"])
        XCTAssertEqual(makeStore().state, before)
    }

    func testSkipSavesNoChoicesAndReviewStaysAvailable() {
        roots = [task("a")]
        let store = makeStore()
        planWeek(["a"], in: store)
        store.add("a", to: period(.day, at(9, day: 1)))
        store.dismissUndo()
        let choices = store.state.choices
        store.offerPlan()
        store.skipPlan()
        XCTAssertEqual(store.state.choices, choices)
        XCTAssertNil(store.undo)
        store.offerPlan()
        XCTAssertNil(store.draft)
        XCTAssertEqual(planner().carryover(to: period(.day, now), state: store.state).map(\.id), ["a"])
        store.openPlan(.today)
        XCTAssertEqual(store.draft?.items.map(\.id), ["a"])
    }

    func testMondayPlansTheWeekThenTodayAndAnEarlyPlanSkipsTheWeek() {
        now = at(18, day: 6)
        roots = [task("a"), task("b")]
        let store = makeStore()
        ["a", "b"].forEach { store.add($0, to: period(.week, now)) }
        store.openPlan(.nextWeek)
        XCTAssertEqual(store.draft?.items.map(\.reason), ["Unfinished this week", "Unfinished this week"])
        store.togglePick("b")
        store.usePlan()
        XCTAssertEqual(store.choices(in: period(.week, at(9, day: 7))), ["a"])
        now = at(9, day: 7)
        store.offerPlan()
        XCTAssertEqual(store.draft?.kind, .today, "Nothing is left to decide for the week")

        store.skipPlan()
        now = at(9, day: 14)
        store.offerPlan()
        XCTAssertEqual(store.draft?.kind, .thisWeek)
        XCTAssertEqual(store.draft.map(selected), ["a"])
        store.usePlan()
        XCTAssertEqual(store.draft?.kind, .today)
        XCTAssertEqual(store.draft.map(selected), ["a"])
        store.usePlan()
        XCTAssertNil(store.draft)
        XCTAssertEqual(store.choices(in: period(.day, now)), ["a"])
    }

    func testLongTermGoalsUseOnePromptAndStaySeparate() {
        roots = [task("goal")]
        goalsNeedPlanning = true
        let store = makeStore()
        store.offerPlan()
        XCTAssertEqual(store.draft?.kind, .thisWeek)
        XCTAssertEqual(goalOffers, 1)
        store.skipPlan()
        XCTAssertNil(store.draft)
        goals = [period(.week, now).id: ["goal"]]
        XCTAssertEqual(planner().draft(.today, state: store.state).items.map(\.reason), ["Long-term goal"])
        XCTAssertEqual(planner().draft(.thisWeek, state: store.state).items, [])
        XCTAssertTrue(store.state.choices.isEmpty, "Goals aren't copied into Focus")
    }

    func testOpenPlanKeepsChoicesWhenTasksChangeAndClosesOnANewDay() {
        roots = [task("a", due: at(0)), task("b", due: at(0))]
        let store = makeStore()
        planWeek(["a", "b"], in: store)
        store.offerPlan()
        store.togglePick("a")
        store.choose("new", inPeriodID: period(.week, now).id)
        let choices = store.state.choices
        roots = [task("a", due: at(0)), task("new", due: at(0)), task("outside", due: at(0))]
        XCTAssertFalse(store.refreshPlan())
        XCTAssertEqual(store.draft.map(selected), ["b"])
        XCTAssertEqual(store.draft?.items.map(\.id), ["a", "b", "new"])
        XCTAssertEqual(store.draft?.items.last?.isMore, false, "A due task added to the week is visible but not selected")
        store.add("extra", to: period(.day, now))
        XCTAssertTrue(store.contains("extra", in: period(.day, now)))
        XCTAssertEqual(store.state.choices, choices, "Additions stay in the open plan until it's used")
        now = at(9, day: 3)
        XCTAssertTrue(store.refreshPlan())
        XCTAssertNil(store.draft)
        XCTAssertEqual(store.state.choices, choices)
    }

    func testPlanWaitsForTasksAndDoesNotOpenBeforeSixOrWithNothingToSuggest() {
        let store = makeStore()
        store.offerPlan()
        XCTAssertNil(store.draft)
        roots = [task("a", due: at(0))]
        isReady = false
        store.offerPlan(evenIfEmpty: true)
        XCTAssertNil(store.draft)
        isReady = true
        now = at(5, 59)
        store.offerPlan()
        XCTAssertNil(store.draft)
        now = at(6)
        store.offerPlan()
        XCTAssertEqual(store.draft?.items.map(\.id), ["a"])
        store.togglePick("a")
        store.usePlan()
        XCTAssertEqual(store.draft?.kind, .today)
        store.usePlan()
        XCTAssertEqual(handledDays, 1)
    }

    // MARK: Week before day

    func testTodayOffersOnlyTheWeeksTasksAndTheirSteps() {
        var big = task("big"); big.steps = [task("step"), task("dueStep", due: at(0))]
        var partial = task("partial"); partial.steps = [task("inWeek"), task("sibling", due: at(0))]
        roots = [big, partial, task("goal"), task("late", due: at(0, day: 1)), task("dueToday", due: at(0)),
                 task("tomorrow", due: at(0, day: 3)), task("mine")]
        let week = period(.week, now), today = period(.day, now)
        goals = [week.id: ["goal"]]
        var state = FocusSelections(choices: [week.id: ["big", "inWeek"], period(.day, at(9, day: 1)).id: ["late"]])
        let draft = planner().draft(.today, state: state)
        XCTAssertEqual(draft.items.map(\.id), ["step", "inWeek", "goal", "dueStep"])
        XCTAssertEqual(planner().carryover(to: today, state: state), [])
        XCTAssertFalse(planner().isInWeek("partial", state), "Choosing a step doesn't include its big task")
        XCTAssertEqual(planner().dueOutsideWeek(state, choosing: draft.items.map(\.id)), 3,
                       "The sibling step and two tasks are due by tomorrow. Older late tasks aren't counted")
        state.choices[today.id] = ["mine"]
        XCTAssertEqual(planner().draft(.today, state: state).items.first?.id, "mine",
                       "A task the user put in Today isn't dropped")
    }

    func testTheWeekListsEveryUnfinishedTaskWithoutSelectingTheBacklog() {
        var big = task("big"); big.steps = [task("step", due: at(0, day: 4))]
        roots = [task("undated"), task("friday", due: at(0, day: 5)), big, task("late", due: at(0, day: 1)),
                 task("carry", due: at(0, day: 1)), task("chosen"), task("goal")]
        let week = period(.week, now), next = period(.week, at(9, day: 9))
        goals = [week.id: ["goal"]]
        let state = FocusSelections(choices: [week.id: ["chosen"], period(.week, at(9, day: 25, month: 11)).id: ["carry"]])
        let draft = planner().draft(.thisWeek, state: state)
        XCTAssertEqual(draft.items.map(\.id), ["chosen", "carry", "late", "big", "friday", "undated"])
        XCTAssertEqual(selected(draft), ["chosen", "carry"])
        XCTAssertEqual(draft.items.first { $0.id == "big" }?.dueTaskID, "step")
        XCTAssertFalse(draft.items.contains(where: \.isMore))
        let later = planner().draft(.nextWeek, state: FocusSelections(choices: [next.id: ["friday"]]))
        XCTAssertEqual(Set(later.items.map(\.id)), Set(roots.map(\.id)))
        XCTAssertEqual(selected(later), ["friday"])
    }

    func testPlanningTodayStartsWithTheWeekUntilItIsConfirmed() {
        roots = [task("a"), task("b")]
        let store = makeStore()
        let week = period(.week, now), today = period(.day, now)
        store.add("a", to: week)
        store.openPlan(.today)
        XCTAssertEqual(store.draft?.kind, .thisWeek, "Adding a task by hand doesn't plan the week")
        store.skipPlan()
        XCTAssertNil(store.draft, "Skipping the week doesn't open Today")
        XCTAssertEqual(handledDays, 1)
        store.offerPlan()
        XCTAssertNil(store.draft, "It isn't offered again that day")
        store.openPlan(.today)
        XCTAssertEqual(store.draft?.kind, .thisWeek, "The user can still ask, and the week still comes first")
        store.skipPlan()

        now = at(9, day: 3)
        store.offerPlan()
        XCTAssertEqual(store.draft?.kind, .thisWeek, "A new day starts with the unplanned week")
        store.togglePick("a")
        XCTAssertFalse(store.canUsePlan(planner()))
        store.usePlan()
        XCTAssertEqual(store.draft?.kind, .thisWeek, "An empty week can't lead to Today")
        store.togglePick("b")
        store.usePlan()
        XCTAssertEqual(store.draft?.kind, .today)
        XCTAssertEqual(store.draft?.items.map(\.id), ["b"])
        XCTAssertTrue(makeStore().planner().isWeekPlanned(makeStore().state), "The planned week survives a restart")
        store.undoLast()
        XCTAssertEqual(store.draft?.kind, .thisWeek)
        XCTAssertFalse(planner().isWeekPlanned(store.state), "Undo also makes the week unplanned")
        store.usePlan()
        store.usePlan()
        XCTAssertNil(store.draft)

        now = at(9, day: 4)
        store.openPlan(.today)
        XCTAssertEqual(store.draft?.kind, .today, "A planned week isn't asked about again")
        store.skipPlan()
        now = at(9, day: 7)
        store.openPlan(.today)
        XCTAssertEqual(store.draft?.kind, .thisWeek, "Each week needs its own plan")
        XCTAssertTrue(store.choices(in: today).isEmpty)
    }

    func testChangingTheWeekKeepsTodaysUnsavedChoices() {
        var big = task("big"); big.steps = [task("step"), task("other")]
        roots = [big, task("a"), task("b"), task("c")]
        let store = makeStore()
        planWeek(["big", "a", "b"], in: store)
        store.openPlan(.today)
        store.togglePick("a")
        store.add("other", to: period(.day, now))
        store.changeWeek()
        XCTAssertEqual(store.draft?.kind, .thisWeek)
        store.skipPlan()
        XCTAssertEqual(store.draft.map(selected), ["step", "b", "other"], "Going back keeps the same choices")
        store.changeWeek()
        store.togglePick("b"); store.togglePick("c")
        store.usePlan()
        XCTAssertEqual(store.draft?.items.map(\.id), ["step", "a", "c", "other"])
        XCTAssertEqual(store.draft.map(selected), ["step", "c", "other"])
        XCTAssertTrue(store.choices(in: period(.day, now)).isEmpty)
        store.undoLast()
        XCTAssertEqual(store.draft?.kind, .thisWeek)
        store.skipPlan()
        XCTAssertEqual(store.draft.map(selected), ["step", "b", "other"], "Undo brings back the earlier choices")
    }

    func testChoicesSavedBeforeThisChangeStillLoad() throws {
        let week = period(.week, now).id
        let old = #"{"choices":{"\#(week)":["a"]},"leftOut":{},"handled":["\#(week)"]}"#
        defaults.set(Data(old.utf8), forKey: "focus.state.v1")
        roots = [task("a")]
        let store = makeStore()
        XCTAssertNil(defaults.data(forKey: "focus.state.v1.unreadable"))
        XCTAssertEqual(store.choices(in: period(.week, now)), ["a"])
        store.openPlan(.today)
        XCTAssertEqual(store.draft?.kind, .thisWeek, "An older week is confirmed once from the full list")
        XCTAssertEqual(store.draft.map(selected), ["a"])
    }

    func testAddRemoveReorderAndUndoChangeOnlyFocus() {
        roots = [task("a"), task("b")]
        let store = makeStore()
        let today = period(.day, now), tomorrow = period(.day, at(9, day: 3))
        store.toggle("a", in: today); store.toggle("b", in: today); store.toggle("b", in: today.moved(by: 1, calendar: calendar))
        store.moveToTop("b")
        XCTAssertEqual(store.choices(in: today), ["b", "a"])
        store.undoLast()
        XCTAssertEqual(store.choices(in: today), ["a", "b"])
        store.remove("a", from: today)
        XCTAssertEqual(store.choices(in: today), ["b"])
        XCTAssertEqual(store.choices(in: tomorrow), ["b"])
        store.undoLast()
        XCTAssertEqual(store.choices(in: today), ["a", "b"])
        store.undoLast()
        XCTAssertEqual(store.choices(in: today), ["a", "b"], "Undo applies once")
        store.forgetTask("b")
        XCTAssertEqual(store.choices(in: today), ["a"])
        XCTAssertTrue(store.choices(in: tomorrow).isEmpty)
        XCTAssertNil(store.undo)
    }

    func testUnreadableChoicesAreKeptAside() {
        let data = Data("not json".utf8)
        defaults.set(data, forKey: "focus.state.v1")
        let store = makeStore()
        store.add("a", to: period(.day, now))
        XCTAssertEqual(defaults.data(forKey: "focus.state.v1.unreadable"), data)
        XCTAssertEqual(makeStore().choices(in: period(.day, now)), ["a"])
    }

    func testResearchProposalMovesForwardOneStepAtATime() async throws {
        let fixture = try await SmartLaterCoordinatorTests.Fixture(now: now, calendar: calendar)
        defer { fixture.close() }
        var proposal = task("proposal", due: at(0, day: 12, month: 1, year: 2027))
        proposal.hierarchy = TaskHierarchyMetadata()
        func step(_ id: String, _ order: Int) -> TaskItem {
            var value = task(id, 40)
            var link = TaskHierarchyMetadata()
            link.parentID = proposal.hierarchy!.id; link.parentTitle = proposal.title; link.order = Double(order)
            value.hierarchy = link
            return value
        }
        fixture.sync.allTasks = [proposal, step("outline", 1), step("draft", 2)]
        let store = FocusStore(defaults: defaults, nowProvider: { [unowned self] in now }, calendar: calendar,
                               makePlanner: { [unowned self] history in
                                   FocusPlanner(roots: fixture.sync.topLevelTasks,
                                                completed: fixture.sync.completedHierarchyTasks,
                                                sessions: fixture.plan.plannedCalendarBlocks.map { FocusSession(block: $0, now: self.now) },
                                                history: history, now: now, calendar: calendar)
                               }, isReady: { true }, goalsNeedPlanning: { _ in false }, didOfferGoals: {}, didHandleToday: {})
        let today = period(.day, now), week = period(.week, now)
        store.add("proposal", to: week)
        let first = store.planner().startable(try XCTUnwrap(store.planner().tasks["proposal"]))
        XCTAssertEqual(first.id, "outline")
        XCTAssertNil(first.dueDate)
        store.add(first.id, to: today)
        XCTAssertEqual(store.planner().parent(of: first.id)?.id, "proposal")

        let request = try XCTUnwrap(fixture.sync.task(withID: first.id).map { fixture.later.request(for: $0, moving: nil) })
        _ = try fixture.later.schedule(DateInterval(start: at(18), duration: 2400), for: request, edits: []).get()
        XCTAssertEqual(store.choices(in: today), ["outline"])
        XCTAssertEqual(store.planner().openSessions(for: "proposal").map(\.start), [at(18)])
        XCTAssertNil(store.planner().firstUnscheduled(in: store.choices(in: today)), "Its 6 PM session already sets the time")
        XCTAssertEqual(fixture.sync.task(withID: "proposal")?.dueDate, proposal.dueDate)

        XCTAssertTrue(fixture.sync.completeTask(try XCTUnwrap(fixture.sync.task(withID: "outline"))))
        let after = store.planner()
        XCTAssertEqual(after.startable(try XCTUnwrap(after.tasks["proposal"])).id, "draft")
        XCTAssertEqual(store.choices(in: today), ["outline"], "The next step isn't added automatically")
        XCTAssertEqual(store.choices(in: week), ["proposal"])
        XCTAssertEqual(after.tasks["outline"]?.isCompleted, true, "Finished work stays visible")
        XCTAssertTrue(fixture.sync.reopenStep("outline"))
        XCTAssertTrue(store.planner().isOpen("outline"))
    }

    // MARK: Layout

    func testSearchFindsStepsByTheirBigTask() {
        var big = task("Research proposal")
        big.steps = [task("Outline")]
        roots = [big, task("Laundry")]
        XCTAssertEqual(FocusTaskPicker.matches(" research ", in: planner()).map(\.id), ["Research proposal", "Outline"])
        XCTAssertEqual(FocusTaskPicker.matches("", in: planner()).count, 3)
        XCTAssertEqual(FocusTaskPicker.matches("none", in: planner()), [])
    }

    func testFocusStaysCompactAtDashboardWidths() throws {
        var big = task("Research proposal", due: at(0, day: 12, month: 1, year: 2027))
        big.steps = [task("Draft the research questions and compare the three possible methods", 40), task("Outline", 30)]
        var worked = task("Review lecture notes", 50); worked.progress = 0.4
        roots = [big, worked, task("ECON problem set", 60, due: at(17), timed: true),
                 task("Email the registrar about the enrollment form", 10, due: at(0, day: 1)), task("Read chapter 6", 90)]
        sessions = [session("Read chapter 6", at(14), minutes: 90)]
        let store = makeStore()
        for scheme in [ColorScheme.light, .dark] {
            for width in [490.0, 948.0] {
                store.openPlan(.today)
                XCTAssertLessThanOrEqual(try render(store, width, scheme, "focus-week-first-\(Int(width))-\(scheme)").height, 420)
                store.skipPlan()
            }
        }
        planWeek(["Research proposal", "Review lecture notes", "ECON problem set"], in: store)
        store.add("Review lecture notes", to: period(.day, at(9, day: 1)))
        store.dismissUndo()
        // 490 includes this check's padding. It matches the Focus section in the narrowest Dashboard with Deadlines open.
        for width in [490.0, 948.0, 1148.0] {
            for scheme in [ColorScheme.light, .dark] {
                let suffix = "\(Int(width))-\(scheme)"
                store.openPlan(.today)
                XCTAssertLessThanOrEqual(try render(store, width, scheme, "focus-plan-\(suffix)").height, 340)
                store.usePlan()
                XCTAssertLessThanOrEqual(try render(store, width, scheme, "focus-today-\(suffix)").height, 400)
                store.showsToday = false
                XCTAssertLessThanOrEqual(try render(store, width, scheme, "focus-week-\(suffix)").height, 360)
                store.undoLast()
                store.skipPlan()
            }
        }
    }

    // MARK: Native controls

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
    private func elements(_ root: Any) -> [AnyObject] {
        let node = root as AnyObject
        return [node] + (node.accessibilityChildren?() ?? []).flatMap { elements($0) }
    }
    private func find(_ id: String, _ window: NSWindow) -> AnyObject? {
        ([window] + (window.childWindows ?? [])).flatMap { elements($0) }.first { $0.accessibilityIdentifier?() == id }
    }
    /// SwiftUI builds the accessibility tree that `find` reads only after the app is told an assistive client is
    /// present. Each window test turns this on itself so it passes when run alone or before other window tests.
    private func exposeControls() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        for attribute in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: attribute)
        }
    }
    private func press(_ id: String, _ window: NSWindow, line: UInt = #line) throws {
        let control = try XCTUnwrap(find(id, window), "Missing \(id)", line: line)
        XCTAssertTrue(control.accessibilityPerformPress?() ?? false, id, line: line)
        settle()
    }

    func testNativeControlsPlanAddRemoveAndUndo() throws {
        // Exercises the old flow, which stays in the code for one release behind PlannerRetirement.
        PlannerRetirement.oldFlowsRetired = false
        defer { PlannerRetirement.oldFlowsRetired = true }
        exposeControls()
        var big = task("proposal"); big.steps = [task("outline")]
        roots = [big, task("a", due: at(0)), task("b", due: at(0)), task("c")]
        let store = makeStore()
        store.add("proposal", to: period(.week, now))
        let today = period(.day, now)
        store.offerPlan()
        XCTAssertEqual(store.draft?.kind, .thisWeek)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 948, height: 600), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FocusSection(store: store, now: now).workspaceAppearance())
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        settle()

        XCTAssertNotNil(find("focus-week-first", window), "The reason is shown before the week is planned")
        try press("focus-choice-a", window)
        try press("focus-choice-b", window)
        try press("focus-use-plan", window)
        XCTAssertEqual(store.draft?.kind, .today)
        XCTAssertNil(find("focus-week-first", window))
        XCTAssertNil(find("focus-choice-c", window), "Today doesn't list tasks outside the week")
        try press("focus-change-week", window)
        XCTAssertNil(find("focus-week-first", window), "The reason isn't repeated once the week is planned")
        try press("focus-skip-plan", window)
        XCTAssertEqual(store.draft?.kind, .today)
        XCTAssertNil(find("focus-start-now", window), "Only the plan's button is highlighted while planning")
        try press("focus-choice-b", window)
        XCTAssertTrue(store.choices(in: today).isEmpty)
        try press("focus-use-plan", window)
        XCTAssertEqual(store.choices(in: today), ["outline", "a"])
        XCTAssertNotNil(find("focus-start-now", window))
        XCTAssertNotNil(find("focus-start-outline", window))
        try press("focus-undo", window)
        XCTAssertTrue(store.choices(in: today).isEmpty)
        XCTAssertNotNil(find("focus-use-plan", window))
        try press("focus-skip-plan", window)
        XCTAssertTrue(store.choices(in: today).isEmpty)
        XCTAssertNotNil(find("focus-plan-today", window))

        store.showsToday = false
        settle()
        try press("focus-add-today-outline", window)
        XCTAssertEqual(store.choices(in: today), ["outline"])
        XCTAssertEqual(store.choices(in: period(.week, now)), ["proposal", "a", "b"])
        XCTAssertNil(find("focus-add-today-outline", window))
        try press("focus-plan-next-week", window)
        XCTAssertEqual(store.draft?.kind, .nextWeek)
        try press("focus-skip-plan", window)
        XCTAssertNil(store.draft)
    }

    func testLongWeekListCanBeSavedFromTheBottomAndTodaysPickerShowsOnlyTheWeek() throws {
        exposeControls()
        roots = (0..<60).map { task("t\($0)") }
        let store = makeStore()
        store.openPlan(.today)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 490, height: 2400), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FocusSection(store: store, now: now).workspaceAppearance())
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        settle()
        XCTAssertNotNil(find("focus-choice-t59", window), "Every task is listed")
        try press("focus-choice-t3", window)
        try press("focus-use-plan-bottom", window)
        XCTAssertEqual(store.choices(in: period(.week, now)), ["t3"])
        XCTAssertEqual(store.draft?.items.map(\.id), ["t3"])
        XCTAssertNil(find("focus-use-plan-bottom", window))
        window.contentView = NSHostingView(rootView: FocusTaskPicker(store: store, planner: planner(),
                                                                     period: period(.day, now), onlyThisWeek: true))
        settle()
        XCTAssertNotNil(find("focus-pick-t3", window))
        XCTAssertNil(find("focus-pick-t4", window))
    }

    func testNativePickerAddsSeveralTasksWithoutClosing() throws {
        exposeControls()
        roots = [task("a"), task("b")]
        let store = makeStore()
        let today = period(.day, now)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 360, height: 400), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FocusTaskPicker(store: store, planner: planner(), period: today))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        settle()
        try press("focus-pick-a", window)
        try press("focus-pick-b", window)
        XCTAssertEqual(store.choices(in: today), ["a", "b"])
        try press("focus-pick-a", window)
        XCTAssertEqual(store.choices(in: today), ["b"])
    }

    private func render(_ store: FocusStore, _ width: CGFloat, _ scheme: ColorScheme, _ name: String) throws -> CGSize {
        let host = NSHostingView(rootView: FocusSection(store: store, now: now).workspaceAppearance()
            .padding(12).frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(scheme))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        XCTAssertEqual(size.width, width, accuracy: 1, "\(name) must fit without sideways scrolling")
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        if let directory = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        window.close()
        return size
    }
}
