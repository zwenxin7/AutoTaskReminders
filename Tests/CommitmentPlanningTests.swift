import CoreData
import XCTest
@testable import TaskReminder

/// Tasks only count once the user marks them.
func markedChoices(_ ids: Set<String>) -> CommitmentPreferences {
    var value = CommitmentPreferences()
    value.marked = ids
    return value
}

final class CommitmentPlanningTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private var now: Date { at(9) }

    private func task(_ id: String, due: Date? = nil, hasTime: Bool = false, minutes: Int = 120,
                      steps: [TaskItem] = []) -> TaskItem {
        var value = TaskItem(id: id, title: id.capitalized, reminderID: id, dueDate: due,
                             dueDateHasTime: hasTime, durationMinutes: minutes)
        value.steps = steps
        return value
    }
    private func targetPlan(_ reminderID: String, by date: Date, effort: Int? = nil,
                            kind: LongTermHorizonKind = .targetDate,
                            state: LongTermPlanState = .active) -> LongTermPlan {
        LongTermPlan(reminderID: reminderID, title: "Plan \(reminderID)", state: state, horizonKind: kind,
                     horizonDate: date, effortMinutes: effort)
    }
    private func block(_ taskID: String, start: Date, minutes: Int = 60,
                       state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
        var value = DailyPlanBlock(task: task(taskID), startDate: start, durationMinutes: minutes)
        value.state = state
        return value
    }
    private func anchor(_ reminderID: String, planID: UUID = UUID(), start: Date, minutes: Int = 60,
                        state: LongTermAnchorState = .planned, keys: Set<String> = []) -> LongTermAnchor {
        LongTermAnchor(planID: planID, weekCommitmentID: UUID(), reminderID: reminderID, title: "Anchor",
                       startDate: start, endDate: start.addingTimeInterval(TimeInterval(minutes * 60)),
                       state: state, sessionDedupeKeys: keys)
    }
    private func commitment(_ taskID: String = "essay", by date: Date, effort: Int? = 240) -> Commitment {
        Commitment(id: "task:\(taskID)", source: .dueDate, title: taskID.capitalized, taskID: taskID,
                   reminderID: taskID, mustBeDoneBy: date, effortMinutes: effort, sessionTaskIDs: [taskID])
    }

    // MARK: Effort

    func testEffectiveEffortPrefersThePlanAndFallsBackToTheTask() {
        XCTAssertEqual(targetPlan("a", by: at(9, day: 5), effort: 90).effectiveEffortMinutes(taskMinutes: 30), 90)
        XCTAssertEqual(targetPlan("a", by: at(9, day: 5)).effectiveEffortMinutes(taskMinutes: 30), 30)
        XCTAssertNil(targetPlan("a", by: at(9, day: 5)).effectiveEffortMinutes(taskMinutes: nil))
        XCTAssertEqual(targetPlan("a", by: at(9, day: 5), effort: -5).effortMinutes, 0)
    }

    func testLegacyEncodedPlanDecodesWithoutEffort() throws {
        var legacy = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(targetPlan("a", by: at(9, day: 5), effort: 45))) as! [String: Any]
        legacy.removeValue(forKey: "effortMinutes")
        let decoded = try JSONDecoder().decode(LongTermPlan.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.effortMinutes)
    }

    // MARK: Commitments

    func testMarkedTasksWithADueDateAreCommitmentsAndPlansWin() {
        let plans = [targetPlan("planned", by: at(12, day: 20), effort: 300),
                     targetPlan("reviewed", by: at(12, day: 3), kind: .reviewDate),
                     targetPlan("finished", by: at(12, day: 3), state: .completed)]
        let tasks = [
            task("planned", due: at(0, day: 10)),
            task("reviewed", due: at(0, day: 4)),
            task("finished", due: at(0, day: 6)),
            task("undated"),
            {
                var done = task("done", due: at(0, day: 2)); done.isCompleted = true; return done
            }()
        ]
        let result = CommitmentProvider.commitments(plans: plans, tasks: tasks,
                                                    preferences: markedChoices(["reviewed", "finished", "undated", "done"]),
                                                    now: at(9), calendar: calendar)
        XCTAssertEqual(result.map(\.id), ["task:reviewed", "task:finished", "plan:\(plans[0].id.uuidString)"])
        let planned = result[2]
        XCTAssertEqual(planned.planID, plans[0].id)
        XCTAssertEqual(planned.effortMinutes, 300)
        // The plan's own date wins; the Reminders date (end of Dec 10) is kept for the note.
        XCTAssertEqual(planned.mustBeDoneBy, at(12, day: 20))
        XCTAssertEqual(planned.remindersDueDate, DeadlineColumnRules.deadline(for: tasks[0], calendar: calendar))
        XCTAssertTrue(planned.datesDiffer(calendar: calendar))
        XCTAssertFalse(result[0].datesDiffer(calendar: calendar))
        XCTAssertEqual(result[0].effortMinutes, 120)
    }

    func testPlanDateWinsWhenEarlierAndPlansWithoutAnOpenTaskStillShow() {
        let early = targetPlan("a", by: at(12, day: 3))
        let orphan = targetPlan("gone", by: at(12, day: 8), effort: 60)
        let result = CommitmentProvider.commitments(plans: [early, orphan],
                                                    tasks: [task("a", due: at(0, day: 9))], now: at(9), calendar: calendar)
        XCTAssertEqual(result.first?.mustBeDoneBy, at(12, day: 3))
        XCTAssertNil(result.last?.taskID)
        XCTAssertEqual(result.last?.title, "Plan gone")
        XCTAssertEqual(result.last?.effortMinutes, 60)
    }

    func testStepsAreNotSeparateCommitmentsAndTheirSessionsCount() {
        let step1 = task("step1", due: at(0, day: 2), minutes: 30)
        let step2 = task("step2", minutes: 45)
        let project = task("project", due: at(0, day: 5), steps: [step1, step2])
        let result = CommitmentProvider.commitments(plans: [], tasks: [project, step1, step2],
                                                    preferences: markedChoices(["project"]), now: at(9), calendar: calendar)
        XCTAssertEqual(result.map(\.id), ["task:project"])
        XCTAssertEqual(result[0].effortMinutes, 75)
        XCTAssertEqual(result[0].sessionTaskIDs, ["project", "step1", "step2"])
    }

    func testSplitPutsOverdueAndNextFourteenDaysFirst() {
        let list = [commitment("overdue", by: at(0, day: 1)), commitment("soon", by: at(18, day: 15)),
                    commitment("far", by: at(9, day: 16))]
        let split = CommitmentProvider.split(list, now: now, calendar: calendar)
        XCTAssertEqual(split.next.map(\.id), ["task:overdue", "task:soon"])
        XCTAssertEqual(split.later.map(\.id), ["task:far"])
    }

    // MARK: Sessions

    func testBlockAndAnchorStatesMapToPlanSessionStates() {
        let blocks = [
            block("a", start: at(10)), block("a", start: at(7), minutes: 30),
            block("a", start: at(8, 30), state: .started), block("a", start: at(6), state: .completed),
            block("a", start: at(5), state: .needsReplan), block("a", start: at(4), state: .moved)
        ]
        XCTAssertEqual(blocks.map { PlanSessionReader.session($0, now: now).state },
                       [.planned, .missed, .planned, .done, .missed, .moved])
        let anchors: [(LongTermAnchorState, PlanSession.State)] = [
            (.planned, .planned), (.started, .planned), (.valid, .done), (.completed, .done),
            (.missed, .missed), (.needsReplan, .missed), (.moved, .moved)
        ]
        for (state, expected) in anchors {
            XCTAssertEqual(PlanSessionReader.session(anchor("a", start: at(10), state: state), now: now).state,
                           expected, "\(state)")
        }
        XCTAssertEqual(PlanSessionReader.session(anchor("a", start: at(7)), now: now).state, .missed)
        let session = PlanSessionReader.session(anchor("a", start: at(10), minutes: 90), now: now)
        XCTAssertEqual(session.minutes, 90)
        XCTAssertEqual(session.taskID, "a")
    }

    func testMovedBlockStateRoundTripsAndUnknownStatesStayReadable() throws {
        var moved = block("a", start: at(10), state: .moved)
        moved.label = "Catch up: A"
        let decoded = try JSONDecoder().decode(DailyPlanBlock.self, from: JSONEncoder().encode(moved))
        XCTAssertEqual(decoded, moved)
        XCTAssertEqual(decoded.displayTitle, "Catch up: A")

        var raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(block("a", start: at(10)))) as! [String: Any]
        raw["state"] = "somethingNew"
        raw.removeValue(forKey: "label")
        let future = try JSONDecoder().decode(DailyPlanBlock.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertEqual(future.state, .needsReplan)
        XCTAssertNil(future.label)
        XCTAssertEqual(future.displayTitle, "A")
    }

    // MARK: Pace

    func testPaceCountsDoneRemainingPlannedAndShortfall() {
        let c = commitment(by: at(23, day: 3), effort: 240)
        let sessions = PlanSessionReader.sessions(blocks: [
            block("essay", start: at(7), minutes: 60, state: .completed),
            block("essay", start: at(14), minutes: 60),
            block("essay", start: at(10, day: 2), minutes: 30),
            block("essay", start: at(10, day: 5), minutes: 60), // after the date
            block("other", start: at(15), minutes: 60, state: .completed),
            block("essay", start: at(6), minutes: 45, state: .needsReplan)
        ], anchors: [], now: now)
        let pace = CommitmentPace.make(for: c, sessions: sessions, now: now)
        XCTAssertEqual(pace.doneMinutes, 60)
        XCTAssertEqual(pace.remainingMinutes, 180)
        XCTAssertEqual(pace.plannedMinutes, 90)
        XCTAssertEqual(pace.shortByMinutes, 90)
        XCTAssertEqual(pace.extraPlannedMinutes, 0)
        XCTAssertEqual(pace.percentDone ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertEqual(pace.missedSessionCount, 1)
        XCTAssertFalse(pace.isOnPace)
    }

    func testPaceDedupesAnchorsAndOverlappingSessions() {
        let planID = UUID()
        var c = commitment(by: at(23, day: 3), effort: 300)
        c.source = .plan(planID)
        let logged = block("essay", start: at(7), minutes: 60, state: .completed)
        let sessions = PlanSessionReader.sessions(blocks: [logged], anchors: [
            // Records the same focus time as the Plan Today session.
            anchor("essay", planID: planID, start: at(7), state: .valid, keys: [logged.id]),
            // Overlaps the logged hour by 30 minutes.
            anchor("essay", planID: planID, start: at(7, 30), state: .completed),
            anchor("unrelated-id", planID: planID, start: at(5), minutes: 30, state: .completed)
        ], now: now)
        XCTAssertEqual(CommitmentPace.make(for: c, sessions: sessions, now: now).doneMinutes, 120)
    }

    func testPaceWithoutEffortPastDateAndSurplus() {
        let sessions = PlanSessionReader.sessions(blocks: [block("essay", start: at(14), minutes: 120)],
                                                  anchors: [], now: now)
        let none = CommitmentPace.make(for: commitment(by: at(23, day: 3), effort: nil), sessions: sessions, now: now)
        XCTAssertFalse(none.hasEffort)
        XCTAssertNil(none.percentDone)
        XCTAssertEqual(none.remainingMinutes, 0)
        XCTAssertEqual(none.shortByMinutes, 0)
        XCTAssertEqual(none.extraPlannedMinutes, 120)

        let past = CommitmentPace.make(for: commitment(by: at(8), effort: 60), sessions: sessions, now: now)
        XCTAssertTrue(past.isPastDue)
        XCTAssertEqual(past.plannedMinutes, 0)
        XCTAssertEqual(past.shortByMinutes, 60)

        let clipped = CommitmentPace.make(for: commitment(by: at(15), effort: 600), sessions: sessions, now: now)
        XCTAssertEqual(clipped.plannedMinutes, 60, "Only planned time before the date counts.")

        let started = PlanSessionReader.sessions(blocks: [block("essay", start: at(8), minutes: 120, state: .started)],
                                                 anchors: [], now: now)
        XCTAssertEqual(CommitmentPace.make(for: commitment(by: at(23), effort: 600), sessions: started, now: now)
            .plannedMinutes, 60, "A running session counts only its time still ahead.")

        let done = PlanSessionReader.sessions(blocks: [block("essay", start: at(6), minutes: 90, state: .completed)],
                                              anchors: [], now: now)
        let over = CommitmentPace.make(for: commitment(by: at(23), effort: 60), sessions: done, now: now)
        XCTAssertEqual(over.percentDone, 1)
        XCTAssertEqual(over.remainingMinutes, 0)
    }

    // MARK: Capacity

    func testCapacityUsesHistoryOrFallsBackToThreeHours() {
        XCTAssertEqual(PlanCapacity.usualMinutesPerDay(FocusHistory()), 180)
        var history = FocusHistory(); history.usualMinutes = 240
        XCTAssertEqual(PlanCapacity.usualMinutesPerDay(history), 240)
    }

    // MARK: Re-spread

    private func hours(days: Int = 6) -> [DateInterval] {
        (0..<days).map { DateInterval(start: at(8, day: 1 + $0), end: at(22, day: 1 + $0)) }
    }

    func testRespreadMovesMissedKeepsPlannedAndFillsLeastLoadedDays() {
        let c = commitment(by: at(23, day: 3), effort: 240)
        let missed = block("essay", start: at(6), minutes: 90, state: .needsReplan)
        let kept = block("essay", start: at(14), minutes: 60)
        let busyDay = block("other", start: at(10, day: 2), minutes: 300)
        let sessions = PlanSessionReader.sessions(blocks: [missed, kept, busyDay], anchors: [], now: now)
        let proposal = RespreadRules.plan(for: c, sessions: sessions, busy: [], hours: hours(), now: now,
                                          calendar: calendar)
        XCTAssertEqual(proposal.moved.map(\.id), ["block:\(missed.id)"])
        let extra = proposal.extended.reduce(0) { $0 + $1.extraMinutes }
        XCTAssertEqual(proposal.added.reduce(0) { $0 + $1.minutes } + extra, 180)
        XCTAssertEqual(proposal.unplacedMinutes, 0)
        XCTAssertTrue(proposal.added.allSatisfy { $0.end <= c.mustBeDoneBy && $0.start >= now.addingTimeInterval(1800) })
        // Today already has the 2 PM session for this item, so it grows instead of a second one.
        XCTAssertEqual(proposal.extended.map(\.session.id), ["block:\(kept.id)"])
        XCTAssertFalse(proposal.added.contains { calendar.isDate($0.start, inSameDayAs: now) })
        // At most one new session per day, and each stays within the merged limit.
        let days = proposal.added.map { calendar.component(.day, from: $0.start) }
        XCTAssertEqual(days.count, Set(days).count)
        XCTAssertTrue(proposal.added.allSatisfy { $0.minutes >= 15 && $0.minutes <= RespreadRules.maximumMergedMinutes })
        // Day 2 already holds 5 hours, so it gets the least.
        let perDay = Dictionary(grouping: proposal.added) { calendar.component(.day, from: $0.start) }
            .mapValues { $0.reduce(0) { $0 + $1.minutes } }
        XCTAssertLessThan(perDay[2] ?? 0, perDay[3] ?? 0)
        // The first new session catches up the missed one.
        XCTAssertEqual(proposal.added.first?.title, "Catch up: Essay")
        // Nothing overlaps: new sessions, the longer 2 PM session and the busy day.
        let longer = DateInterval(start: kept.startDate, duration: TimeInterval((60 + extra) * 60))
        let all = proposal.added.map { DateInterval(start: $0.start, end: $0.end) } + [longer, busyDay.interval]
        for (i, a) in all.enumerated() {
            for b in all.dropFirst(i + 1) { XCTAssertFalse(a.intersects(b) && a.end != b.start && b.end != a.start) }
        }
    }

    func testRespreadGrowsAnExistingSessionInsteadOfAddingASecondOneThatDay() {
        let c = commitment(by: at(23), effort: 120)
        let planned = block("essay", start: at(14), minutes: 30)
        let sessions = PlanSessionReader.sessions(blocks: [planned], anchors: [], now: now)
        let proposal = RespreadRules.plan(for: c, sessions: sessions, busy: [], hours: hours(), now: now, calendar: calendar)
        XCTAssertTrue(proposal.added.isEmpty, "No \"Extra time\" next to the 2 PM session.")
        XCTAssertEqual(proposal.extended.map(\.extraMinutes), [90])
        // When the time after it is taken, the day gets nothing rather than a second session.
        let busy = [LaterBusyTime(interval: DateInterval(start: at(14, 30), end: at(23)), title: "Shift")]
        let blocked = RespreadRules.plan(for: c, sessions: sessions, busy: busy, hours: hours(), now: now, calendar: calendar)
        XCTAssertTrue(blocked.added.isEmpty)
        XCTAssertTrue(blocked.extended.isEmpty)
        XCTAssertEqual(blocked.unplacedMinutes, 90)
    }

    func testRespreadAvoidsBusyTimeAndReportsWhatDidNotFit() {
        let c = commitment(by: at(13), effort: 300)
        let busy = [LaterBusyTime(interval: DateInterval(start: at(9), end: at(12)), title: "Meeting")]
        let proposal = RespreadRules.plan(for: c, sessions: [], busy: busy, hours: hours(), now: now,
                                          calendar: calendar)
        // 12:05 to 13:00 is the only free time today, rounded to quarter hours.
        XCTAssertEqual(proposal.added.map(\.start), [at(12, 15)])
        XCTAssertEqual(proposal.added.map(\.minutes), [45])
        XCTAssertEqual(proposal.unplacedMinutes, 255)
    }

    func testRespreadDoesNothingWhenOnPaceButStillMovesMissed() {
        let c = commitment(by: at(23, day: 3), effort: 60)
        let sessions = PlanSessionReader.sessions(blocks: [
            block("essay", start: at(6), minutes: 60, state: .needsReplan),
            block("essay", start: at(14), minutes: 60)
        ], anchors: [], now: now)
        let proposal = RespreadRules.plan(for: c, sessions: sessions, busy: [], hours: hours(), now: now,
                                          calendar: calendar)
        XCTAssertEqual(proposal.moved.count, 1)
        XCTAssertTrue(proposal.added.isEmpty)
        XCTAssertEqual(proposal.unplacedMinutes, 0)
    }

    func testRespreadPastDateAddsNothing() {
        let c = commitment(by: at(8), effort: 60)
        let proposal = RespreadRules.plan(for: c, sessions: [], busy: [], hours: hours(), now: now, calendar: calendar)
        XCTAssertTrue(proposal.added.isEmpty)
        XCTAssertEqual(proposal.unplacedMinutes, 60)
    }
}

