import XCTest
@testable import TaskReminder

final class DashboardLayoutTests: XCTestCase {
    func testWholeCardKeepsGrabPointUnderPointerEvenWhenRestingSlotChanges() {
        var drag = DashboardListDrag(id: "a", grabOffset: CGSize(width: 28, height: 24),
                                     location: CGPoint(x: 48, y: 44))
        XCTAssertEqual(drag.origin, CGPoint(x: 20, y: 20))
        drag.location = CGPoint(x: 300, y: 430)
        XCTAssertEqual(drag.origin, CGPoint(x: 272, y: 406))
        let before = DashboardListGeometry(columns: [["a"], ["b"]], width: 416,
                                           heights: ["a": 100, "b": 600])
        let after = DashboardListGeometry(columns: [[], ["b", "a"]], width: 416,
                                          heights: ["a": 100, "b": 600])
        XCTAssertNotEqual(before.frames["a"], after.frames["a"])
        XCTAssertEqual(drag.origin.x + drag.grabOffset.width, drag.location.x)
        XCTAssertEqual(drag.origin.y + drag.grabOffset.height, drag.location.y)
    }

    func testDragGeometryKeepsTwoColumnsIndependentWithUnequalHeights() {
        let geometry = DashboardListGeometry(columns: [["a", "c"], ["b"]], width: 416,
                                             heights: ["a": 100, "c": 300, "b": 80], spacing: 16)
        XCTAssertEqual(geometry.frames["a"], CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertEqual(geometry.frames["c"], CGRect(x: 0, y: 116, width: 200, height: 300))
        XCTAssertEqual(geometry.frames["b"], CGRect(x: 216, y: 0, width: 200, height: 80))
    }

    func testLiveDragMovesBeforeReleaseAndDoesNotOscillateAtStationaryPointer() {
        let heights: [String: CGFloat] = ["a": 100, "b": 600, "c": 180]
        var preview = DashboardListLayout(columns: [["a", "b", "c"], []])
        let original = preview
        let point = CGPoint(x: 40, y: 430)
        var geometry = DashboardListGeometry(columns: preview.columns, width: 416, heights: heights)
        let destination = geometry.destination(for: "a", at: point, in: preview)
        XCTAssertEqual(destination, .init(column: 0, anchor: "b", after: true))
        if let destination {
            preview.move("a", to: destination.column, relativeTo: destination.anchor, after: destination.after)
        }
        XCTAssertEqual(preview.columns, [["b", "a", "c"], []])
        XCTAssertEqual(original.columns, [["a", "b", "c"], []], "Preview must not mutate the saved layout")
        geometry = DashboardListGeometry(columns: preview.columns, width: 416, heights: heights)
        XCTAssertNil(geometry.destination(for: "a", at: point, in: preview))
        let upward = geometry.destination(for: "a", at: CGPoint(x: 40, y: 280), in: preview)
        XCTAssertEqual(upward, .init(column: 0, anchor: "b"))
    }

    func testDraggingLargeListPastSmallListDoesNotSwapBack() {
        let heights: [String: CGFloat] = ["a": 600, "b": 100]
        var preview = DashboardListLayout(columns: [["a", "b"], []])
        let point = CGPoint(x: 40, y: 680)
        let geometry = DashboardListGeometry(columns: preview.columns, width: 416, heights: heights)
        let destination = geometry.destination(for: "a", at: point, in: preview)
        XCTAssertEqual(destination, .init(column: 0, anchor: "b", after: true))
        if let destination {
            preview.move("a", to: destination.column, relativeTo: destination.anchor, after: destination.after)
        }
        let moved = DashboardListGeometry(columns: preview.columns, width: 416, heights: heights)
        XCTAssertNil(moved.destination(for: "a", at: point, in: preview))
    }

    func testLiveDragCanCrossColumnsAndLeaveAnEmptyColumn() {
        let layout = DashboardListLayout(columns: [["a"], ["b", "c"]])
        let geometry = DashboardListGeometry(columns: layout.columns, width: 416,
                                             heights: ["a": 100, "b": 200, "c": 100])
        XCTAssertEqual(geometry.destination(for: "a", at: CGPoint(x: 300, y: 40), in: layout),
                       .init(column: 1, anchor: "b"))
        XCTAssertEqual(geometry.destination(for: "a", at: CGPoint(x: 300, y: 180), in: layout),
                       .init(column: 1, anchor: "b", after: true))
        XCTAssertEqual(geometry.destination(for: "a", at: CGPoint(x: 300, y: 350), in: layout),
                       .init(column: 1, anchor: nil))
        let empty = DashboardListLayout(columns: [["a", "b", "c"], []])
        XCTAssertEqual(geometry.destination(for: "a", at: CGPoint(x: 300, y: 40), in: empty),
                       .init(column: 1, anchor: nil))
    }

    func testGutterAndMidpointDeadBandsPreventJitter() {
        let layout = DashboardListLayout(columns: [["a", "b"], ["c"]])
        let geometry = DashboardListGeometry(columns: layout.columns, width: 416,
                                             heights: ["a": 100, "b": 100, "c": 100])
        XCTAssertNil(geometry.destination(for: "a", at: CGPoint(x: 210, y: 40), in: layout))
        XCTAssertNil(geometry.destination(for: "a", at: CGPoint(x: 40, y: 166), in: layout))
        XCTAssertNil(geometry.destination(for: "missing", at: CGPoint(x: 40, y: 166), in: layout))
    }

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
