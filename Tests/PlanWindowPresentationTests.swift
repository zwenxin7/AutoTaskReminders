import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

final class PlanWindowPresentationTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    /// Wednesday, December 9, 2026. The week starts Monday the 7th.
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private var now: Date { at(9) }
    private var weekStart: Date { at(0, day: 7) }

    private func commitment(_ id: String, by date: Date, effort: Int? = 240) -> Commitment {
        Commitment(id: "task:\(id)", source: .dueDate, title: id.capitalized, taskID: id, reminderID: id,
                   mustBeDoneBy: date, effortMinutes: effort, sessionTaskIDs: [id])
    }
    private func block(_ taskID: String, start: Date, minutes: Int = 60,
                       state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
        var value = DailyPlanBlock(task: TaskItem(id: taskID, title: taskID.capitalized, reminderID: taskID),
                                   startDate: start, durationMinutes: minutes)
        value.state = state
        return value
    }
    private func sessions(_ blocks: [DailyPlanBlock]) -> [PlanSession] {
        PlanSessionReader.sessions(blocks: blocks, anchors: [], now: now)
    }

    // MARK: Rail

    func testRailRowPlacesTodayFlagAndFillOnTheFourteenDayTrack() {
        let c = commitment("essay", by: at(23, 59, day: 14), effort: 240)
        let done = block("essay", start: at(6), minutes: 60, state: .completed)
        let row = PlanRail.row(for: c, sessions: sessions([done]), now: now, calendar: calendar)
        // Monday the 7th starts the track; Wednesday 9 AM is 2 days and 9 hours in.
        XCTAssertEqual(row.todayFraction, (2 * 24 + 9) / (14 * 24.0), accuracy: 0.0001)
        XCTAssertEqual(row.flagFraction, (7 * 24 + 23 + 59 / 60.0) / (14 * 24.0), accuracy: 0.0001)
        XCTAssertEqual(row.fillFraction, row.flagFraction * 0.25, accuracy: 0.0001)
        XCTAssertEqual(row.daysLeft, 5)
        XCTAssertEqual(row.detailText, "5 days left · 25% done")
        XCTAssertEqual(row.status, .shortBy(180))
        XCTAssertEqual(row.colorHex, PlanPalette.colorHex(for: c.id))
    }

    func testRailStatusOnPacePastDueAndNoEstimate() {
        let planned = [block("essay", start: at(14), minutes: 120)]
        XCTAssertEqual(PlanRail.row(for: commitment("essay", by: at(23), effort: 120), sessions: sessions(planned),
                                    now: now, calendar: calendar).status, .onPace)
        let late = PlanRail.row(for: commitment("essay", by: at(0, day: 8), effort: 90), sessions: [], now: now,
                                calendar: calendar)
        XCTAssertEqual(late.status, .pastDue(90))
        XCTAssertEqual(late.detailText, "1 day overdue · 0% done")
        XCTAssertEqual(late.flagFraction, 1 / 14.0, accuracy: 0.0001)
        let none = PlanRail.row(for: commitment("essay", by: at(23), effort: nil), sessions: [], now: now,
                                calendar: calendar)
        XCTAssertEqual(none.status, .onPace)
        XCTAssertEqual(none.detailText, "Due today · No estimate")
        XCTAssertEqual(none.fillFraction, 0)
        let far = PlanRail.row(for: commitment("far", by: at(9, day: 30)), sessions: [], now: now, calendar: calendar)
        XCTAssertEqual(far.flagFraction, 1, "A date past the track pins the flag to its end.")
    }

    func testLaterCommitmentsFoldPastFourteenDays() {
        let rows = PlanRail.rows(commitments: [commitment("late", by: at(9, day: 2)), commitment("soon", by: at(9, day: 22)),
                                               commitment("far", by: at(9, day: 24))],
                                 sessions: [], now: now, calendar: calendar)
        XCTAssertEqual(rows.next.map(\.id), ["task:late", "task:soon"])
        XCTAssertEqual(rows.later.map(\.id), ["task:far"])
    }

    func testTextFormats() {
        XCTAssertEqual(PlanText.duration(90), "1h 30m")
        XCTAssertEqual(PlanText.duration(120), "2h")
        XCTAssertEqual(PlanText.duration(45), "45m")
        XCTAssertEqual(PlanText.daysLeft(1), "1 day left")
        XCTAssertEqual(PlanText.daysLeft(-3), "3 days overdue")
        XCTAssertEqual(PlanPalette.colorHex(for: "task:essay"), PlanPalette.colorHex(for: "task:essay"))
        XCTAssertTrue(PlanPalette.hexes.contains(PlanPalette.colorHex(for: "anything")))
    }

    // MARK: Columns

    func testColumnsLoadFlagsBusyAndCards() {
        let essay = commitment("essay", by: at(18, day: 10))
        let blocks = [
            block("essay", start: at(14), minutes: 90),
            block("essay", start: at(7), minutes: 60, state: .completed),
            block("essay", start: at(6), minutes: 30, state: .needsReplan),
            block("essay", start: at(5), minutes: 45, state: .moved),
            block("other", start: at(16), minutes: 120)
        ]
        let busy = [PlanBusyItem(title: "Standup", interval: DateInterval(start: at(10), duration: 1800))]
        let columns = PlanWeek.columns(weekStart: weekStart, commitments: [essay], sessions: sessions(blocks),
                                       busy: busy, capacityMinutes: 180, now: now, calendar: calendar)
        XCTAssertEqual(columns.count, 7)
        XCTAssertEqual(columns.filter(\.isToday).map { calendar.component(.day, from: $0.date) }, [9])
        let today = columns[2]
        XCTAssertEqual(today.loadMinutes, 270, "Planned and done count; missed and moved don't.")
        XCTAssertTrue(today.isOverCapacity)
        XCTAssertEqual(today.loadFraction, 1)
        XCTAssertEqual(today.busy.map(\.title), ["Standup"])
        XCTAssertEqual(today.cards.map(\.style), [.missed, .done, .planned, .planned])
        XCTAssertEqual(today.cards.first?.title, "Missed: Essay")
        XCTAssertEqual(today.cards.first?.colorHex, PlanPalette.colorHex(for: essay.id))
        XCTAssertEqual(today.cards.last?.colorHex, PlanPalette.neutral)
        XCTAssertEqual(columns[3].flags.map(\.title), ["Essay"])
        XCTAssertTrue(columns[3].cards.isEmpty)
        XCTAssertFalse(columns[3].isOverCapacity)
    }

    func testBusyItemsSkipAllDayAndFreeEvents() {
        let weekly = ScheduleEvent(title: "Class", startDate: at(13, day: 7), endDate: at(14, day: 7), recurrence: .weekly,
                                   weekdays: [.monday, .wednesday])
        let holiday = ScheduleEvent(title: "Holiday", startDate: at(0, day: 8), endDate: at(0, day: 9), isAllDay: true)
        func snapshot(_ title: String, _ start: Date, allDay: Bool = false, free: Bool = false) -> CalendarEventSnapshot {
            CalendarEventSnapshot(eventID: title, calendarID: "c", calendarTitle: "Work", calendarColorHex: "#000000",
                                  title: title, location: nil, notes: nil, startDate: start,
                                  endDate: start.addingTimeInterval(3600), isAllDay: allDay, isFree: free,
                                  isOwnedSchedule: false, isOwnedAnchor: false, stableIdentity: nil)
        }
        let items = PlanWeek.busyItems(scheduleEvents: [weekly, holiday], exceptions: [],
                                       externalEvents: [snapshot("Dentist", at(15, day: 10)),
                                                        snapshot("Trip", at(0, day: 11), allDay: true),
                                                        snapshot("Maybe", at(11), free: true)],
                                       weekStart: weekStart, calendar: calendar)
        XCTAssertEqual(items.map(\.title), ["Class", "Class", "Dentist"])
    }

    func testDoneMinutesPerDayUsesWorkOrFinishedSessions() {
        let runs = [WorkRun(taskID: "essay", title: "Essay", listID: nil, start: at(7, day: 8), end: at(8, 30, day: 8),
                            lastSeen: at(8, 30, day: 8)),
                    WorkRun(taskID: "essay", title: "Essay", listID: nil, start: at(8, 30), end: nil, lastSeen: at(8, 45))]
        let finished = sessions([block("essay", start: at(6), minutes: 90, state: .completed)])
        let result = PlanWeek.doneMinutesByDay(weekStart: weekStart, runs: runs, sessions: finished, now: now,
                                               calendar: calendar)
        XCTAssertEqual(result.map(\.minutes), [0, 90, 90, 0, 0, 0, 0])
    }

    // MARK: Placement

    private var hours: [DateInterval] {
        (7...13).map { DateInterval(start: at(8, day: $0), end: at(22, day: $0)) }
    }

    func testDragToAnotherDayKeepsTheTimeWhenFree() {
        let session = sessions([block("essay", start: at(14), minutes: 60)])[0]
        let placed = PlanPlacementRules.placement(of: session, to: at(0, day: 11), busy: [], hours: hours, now: now,
                                                  calendar: calendar)
        XCTAssertEqual(placed, DateInterval(start: at(14, day: 11), duration: 3600))
        XCTAssertNil(PlanPlacementRules.placement(of: session, to: at(0), busy: [], hours: hours, now: now,
                                                  calendar: calendar), "Same day is not a move.")
    }

    func testDragFindsTheFirstFreeSlotWhenTheTimeIsTakenOrPast() {
        let session = sessions([block("essay", start: at(14), minutes: 60)])[0]
        let busy = [LaterBusyTime(interval: DateInterval(start: at(13, day: 11), end: at(15, day: 11)), title: "Lab"),
                    LaterBusyTime(interval: session.interval, title: "Essay")]
        let placed = PlanPlacementRules.placement(of: session, to: at(0, day: 11), busy: busy, hours: hours, now: now,
                                                  calendar: calendar)
        XCTAssertEqual(placed, DateInterval(start: at(8, day: 11), duration: 3600))

        let tomorrowMorning = sessions([block("essay", start: at(7, day: 10), minutes: 60)])[0]
        let today = PlanPlacementRules.placement(of: tomorrowMorning, to: at(0), busy: [], hours: hours, now: now,
                                                 calendar: calendar)
        XCTAssertEqual(today?.start, at(9, 30), "7 AM has passed, so it takes the first free time after now.")
        XCTAssertNil(PlanPlacementRules.placement(of: tomorrowMorning, to: at(0, day: 8), busy: [], hours: hours,
                                                  now: now, calendar: calendar), "Past days have no free time.")
    }

    func testAddedSessionLength() {
        XCTAssertEqual(PlanPlacementRules.addedMinutes(for: nil), 30)
        var pace = CommitmentPace.make(for: commitment("essay", by: at(23, day: 12), effort: 200), sessions: [], now: now)
        XCTAssertEqual(PlanPlacementRules.addedMinutes(for: pace), 60)
        pace.shortByMinutes = 20
        XCTAssertEqual(PlanPlacementRules.addedMinutes(for: pace), 30)
        let slot = PlanPlacementRules.firstFreeSlot(on: at(0, day: 10), minutes: 45, busy: [], hours: hours, now: now,
                                                    calendar: calendar)
        XCTAssertEqual(slot, DateInterval(start: at(8, day: 10), duration: 45 * 60))
    }

    // MARK: Rendering

    /// Renders the window with sample data. With PLAN_SCREENSHOT_DIR set, also saves PNGs.
    @MainActor
    func testPlanWindowRendersInBothModes() throws {
        let essay = commitment("essay", by: at(18, day: 11), effort: 360)
        let deck = commitment("deck", by: at(12, day: 14), effort: 180)
        let taxes = Commitment(id: "task:taxes", source: .dueDate, title: "Taxes", taskID: "taxes", reminderID: "taxes",
                               mustBeDoneBy: at(17, day: 28), effortMinutes: 120, sessionTaskIDs: ["taxes"])
        let blocks = [
            block("essay", start: at(9, day: 7), minutes: 60, state: .completed),
            block("essay", start: at(10, day: 8), minutes: 90, state: .completed),
            block("deck", start: at(14, day: 8), minutes: 60, state: .needsReplan),
            block("essay", start: at(14), minutes: 60),
            block("deck", start: at(16), minutes: 45),
            block("essay", start: at(10, day: 10), minutes: 60),
            block("deck", start: at(13, day: 12), minutes: 60)
        ].map { value -> DailyPlanBlock in
            var copy = value; copy.title = value.taskID == "essay" ? "Essay draft" : "Pitch deck"; return copy
        }
        let renamed = [Commitment](arrayLiteral: { var c = essay; c.title = "Essay draft"; return c }(),
                                   { var c = deck; c.title = "Pitch deck"; return c }(), taxes)
        let all = sessions(blocks)
        let rows = PlanRail.rows(commitments: renamed, sessions: all, now: now, calendar: calendar)
        let busy = [PlanBusyItem(title: "Standup", interval: DateInterval(start: at(10, day: 8), duration: 1800)),
                    PlanBusyItem(title: "Seminar", interval: DateInterval(start: at(13), duration: 3600))]
        var snapshot = PlanSnapshot(
            now: now, weekStart: weekStart, commitments: renamed, sessions: all, nextRows: rows.next,
            laterRows: rows.later,
            columns: PlanWeek.columns(weekStart: weekStart, commitments: renamed, sessions: all, busy: busy,
                                      capacityMinutes: 120, now: now, calendar: calendar),
            doneByDay: PlanWeek.doneMinutesByDay(weekStart: weekStart, runs: [], sessions: all, now: now,
                                                 calendar: calendar),
            capacityMinutes: 120)
        snapshot.runway = RunwayPresentation.make(start: weekStart, commitments: renamed, sessions: all,
                                                  capacityMinutes: 120, now: now, calendar: calendar)
        let events = busy + [PlanBusyItem(title: "ECON 400", interval: DateInterval(start: at(13, day: 7), end: at(15, day: 7))),
                             PlanBusyItem(title: "Shift", interval: DateInterval(start: at(17, day: 10), end: at(21, day: 10)))]
        snapshot.hours = PlanHoursPresentation.make(weekStart: weekStart, commitments: renamed, sessions: all, busy: events,
                                                    activeStartMinutes: 8 * 60, activeEndMinutes: 22 * 60 - 1,
                                                    now: now, calendar: calendar)
        let directory = ProcessInfo.processInfo.environment["PLAN_SCREENSHOT_DIR"].map(URL.init(fileURLWithPath:))
        let suite = "PlanRender.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for mode in PlanDisplayMode.allCases {
            let model = PlanWindowModel(now: now, calendar: calendar, defaults: defaults)
            model.mode = mode
            if mode == .spread { model.selectedSessionID = all.first { $0.start == at(14) }?.id }
            let navigation = CalendarNavigation(date: now, mode: .week, calendar: calendar)
            navigation.showsTasks = false
            let view = PlanContentView(snapshot: snapshot, model: model, actions: PlanActions())
            .environment(\.calendar, calendar).environment(\.timeZone, calendar.timeZone)
            // Tall enough for Hours to show its whole grid below the runway.
            let height: CGFloat = mode == .hours ? 1800 : 860
            let sized = view.frame(width: 1280, height: height)
            let hosting = NSHostingView(rootView: sized)
            hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: height)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            XCTAssertEqual(bitmap.pixelsWide > 0, true)
            if let directory {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent("plan-window-\(mode.rawValue.lowercased()).png"))
            }
        }
    }
}

