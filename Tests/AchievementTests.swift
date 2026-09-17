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
