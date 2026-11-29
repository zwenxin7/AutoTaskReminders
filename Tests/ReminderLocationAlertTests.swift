import EventKit
import XCTest
@testable import TaskReminder

final class ReminderLocationAlertTests: XCTestCase {
    private func locationAlarm(_ proximity: EKAlarmProximity) -> EKAlarm {
        let alarm = EKAlarm()
        alarm.structuredLocation = EKStructuredLocation(title: "Campus")
        alarm.proximity = proximity
        return alarm
    }

    func testDeadlineEditsReplaceTimeAlertsAndKeepLocationAlerts() {
        let arriving = locationAlarm(.enter), leaving = locationAlarm(.leave)
        let existing = [EKAlarm(relativeOffset: -600), arriving, EKAlarm(absoluteDate: Date()), leaving]

        let cleared = ReminderStore.alarms(byApplying: .clear, to: existing)
        XCTAssertEqual(cleared.map(\.proximity), [.enter, .leave])
        XCTAssertTrue(cleared.allSatisfy { $0.structuredLocation?.title == "Campus" })

        let set = ReminderStore.alarms(byApplying: .set(minutesPrior: 15), to: existing)
        XCTAssertEqual(set.filter { $0.structuredLocation != nil }.map(\.proximity), [.enter, .leave])
        XCTAssertEqual(set.filter { $0.structuredLocation == nil }.map(\.relativeOffset), [-900])
        XCTAssertTrue(ReminderStore.alarms(byApplying: .clear, to: [EKAlarm(relativeOffset: 0)]).isEmpty)
    }

    func testLocationAlertsAreNotReadAsTimeAlerts() {
        let due = Date(timeIntervalSince1970: 1_900_000_000)
        XCTAssertNil(ReminderStore.minutesPrior(from: [locationAlarm(.enter)], dueDate: due, hasTime: true))
        XCTAssertEqual(ReminderStore.minutesPrior(
            from: [locationAlarm(.enter), EKAlarm(relativeOffset: -1_800)], dueDate: due, hasTime: true), 30)
    }
}