final class CommitmentBadgeTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testBadgesShowShortByOnlyWhenBehindAndKeyByTaskAndReminder() {
        let behind = Commitment(id: "task:essay", source: .dueDate, title: "Essay", taskID: "essay-id", reminderID: "essay",
                                mustBeDoneBy: at(18, day: 12), effortMinutes: 150, sessionTaskIDs: ["essay-id"])
        let onPace = Commitment(id: "task:deck", source: .dueDate, title: "Deck", taskID: "deck", reminderID: "deck",
                                mustBeDoneBy: at(18, day: 12), effortMinutes: 60, sessionTaskIDs: ["deck"])
        let late = Commitment(id: "task:old", source: .dueDate, title: "Old", taskID: "old", reminderID: "old",
                              mustBeDoneBy: at(8), effortMinutes: 45, sessionTaskIDs: ["old"])
        var block = DailyPlanBlock(task: TaskItem(id: "deck", reminderID: "deck"), startDate: at(14, day: 10), durationMinutes: 60)
        block.state = .pending
        let sessions = PlanSessionReader.sessions(blocks: [block], anchors: [], now: at(9))
        let badges = CommitmentBadge.badges(commitments: [behind, onPace, late], sessions: sessions, now: at(9))
        XCTAssertEqual(badges["essay-id"]?.label, "short by 2h 30m")
        XCTAssertEqual(badges["essay"]?.commitmentID, "task:essay", "Found by Reminder ID too.")
        XCTAssertNotNil(badges["deck"])
        XCTAssertNil(badges["deck"]?.label, "On pace shows only the flag.")
        XCTAssertEqual(badges["old"]?.label, "past due · 45m left")
        XCTAssertNil(badges["unrelated"])
    }

    @MainActor
    func testOpeningFromAMarkFocusesThatItemInSpread() {
        let model = PlanWindowModel()
        model.mode = .hours
        model.focus(commitmentID: "task:essay")
        XCTAssertEqual(model.mode, .spread)
        XCTAssertEqual(model.focusedCommitmentID, "task:essay")
    }
}

