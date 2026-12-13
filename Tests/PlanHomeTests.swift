import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

final class PlanSuggestionRuleTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    /// Sunday, December 13, 2026, 10 AM.
    private func at(_ hour: Int, day: Int = 13) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
    private var now: Date { at(10) }
    private func task(_ id: String, due day: Int?, created: Date? = nil, minutes: Int = 30) -> TaskItem {
        TaskItem(id: id, title: id.capitalized, reminderID: id, dueDate: day.map { at(0, day: $0) },
                 durationMinutes: minutes, createdAt: created ?? at(9, day: 1))
    }
    private func suggest(_ tasks: [TaskItem], commitments: [Commitment] = [], sessions: [PlanSession] = [],
                         dismissed: [String: Int] = [:], settings: SuggestionSettings = SuggestionSettings()) -> [String] {
        PlanSuggestionRules.suggestions(tasks: tasks, commitments: commitments, sessions: sessions, dismissed: dismissed,
                                        settings: settings, now: now, calendar: calendar).map(\.task.id)
    }

    func testDueWithinTheWindowAndPastDueSoonestFirst() {
        let tasks = [task("far", due: 20), task("tomorrow", due: 14), task("edge", due: 16), task("late", due: 10),
                     task("undated", due: nil), task("beyond", due: 17)]
        XCTAssertEqual(suggest(tasks), ["late", "tomorrow", "edge"])
        let reasons = PlanSuggestionRules.suggestions(tasks: tasks, commitments: [], sessions: [], dismissed: [:],
                                                      settings: SuggestionSettings(), now: now, calendar: calendar)
        XCTAssertEqual(reasons.map(\.reasonText), ["past due", "due tomorrow", "due in 3 days"])
        XCTAssertEqual(reasons[1].detailText, "Suggested · due tomorrow · ~30m")
    }

    func testNewInRemindersCountsOnlyWhileTheSettingIsOn() {
        let fresh = task("fresh", due: nil, created: at(8))
        let freshLater = task("later", due: 25, created: at(7))
        XCTAssertEqual(suggest([fresh, freshLater]), ["later", "fresh"], "Dated first, then undated.")
        var settings = SuggestionSettings(); settings.includesNew = false
        XCTAssertEqual(suggest([fresh, freshLater], settings: settings), [])
        let old = task("old", due: nil, created: at(9, day: 10))
        XCTAssertEqual(suggest([old]), [], "Older than two days isn't new.")
    }

    func testMarkedPlannedDoneAndStepsAreExcluded() {
        var done = task("done", due: 14); done.isCompleted = true
        let marked = task("marked", due: 14)
        let planned = task("planned", due: 14)
        let step = task("step", due: 14)
        var parent = task("parent", due: 30); parent.steps = [step]
        let commitment = Commitment(id: "task:marked", source: .dueDate, title: "Marked", taskID: "marked", reminderID: "marked",
                                    mustBeDoneBy: at(23, day: 14), effortMinutes: 30, sessionTaskIDs: ["marked"])
        var block = DailyPlanBlock(task: planned, startDate: at(15), durationMinutes: 30); block.state = .pending
        let sessions = PlanSessionReader.sessions(blocks: [block], anchors: [], now: now)
        XCTAssertEqual(suggest([done, marked, planned, parent, step], commitments: [commitment], sessions: sessions), [])
        // A session that already passed doesn't count as planned.
        var past = DailyPlanBlock(task: planned, startDate: at(7), durationMinutes: 30); past.state = .completed
        XCTAssertEqual(suggest([planned], sessions: PlanSessionReader.sessions(blocks: [past], anchors: [], now: now)), ["planned"])
    }

    func testNotNowHidesUntilFewerDaysAreLeft() {
        let soon = task("soon", due: 16) // 3 days left
        XCTAssertEqual(suggest([soon], dismissed: ["soon": 3]), [])
        // Two days later only one day is left: it comes back.
        let later = PlanSuggestionRules.suggestions(tasks: [soon], commitments: [], sessions: [], dismissed: ["soon": 3],
                                                    settings: SuggestionSettings(), now: at(10, day: 15), calendar: calendar)
        XCTAssertEqual(later.map(\.task.id), ["soon"])
        let undated = task("undated", due: nil, created: at(8))
        let suggestion = PlanSuggestionRules.suggestions(tasks: [undated], commitments: [], sessions: [], dismissed: [:],
                                                         settings: SuggestionSettings(), now: now, calendar: calendar)[0]
        XCTAssertEqual(PlanSuggestionRules.dismissalValue(for: suggestion), .max)
        XCTAssertEqual(suggest([undated], dismissed: ["undated": .max]), [], "No date: never again.")
    }

    func testAtMostTheChosenNumberAndWiderWindows() {
        let tasks = (14...20).map { (day: Int) in task("t\(day)", due: day) }
        XCTAssertEqual(suggest(tasks).count, 3)
        var settings = SuggestionSettings(); settings.maximum = 5; settings.days = 7
        XCTAssertEqual(suggest(tasks, settings: settings), ["t14", "t15", "t16", "t17", "t18"])
        settings.days = 1
        XCTAssertEqual(suggest(tasks, settings: settings), ["t14"])
    }

    func testSettingsAndDismissalsSaveAndOlderSavesLoad() throws {
        let suite = "PlanSuggestionRuleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SuggestionSettings.load(defaults), SuggestionSettings())
        var settings = SuggestionSettings(); settings.days = 5; settings.includesNew = false; settings.maximum = 2
        settings.save(defaults)
        XCTAssertEqual(SuggestionSettings.load(defaults), settings)
        let old = #"{"removed":{},"kept":["a"],"titles":{},"efforts":{},"version":2}"#
        let decoded = try JSONDecoder().decode(CommitmentPreferences.self, from: Data(old.utf8))
        XCTAssertTrue(decoded.dismissedSuggestions.isEmpty)
        XCTAssertEqual(decoded.marked, ["a"])
    }
}

