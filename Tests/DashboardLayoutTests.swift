import XCTest
@testable import TaskReminder

final class DashboardLayoutTests: XCTestCase {
    func testDashboardSectionsRemainMainAchievementsReportsAndSettings() {
        XCTAssertEqual(
            DashboardSection.allCases.map(\.rawValue),
            ["Main", "Achievements", "Reports", "Settings"]
        )
    }

    func testGroupingUsesStableListIDAndKeepsEveryTaskVisible() {
        let tasks = [
            TaskItem(
                id: "school-1",
                title: "Read",
                reminderID: "school-1",
                reminderListIdentifier: "school-id",
                reminderListName: "School"
            ),
            TaskItem(
                id: "school-2",
                title: "Write",
                reminderID: "school-2",
                reminderListIdentifier: "school-id",
                reminderListName: "School"
            ),
            TaskItem(
                id: "work-1",
                title: "Email",
                reminderID: "work-1",
                reminderListIdentifier: "work-id",
                reminderListName: "Work"
            )
        ]
        let groups = DashboardGrouping.taskGroups(from: tasks, listNamesByID: [:])
        XCTAssertEqual(groups.map(\.id), ["school-id", "work-id"])
        XCTAssertEqual(groups.first?.tasks.count, 2)
        XCTAssertEqual(groups.flatMap(\.tasks).count, tasks.count)
    }
}
