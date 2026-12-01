import XCTest
@testable import TaskReminder

final class AchievementTests: XCTestCase {
    func testCurrentFocusUsesLocalDayAndCalendarWeekWithoutLosingLifetimeFocus() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        func date(_ day: Int, hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
        }
        func event(_ timestamp: Date, seconds: TimeInterval?, type: BehaviorEventType = .progress) -> BehaviorEvent {
            BehaviorEvent(
                id: UUID(), type: type, occurredAt: timestamp, itemID: "task", itemKind: .task,
                title: "Task", difficulty: nil, priority: nil, category: nil, estimatedMinutes: 120,
                progressBefore: 0, progressAfter: 1, creditedProgress: 1, activeSeconds: seconds,
                source: .app, dedupeKey: nil
            )
        }

        let monday = date(23)
        let now = date(24, hour: 12)
        let events = [
            event(monday.addingTimeInterval(-1), seconds: 1_800),
            event(monday, seconds: 600),
            event(date(24).addingTimeInterval(-1), seconds: 300),
            event(date(24), seconds: 900),
            event(now, seconds: 1_200),
            event(now.addingTimeInterval(1), seconds: 2_400),
            event(now, seconds: nil),
            event(now, seconds: .infinity),
            event(now, seconds: -100),
            event(now, seconds: nil, type: .taskCompleted)
        ]

        // "Focus this week" starts on Monday even when the Mac's weeks start on Sunday.
        var sundayCalendar = calendar
        sundayCalendar.firstWeekday = 1
        for (day, seconds) in [(24, 3_000.0), (29, 5_400), (30, 0)] {
            XCTAssertEqual(AchievementMetrics.make(events: events, completedLongTermTasks: 0, now: date(day, hour: 12),
                                                   calendar: sundayCalendar).weekFocusSeconds, seconds, "November \(day)")
        }
        let sundayFocus = [event(date(29, hour: 20), seconds: 6_960)]
        XCTAssertEqual(AchievementMetrics.make(events: sundayFocus, completedLongTermTasks: 0, now: date(30, hour: 14),
                                               calendar: sundayCalendar).weekFocusSeconds, 0)

        let metrics = AchievementMetrics.make(events: events, completedLongTermTasks: 4, now: now, calendar: calendar)
        XCTAssertEqual(metrics.todayFocusSeconds, 2_100)
        XCTAssertEqual(metrics.weekFocusSeconds, 3_000)
        XCTAssertEqual(metrics.focusedHours, 2)
        XCTAssertEqual(metrics.completedTasks, 1)
        XCTAssertEqual(metrics.completedLongTermTasks, 4)

        let nextDay = AchievementMetrics.make(events: events, completedLongTermTasks: 4, now: date(25), calendar: calendar)
        XCTAssertEqual(nextDay.todayFocusSeconds, 0)
        XCTAssertEqual(nextDay.weekFocusSeconds, 5_400)
        XCTAssertEqual(nextDay.focusedHours, 2)

        let nextWeek = AchievementMetrics.make(events: events, completedLongTermTasks: 4, now: date(30), calendar: calendar)
        XCTAssertEqual(nextWeek.todayFocusSeconds, 0)
        XCTAssertEqual(nextWeek.weekFocusSeconds, 0)
        XCTAssertEqual(nextWeek.focusedHours, 2)
    }

    func testTaskAndFocusMilestonesRepeatEveryFiftyAfterOneHundred() {
        XCTAssertEqual(
            AchievementRules.milestonesReached(
                by: 151,
                initial: AchievementRules.taskMilestones,
                repeatingEvery: 50
            ),
            [1, 5, 10, 25, 50, 100, 150]
        )
        XCTAssertEqual(
            AchievementRules.nextMilestone(
                after: 150,
                initial: AchievementRules.focusedHourMilestones,
                repeatingEvery: 50
            ),
            200
        )
    }

    func testLongTermMilestonesRepeatEveryFiveAfterTen() {
        XCTAssertEqual(
            AchievementRules.milestonesReached(
                by: 21,
                initial: AchievementRules.longTermMilestones,
                repeatingEvery: 5
            ),
            [1, 5, 10, 15, 20]
        )
        XCTAssertEqual(
            AchievementRules.nextMilestone(
                after: 20,
                initial: AchievementRules.longTermMilestones,
                repeatingEvery: 5
            ),
            25
        )
    }

    func testBaselineClaimsExistingMilestonesWithoutInventingRecords() {
        let baseline = AchievementMetrics(
            completedTasks: 57,
            focusedSeconds: 11 * 3600,
            completedLongTermTasks: 6
        )
        let claimed = AchievementRules.majorMilestoneKeys(for: baseline)
        XCTAssertEqual(
            claimed,
            [
                "tasks:1", "tasks:5", "tasks:10", "tasks:25", "tasks:50",
                "focus:1", "focus:5", "focus:10",
                "long-term:1", "long-term:5"
            ]
        )
        XCTAssertTrue(
            AchievementRules.majorMilestoneKeys(for: baseline).subtracting(claimed).isEmpty,
            "A first-run baseline must not produce historical celebration records."
        )
    }
}

extension AchievementTests {
    func testFeaturedCardsKeepHighestEarnedMilestonePerCategoryInStableOrder() {
        let old = Date(timeIntervalSince1970: 1)
        let recent = Date(timeIntervalSince1970: 2)
        func record(_ metric: AchievementMetric, _ value: Double, _ date: Date) -> AchievementRecord {
            AchievementRecord(metric: metric, title: "Milestone", detail: "", value: value,
                              earnedAt: date, dedupeKey: UUID().uuidString)
        }
        let highestTasks = record(.completedTasks, 100, old)
        let newestFocus = record(.focusedHours, 50, recent)
        let longTerm = record(.completedLongTermTasks, 5, old)
        let records = [
            record(.light, 1, recent), longTerm, record(.completedTasks, 50, recent),
            record(.focusedHours, 50, old), newestFocus, highestTasks
        ]
        XCTAssertEqual(AchievementPresentation.featuredRecords(from: records).map(\.id),
                       [highestTasks.id, newestFocus.id, longTerm.id])
        XCTAssertEqual(records.count, 6, "Selecting featured cards must preserve the history.")
    }

    func testFeaturedCardsDoNotInventMissingOrUnearnedCategories() {
        let focus = AchievementRecord(metric: .focusedHours, title: "1 focused hour", detail: "",
                                      value: 1, earnedAt: Date(), dedupeKey: "focus:1")
        let light = AchievementRecord(metric: .light, title: "Today's plan complete", detail: "",
                                      value: 1, earnedAt: Date(), dedupeKey: "light:1")
        XCTAssertEqual(AchievementPresentation.featuredRecords(from: [light, focus]).map(\.id), [focus.id])
        XCTAssertTrue(AchievementPresentation.featuredRecords(from: [light]).isEmpty)
        XCTAssertTrue(AchievementPresentation.featuredRecords(from: []).isEmpty)
        XCTAssertEqual(AchievementPresentation.label(for: focus), "hour of focus")
        var multiple = focus
        multiple.value = 50
        XCTAssertEqual(AchievementPresentation.label(for: multiple), "hours of focus")
    }
}
