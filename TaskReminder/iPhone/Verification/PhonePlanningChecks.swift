#if PHONE_PLANNING_CHECKS
import Foundation

@main
enum PhonePlanningChecks {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let spring = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!
        let fall = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!
        let shortDay = calendar.dateInterval(of: .day, for: spring)!
        let longDay = calendar.dateInterval(of: .day, for: fall)!
        precondition(shortDay.duration == 23 * 3600 && longDay.duration == 25 * 3600)
        for day in [shortDay, longDay] {
            let end = PhonePlanTime.placing(at: 2000, duration: 45, in: day)
            precondition(end.end == day.end && end.isValid(calendar: calendar))
        }
        let start = spring.addingTimeInterval(7 * 60)
        precondition(PhonePlanTime(start: start, minutes: 37).isValid(calendar: calendar))
        let ref = PhoneTaskReference(externalID: "native-id", listName: "School")
        precondition(ref.match(among: [(1, ref), (2, ref)]) == nil)
        let movedList = PhoneTaskReference(externalID: "native-id", listName: "Other")
        precondition(ref.match(among: [(1, movedList)]) == 1)
        precondition(ref.match(among: [(1, movedList), (2, ref)]) == 2)

        let plan = SharedPhonePlan(id: "one", task: ref, time: PhonePlanTime(start: start, minutes: 45), finished: false)
        let other = SharedPhonePlan(id: "two", task: ref, time: PhonePlanTime(start: start, minutes: 30), finished: false)
        var phone = PhonePlanReplica()
        phone.edit(plan.id, .plan(plan))
        let first = phone.merge([:])
        precondition(first[plan.id] == .plan(plan))
        phone.acknowledge(first)
        var mac = PhonePlanReplica()
        _ = mac.merge(first)
        mac.edit(plan.id, .deleted)
        let deleted = mac.merge(first)
        mac.acknowledge(deleted)
        var moved = plan
        moved.time = PhonePlanTime(start: start.addingTimeInterval(60), minutes: 37)
        phone.edit(plan.id, .plan(moved))
        phone.edit(other.id, .plan(other))
        let conflict = phone.merge(deleted)
        precondition(conflict[plan.id] == .deleted && conflict[other.id] == .plan(other))
        precondition(phone.conflicts[plan.id]?.local == .plan(moved))
        let bytes = try JSONEncoder().encode(phone)
        phone = try JSONDecoder().decode(PhonePlanReplica.self, from: bytes)
        phone.resolve(plan.id, keepLocal: false)
        precondition(phone.entries[plan.id] == .deleted)
        precondition(phone.merge(conflict)[plan.id] == .deleted)

        // An upload acknowledgement must not swallow edits made while the upload was in flight.
        let firstUpload = phone.merge(conflict)
        phone.edit(other.id, .deleted)
        phone.acknowledge(firstUpload)
        precondition(phone.pending && phone.merge(firstUpload)[other.id] == .deleted)
        var unexpectedReset = mac
        let afterReset = unexpectedReset.merge([:])
        precondition(afterReset[plan.id] == .deleted)

        var timer = PhoneFocusSession(blockID: plan.id, taskID: "local", title: "Task", minutes: 45, now: start)
        let later = start.addingTimeInterval(600)
        precondition(timer.remaining(at: later) == 2100)
        timer.togglePause(now: later)
        let restart = start.addingTimeInterval(2400)
        let persisted = try JSONEncoder().encode(timer)
        var resumed = try JSONDecoder().decode(PhoneFocusSession.self, from: persisted)
        precondition(resumed.isPaused && resumed.remaining(at: restart) == 2100)
        resumed.togglePause(now: restart)
        precondition(resumed.remaining(at: restart.addingTimeInterval(30000)) == 0)
        precondition(resumed.interval?.upperBound == restart.addingTimeInterval(2100))
        print("Phone planning checks passed: DST, minute edits, identity, offline merge/deletion, upload races, and durable focus clock.")
    }
}
#endif
