import XCTest
@testable import TaskReminder

final class ClassificationDueDateTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(month: Int = 10, day: Int = 20, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    func testUrgencyBandsIncludeTheirLowerBoundaryAndUseDateOnly() {
        let cases: [(Double, Int)] = [
            (0, 7), (1.0 / 3 - 0.0001, 7), (1.0 / 3, 3),
            (0.5999, 3), (0.6, 1), (0.8499, 1), (0.85, 0), (1, 0)
        ]
        for (urgency, days) in cases {
            let expected = calendar.date(byAdding: .day, value: days, to: date())!
            XCTAssertEqual(DueDateEditorRules.defaultDueDate(
                referenceDate: date(hour: 23), calendar: calendar, urgency: urgency
            ), expected, "Urgency: \(urgency)")
        }
    }

    func testSuggestionFollowsCommittedUrgencyInBothDirectionsAndIgnoresImportance() {
        var draft = ClassificationDueDate()
        draft.updateSuggestion(for: nil, referenceDate: date(), calendar: calendar)
        XCTAssertEqual(draft.date, date(day: 23))
        for importance in [0.0, 0.5, 1.0] {
            for (urgency, day) in [(0.95, 20), (0.1, 27), (0.7, 21), (0.5, 23)] {
                draft.updateSuggestion(
                    for: PriorityAssessment(importance: importance, urgency: urgency),
                    referenceDate: date(), calendar: calendar
                )
                XCTAssertEqual(draft.date, date(day: day))
                XCTAssertTrue(draft.isAutomatic)
            }
        }
    }

    func testExistingDateAndSpecificTimeArePreserved() {
        for existing in [date(day: 25), date(day: 25, hour: 14)] {
            var draft = ClassificationDueDate(existingDate: existing)
            draft.updateSuggestion(
                for: PriorityAssessment(importance: 1, urgency: 1),
                referenceDate: date(), calendar: calendar
            )
            XCTAssertEqual(draft.date, existing)
            XCTAssertFalse(draft.isAutomatic)
        }
    }

    func testReselectingSuggestedDateStopsFurtherAutomaticChanges() {
        var draft = ClassificationDueDate()
        draft.updateSuggestion(
            for: PriorityAssessment(importance: 1, urgency: 0.95),
            referenceDate: date(), calendar: calendar
        )
        XCTAssertEqual(draft.date, date())
        // Both date pickers report an explicit selection, even when the value is unchanged.
        draft.keepSelectedDate()
        draft.updateSuggestion(
            for: PriorityAssessment(importance: 1, urgency: 0),
            referenceDate: date(), calendar: calendar
        )
        XCTAssertEqual(draft.date, date())
        XCTAssertFalse(draft.isAutomatic)
    }

    func testManualDateOrTimeSurvivesSubsequentAssessmentChanges() {
        var draft = ClassificationDueDate()
        draft.date = date(day: 22, hour: 16)
        draft.keepSelectedDate()
        for urgency in [0.0, 1.0] {
            draft.updateSuggestion(
                for: PriorityAssessment(importance: 0.5, urgency: urgency),
                referenceDate: date(), calendar: calendar
            )
            XCTAssertEqual(draft.date, date(day: 22, hour: 16))
        }
    }

    func testCalendarDaysRemainAtMidnightAcrossDaylightSavingTransition() {
        XCTAssertEqual(DueDateEditorRules.defaultDueDate(
            referenceDate: date(month: 10, day: 31, hour: 23),
            calendar: calendar, urgency: 0.5
        ), date(month: 11, day: 3))
        XCTAssertEqual(DueDateEditorRules.defaultDueDate(
            referenceDate: date(month: 10, day: 31, hour: 23),
            calendar: calendar, urgency: 0.7
        ), date(month: 11, day: 1))
    }
}
