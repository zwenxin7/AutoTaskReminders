import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

final class PlanSheetStyleTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()
    /// Wednesday, December 9, 2026.
    private func at(_ hour: Int, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func testQuickDatesAreFridayNextMondayAndOneOrTwoWeeks() {
        let dates = PlanSheetChoices.quickDates(now: at(9), calendar: calendar)
        XCTAssertEqual(dates.map(\.title), ["Fri", "Next Mon", "+1 wk", "+2 wks"])
        XCTAssertEqual(dates.map { calendar.component(.day, from: $0.day) }, [11, 14, 16, 23])
        // On a Friday, "Fri" is the next one.
        let friday = PlanSheetChoices.quickDates(now: at(9, day: 11), calendar: calendar)
        XCTAssertEqual(calendar.component(.day, from: friday[0].day), 18)
    }

    func testPreviewSpreadsWhatsLeftOverTheDaysIncludingToday() {
        XCTAssertEqual(PlanSheetChoices.preview(day: at(0, day: 11), effortMinutes: 240, now: at(9), calendar: calendar),
                       "2 days left · about 1h 20m/day needed")
        XCTAssertEqual(PlanSheetChoices.preview(day: at(0, day: 9), effortMinutes: 50, now: at(9), calendar: calendar),
                       "Due today · about 50m/day needed")
        XCTAssertEqual(PlanSheetChoices.preview(day: at(0, day: 12), effortMinutes: 60, doneMinutes: 90, now: at(9),
                                                calendar: calendar), "3 days left · nothing left to do")
        XCTAssertEqual(PlanSheetChoices.preview(day: at(0, day: 7), effortMinutes: 60, doneMinutes: 15, now: at(9),
                                                calendar: calendar), "2 days overdue · 45m left")
        XCTAssertEqual(PlanSheetChoices.efforts, [30, 60, 120, 240])
    }

    /// Renders each sheet and card opened from the Plan window. With PLAN_SCREENSHOT_DIR set, saves PNGs.
    @MainActor
    func testPlanSheetsRenderInThePlanLook() throws {
        let tasks = [
            TaskItem(id: "essay", title: "Essay draft", reminderID: "essay", dueDate: at(0, day: 11), durationMinutes: 240),
            TaskItem(id: "deck", title: "Pitch deck", reminderID: "deck", dueDate: at(0, day: 14), durationMinutes: 120),
            TaskItem(id: "tax", title: "Tax forms", reminderID: "tax", durationMinutes: 60),
            TaskItem(id: "letters", title: "Thank-you letters", reminderID: "letters", dueDate: at(0, day: 10), durationMinutes: 30)
        ]
        let commitment = Commitment(id: "task:essay", source: .dueDate, title: "Essay draft", taskID: "essay",
                                    reminderID: "essay", mustBeDoneBy: at(18, day: 14), remindersDueDate: at(23, day: 11),
                                    effortMinutes: 240, sessionTaskIDs: ["essay"])
        let next = NextUp(taskID: "essay", title: "Essay draft", session: nil, detail: "Planned 2:00 PM · 1h")
        let views: [(String, AnyView, CGSize)] = [
            ("new", AnyView(NewCommitmentSheet(tasks: tasks, now: at(9), removed: [("old", "Old task")]) { _ in nil }),
             CGSize(width: 460, height: 640)),
            ("edit", AnyView(EditCommitmentSheet(commitment: commitment, doneMinutes: 60, now: at(9)) { _, _, _ in nil }),
             CGSize(width: 460, height: 520)),
            ("mark", AnyView(EditCommitmentSheet(commitment: commitment, heading: "Mark must be done by", now: at(9)) { _, _, _ in nil }),
             CGSize(width: 460, height: 520)),
            ("nudge", AnyView(MomentumNudgeView(message: "Your break is over.", next: next, canSnooze: true,
                                                onStart: {}, onSnooze: {}, onDismiss: {})),
             CGSize(width: 340, height: 190))
        ]
        let directory = ProcessInfo.processInfo.environment["PLAN_SCREENSHOT_DIR"].map(URL.init(fileURLWithPath:))
        for (name, view, size) in views {
            let hosting = NSHostingView(rootView: view.environment(\.timeZone, calendar.timeZone)
                .frame(width: size.width, height: size.height, alignment: .top).background(Color(hex: PlanPalette.page)))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            XCTAssertGreaterThan(bitmap.pixelsWide, 0)
            if let directory {
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: directory.appendingPathComponent("plan-sheet-\(name).png"))
            }
        }
    }
}
