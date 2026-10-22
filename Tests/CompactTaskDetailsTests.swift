import XCTest
import SwiftUI
@testable import TaskReminder

@MainActor
final class CompactTaskDetailsTests: XCTestCase {
    private func sample(timed: Bool = false, notes: Bool = false) -> TaskItem {
        var task = TaskItem(id: "compact-layout", title: "ECON assignment", dueDate: Date(timeIntervalSince1970: 1_792_608_000),
            dueDateHasTime: timed, priorityAssessment: PriorityAssessment(importance: 0.85, urgency: 0.7), durationMinutes: 45, progress: 0.25)
        if notes {
            task.timeSegments = [ProgressSegment(timestamp: Date(), progress: 0.25,
                note: "Reviewed the first two chapters; practice questions next.")]
        }
        return task
    }

    private func render<V: View>(_ view: V, width: CGFloat, name: String) throws -> CGSize {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
            .preferredColorScheme(.dark))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        if let directory = ProcessInfo.processInfo.environment["TASKREMINDER_UI_OUTPUT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }
        window.close()
        return size
    }

    func testRoutineExpansionStaysCompactInBothPlacements() throws {
        let dashboard = try render(DashboardTaskRow(task: sample(), initiallyExpanded: true), width: 620, name: "native-dashboard")
        let deadlines = try render(DashboardTaskRow(task: sample(), initiallyExpanded: true, presentation: .deadlines), width: 270, name: "native-deadlines")
        XCTAssertLessThanOrEqual(dashboard.height, 180)
        XCTAssertLessThanOrEqual(deadlines.height, 140)
        let narrow = try render(DashboardTaskRow(task: sample(timed: true, notes: true), initiallyExpanded: true, presentation: .deadlines), width: 236, name: "native-deadlines-narrow")
        XCTAssertLessThanOrEqual(narrow.height, 230, "Timed tasks and existing notes must still fit a concise card")
    }

    func testCompactMapHasSmallFootprintWithoutChangingClassificationPresentation() throws {
        let point = sample().priorityAssessment
        let compact = try render(PriorityMapView(assessment: .constant(point), presentation: .compact), width: 193, name: "native-map")
        XCTAssertLessThanOrEqual(compact.height, 100)
        let full = try render(PriorityMapView(assessment: .constant(point)), width: 450, name: "native-classification")
        XCTAssertGreaterThan(full.height, 300)
    }

    func testTwoEditorsMergeUntouchedFieldsAndRetryOnlyTheOutstandingDraft() {
        let original = sample()
        var home = DashboardTaskEdit(task: original, initiallyExpanded: true)
        var deadlines = DashboardTaskEdit(task: original, initiallyExpanded: true)
        home.task.durationMinutes = 75
        deadlines.task.progress = 0.6
        var canonical = original
        XCTAssertTrue(deadlines.saveChanges { canonical = $0; return true })
        home.receive(canonical)
        XCTAssertEqual(home.task.durationMinutes, 75)
        XCTAssertEqual(home.task.progress, 0.6)
        XCTAssertFalse(home.saveChanges { _ in false })
        XCTAssertTrue(home.isExpanded)
        XCTAssertNotNil(home.saveError)
        XCTAssertEqual(home.task.durationMinutes, 75)
        canonical.timeSegments.append(ProgressSegment(timestamp: Date(), progress: 0.6, note: "Synced meanwhile"))
        home.receive(canonical)
        XCTAssertTrue(home.saveChanges { canonical = $0; return true })
        deadlines.receive(canonical)
        XCTAssertEqual(deadlines.task.durationMinutes, 75)
        XCTAssertEqual(deadlines.task.progress, 0.6)
        XCTAssertEqual(deadlines.task.progressNotes.last?.note, "Synced meanwhile")
        XCTAssertFalse(deadlines.hasChanges)
        XCTAssertNil(home.saveError)
        var writes = 0
        XCTAssertTrue(home.saveChanges { _ in writes += 1; return true })
        XCTAssertEqual(writes, 0)
    }
}