@MainActor
final class PlannerMigrationTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 13) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private var hours: [DateInterval] { (12...16).map { DateInterval(start: at(8, day: $0), end: at(22, day: $0)) } }
    private func selections(_ choices: [String: [String]]) -> FocusSelections {
        var value = FocusSelections(); value.choices = choices; return value
    }

    func testTodaysAndLaterDayPicksBecomeSessionsInTheFirstFreeTime() {
        let tasks = [TaskItem(id: "essay", title: "Essay", reminderID: "essay", durationMinutes: 50),
                     TaskItem(id: "deck", title: "Deck", reminderID: "deck", durationMinutes: 200),
                     { var t = TaskItem(id: "done", title: "Done", reminderID: "done"); t.isCompleted = true; return t }()]
        let picks = selections(["day:2026-12-12": ["essay"], "day:2026-12-13": ["essay", "deck", "done", "gone"],
                                "day:2026-12-14": ["essay"], "week:2026-12-07": ["deck"]])
        let busy = [LaterBusyTime(interval: DateInterval(start: at(11), end: at(13)), title: "Class")]
        let sessions = FocusSelectionMigration.sessions(from: picks, tasks: tasks, existing: [], busy: busy, hours: hours,
                                                        now: at(10), calendar: calendar)
        XCTAssertEqual(sessions.map(\.taskID), ["essay", "deck", "essay"], "Past days, done, missing and week picks are left.")
        XCTAssertEqual(sessions[0].start, at(13, 15), "After the class and its buffer, 30 minutes from now at least.")
        XCTAssertEqual(sessions[0].minutes, 60)
        XCTAssertEqual(sessions[1].minutes, 60, "Capped at an hour.")
        XCTAssertGreaterThanOrEqual(sessions[1].start, sessions[0].start.addingTimeInterval(3600))
        XCTAssertTrue(calendar.isDate(sessions[2].start, inSameDayAs: at(0, day: 14)))
    }

    func testATaskWithASessionThatDayIsLeftAlone() {
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay", durationMinutes: 30)
        var existing = DailyPlanBlock(task: task, startDate: at(16), durationMinutes: 30); existing.state = .pending
        let sessions = FocusSelectionMigration.sessions(from: selections(["day:2026-12-13": ["essay"]]), tasks: [task],
                                                        existing: [existing], busy: [], hours: hours, now: at(10), calendar: calendar)
        XCTAssertTrue(sessions.isEmpty)
    }

    func testRunnerBacksUpFirstRunsOnceAndAddsSessions() throws {
        let suite = "PlannerMigrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let calendar = self.calendar
        let plan = DailyPlanManager(defaults: defaults, nowProvider: { now }, calendar: calendar)
        var backups = 0
        let runner = PlannerMigrationRunner(defaults: defaults, plan: plan, nowProvider: { now }, calendar: calendar,
                                            backup: { backups += 1 })
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay", durationMinutes: 30)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let key = FocusPeriod(.day, containing: tomorrow, calendar: calendar).id
        let dayHours = [DateInterval(start: tomorrow.addingTimeInterval(9 * 3600), end: tomorrow.addingTimeInterval(17 * 3600))]
        let added = runner.run(selections: selections([key: ["essay"]]), tasks: [task], busy: [], hours: dayHours)
        XCTAssertEqual(backups, 1)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(plan.plannedCalendarBlocks.map(\.taskID), ["essay"])
        XCTAssertTrue(runner.hasRun)
        XCTAssertTrue(runner.run(selections: selections([key: ["essay"]]), tasks: [task], busy: [], hours: dayHours).isEmpty)
        XCTAssertEqual(backups, 1, "Runs once.")
    }

    func testNothingChangesWhenTheBackupFails() throws {
        let suite = "PlannerMigrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let plan = DailyPlanManager(defaults: defaults, calendar: calendar)
        struct Failure: Error {}
        let runner = PlannerMigrationRunner(defaults: defaults, plan: plan, calendar: calendar, backup: { throw Failure() })
        let task = TaskItem(id: "essay", title: "Essay", reminderID: "essay")
        let key = FocusPeriod(.day, containing: Date(), calendar: calendar).id
        XCTAssertTrue(runner.run(selections: selections([key: ["essay"]]), tasks: [task], busy: [], hours: []).isEmpty)
        XCTAssertFalse(runner.hasRun, "It tries again next time.")
        XCTAssertTrue(plan.plannedCalendarBlocks.isEmpty)
    }
}