@MainActor
final class CommitmentPlannerStoreTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()

    func testApplyWritesToOwningStoresAndUndoRestoresEverything() async throws {
        let suite = "CommitmentPlannerStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let calendar = self.calendar
        let plan = DailyPlanManager(defaults: defaults, nowProvider: { now }, calendar: calendar)
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay",
                            dueDate: now.addingTimeInterval(5 * 86_400), durationMinutes: 240)

        // A Plan Today session from earlier today that was missed.
        let dayStart = calendar.startOfDay(for: now)
        let missedStart = max(dayStart, now.addingTimeInterval(-3 * 3600))
        var missed = DailyPlanBlock(task: task, startDate: missedStart, durationMinutes: 30)
        missed.state = .needsReplan
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [missed], deletions: []))
        let planID = UUID()
        let missedAnchor = LongTermAnchor(planID: planID, weekCommitmentID: UUID(), reminderID: "essay",
                                          title: "Essay", startDate: now.addingTimeInterval(-2 * 86_400),
                                          endDate: now.addingTimeInterval(-2 * 86_400 + 3600), state: .missed)
        XCTAssertTrue(store.saveAnchor(missedAnchor, projectToCalendar: false))

        let planner = CommitmentPlanner(plan: plan, store: store, preferences: CommitmentPreferencesStore(defaults: defaults), nowProvider: { now }, calendar: calendar)
        planner.preferences.update { $0.marked.insert("essay") }
        let commitment = try XCTUnwrap(planner.commitments(tasks: [task]).first)
        XCTAssertEqual(planner.sessions.filter(commitment.owns).map(\.state), [.missed, .missed])

        // Hours far in the future today so every new session is valid.
        let start = now.addingTimeInterval(3600)
        let proposal = RespreadPlan(
            moved: planner.sessions.filter { commitment.owns($0) && $0.state == .missed },
            added: [RespreadSession(taskID: "essay", title: "Catch up: Essay",
                                    start: calendar.date(bySetting: .second, value: 0, of: start)!, minutes: 15)])
        let change = try planner.apply(proposal, for: commitment, tasks: [task]).get()
        XCTAssertEqual(plan.scheduledBlock(id: missed.id)?.state, .moved)
        XCTAssertEqual(store.anchors.first { $0.id == missedAnchor.id }?.state, .moved)
        XCTAssertEqual(change.addedBlocks.count, 1)
        let added = try XCTUnwrap(plan.scheduledBlock(id: change.addedBlocks[0].id))
        XCTAssertEqual(added.label, "Catch up: Essay")
        XCTAssertEqual(added.state, .pending)
        XCTAssertEqual(planner.pace(for: commitment).missedSessionCount, 0)
        XCTAssertNil(plan.missedBlocks(at: now).first { $0.id == missed.id }, "Moved sessions stop asking.")

        XCTAssertNil(planner.undo(change))
        XCTAssertNil(plan.scheduledBlock(id: added.id))
        XCTAssertEqual(plan.scheduledBlock(id: missed.id)?.state, .needsReplan)
        XCTAssertEqual(store.anchors.first { $0.id == missedAnchor.id }?.state, .missed)
    }

    func testApplyRollsBackWhenANewSessionCannotBeSaved() async throws {
        let suite = "CommitmentPlannerStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let plan = DailyPlanManager(defaults: defaults, nowProvider: { now }, calendar: calendar)
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay",
                            dueDate: now.addingTimeInterval(5 * 86_400), durationMinutes: 240)
        var missed = DailyPlanBlock(task: task, startDate: now.addingTimeInterval(-7200), durationMinutes: 30)
        missed.state = .needsReplan
        XCTAssertTrue(plan.applyPhonePlanChanges(replacements: [missed], deletions: []))
        let planner = CommitmentPlanner(plan: plan, store: store, preferences: CommitmentPreferencesStore(defaults: defaults), nowProvider: { now }, calendar: calendar)
        planner.preferences.update { $0.marked.insert("essay") }
        let commitment = try XCTUnwrap(planner.commitments(tasks: [task]).first)
        let proposal = RespreadPlan(
            moved: planner.sessions.filter(commitment.owns),
            // In the past, so the plan refuses it.
            added: [RespreadSession(taskID: "essay", title: "Catch up: Essay",
                                    start: now.addingTimeInterval(-3600), minutes: 15)])
        guard case .failure = planner.apply(proposal, for: commitment, tasks: [task]) else {
            return XCTFail("Expected the past session to be refused.")
        }
        XCTAssertEqual(plan.scheduledBlock(id: missed.id)?.state, .needsReplan)
        XCTAssertEqual(plan.plannedCalendarBlocks.count, 1)
    }

    func testPlanEffortIsStoredKeptOnEditAndCleared() async throws {
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let draft = LongTermPlanDraft(horizonKind: .targetDate, horizonDate: Date().addingTimeInterval(86_400 * 10))
        let staged = try XCTUnwrap(store.stagePlan(reminderID: "essay", title: "Essay", draft: draft))
        try stack.saveContextThrowing(); try store.reload()
        XCTAssertNil(store.plans.first?.effortMinutes)
        XCTAssertTrue(store.setPlanEffort(planID: staged.id, minutes: 300))
        XCTAssertEqual(store.plans.first?.effortMinutes, 300)
        var edited = draft; edited.desiredAnchorsPerWeek = 3
        XCTAssertEqual(try store.stagePlan(reminderID: "essay", title: "Essay", draft: edited)?.effortMinutes, 300)
        try stack.saveContextThrowing(); try store.reload()
        XCTAssertEqual(store.plans.first?.effortMinutes, 300)
        XCTAssertTrue(store.setPlanEffort(planID: staged.id, minutes: nil))
        XCTAssertNil(store.plans.first?.effortMinutes)
        XCTAssertFalse(store.setPlanEffort(planID: UUID(), minutes: 10))
    }

    func testV7StoreMigratesToV8WithPlansAndAnchorsUnchanged() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PlannerV8-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Planner.sqlite")
        let old = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v7))
        try await old.prepare()
        let oldStore = LongTermStore(coreDataStack: old)
        let horizon = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let draft = LongTermPlanDraft(horizonKind: .targetDate, horizonDate: horizon, desiredAnchorsPerWeek: 3,
                                      minimumFocusMinutes: 40)
        let plan = try XCTUnwrap(oldStore.stagePlan(reminderID: "essay", title: "Essay", draft: draft))
        try old.saveContextThrowing()
        XCTAssertFalse(oldStore.setPlanEffort(planID: plan.id, minutes: 10), "V7 has no effort field.")
        let anchor = LongTermAnchor(planID: plan.id, weekCommitmentID: UUID(), reminderID: "essay", title: "Essay",
                                    startDate: horizon.addingTimeInterval(-86_400),
                                    endDate: horizon.addingTimeInterval(-82_800), isManuallyScheduled: true)
        XCTAssertTrue(oldStore.saveAnchor(anchor, projectToCalendar: false))
        try close(old)

        let backup = try XCTUnwrap(PersistentStoreBackupManager().createVerifiedPreV8BackupIfNeeded(sourceURL: url))
        XCTAssertTrue(backup.lastPathComponent.hasPrefix("TaskReminder-pre-v8-"))
        let upgraded = CoreDataStack(configuration: .sqlite(at: url, modelVersion: .v8))
        try await upgraded.prepare()
        let store = LongTermStore(coreDataStack: upgraded)
        try store.reload()
        let migrated = try XCTUnwrap(store.plans.first)
        XCTAssertEqual(migrated.id, plan.id)
        XCTAssertEqual(migrated.horizonKind, .targetDate)
        XCTAssertEqual(migrated.horizonDate, horizon)
        XCTAssertEqual(migrated.desiredAnchorsPerWeek, 3)
        XCTAssertEqual(migrated.minimumFocusMinutes, 40)
        XCTAssertNil(migrated.effortMinutes)
        XCTAssertEqual(store.anchors.first?.id, anchor.id)
        XCTAssertEqual(store.anchors.first?.isManuallyScheduled, true)
        XCTAssertTrue(store.setPlanEffort(planID: plan.id, minutes: 180))
        try store.reload()
        XCTAssertEqual(store.plans.first?.effortMinutes, 180)
        XCTAssertNil(try PersistentStoreBackupManager().createVerifiedPreV8BackupIfNeeded(sourceURL: url))
        try close(upgraded)
    }

    func testV8ModelOnlyAddsTheOptionalEffortField() {
        let v7 = CoreDataStack.makeManagedObjectModel(version: .v7)
        let v8 = CoreDataStack.makeManagedObjectModel(version: .v8)
        XCTAssertEqual(CoreDataStack.currentModelVersion, .v8)
        XCTAssertNil(v7.entitiesByName["LongTermPlanEntity"]?.attributesByName["effortMinutes"])
        let effort = v8.entitiesByName["LongTermPlanEntity"]?.attributesByName["effortMinutes"]
        XCTAssertEqual(effort?.isOptional, true)
        XCTAssertEqual(effort?.attributeType, .integer64AttributeType)
        XCTAssertEqual(Set(v7.entitiesByName.keys), Set(v8.entitiesByName.keys))
        for (name, entity) in v7.entitiesByName {
            var expected = Set(entity.attributesByName.keys)
            if name == "LongTermPlanEntity" { expected.insert("effortMinutes") }
            XCTAssertEqual(Set(v8.entitiesByName[name]!.attributesByName.keys), expected, name)
        }
    }

    private func close(_ stack: CoreDataStack) throws {
        let coordinator = stack.persistentContainer.persistentStoreCoordinator
        for store in coordinator.persistentStores { try coordinator.remove(store) }
    }
}