final class RunwayTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    /// Wednesday, December 9, 2026. The runway starts Monday the 7th.
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func commitment(_ id: String, by date: Date, effort: Int = 240, taskID: String? = nil) -> Commitment {
        Commitment(id: "task:\(id)", source: .dueDate, title: id.capitalized, taskID: taskID ?? id, reminderID: id,
                   mustBeDoneBy: date, effortMinutes: effort, sessionTaskIDs: [id])
    }
    private func block(_ taskID: String, start: Date, minutes: Int = 60,
                       state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
        var value = DailyPlanBlock(task: TaskItem(id: taskID, title: taskID, reminderID: taskID), startDate: start,
                                   durationMinutes: minutes)
        value.state = state
        return value
    }

    func testCellsShowDonePlannedMissedOpenAndClosedDays() {
        let essay = commitment("essay", by: at(18, day: 12))
        let sessions = PlanSessionReader.sessions(blocks: [
            block("essay", start: at(9, day: 7), minutes: 120, state: .completed),
            block("essay", start: at(10, day: 8), minutes: 30, state: .needsReplan),
            block("essay", start: at(14), minutes: 60),
            block("essay", start: at(15), minutes: 30),
            block("essay", start: at(9, day: 10), minutes: 45, state: .moved),
            block("other", start: at(9, day: 11), minutes: 90)
        ], anchors: [], now: at(9))
        let runway = RunwayPresentation.make(start: at(0, day: 7), commitments: [essay], sessions: sessions,
                                             capacityMinutes: 60, now: at(9), calendar: calendar)
        XCTAssertEqual(runway.days.count, 14)
        let cells = runway.rows[0].cells
        XCTAssertEqual(cells.map(\.kind), [.done, .missed, .planned, .open, .open, .open,
                                           .closed, .closed, .closed, .closed, .closed, .closed, .closed, .closed])
        XCTAssertEqual(cells[0].text, "✓ 2h")
        XCTAssertEqual(cells[1].text, "30m")
        XCTAssertEqual(cells[2].text, "1h 30m")
        XCTAssertEqual(cells[3].text, "+", "A moved session leaves its day open.")
        XCTAssertTrue(cells[2].isToday)
        XCTAssertEqual(cells.filter(\.isFlag).map { calendar.component(.day, from: $0.day) }, [12])
        XCTAssertFalse(cells[5].isAfterFlag)
        XCTAssertTrue(cells[6].isAfterFlag)
        XCTAssertEqual(runway.rows[0].statusText, "Short by 30m")
        XCTAssertTrue(runway.rows[0].isBehind)
        // Only must-be-done-by time counts toward the load; "other" isn't on the list.
        XCTAssertEqual(runway.load.map(\.minutes).prefix(5), [120, 0, 90, 0, 0])
        XCTAssertEqual(runway.load.map(\.isOver).prefix(3), [true, false, true])
    }

    func testRowsSortSoonestFirstAndPlansWithoutAnOpenTaskCantAdd() {
        let late = commitment("late", by: at(9, day: 18))
        let soon = commitment("soon", by: at(9, day: 10))
        let orphan = Commitment(id: "plan:x", source: .plan(UUID()), title: "Orphan", taskID: nil, reminderID: "x",
                                mustBeDoneBy: at(9, day: 15), effortMinutes: 60, sessionTaskIDs: ["x"])
        let runway = RunwayPresentation.make(start: at(0, day: 7), commitments: [late, orphan, soon], sessions: [],
                                             capacityMinutes: 180, now: at(9), calendar: calendar)
        XCTAssertEqual(runway.rows.map(\.commitment.title), ["Soon", "Orphan", "Late"])
        XCTAssertTrue(runway.rows[1].cells.allSatisfy { $0.kind == .closed })
        XCTAssertEqual(runway.rows[2].cells.filter { $0.kind == .open }.count, 10, "Today through the 18th, inside 14 days.")
    }

    @MainActor
    func testRunwayClicksAddThirtyMinutesAndClearADayWithUndo() async throws {
        let suite = "RunwayTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = at(9)
        let plan = DailyPlanManager(defaults: defaults, nowProvider: { now }, calendar: calendar)
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let planner = CommitmentPlanner(plan: plan, store: store, preferences: CommitmentPreferencesStore(defaults: defaults),
                                        nowProvider: { now }, calendar: calendar)
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay", dueDate: at(0, day: 12), durationMinutes: 240)
        let essay = commitment("essay", by: at(18, day: 12))
        let hours = (9...12).map { DateInterval(start: at(8, day: $0), end: at(22, day: $0)) }
        let busy = [LaterBusyTime(interval: DateInterval(start: at(8, day: 10), end: at(11, day: 10)), title: "Class")]

        let undoAdd = try planner.addSession(essay, on: at(0, day: 10), minutes: 30, busy: busy, hours: hours,
                                             tasks: [task]).get()
        let added = try XCTUnwrap(plan.plannedCalendarBlocks.first)
        XCTAssertEqual(added.startDate, at(11, 15, day: 10), "First free time after the class and its buffer.")
        XCTAssertEqual(added.durationMinutes, 30)
        XCTAssertNil(undoAdd())
        XCTAssertTrue(plan.plannedCalendarBlocks.isEmpty)

        _ = try planner.addSession(essay, on: at(0, day: 11), minutes: 30, busy: [], hours: hours, tasks: [task]).get()
        _ = try planner.addSession(essay, on: at(0, day: 11), minutes: 30, busy: [], hours: hours, tasks: [task]).get()
        XCTAssertEqual(plan.plannedCalendarBlocks.count, 2)
        let undoClear = try planner.clearPlanned(essay, on: at(0, day: 11), tasks: [task]).get()
        XCTAssertTrue(plan.plannedCalendarBlocks.isEmpty)
        XCTAssertNil(undoClear())
        XCTAssertEqual(plan.plannedCalendarBlocks.count, 2)
        guard case .failure = planner.clearPlanned(essay, on: at(0, day: 12), tasks: [task]) else {
            return XCTFail("Nothing planned that day.")
        }
    }

    /// Renders the runway with sample data. With PLAN_SCREENSHOT_DIR set, also saves a PNG.
    @MainActor
    func testRunwayRenders() throws {
        let now = at(9)
        let commitments = [commitment("essay draft", by: at(18, day: 11), effort: 360),
                           commitment("pitch deck", by: at(12, day: 14), effort: 180),
                           commitment("tax forms", by: at(17, day: 18), effort: 120)]
        let sessions = PlanSessionReader.sessions(blocks: [
            block("essay draft", start: at(9, day: 7), minutes: 60, state: .completed),
            block("essay draft", start: at(10, day: 8), minutes: 90, state: .completed),
            block("pitch deck", start: at(14, day: 8), minutes: 60, state: .needsReplan),
            block("essay draft", start: at(14), minutes: 60),
            block("pitch deck", start: at(16), minutes: 45),
            block("essay draft", start: at(10, day: 10), minutes: 60),
            block("pitch deck", start: at(13, day: 12), minutes: 60),
            block("tax forms", start: at(10, day: 15), minutes: 60)
        ], anchors: [], now: now)
        let runway = RunwayPresentation.make(start: at(0, day: 7), commitments: commitments, sessions: sessions,
                                             capacityMinutes: 120, now: now, calendar: calendar)
        let view = PlanRunwayView(runway: runway, now: now, calendar: calendar, onTap: { _, _ in })
            .padding(22).background(Color(hex: PlanPalette.page))
            .environment(\.colorScheme, .light).environment(\.timeZone, calendar.timeZone)
            .frame(width: 1280, height: 360)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 360)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["PLAN_SCREENSHOT_DIR"] {
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("plan-window-runway.png"))
        }
    }
}