@MainActor
final class PlanHomeRoutingTests: XCTestCase {
    func testSidebarPagesAndOpeningOnPlan() throws {
        let suite = "PlanHomeRoutingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = PlanWindowModel(defaults: defaults)
        XCTAssertEqual(model.page, .plan, "Plan is the home page.")
        model.page = .settings
        model.focus(commitmentID: "task:essay")
        XCTAssertEqual(model.mode, .spread)
        XCTAssertEqual(PlanHomePage.allCases.map(\.rawValue), ["Plan", "Data", "Settings"])
        XCTAssertEqual(PlanSuggestionStyle.caption(SuggestionSettings()),
                       "Unmarked tasks due within 3 days or new in Reminders, 3 at most.")
        var settings = SuggestionSettings(); settings.days = 1; settings.includesNew = false; settings.maximum = 2
        XCTAssertEqual(PlanSuggestionStyle.caption(settings), "Unmarked tasks due within 1 day, 2 at most.")
    }

    func testOldFlowsAreRetiredByDefault() {
        XCTAssertTrue(PlannerRetirement.oldFlowsRetired)
    }

    /// Renders each home page with sample data. With PLAN_SCREENSHOT_DIR set, also saves PNGs.
    func testHomePagesRender() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func at(_ hour: Int, _ minute: Int = 0, day: Int = 9) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let now = at(9)
        let weekStart = at(0, day: 7)
        let commitments = [
            Commitment(id: "task:essay", source: .dueDate, title: "Essay draft", taskID: "essay", reminderID: "essay",
                       mustBeDoneBy: at(18, day: 11), effortMinutes: 360, sessionTaskIDs: ["essay"]),
            Commitment(id: "task:deck", source: .dueDate, title: "Pitch deck", taskID: "deck", reminderID: "deck",
                       mustBeDoneBy: at(12, day: 14), effortMinutes: 180, sessionTaskIDs: ["deck"])]
        func block(_ id: String, _ start: Date, _ minutes: Int, _ state: DailyPlanBlock.State = .pending) -> DailyPlanBlock {
            var value = DailyPlanBlock(task: TaskItem(id: id, title: id == "essay" ? "Essay draft" : "Pitch deck", reminderID: id),
                                       startDate: start, durationMinutes: minutes)
            value.state = state
            return value
        }
        let sessions = PlanSessionReader.sessions(blocks: [
            block("essay", at(9, day: 7), 60, .completed), block("essay", at(10, day: 8), 90, .completed),
            block("deck", at(14, day: 8), 60, .needsReplan), block("essay", at(14), 60), block("deck", at(16), 45),
            block("essay", at(10, day: 10), 60), block("deck", at(13, day: 12), 60)], anchors: [], now: now)
        let rows = PlanRail.rows(commitments: commitments, sessions: sessions, now: now, calendar: calendar)
        var snapshot = PlanSnapshot(now: now, weekStart: weekStart, commitments: commitments, sessions: sessions,
                                    nextRows: rows.next, laterRows: rows.later,
                                    columns: PlanWeek.columns(weekStart: weekStart, commitments: commitments, sessions: sessions,
                                                              busy: [], capacityMinutes: 120, now: now, calendar: calendar),
                                    doneByDay: PlanWeek.doneMinutesByDay(weekStart: weekStart, runs: [], sessions: sessions,
                                                                         now: now, calendar: calendar),
                                    capacityMinutes: 120)
        snapshot.runway = RunwayPresentation.make(start: weekStart, commitments: commitments, sessions: sessions,
                                                  capacityMinutes: 120, now: now, calendar: calendar)
        let tasks = [
            TaskItem(id: "bill", title: "Pay the electricity bill", reminderID: "bill", dueDate: at(0, day: 10),
                     durationMinutes: 15, createdAt: at(9, day: 1)),
            TaskItem(id: "kim", title: "Email Prof. Kim about office hours", reminderID: "kim", dueDate: at(0, day: 11),
                     durationMinutes: 15, createdAt: at(9, day: 1)),
            TaskItem(id: "apply", title: "Apply to big company freshman programs", reminderID: "apply",
                     dueDate: at(0, day: 20), durationMinutes: 120, createdAt: at(8))]
        snapshot.suggestions = PlanSuggestionRules.suggestions(tasks: tasks, commitments: commitments, sessions: sessions,
                                                               dismissed: [:], settings: SuggestionSettings(), now: now,
                                                               calendar: calendar)
        XCTAssertEqual(snapshot.suggestions.map(\.task.id), ["bill", "kim", "apply"])
        let suite = "PlanHomeRender.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = ProcessInfo.processInfo.environment["PLAN_SCREENSHOT_DIR"].map(URL.init(fileURLWithPath:))
        // More marked items: four on the list plus three suggestions, as in daily use.
        let extra = [
            Commitment(id: "task:taxes", source: .dueDate, title: "Tax forms", taskID: "taxes", reminderID: "taxes",
                       mustBeDoneBy: at(17, day: 16), effortMinutes: 120, sessionTaskIDs: ["taxes"]),
            Commitment(id: "task:site", source: .dueDate, title: "Portfolio site, first version", taskID: "site",
                       reminderID: "site", mustBeDoneBy: at(17, day: 19), effortMinutes: 240, sessionTaskIDs: ["site"])]
        let all = commitments + extra
        let allRows = PlanRail.rows(commitments: all, sessions: sessions, now: now, calendar: calendar)
        snapshot.commitments = all
        snapshot.nextRows = allRows.next
        snapshot.laterRows = allRows.later
        snapshot.runway = RunwayPresentation.make(start: weekStart, commitments: all, sessions: sessions,
                                                  capacityMinutes: 120, now: now, calendar: calendar)
        snapshot.nextUp = NextUp(taskID: "essay", title: "Essay draft", session: nil, detail: "Planned 2:00 PM · 1h")
        let sizes: [(name: String, size: CGSize, compact: Bool)] = [
            ("dense-1440", CGSize(width: 1440, height: 900), false), ("full-1280", CGSize(width: 1280, height: 800), false),
            ("compact-1280", CGSize(width: 1280, height: 800), true)]
        for (name, size, compact) in sizes {
            let model = PlanWindowModel(now: now, calendar: calendar, defaults: defaults)
            model.compactList = compact
            let view = PlanHomeView(model: model, suggestionCount: snapshot.suggestions.count,
                                    plan: AnyView(PlanContentView(snapshot: snapshot, model: model, actions: PlanActions())),
                                    data: AnyView(PlanDataPage()), settings: AnyView(EmptyView()))
                .environment(\.timeZone, calendar.timeZone)
                .frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            if let directory {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent("home-plan-\(name).png"))
            }
        }
        for page in PlanHomePage.allCases {
            let model = PlanWindowModel(now: now, calendar: calendar, defaults: defaults)
            model.page = page
            let view = PlanHomeView(model: model, suggestionCount: snapshot.suggestions.count,
                                    plan: AnyView(PlanContentView(snapshot: snapshot, model: model, actions: PlanActions())),
                                    data: AnyView(PlanDataPage()),
                                    settings: AnyView(PlanSettingsPage(suggestions: SuggestionSettingsStore(defaults: defaults))))
                .environment(\.timeZone, calendar.timeZone)
                .frame(width: 1490, height: 900)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 1490, height: 900)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            if let directory {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                let file = page == .data ? "home-data-dense.png" : "home-\(page.rawValue.lowercased()).png"
                try data.write(to: directory.appendingPathComponent(file))
            }
        }
    }
}