final class CommitmentStepProgressTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testFinishedStepsCountAsDoneWithoutTimedSessions() {
        var done1 = TaskItem(id: "s1", title: "Outline", reminderID: "s1", durationMinutes: 30); done1.isCompleted = true
        var done2 = TaskItem(id: "s2", title: "Draft", reminderID: "s2", durationMinutes: 90); done2.isCompleted = true
        let open = TaskItem(id: "s3", title: "Edit", reminderID: "s3", durationMinutes: 120)
        var project = TaskItem(id: "essay", title: "Essay", reminderID: "essay", dueDate: at(0, day: 8))
        project.steps = [done1, done2, open]
        let commitment = CommitmentProvider.commitments(plans: [], tasks: [project, open], preferences: markedChoices(["essay"]),
                                                        now: at(9), calendar: calendar)[0]
        XCTAssertEqual(commitment.completedStepMinutes, 120)
        XCTAssertEqual(commitment.effortMinutes, 240)
        let pace = CommitmentPace.make(for: commitment, sessions: [], now: at(9))
        XCTAssertEqual(pace.doneMinutes, 120)
        XCTAssertEqual(pace.remainingMinutes, 120)
        XCTAssertEqual(pace.percentDone ?? 0, 0.5, accuracy: 0.0001)
    }

    func testTimedSessionsWinWhenTheyAddUpToMore() {
        var finished = TaskItem(id: "s1", title: "Outline", reminderID: "s1", durationMinutes: 30); finished.isCompleted = true
        var project = TaskItem(id: "essay", title: "Essay", reminderID: "essay", dueDate: at(0, day: 8))
        project.steps = [finished, TaskItem(id: "s2", reminderID: "s2", durationMinutes: 90)]
        let commitment = CommitmentProvider.commitments(plans: [], tasks: [project], preferences: markedChoices(["essay"]),
                                                        now: at(9), calendar: calendar)[0]
        var block = DailyPlanBlock(task: project, startDate: at(6), durationMinutes: 75)
        block.state = .completed
        let sessions = PlanSessionReader.sessions(blocks: [block], anchors: [], now: at(9))
        XCTAssertEqual(CommitmentPace.make(for: commitment, sessions: sessions, now: at(9)).doneMinutes, 75)
        let plan = LongTermPlan(reminderID: "essay", title: "Essay", horizonKind: .targetDate, horizonDate: at(0, day: 9))
        XCTAssertEqual(CommitmentProvider.commitments(plans: [plan], tasks: [project], now: at(9), calendar: calendar)[0]
            .completedStepMinutes, 30)
    }
}