final class PlanHoursTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func block(_ taskID: String, start: Date, minutes: Int = 60,
                       state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
        var value = DailyPlanBlock(task: TaskItem(id: taskID, title: taskID.capitalized, reminderID: taskID),
                                   startDate: start, durationMinutes: minutes)
        value.state = state
        return value
    }

    func testBlockStylesDayTotalsFlagsAndOverlaps() {
        let essay = Commitment(id: "task:essay", source: .dueDate, title: "Essay", taskID: "essay", reminderID: "essay",
                               mustBeDoneBy: at(18, day: 10), effortMinutes: 240, sessionTaskIDs: ["essay"])
        let sessions = PlanSessionReader.sessions(blocks: [
            block("essay", start: at(7), minutes: 60, state: .completed),
            block("essay", start: at(14), minutes: 90),
            block("essay", start: at(6, 30), minutes: 30, state: .needsReplan),
            block("errand", start: at(14, 30), minutes: 30),
            block("essay", start: at(9, day: 8), minutes: 45, state: .moved)
        ], anchors: [], now: at(9))
        let busy = [PlanBusyItem(title: "Class", interval: DateInterval(start: at(13), end: at(15)))]
        let hours = PlanHoursPresentation.make(weekStart: at(0, day: 7), commitments: [essay], sessions: sessions, busy: busy,
                                               activeStartMinutes: 8 * 60, activeEndMinutes: 22 * 60 - 1, now: at(9),
                                               calendar: calendar)
        XCTAssertEqual(hours.title, "Week of Dec 7 – Dec 13")
        XCTAssertEqual(hours.days.count, 7)
        let today = hours.days[2]
        XCTAssertTrue(today.isToday)
        XCTAssertEqual(today.loadMinutes, 180, "Done and planned count, missed doesn't.")
        XCTAssertEqual(today.blocks.map(\.style), [.missed, .done, .event, .planned, .neutral])
        XCTAssertEqual(today.blocks.map(\.title), ["Missed: Essay", "✓ Essay", "Class", "Essay", "Errand"])
        XCTAssertEqual(today.blocks[2].timeText, "1:00\u{202F}PM–3:00\u{202F}PM")
        XCTAssertEqual(today.blocks[3].colorHex, PlanPalette.colorHex(for: essay.id))
        XCTAssertEqual(today.blocks[4].colorHex, PlanPalette.neutral)
        XCTAssertEqual(Set(today.blocks.filter { $0.start >= at(13) }.map(\.columnCount)), [3], "Class, essay and errand overlap.")
        XCTAssertFalse(today.blocks[2].isEditable)
        XCTAssertFalse(today.blocks[1].isEditable, "Finished sessions stay put.")
        XCTAssertTrue(today.blocks[3].isEditable)
        XCTAssertTrue(hours.days[1].blocks.isEmpty, "Moved sessions are hidden.")
        XCTAssertEqual(hours.days[3].flags.map(\.title), ["Essay"])
        // The day starts earlier to fit the 6:30 AM session.
        XCTAssertEqual(hours.firstHour, 6)
        XCTAssertEqual(hours.lastHour, 22)
    }

    func testHourRangeUsesActiveHoursOrEightToTen() {
        XCTAssertTrue(PlanHoursPresentation.hourRange(activeStartMinutes: 0, activeEndMinutes: 1439, blocks: [], calendar: calendar)
            == (8, 22))
        XCTAssertTrue(PlanHoursPresentation.hourRange(activeStartMinutes: 9 * 60 + 30, activeEndMinutes: 18 * 60 - 1, blocks: [],
                                                      calendar: calendar) == (9, 18))
        XCTAssertTrue(PlanHoursPresentation.hourRange(activeStartMinutes: nil, activeEndMinutes: nil, blocks: [], calendar: calendar)
            == (8, 22))
        XCTAssertEqual(PlanHoursView.hourLabel(8), "8 AM")
        XCTAssertEqual(PlanHoursView.hourLabel(12), "12 PM")
        XCTAssertEqual(PlanHoursView.hourLabel(15), "3 PM")
    }

    func testDraggingAndResizingSnapToQuarterHoursWithinTheDay() {
        let block = PlanHourBlock(id: "b", session: nil, title: "Essay", start: at(14), end: at(15), style: .planned,
                                  colorHex: "#000000", timeText: "")
        XCTAssertEqual(PlanHoursPresentation.moved(block, days: 1, minutes: 37, calendar: calendar),
                       DateInterval(start: at(14, 30, day: 10), end: at(15, 30, day: 10)))
        XCTAssertEqual(PlanHoursPresentation.resized(block, minutes: 22, calendar: calendar),
                       DateInterval(start: at(14), end: at(15, 15)))
        XCTAssertEqual(PlanHoursPresentation.resized(block, minutes: -120, calendar: calendar).duration, 15 * 60)
        XCTAssertEqual(PlanHoursPresentation.time(on: at(0), offsetMinutes: 97, firstHour: 8, calendar: calendar), at(9, 30))
    }

    func testAddChoicesListMustBeDoneByTasksFirst() {
        let essay = Commitment(id: "task:essay", source: .dueDate, title: "Essay", taskID: "essay", reminderID: "essay",
                               mustBeDoneBy: at(18, day: 10), effortMinutes: 240, sessionTaskIDs: ["essay"])
        let tasks = [TaskItem(id: "b", title: "Buy milk"), TaskItem(id: "essay", title: "Essay"), TaskItem(id: "a", title: "Answer email")]
        XCTAssertEqual(PlanTaskChoice.make(commitments: [essay], tasks: tasks).map(\.id), ["essay", "a", "b"])
        XCTAssertEqual(PlanTaskChoice.make(commitments: [essay], tasks: tasks, limit: 2).map(\.id), ["essay", "a"])
    }
}
