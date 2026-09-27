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

    func testHoverWheelWaitsThreeTenthsOfASecondBeforeExpanding() {
        XCTAssertEqual(HoverWheelRules.expansionDelay, 0.3, accuracy: 0.0001)
    }

    func testHoverWheelWrapsAtBothEnds() {
        XCTAssertEqual(HoverWheelRules.wrappedIndex(-1, count: 24), 23)
        XCTAssertEqual(HoverWheelRules.wrappedIndex(24, count: 24), 0)
        XCTAssertEqual(
            HoverWheelRules.steppedIndex(currentIndex: 0, delta: -1, count: 60),
            59
        )
    }

    func testTimeWheelNormalizesToTwentyFourHourDay() {
        XCTAssertEqual(HoverWheelRules.normalizedMinutesSinceMidnight(-1), 1_439)
        XCTAssertEqual(HoverWheelRules.normalizedMinutesSinceMidnight(1_440), 0)
        XCTAssertEqual(HoverWheelRules.normalizedMinutesSinceMidnight(18 * 60 + 25), 1_105)
    }

    func testWheelMovementPreservesPartialTrackpadDistanceUntilSnap() {
        let partial = HoverWheelRules.continuousPosition(
            currentIndex: 10,
            currentOffset: 0,
            delta: 9,
            count: 24
        )
        XCTAssertEqual(partial, HoverWheelPosition(index: 10, offset: 9))

        let crossedRow = HoverWheelRules.continuousPosition(
            currentIndex: partial.index,
            currentOffset: partial.offset,
            delta: 25,
            count: 24
        )
        XCTAssertEqual(crossedRow, HoverWheelPosition(index: 9, offset: 6))

        let snapped = HoverWheelRules.snappedPosition(
            currentIndex: 10,
            currentOffset: 18,
            count: 24
        )
        XCTAssertEqual(snapped, HoverWheelPosition(index: 9, offset: -10))

        let boundedAtFirstOption = HoverWheelRules.continuousPosition(
            currentIndex: 0,
            currentOffset: 0,
            delta: 40,
            count: 7,
            wraps: false
        )
        XCTAssertEqual(boundedAtFirstOption.index, 0)
        XCTAssertEqual(
            boundedAtFirstOption.offset,
            HoverWheelRules.rowHeight * 0.35,
            accuracy: 0.0001
        )
    }

    func testLongDurationsUseHumanReadableLabels() {
        XCTAssertEqual(HoverWheelRules.durationTitle(minutes: 45), "45 min")
        XCTAssertEqual(HoverWheelRules.durationTitle(minutes: 60), "1 hour")
        XCTAssertEqual(HoverWheelRules.durationTitle(minutes: 135), "2h 15m")
        XCTAssertEqual(HoverWheelRules.durationTitle(minutes: 480), "8 hours")
    }

    func testDateWheelClampsDayWhenMonthOrYearHasFewerDays() {
        let january31 = date(year: 2027, month: 1, day: 31, hour: 14, minute: 20)
        XCTAssertEqual(
            HoverWheelRules.replacingDateComponents(
                in: january31,
                month: 2,
                calendar: calendar
            ),
            date(year: 2027, month: 2, day: 28, hour: 14, minute: 20)
        )

        let leapDay = date(year: 2028, month: 2, day: 29, hour: 9, minute: 15)
        XCTAssertEqual(
            HoverWheelRules.replacingDateComponents(
                in: leapDay,
                year: 2027,
                calendar: calendar
            ),
            date(year: 2027, month: 2, day: 28, hour: 9, minute: 15)
        )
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

    func testReminderLeadTimeUsesHoursAndMinutesInsteadOfLargeMinuteCounts() {
        XCTAssertEqual(
            HoverWheelRules.leadTimeTitle(minutes: 60),
            "1 hr before"
        )
        XCTAssertEqual(
            HoverWheelRules.leadTimeTitle(minutes: 17),
            "17 min before"
        )
        XCTAssertEqual(
            HoverWheelRules.leadTimeTitle(minutes: 1_435),
            "23 hr 55 min before"
        )
        XCTAssertEqual(
            HoverWheelRules.leadTimeTitle(minutes: 10_080),
            "168 hr before"
        )
    }

    func testReminderMustBeScheduledInTheFuture() {
        let now = date(day: 26, hour: 12)

        XCTAssertFalse(DueDateEditorRules.isFutureReminder(now, now: now))
        XCTAssertFalse(
            DueDateEditorRules.isFutureReminder(
                date(day: 26, hour: 11, minute: 59),
                now: now
            )
        )
        XCTAssertTrue(
            DueDateEditorRules.isFutureReminder(
                date(day: 26, hour: 12, minute: 1),
                now: now
            )
        )
    }

    func testReminderAlertDateSubtractsAndBoundsLeadTime() {
        let dueDate = date(day: 27, hour: 12)

        XCTAssertEqual(
            DueDateEditorRules.reminderAlertDate(
                dueDate: dueDate,
                minutesPrior: 30,
                calendar: calendar
            ),
            date(day: 27, hour: 11, minute: 30)
        )
        XCTAssertEqual(
            DueDateEditorRules.reminderAlertDate(
                dueDate: dueDate,
                minutesPrior: 20_000,
                calendar: calendar
            ),
            date(day: 20, hour: 12)
        )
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