final class CompactCommitmentChipTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    private func at(_ hour: Int, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
    private func chip(by date: Date, effort: Int, done: Int = 0, planned: Int = 0) -> CompactCommitmentChip {
        let commitment = Commitment(id: "task:essay", source: .dueDate, title: "Essay draft", taskID: "essay", reminderID: "essay",
                                    mustBeDoneBy: date, effortMinutes: effort, sessionTaskIDs: ["essay"])
        var blocks: [DailyPlanBlock] = []
        if done > 0 {
            var block = DailyPlanBlock(task: TaskItem(id: "essay", reminderID: "essay"), startDate: at(6), durationMinutes: done)
            block.state = .completed; blocks.append(block)
        }
        if planned > 0 {
            blocks.append(DailyPlanBlock(task: TaskItem(id: "essay", reminderID: "essay"), startDate: at(14), durationMinutes: planned))
        }
        let sessions = PlanSessionReader.sessions(blocks: blocks, anchors: [], now: at(9))
        return .make(PlanRail.row(for: commitment, sessions: sessions, now: at(9), calendar: calendar), calendar: calendar)
    }

    func testStatusDaysAndProgress() {
        let short = chip(by: at(18, day: 14), effort: 240, done: 60, planned: 90)
        XCTAssertEqual(short.status, .short(90))
        XCTAssertEqual(short.statusText, "−1h30 ↻")
        XCTAssertEqual(short.daysText, "5d")
        XCTAssertFalse(short.isLate)
        XCTAssertEqual(short.progress, 0.25, accuracy: 0.001)
        XCTAssertTrue(short.help.contains("Essay draft · must be done by Mon, Dec 14"))

        let onPace = chip(by: at(23), effort: 60, planned: 60)
        XCTAssertEqual(onPace.status, .onPace)
        XCTAssertEqual(onPace.statusText, "✓ pace")
        XCTAssertEqual(onPace.daysText, "today")

        let late = chip(by: at(12, day: 6), effort: 60)
        XCTAssertEqual(late.status, .pastDue)
        XCTAssertEqual(late.statusText, "Past due")
        XCTAssertEqual(late.daysText, "3d over")
        XCTAssertTrue(late.isLate)

        XCTAssertEqual(PlanText.compactDuration(60), "1h")
        XCTAssertEqual(PlanText.compactDuration(45), "45m")
        XCTAssertEqual(PlanText.compactDuration(125), "2h05")
    }

    @MainActor
    func testTheCompactChoiceIsRemembered() throws {
        let suite = "CompactCommitmentChipTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(PlanWindowModel(defaults: defaults).compactList, "Full to start.")
        PlanWindowModel(defaults: defaults).compactList = true
        XCTAssertTrue(PlanWindowModel(defaults: defaults).compactList)
    }
}
