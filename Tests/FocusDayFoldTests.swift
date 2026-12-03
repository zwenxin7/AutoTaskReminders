import XCTest
@testable import TaskReminder

final class FocusDayFoldTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// A focus record saved at `saved`, with `minutes` of active time since the save before.
    private func event(_ saved: Date, minutes: Double, task: String = "task", list: String? = "school") -> BehaviorEvent {
        BehaviorEvent(
            id: UUID(), type: .progress, occurredAt: saved, itemID: task, itemKind: .task,
            title: "Task \(task)", difficulty: nil, priority: nil, category: nil,
            estimatedMinutes: nil, progressBefore: 0, progressAfter: 0.5, creditedProgress: 0.5,
            activeSeconds: minutes * 60, source: .app, dedupeKey: nil,
            reminderListIdentifier: list, reminderListName: "School"
        )
    }

    private func run(_ start: Date, _ end: Date, task: String = "task") -> WorkRun {
        WorkRun(taskID: task, title: "Task \(task)", listID: "school", start: start, end: end, lastSeen: end)
    }

    func testUsesTheLastFinishedDaysAndLeavesTodayOut() {
        let fold = FocusDayFold.make(events: [
            event(date(11, 24, 23, 59), minutes: 10),  // Before the 7 days.
            event(date(11, 25, 10), minutes: 30),
            event(date(12, 1, 10), minutes: 30),
            event(date(12, 2, 9), minutes: 30)         // Today isn't over.
        ], runs: [], span: .week, now: date(12, 2, 15), calendar: calendar)

        XCTAssertEqual(fold.days.map(\.date), (25...30).map { date(11, $0) } + [date(12, 1)])
        XCTAssertEqual(fold.countedDays.map(\.date), [date(11, 25), date(12, 1)])
    }

    func testEstimatesEndWhenProgressWasSavedAndAreMarked() throws {
        let fold = FocusDayFold.make(events: [event(date(12, 1, 10, 50), minutes: 100)],
                                     runs: [], span: .week, now: date(12, 2, 8), calendar: calendar)
        let stretch = try XCTUnwrap(fold.days.last?.stretches.first)
        XCTAssertEqual(stretch.startMinute, 9 * 60 + 10, accuracy: 0.001)
        XCTAssertEqual(stretch.endMinute, 10 * 60 + 50, accuracy: 0.001)
        XCTAssertTrue(stretch.isEstimated)
        XCTAssertTrue(fold.hasEstimates)
    }

    func testTimedWorkReplacesTheSameTasksEstimateButNotOtherTasks() throws {
        let fold = FocusDayFold.make(events: [
            event(date(12, 1, 10, 50), minutes: 90, task: "a"),   // Timed below, with a pause.
            event(date(12, 1, 15), minutes: 30, task: "b")        // No timed work.
        ], runs: [
            run(date(12, 1, 9), date(12, 1, 9, 50), task: "a"),
            run(date(12, 1, 10, 10), date(12, 1, 10, 50), task: "a")
        ], span: .week, now: date(12, 2, 8), calendar: calendar)

        let day = try XCTUnwrap(fold.days.last)
        XCTAssertEqual(day.stretches.map(\.taskID), ["a", "a", "b"])
        XCTAssertEqual(day.stretches.map(\.isEstimated), [false, false, true])
        XCTAssertEqual(day.firstStart, 9 * 60, "The exact start wins over the estimate's 9:20.")
    }

    func testStretchAcrossMidnightIsSplitBetweenDays() throws {
        let fold = FocusDayFold.make(events: [], runs: [run(date(11, 30, 23, 30), date(12, 1, 0, 45))],
                                     span: .week, now: date(12, 2, 8), calendar: calendar)
        let monday = try XCTUnwrap(fold.days.first { $0.date == date(11, 30) }?.stretches.first)
        let tuesday = try XCTUnwrap(fold.days.first { $0.date == date(12, 1) }?.stretches.first)
        XCTAssertEqual(monday.startMinute, 23 * 60 + 30, accuracy: 0.001)
        XCTAssertEqual(monday.endMinute, 1_440, accuracy: 0.001)
        XCTAssertEqual(tuesday.startMinute, 0, accuracy: 0.001)
        XCTAssertEqual(tuesday.endMinute, 45, accuracy: 0.001)
    }

    func testDaylightSavingDayKeepsClockTimes() throws {
        // Nov 1, 2026 is 25 hours long in New York.
        let fold = FocusDayFold.make(events: [], runs: [run(date(11, 1, 9), date(11, 1, 10))],
                                     span: .week, now: date(11, 2, 8), calendar: calendar)
        let stretch = try XCTUnwrap(fold.days.last?.stretches.first)
        XCTAssertEqual(stretch.startMinute, 540, accuracy: 0.001)
        XCTAssertEqual(stretch.endMinute, 600, accuracy: 0.001)
    }

    func testFoldCountsEachDayOnceAndSkipsDaysUnderAMinute() {
        let fold = FocusDayFold.make(events: [
            event(date(11, 29, 10), minutes: 60),
            event(date(11, 30, 10), minutes: 30), event(date(11, 30, 10, 10), minutes: 20), // Overlaps itself.
            event(date(12, 1, 10), minutes: 0.4)                                            // Shows as <1m.
        ], runs: [], span: .week, now: date(12, 2, 8), calendar: calendar)

        XCTAssertEqual(fold.countedDays.count, 2)
        XCTAssertEqual(fold.density[9 * 60 + 45], 2)
        XCTAssertEqual(fold.density[9 * 60 + 59], 2, "The minute the tiny day covers isn't counted.")
        XCTAssertEqual(fold.density[9 * 60 + 15], 1)
        XCTAssertEqual(fold.peak, 2)
    }

    func testThreeTimersAtOnceAreOneHourOfTheDay() throws {
        let fold = FocusDayFold.make(events: [], runs: [
            run(date(11, 30, 9), date(11, 30, 10), task: "a"),
            run(date(11, 30, 9), date(11, 30, 10), task: "b"),
            run(date(11, 30, 9), date(11, 30, 10), task: "c")
        ], span: .week, now: date(12, 2, 8), calendar: calendar)

        let day = try XCTUnwrap(fold.days.first { $0.date == date(11, 30) })
        XCTAssertEqual(day.stretches.count, 3)
        XCTAssertEqual(day.seconds, 3_600)
        XCTAssertEqual(fold.density[9 * 60 + 30], 1)
    }

    func testUsualTimesPrimeTimeAndRange() throws {
        let fold = FocusDayFold.make(events: [
            event(date(11, 27, 10), minutes: 60), event(date(11, 27, 21), minutes: 30),
            event(date(11, 28, 10, 30), minutes: 60), event(date(11, 28, 16), minutes: 60),
            event(date(11, 29, 11), minutes: 60)
        ], runs: [], span: .week, now: date(12, 2, 8), calendar: calendar)

        XCTAssertEqual(fold.usualStart, 9 * 60 + 30)
        XCTAssertEqual(fold.usualWrapUp, 16 * 60)
        XCTAssertEqual(fold.earliestStart, 9 * 60)
        XCTAssertEqual(fold.latestFinish, 21 * 60)
        XCTAssertEqual(fold.primeTime, (9 * 60 + 30)..<(10 * 60 + 30))
        XCTAssertEqual(fold.primeDays, 3)
        XCTAssertEqual(fold.visibleMinutes, (9 * 60)...(21 * 60))
    }

    func testShortRangeGrowsToEightHoursAndEmptyPeriodHasNoInsights() {
        let short = FocusDayFold.make(events: [event(date(12, 1, 10), minutes: 60)],
                                      runs: [], span: .week, now: date(12, 2, 8), calendar: calendar)
        XCTAssertEqual(short.visibleMinutes.upperBound - short.visibleMinutes.lowerBound, 480)
        XCTAssertTrue(short.visibleMinutes.contains(9 * 60) && short.visibleMinutes.contains(10 * 60))

        let empty = FocusDayFold.make(events: [], runs: [], span: .month, now: date(12, 2, 8), calendar: calendar)
        XCTAssertEqual(empty.days.count, 30)
        XCTAssertNil(empty.usualStart)
        XCTAssertNil(empty.primeTime)
        XCTAssertFalse(empty.hasEstimates)
    }

    func testPreviousPeriodIsTheSameLengthJustBefore() {
        let previous = FocusDayFold.make(events: [
            event(date(11, 17, 10), minutes: 30), event(date(11, 18, 10), minutes: 30)
        ], runs: [], span: .twoWeeks, offset: 1, now: date(12, 2, 8), calendar: calendar)
        XCTAssertEqual(previous.days.first?.date, date(11, 4))
        XCTAssertEqual(previous.days.last?.date, date(11, 17))
        XCTAssertEqual(previous.countedDays.map(\.date), [date(11, 17)])
    }

    func testLayersReachNearlySolidAtTheBusiestMinute() {
        for peak in [1, 3, 7, 12, 30] {
            XCTAssertEqual(FocusDayFold.solidity(layers: peak, peak: peak), 0.95, accuracy: peak > 28 ? 0.05 : 0.001)
            XCTAssertLessThan(FocusDayFold.solidity(layers: 1, peak: peak), FocusDayFold.solidity(layers: 2, peak: peak))
        }
    }
}