final class CommitmentListChoiceTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, day: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
    private func task(_ id: String, due: Date?, hasTime: Bool = false) -> TaskItem {
        TaskItem(id: id, title: id.capitalized, reminderID: id, dueDate: due, dueDateHasTime: hasTime, durationMinutes: 60)
    }

    func testOnlyMarkedTasksCountWhateverTheirDueDate() {
        let tasks = [task("yesterday", due: at(0, day: 9)), task("lastweek", due: at(0, day: 2)),
                     task("today", due: at(0)), task("earlytoday", due: at(7), hasTime: true),
                     task("tomorrow", due: at(0, day: 11))]
        XCTAssertTrue(CommitmentProvider.commitments(plans: [], tasks: tasks, now: at(9), calendar: calendar).isEmpty,
                      "A due date in Reminders alone never adds an item.")

        let marked = CommitmentProvider.commitments(plans: [], tasks: tasks, preferences: markedChoices(["yesterday", "tomorrow"]),
                                                    now: at(9), calendar: calendar)
        XCTAssertEqual(marked.map(\.reminderID), ["yesterday", "tomorrow"], "A marked past-due task stays.")

        // A target-date plan is the user's own choice, so a past date still shows.
        let plan = LongTermPlan(reminderID: "lastweek", title: "Lastweek", horizonKind: .targetDate,
                                horizonDate: at(12, day: 5))
        let planned = CommitmentProvider.commitments(plans: [plan], tasks: tasks, now: at(9), calendar: calendar)
        XCTAssertEqual(planned.map(\.planID), [plan.id])
    }

    func testOlderListsKeepOnlyWhatTheUserTouched() throws {
        let suite = "CommitmentListChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = #"{"removed":{"gone":"Gone"},"kept":["late"],"titles":{"renamed":"New name"},"efforts":{"sized":90}}"#
        defaults.set(Data(old.utf8), forKey: CommitmentPreferencesStore.key)
        let store = CommitmentPreferencesStore(defaults: defaults)
        XCTAssertEqual(store.value.version, 1)
        XCTAssertEqual(store.value.marked, ["late"])
        store.migrateToMarkedOnly(touched: ["planned"])
        XCTAssertEqual(store.value.marked, ["late", "renamed", "sized", "planned"])
        XCTAssertEqual(store.value.version, 2)
        store.update { $0.marked.remove("planned") }
        store.migrateToMarkedOnly(touched: ["planned"])
        XCTAssertFalse(store.value.marked.contains("planned"), "Runs once.")
        XCTAssertEqual(CommitmentPreferencesStore(defaults: defaults).value.version, 2)
    }

    func testRemovedItemsStayOffEvenWhenTheirDateChanges() {
        var choices = CommitmentPreferences()
        choices.removed = ["essay": "Essay"]
        let plan = LongTermPlan(reminderID: "essay", title: "Essay", horizonKind: .targetDate, horizonDate: at(12, day: 20))
        for due in [at(0, day: 12), at(0, day: 30)] {
            let result = CommitmentProvider.commitments(plans: [plan], tasks: [task("essay", due: due)],
                                                        preferences: choices, now: at(9), calendar: calendar)
            XCTAssertTrue(result.isEmpty)
        }
        choices.titles = ["deck": "Pitch deck v2"]
        choices.marked = ["deck"]
        let renamed = CommitmentProvider.commitments(plans: [], tasks: [task("deck", due: at(0, day: 12))],
                                                     preferences: choices, now: at(9), calendar: calendar)
        XCTAssertEqual(renamed.first?.title, "Pitch deck v2")
    }

    func testPreferencesPersistAndTitlesClearWhenMatchingTheTask() throws {
        let suite = "CommitmentListChoiceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CommitmentPreferencesStore(defaults: defaults)
        store.remove(reminderID: "a", title: "A")
        store.setTitle("  Better name ", for: "b", taskTitle: "B")
        XCTAssertEqual(CommitmentPreferencesStore(defaults: defaults).value.removed, ["a": "A"])
        XCTAssertEqual(CommitmentPreferencesStore(defaults: defaults).value.titles, ["b": "Better name"])
        store.setTitle("B", for: "b", taskTitle: "B")
        XCTAssertTrue(store.value.titles.isEmpty)
        store.addBack(reminderID: "a")
        XCTAssertTrue(store.value.removed.isEmpty)
        XCTAssertEqual(store.value.marked, ["a"])
    }

    func testHoursModeKeepsMostOfTheWindowForTheGrid() {
        XCTAssertEqual(PlanLayout.hoursRailHeight(available: 300), 120)
        XCTAssertEqual(PlanLayout.hoursRailHeight(available: 600), 192, accuracy: 0.5)
        XCTAssertEqual(PlanLayout.hoursRailHeight(available: 2000), 280)
        for height in stride(from: CGFloat(400), through: 1600, by: 100) {
            XCTAssertGreaterThanOrEqual(height - PlanLayout.hoursRailHeight(available: height), height * 0.6)
        }
    }
}

