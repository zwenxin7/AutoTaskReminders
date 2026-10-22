import XCTest
@testable import TaskReminder

final class AchievementTests: XCTestCase {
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
