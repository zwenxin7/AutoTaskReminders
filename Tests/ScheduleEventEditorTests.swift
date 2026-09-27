import XCTest
@testable import TaskReminder

final class ScheduleEventEditorTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(
        year: Int = 2026,
        month: Int = 9,
        day: Int = 15,
        hour: Int,
        minute: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ))!
    }

    func testSelectingWeeklyDefaultsToStartWeekday() {
        let event = ScheduleEvent(
            title: "ECON400",
            startDate: date(hour: 11),
            endDate: date(hour: 12, minute: 15)
        )

        let updated = ScheduleEventEditorRules.updatingRecurrence(
            .weekly,
            in: event,
            calendar: calendar
        )

        XCTAssertEqual(updated.recurrence, .weekly)
        XCTAssertEqual(updated.weekdays, [.tuesday])
    }

    func testWeekdaySelectionAddsAndRemovesTheChosenDay() {
        let event = ScheduleEvent(
            title: "ECON400",
            startDate: date(hour: 11),
            endDate: date(hour: 12, minute: 15),
            recurrence: .weekly,
            weekdays: [.tuesday]
        )

        let withThursday = ScheduleEventEditorRules.updatingWeekday(
            .thursday,
            isSelected: true,
            in: event
        )
        XCTAssertEqual(withThursday.weekdays, [.tuesday, .thursday])

        let withoutTuesday = ScheduleEventEditorRules.updatingWeekday(
            .tuesday,
            isSelected: false,
            in: withThursday
        )
        XCTAssertEqual(withoutTuesday.weekdays, [.thursday])
    }

    func testInvalidTimeExplainsWhySaveIsUnavailable() {
        var event = ScheduleEvent(
            title: "ECON400",
            startDate: date(hour: 11),
            endDate: date(hour: 12, minute: 15),
            recurrence: .weekly,
            weekdays: [.tuesday]
        )
        event.endDate = date(hour: 0, minute: 15)

        XCTAssertEqual(
            ScheduleEventEditorRules.validationMessage(for: event),
            "End must be after Start."
        )

        event.endDate = date(hour: 12, minute: 15)
        XCTAssertNil(ScheduleEventEditorRules.validationMessage(for: event))
    }

    func testWeeklyRequiresARepeatDayButOneTimeDoesNot() {
        let event = ScheduleEvent(
            title: "ECON400",
            startDate: date(hour: 11),
            endDate: date(hour: 12, minute: 15)
        )

        XCTAssertNil(ScheduleEventEditorRules.validationMessage(for: event))

        var weekly = event
        weekly.recurrence = .weekly
        XCTAssertEqual(
            ScheduleEventEditorRules.validationMessage(for: weekly),
            "Select at least one repeat day."
        )
    }

    func testAvailabilityEditorExpandsForWeeklyAndRecurrenceEnd() {
        let baseHeight = AvailabilityEditorRules.contentHeight(
            recurrence: .oneDate,
            hasRecurrenceEnd: false
        )
        let weeklyHeight = AvailabilityEditorRules.contentHeight(
            recurrence: .weekly,
            hasRecurrenceEnd: false
        )
        let weeklyWithEndHeight = AvailabilityEditorRules.contentHeight(
            recurrence: .weekly,
            hasRecurrenceEnd: true
        )

        XCTAssertGreaterThan(weeklyHeight, baseHeight)
        XCTAssertGreaterThan(weeklyWithEndHeight, weeklyHeight)
        XCTAssertEqual(weeklyHeight - baseHeight, 102)
        XCTAssertEqual(weeklyWithEndHeight - weeklyHeight, 44)
    }

    func testAvailabilityWeeklyDefaultsToStartWeekday() {
        let block = AvailabilityBlock(
            startDate: date(hour: 11),
            endDate: date(hour: 12),
            taskTypeListIDs: []
        )

        let updated = AvailabilityEditorRules.updatingRecurrence(
            .weekly,
            in: block,
            calendar: calendar
        )

        XCTAssertEqual(updated.recurrence, .weekly)
        XCTAssertEqual(updated.weekdays, [.tuesday])
    }

    func testAvailabilityTimeWheelPreservesDateAndUses24HourValues() {
        let original = date(year: 2026, month: 9, day: 15, hour: 7, minute: 5)
        let updated = AvailabilityEditorRules.replacingTime(
            in: original,
            minutesSinceMidnight: 23 * 60 + 47,
            calendar: calendar
        )

        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day, .hour, .minute], from: updated),
            DateComponents(year: 2026, month: 9, day: 15, hour: 23, minute: 47)
        )
        XCTAssertEqual(
            AvailabilityEditorRules.minutesSinceMidnight(in: updated, calendar: calendar),
            23 * 60 + 47
        )
    }

    func testTaskTypeListGetsAStableVisibleHeight() {
        XCTAssertEqual(AvailabilityEditorRules.taskTypeListHeight(count: 0), 34)
        XCTAssertEqual(AvailabilityEditorRules.taskTypeListHeight(count: 3), 75)
        XCTAssertEqual(AvailabilityEditorRules.taskTypeListHeight(count: 30), 180)
    }
}
