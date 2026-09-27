import XCTest
@testable import TaskReminder

final class DueDateEditorTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(
        year: Int = 2026,
        month: Int = 9,
        day: Int,
        hour: Int = 0,
        minute: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            timeZone: calendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ))!
    }

    func testQuickPickerBuildsEightScrollableWeeksOfConsecutiveDates() {
        let dates = DueDateEditorRules.quickPickerDates(
            referenceDate: date(day: 26),
            calendar: calendar
        )

        XCTAssertEqual(dates.count, 56)
        XCTAssertEqual(dates.first, date(day: 26))
        XCTAssertEqual(dates.last, date(month: 11, day: 20))
    }

    func testMissingDueDateDefaultsToThreeCalendarDaysLater() {
        XCTAssertEqual(
            DueDateEditorRules.defaultDueDate(
                referenceDate: date(day: 26, hour: 22, minute: 45),
                calendar: calendar
            ),
            date(day: 29)
        )
    }

    func testExpandedCalendarBuildsSixEvenWeeksStartingOnCalendarFirstWeekday() {
        var sundayFirstCalendar = calendar
        sundayFirstCalendar.firstWeekday = 1

        let dates = DueDateEditorRules.monthGridDates(
            containing: date(day: 29),
            calendar: sundayFirstCalendar
        )

        XCTAssertEqual(dates.count, 42)
        XCTAssertEqual(dates.first, date(month: 8, day: 30))
        XCTAssertEqual(dates.last, date(month: 10, day: 10))
    }

    func testExpandedCalendarWeekdayHeadersFollowCalendarFirstWeekday() {
        var mondayFirstCalendar = calendar
        mondayFirstCalendar.firstWeekday = 2

        XCTAssertEqual(
            DueDateEditorRules.orderedWeekdaySymbols(calendar: mondayFirstCalendar),
            ["M", "T", "W", "T", "F", "S", "S"]
        )
    }

    func testSelectingAnotherDayPreservesSpecificReminderTime() {
        let selected = DueDateEditorRules.selectingDate(
            date(day: 29),
            existingDueDate: date(day: 26, hour: 18, minute: 35),
            hasSpecificTime: true,
            calendar: calendar
        )

        XCTAssertEqual(selected, date(day: 29, hour: 18, minute: 35))
    }

    func testDateOnlySelectionUsesStartOfDay() {
        let selected = DueDateEditorRules.selectingDate(
            date(day: 29, hour: 13, minute: 45),
            existingDueDate: date(day: 26, hour: 18, minute: 35),
            hasSpecificTime: false,
            calendar: calendar
        )

        XCTAssertEqual(selected, date(day: 29))
    }

    func testReminderModeAloneHidesExtendedTaskFields() {
        XCTAssertTrue(TaskFormMode.task.showsExtendedTaskFields)
        XCTAssertFalse(TaskFormMode.reminder.showsExtendedTaskFields)
    }

    func testMinutesPriorRequiresTimedDueDateAndIsBoundedToOneWeek() {
        XCTAssertNil(TaskItem.normalizedMinutesPrior(10, hasDueDateAndTime: false))
        XCTAssertEqual(
            TaskItem.normalizedMinutesPrior(-5, hasDueDateAndTime: true),
            0
        )
        XCTAssertEqual(
            TaskItem.normalizedMinutesPrior(20_000, hasDueDateAndTime: true),
            10_080
        )
    }

    func testLegacyPayloadLeavesNewReminderFieldsUnmanaged() throws {
        let data = Data(
            """
            {
              "reminderID": "legacy",
              "dueDate": { "action": "unchanged" },
              "completion": { "action": "unchanged" }
            }
            """.utf8
        )

        let payload = try JSONDecoder().decode(ReminderStateSyncPayload.self, from: data)

        XCTAssertNil(payload.dueDateHasTime)
        XCTAssertNil(payload.alarm)
    }

    @MainActor
    func testTimedReminderWriteCarriesTimeAndMinutesPrior() async throws {
        let writer = TimedReminderWriter()
        let engine = ReminderSyncEngine(dueDateWriter: writer)
        let dueDate = date(day: 29, hour: 18, minute: 35)
        let task = TaskItem(
            id: "timed",
            reminderID: "timed",
            dueDate: dueDate,
            dueDateHasTime: true,
            reminderMinutesPrior: 15
        )

        try await engine.persistDueDate(for: task)
        let recordedWrite = await writer.latestWrite()
        let write = try XCTUnwrap(recordedWrite)

        XCTAssertEqual(write.reminderID, "timed")
        XCTAssertEqual(write.dueDate, dueDate)
        XCTAssertTrue(write.hasTime)
        XCTAssertEqual(write.minutesPrior, 15)
    }
}

private actor TimedReminderWriter: ReminderDueDateWriting {
    struct Write: Sendable {
        let reminderID: String
        let dueDate: Date?
        let hasTime: Bool
        let minutesPrior: Int?
    }

    private var write: Write?

    func updateReminderDueDate(withID reminderID: String, dueDate: Date?) async throws {
        write = Write(
            reminderID: reminderID,
            dueDate: dueDate,
            hasTime: false,
            minutesPrior: nil
        )
    }

    func updateReminderSchedule(
        withID reminderID: String,
        dueDate: Date?,
        hasTime: Bool,
        minutesPrior: Int?
    ) async throws {
        write = Write(
            reminderID: reminderID,
            dueDate: dueDate,
            hasTime: hasTime,
            minutesPrior: minutesPrior
        )
    }

    func latestWrite() -> Write? { write }
}
