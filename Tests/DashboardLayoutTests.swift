import XCTest
@testable import TaskReminder

final class DashboardLayoutTests: XCTestCase {
    func testNewListsAlternateBetweenColumnsWithoutDuplicates() {
        let layout = DashboardListLayout().reconciled(with: ["a", "b", "c", "d", "a"])
        XCTAssertEqual(layout.columns, [["a", "c"], ["b", "d"]])
    }

    func testMoveAcrossColumnsAndWithinColumnPreservesEveryList() {
        var layout = DashboardListLayout(columns: [["a", "c"], ["b", "d"]])
        layout.move("c", to: 1, relativeTo: "d", after: false)
        XCTAssertEqual(layout.columns, [["a"], ["b", "c", "d"]])
        layout.move("d", to: 1, relativeTo: "b", after: false)
        XCTAssertEqual(layout.columns, [["a"], ["d", "b", "c"]])
        layout.move("a", to: 1, relativeTo: nil, after: false)
        XCTAssertEqual(layout.columns, [[], ["d", "b", "c", "a"]])
        XCTAssertEqual(Set(layout.columns.flatMap { $0 }), Set(["a", "b", "c", "d"]))
    }

    func testInvalidAndSelfDropsDoNotLoseLists() {
        var layout = DashboardListLayout(columns: [["a"], ["b"]])
        let original = layout
        layout.move("a", to: 0, relativeTo: "a", after: true)
        layout.move("a", to: 2, relativeTo: nil, after: false)
        layout.move("outside", to: 1, relativeTo: "b", after: false)
        layout.move("a", to: 1, relativeTo: "missing", after: false)
        XCTAssertEqual(layout, original)
    }

    func testSavedLayoutRetainsPositionsWhenListsTemporarilyDisappear() throws {
        let original = DashboardListLayout(columns: [["c", "a"], ["b", "d"]])
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(DashboardListLayout.self, from: data)
        XCTAssertEqual(restored.reconciled(with: ["a", "d"]), original)
        XCTAssertEqual(restored.reconciled(with: ["a", "b", "c", "d"]), original)
        XCTAssertEqual(restored.reconciled(with: ["a", "b", "c", "d", "e"]).columns,
                       [["c", "a", "e"], ["b", "d"]])
    }

    func testMalformedSavedColumnsAreNormalized() {
        let saved = DashboardListLayout(columns: [["a", "a", ""], ["a", "b"], ["c"]])
        XCTAssertEqual(saved.reconciled(with: ["a", "b", "c"]).columns, [["a", "c"], ["b"]])
    }

    func testDashboardSectionsExcludeReportsAndUseCompletionTitle() {
        XCTAssertEqual(
            DashboardSection.allCases.map(\.rawValue),
            ["Main", "Completion and Achievements", "Settings"]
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