@MainActor
final class CommitmentEditRemoveTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()

    private struct Fixture {
        let defaults: UserDefaults
        let suite: String
        let plan: DailyPlanManager
        let store: LongTermStore
        let planner: CommitmentPlanner
        let now: Date
    }

    private func fixture() async throws -> Fixture {
        let suite = "CommitmentEditRemoveTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let now = Date()
        let calendar = self.calendar
        let plan = DailyPlanManager(defaults: defaults, nowProvider: { now }, calendar: calendar)
        let stack = CoreDataStack(configuration: .inMemory())
        try await stack.prepare()
        let store = LongTermStore(coreDataStack: stack)
        let planner = CommitmentPlanner(plan: plan, store: store, preferences: CommitmentPreferencesStore(defaults: defaults),
                                        nowProvider: { now }, calendar: calendar)
        return Fixture(defaults: defaults, suite: suite, plan: plan, store: store, planner: planner, now: now)
    }

    func testRemoveKeepsRemindersAndSessionsAndUndoAndAddBackWork() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        f.planner.preferences.update { $0.marked.insert("essay") }
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay",
                            dueDate: f.now.addingTimeInterval(5 * 86_400), durationMinutes: 240)
        let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: f.now.addingTimeInterval(2 * 86_400))!
        let block = DailyPlanBlock(task: task, startDate: start, durationMinutes: 30)
        XCTAssertNil(f.plan.editCalendarBlock(block, replacing: nil, tasks: [task]))
        let commitment = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)

        let undo = f.planner.remove(commitment, tasks: [task])
        XCTAssertTrue(f.planner.commitments(tasks: [task]).isEmpty)
        XCTAssertNotNil(f.plan.scheduledBlock(id: block.id), "Removing keeps sessions by default.")
        XCTAssertNil(undo())
        XCTAssertEqual(f.planner.commitments(tasks: [task]).map(\.id), [commitment.id])

        let undoDelete = f.planner.remove(commitment, deletingPlannedSessions: true, tasks: [task])
        XCTAssertNil(f.plan.scheduledBlock(id: block.id))
        XCTAssertNil(undoDelete())
        XCTAssertNotNil(f.plan.scheduledBlock(id: block.id), "Undo puts deleted sessions back.")

        _ = f.planner.remove(commitment, tasks: [task])
        let undoAddBack = f.planner.addBack(reminderID: "essay")
        XCTAssertEqual(f.planner.commitments(tasks: [task]).count, 1)
        XCTAssertNil(undoAddBack())
        XCTAssertTrue(f.planner.commitments(tasks: [task]).isEmpty)
    }

    func testEditStoresDateEffortAndNameLocallyAndPaceFollows() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        f.planner.preferences.update { $0.marked.insert("essay") }
        let due = f.now.addingTimeInterval(3 * 86_400)
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay", dueDate: due, durationMinutes: 120)
        let original = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        XCTAssertEqual(original.effortMinutes, 120)
        let paceBefore = CommitmentPace.make(for: original, sessions: [], now: f.now)

        let newDay = f.now.addingTimeInterval(10 * 86_400)
        let undo = try f.planner.edit(original, title: "Essay final", day: newDay, effortMinutes: 300, tasks: [task]).get()
        let edited = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        XCTAssertNotNil(edited.planID)
        XCTAssertEqual(edited.title, "Essay final")
        XCTAssertEqual(edited.effortMinutes, 300)
        XCTAssertTrue(calendar.isDate(edited.mustBeDoneBy, inSameDayAs: newDay))
        XCTAssertTrue(edited.datesDiffer(calendar: calendar))
        XCTAssertEqual(task.title, "Essay", "Reminders data is untouched.")
        XCTAssertEqual(task.dueDate, due)
        let paceAfter = CommitmentPace.make(for: edited, sessions: [], now: f.now)
        XCTAssertEqual(paceBefore.remainingMinutes, 120)
        XCTAssertEqual(paceAfter.remainingMinutes, 300)
        XCTAssertEqual(f.store.plans.first?.effortMinutes, 300)

        XCTAssertNil(undo())
        let restored = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        XCTAssertNil(restored.planID)
        XCTAssertEqual(restored.title, "Essay")
        XCTAssertEqual(restored.effortMinutes, 120)
        XCTAssertTrue(f.store.plans.isEmpty)

        // Editing to the task's own estimate keeps following the task.
        _ = try f.planner.edit(original, title: "Essay", day: due, effortMinutes: 120, tasks: [task]).get()
        XCTAssertNil(f.store.plans.first?.effortMinutes)
        XCTAssertEqual(f.planner.commitments(tasks: [task]).first?.mustBeDoneBy, original.mustBeDoneBy)
    }

    func testEditingAPastDueTaskKeepsItAndUndoRestoresAnEarlierPlan() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let task = TaskItem(id: "old", title: "Old", reminderID: "old",
                            dueDate: f.now.addingTimeInterval(-5 * 86_400), durationMinutes: 60)
        XCTAssertTrue(f.planner.commitments(tasks: [task]).isEmpty, "Past due tasks don't appear on their own.")
        let existing = try XCTUnwrap(f.store.saveTargetPlan(for: task, by: f.now.addingTimeInterval(-2 * 86_400),
                                                            effortMinutes: 45))
        let commitment = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        let undo = try f.planner.edit(commitment, title: "Old", day: f.now.addingTimeInterval(4 * 86_400),
                                      effortMinutes: 90, tasks: [task]).get()
        XCTAssertEqual(f.store.plans.first?.effortMinutes, 90)
        XCTAssertNil(undo())
        XCTAssertEqual(f.store.plans.first?.id, existing.id)
        XCTAssertEqual(f.store.plans.first?.effortMinutes, 45)
        XCTAssertEqual(f.store.plans.first?.horizonDate, existing.horizonDate)
    }

    func testEffortOnADueDateTaskStaysLocalWithoutAPlan() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        f.planner.preferences.update { $0.marked.insert("essay") }
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay",
                            dueDate: f.now.addingTimeInterval(3 * 86_400), durationMinutes: 120)
        let commitment = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        let undo = try f.planner.setEffort(commitment, minutes: 200).get()
        XCTAssertTrue(f.store.plans.isEmpty)
        XCTAssertEqual(f.planner.commitments(tasks: [task]).first?.effortMinutes, 200)
        XCTAssertNil(undo())
        XCTAssertEqual(f.planner.commitments(tasks: [task]).first?.effortMinutes, 120)

        // Editing only the name and effort keeps the Reminders date and makes no plan.
        let editUndo = try f.planner.edit(commitment, title: "Essay v2", day: task.dueDate!, effortMinutes: 90,
                                          tasks: [task]).get()
        XCTAssertTrue(f.store.plans.isEmpty)
        let edited = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        XCTAssertEqual(edited.title, "Essay v2")
        XCTAssertEqual(edited.effortMinutes, 90)
        XCTAssertNil(edited.planID)
        XCTAssertNil(editUndo())
        XCTAssertEqual(f.planner.commitments(tasks: [task]).first?.title, "Essay")
    }

    func testDeletingAFocusBlockQueuesItsCalendarDeleteAndUndoRestoresIt() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let start = f.now.addingTimeInterval(86_400)
        let anchor = LongTermAnchor(planID: UUID(), weekCommitmentID: UUID(), reminderID: "essay", title: "Essay",
                                    startDate: start, endDate: start.addingTimeInterval(3600), calendarEventID: "event-1")
        XCTAssertTrue(f.store.saveAnchor(anchor, projectToCalendar: false))
        let undo = try f.planner.deleteAnchor(id: anchor.id).get()
        XCTAssertTrue(f.store.anchors.isEmpty)
        XCTAssertTrue(f.store.hasPendingCalendarIntent(coalescingKey: SyncOperationKey.longTermAnchorCalendar(anchor.id)))
        XCTAssertNil(undo())
        let restored = try XCTUnwrap(f.store.anchors.first)
        XCTAssertEqual(restored.startDate, anchor.startDate)
        XCTAssertEqual(restored.title, anchor.title)
        XCTAssertNotEqual(restored.id, anchor.id, "A fresh identity, so the pending delete can't remove it.")
        XCTAssertNil(restored.calendarEventID)

        var done = anchor; done.id = UUID(); done.state = .valid
        XCTAssertTrue(f.store.saveAnchor(done, projectToCalendar: false))
        guard case .failure = f.planner.deleteAnchor(id: done.id) else { return XCTFail("Finished blocks stay.") }
    }

    func testHoursToolbarWeekMovesThePlanHeader() {
        let model = PlanWindowModel(now: Date(timeIntervalSinceReferenceDate: 818_000_000), calendar: calendar)
        let start = model.weekStart
        model.hoursNavigation.move(1)
        XCTAssertEqual(model.weekStart, calendar.date(byAdding: .day, value: 7, to: start))
        model.moveWeek(-1)
        XCTAssertEqual(model.weekStart, start)
        XCTAssertTrue(calendar.isDate(model.hoursNavigation.selectedDate, inSameDayAs: start))
    }

    func testMarkingPutsATaskOnTheListAndUnmarkTakesItOff() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let due = f.now.addingTimeInterval(4 * 86_400)
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay", dueDate: due, durationMinutes: 120)
        let undated = TaskItem(id: "idea", title: "Idea", reminderID: "idea", durationMinutes: 45)
        XCTAssertTrue(f.planner.commitments(tasks: [task, undated]).isEmpty)

        let draft = f.planner.markDraft(for: task)
        XCTAssertTrue(calendar.isDate(draft.mustBeDoneBy, inSameDayAs: due))
        XCTAssertEqual(draft.effortMinutes, 120)
        let undo = try f.planner.mark(task, title: "Essay", day: due, effortMinutes: 120, tasks: [task]).get()
        let marked = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        XCTAssertNil(marked.planID, "Keeping the Reminders date needs no plan.")
        XCTAssertTrue(f.planner.isMarked(task))
        XCTAssertNil(undo())
        XCTAssertTrue(f.planner.commitments(tasks: [task]).isEmpty)

        // A task with no due date gets its date from the sheet, kept as a target-date plan.
        let undatedDraft = f.planner.markDraft(for: undated)
        XCTAssertNil(undatedDraft.remindersDueDate)
        _ = try f.planner.mark(undated, title: "Idea", day: f.now.addingTimeInterval(6 * 86_400), effortMinutes: 45,
                               tasks: [undated]).get()
        XCTAssertEqual(f.planner.commitments(tasks: [undated]).first?.planID, f.store.plans.first?.id)

        _ = try f.planner.mark(task, title: "Essay", day: due, effortMinutes: 120, tasks: [task]).get()
        let commitment = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        let undoUnmark = f.planner.unmark(commitment, tasks: [task])
        XCTAssertFalse(f.planner.isMarked(task))
        XCTAssertNil(undoUnmark())
        XCTAssertTrue(f.planner.isMarked(task))
    }

    func testApplyingAGrowthMakesTheSessionLongerAndUndoPutsItBack() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        f.planner.preferences.update { $0.marked.insert("essay") }
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay",
                            dueDate: f.now.addingTimeInterval(4 * 86_400), durationMinutes: 240)
        let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: f.now.addingTimeInterval(86_400))!
        let block = DailyPlanBlock(task: task, startDate: start, durationMinutes: 30)
        XCTAssertNil(f.plan.editCalendarBlock(block, replacing: nil, tasks: [task]))
        let commitment = try XCTUnwrap(f.planner.commitments(tasks: [task]).first)
        let session = try XCTUnwrap(f.planner.sessions.first)
        let change = try f.planner.apply(RespreadPlan(extended: [RespreadExtension(session: session, extraMinutes: 45)]),
                                         for: commitment, tasks: [task]).get()
        XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.durationMinutes, 75)
        XCTAssertEqual(f.plan.plannedCalendarBlocks.count, 1, "Still one session that day.")
        XCTAssertNil(f.planner.undo(change))
        XCTAssertEqual(f.plan.scheduledBlock(id: block.id)?.durationMinutes, 30)
    }

    func testMigrationKeepsTasksWithPlanWindowSessions() async throws {
        let f = try await fixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay",
                            dueDate: f.now.addingTimeInterval(4 * 86_400), durationMinutes: 120)
        let other = TaskItem(id: "other", title: "Other", reminderID: "other",
                             dueDate: f.now.addingTimeInterval(4 * 86_400), durationMinutes: 60)
        var block = DailyPlanBlock(task: task, startDate: calendar.date(bySettingHour: 12, minute: 0, second: 0,
                                                                        of: f.now.addingTimeInterval(86_400))!,
                                   durationMinutes: 30)
        block.label = "Catch up: Essay"
        XCTAssertNil(f.plan.editCalendarBlock(block, replacing: nil, tasks: [task]))
        f.planner.migrateToMarkedOnly()
        XCTAssertEqual(f.planner.commitments(tasks: [task, other]).map(\.reminderID), ["essay"])
    }
}
