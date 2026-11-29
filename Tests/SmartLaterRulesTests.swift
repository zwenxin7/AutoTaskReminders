import XCTest
@testable import TaskReminder

final class SmartLaterRulesTests: XCTestCase {
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }()

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    private func busy(_ start: Date, _ end: Date) -> LaterBusyTime {
        LaterBusyTime(interval: DateInterval(start: start, end: end), title: "Busy")
    }
    private var sampleBusy: [LaterBusyTime] {
        [busy(at(1, 15), at(1, 16)), busy(at(1, 17, 15), at(1, 18)), busy(at(2, 9), at(2, 10, 30))]
    }
    private func find(_ minutes: Int, deadline: Date?, now: Date? = nil, busy: [LaterBusyTime]? = nil,
                      settings: SettingsModel = SettingsModel()) -> LaterSuggestions {
        let now = now ?? at(1, 14, 40)
        return SmartLaterRules.suggestions(
            minutes: minutes, now: now,
            limit: SmartLaterRules.searchLimit(deadline: deadline, now: now, calendar: calendar),
            busy: busy ?? sampleBusy,
            hours: SmartLaterRules.reminderHours(settings: settings, from: now, calendar: calendar))
    }

    func testMatchesTheApprovedPrototype() {
        XCTAssertEqual(find(45, deadline: at(3, 0)).slots.map(\.start), [at(1, 16, 15), at(1, 18, 15), at(2, 8)])
        XCTAssertEqual(find(60, deadline: at(3, 0)).slots.map(\.start), [at(1, 18, 15), at(2, 10, 45)])
        let tight = find(90, deadline: at(1, 17))
        XCTAssertTrue(tight.isPartial)
        XCTAssertEqual(tight.slots, [DateInterval(start: at(1, 16, 15), end: at(1, 17))])
        XCTAssertEqual(find(30, deadline: at(1, 15, 30)), LaterSuggestions())
        XCTAssertEqual(find(90, deadline: at(1, 17), now: at(1, 17)).slots.first?.start, at(1, 18, 15),
                       "An overdue task still gets the next free time")
    }

    func testSessionLengthUsesPlanLimits() {
        XCTAssertEqual([5, 15, 16, 45, 239, 480].map(SmartLaterRules.sessionMinutes), [15, 15, 30, 45, 240, 240])
    }

    func testDefaultSettingsNeverSuggestOvernightTimes() {
        let late = find(30, deadline: nil, now: at(1, 23), busy: [])
        XCTAssertEqual(late.slots.first?.start, at(2, 8))
        let hours = SmartLaterRules.reminderHours(settings: SettingsModel(), from: at(1, 14), calendar: calendar)
        XCTAssertEqual(hours.first, DateInterval(start: at(1, 8), end: at(1, 22)))
    }

    func testConfiguredHoursCanCrossMidnightAndHonorDNDWeekdays() {
        let settings = SettingsModel()
        settings.activeTimeStartMinutes = 18 * 60
        settings.activeTimeEndMinutes = 2 * 60 - 1
        // December 1, 2026 is a Tuesday (weekday 3).
        settings.dndSlots = [DNDSlot(dayOfWeek: 3, startMinutes: 23 * 60, endMinutes: 60 - 1)]
        let hours = SmartLaterRules.reminderHours(settings: settings, from: at(1, 12), calendar: calendar)
        XCTAssertEqual(Array(hours.prefix(4)), [
            DateInterval(start: at(1, 18), end: at(1, 23)),
            DateInterval(start: at(2, 1), end: at(2, 2)),
            DateInterval(start: at(2, 18), end: at(3, 0)),
            DateInterval(start: at(3, 0), end: at(3, 2))
        ])
    }

    func testDaylightSavingChangesKeepWallClockHours() {
        // Clocks go back on November 1, 2026.
        let hours = SmartLaterRules.reminderHours(settings: SettingsModel(), from: at(31, 12, month: 10), calendar: calendar)
        XCTAssertEqual(hours[0], DateInterval(start: at(31, 8, month: 10), end: at(31, 22, month: 10)))
        XCTAssertEqual(hours[1], DateInterval(start: at(1, 8, month: 11), end: at(1, 22, month: 11)))
    }

    func testDisplayedTimeIsRejectedOnlyWhenItIsNoLongerUsable() {
        let slot = DateInterval(start: at(1, 16, 15), end: at(1, 17))
        func free(now: Date, limit: Date, busy: [LaterBusyTime]) -> Bool {
            SmartLaterRules.isStillFree(slot, now: now, limit: limit, busy: busy,
                hours: SmartLaterRules.reminderHours(settings: SettingsModel(), from: now, calendar: calendar))
        }
        XCTAssertTrue(free(now: at(1, 16), limit: at(3, 0), busy: sampleBusy), "Less than 30 minutes away is still free")
        XCTAssertFalse(free(now: at(1, 16, 15), limit: at(3, 0), busy: sampleBusy))
        XCTAssertFalse(free(now: at(1, 14, 40), limit: at(1, 16, 45), busy: sampleBusy))
        XCTAssertFalse(free(now: at(1, 14, 40), limit: at(3, 0), busy: sampleBusy + [busy(at(1, 17, 2), at(1, 17, 10))]),
                       "The buffer still applies")
    }

    func testRandomCalendarsNeverProduceAnInvalidSuggestion() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<1_500 {
            let now = at(1, 6).addingTimeInterval(TimeInterval(Int.random(in: 0..<4_000, using: &random) * 60))
            let events = (0..<8).map { _ -> LaterBusyTime in
                let start = at(1, 0).addingTimeInterval(TimeInterval(Int.random(in: 0..<8_000, using: &random) * 60))
                return busy(start, start.addingTimeInterval(TimeInterval(Int.random(in: 5..<240, using: &random) * 60)))
            }
            let settings = SettingsModel()
            settings.activeTimeStartMinutes = Int.random(in: 0..<1_440, using: &random)
            settings.activeTimeEndMinutes = Int.random(in: 0..<1_440, using: &random)
            let deadline = Bool.random(using: &random) ? now.addingTimeInterval(TimeInterval(Int.random(in: -500..<9_000, using: &random) * 60)) : nil
            let minutes = Int.random(in: 1...16, using: &random) * 15
            let limit = SmartLaterRules.searchLimit(deadline: deadline, now: now, calendar: calendar)
            let hours = SmartLaterRules.reminderHours(settings: settings, from: now, calendar: calendar)
            let found = SmartLaterRules.suggestions(minutes: minutes, now: now, limit: limit, busy: events, hours: hours)
            for slot in found.slots {
                XCTAssertTrue(SmartLaterRules.isStillFree(slot, now: now, limit: limit, busy: events, hours: hours))
                XCTAssertGreaterThanOrEqual(slot.start.timeIntervalSince(now), SmartLaterRules.minimumDelay)
                XCTAssertEqual(calendar.component(.minute, from: slot.start) % 15, 0)
                XCTAssertLessThanOrEqual(slot.end, calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: slot.start))!)
                XCTAssertTrue(found.isPartial ? slot.duration < Double(minutes * 60) : slot.duration == Double(minutes * 60))
            }
        }
    }
}
