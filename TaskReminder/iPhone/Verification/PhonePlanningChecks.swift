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

        let timing = PhonePlanTime(start: start, minutes: 30)
        let beforeDrag = LocalPhonePlan(id: "scheduled", localTaskID: "local", reference: nil, time: timing)
        let afterReminderSync = LocalPhonePlan(id: "scheduled", localTaskID: "local", reference: ref, time: timing)
        precondition(afterReminderSync.matchesSchedule(of: beforeDrag))
        var resized = beforeDrag
        resized.time = PhonePlanTime(start: timing.start, minutes: 60)
        let saved = afterReminderSync.applyingSchedule(from: resized)
        precondition(saved.time.start == timing.start && saved.time.minutes == 60 && saved.sharing?.task == ref)
        // A second write from the same gesture snapshot must not move the resized block.
        precondition(!saved.matchesSchedule(of: beforeDrag))
        let renamed = LocalPhonePlan(id: saved.id, localTaskID: "local", reference: movedList, time: saved.time)
        precondition(renamed.matchesSchedule(of: saved))
        let undone = renamed.applyingSchedule(from: afterReminderSync)
        precondition(undone.time == timing && undone.reference == movedList)
        let replacedTask = LocalPhonePlan(id: saved.id, localTaskID: "local", reference: PhoneTaskReference(externalID: "other", listName: "School"), time: saved.time)
        precondition(!replacedTask.matchesSchedule(of: saved))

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
        taskBoardChecks(calendar: calendar)
        print("Phone planning checks passed: task grouping, search, upcoming deadlines, DST, minute edits, identity, offline merge/deletion, upload races, and durable focus clock.")
    }

    private static func taskBoardChecks(calendar: Calendar) {
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12))!
        func task(_ id: String, list: String = "course", name: String = "Courses",
                  dueDay: Int? = nil, done: Bool = false, notes: String = "") -> PhoneTask {
            let date = dueDay.map { DateComponents(year: 2026, month: 11, day: $0) }
            return PhoneTask(id: id, reference: nil, title: id, notes: notes, due: date,
                             listID: list, listName: name, done: done, listColor: 0x115599)
        }

        let sample = [
            task("overdue", dueDay: 19), task("today", dueDay: 20),
            task("third", dueDay: 21), task("fourth", dueDay: 23), task("fifth", dueDay: 24),
            task("sixth", dueDay: 25), task("later", dueDay: 29),
            task("completed", dueDay: 21, done: true),
            task("note match", list: "another-list", notes: "recursive worksheet"),
            task("other visible", list: "another-list")
        ]
        let small = PhoneTaskBoard(tasks: sample, completed: false, now: now, calendar: calendar)
        precondition(small.groups.count == 2) // Same list name, different native Reminders IDs.
        precondition(small.groups.allSatisfy { $0.color == 0x115599 })
        precondition(small.groups.first { $0.id == "course" }?.rows.prefix(2).map(\.id) == ["overdue", "today"])
        precondition(small.upcoming.map(\.id) == ["third", "fourth", "fifth"])
        precondition(small.groups.flatMap(\.rows).first { $0.id == "today" }!.deadline! > now)

        let search = PhoneTaskBoard(tasks: sample, completed: false, query: "  WORKSHEET ", now: now, calendar: calendar)
        precondition(search.groups.flatMap(\.rows).map(\.id) == ["note match"] && search.upcoming.isEmpty)
        let completed = PhoneTaskBoard(tasks: sample, completed: true, query: "Courses", now: now, calendar: calendar)
        precondition(completed.groups.flatMap(\.rows).map(\.id) == ["completed"])

        let large = (0..<14).flatMap { list in
            (0..<(list == 0 ? 40 : 9)).map { index in
                task("\(list)-\(index)", list: "list-\(list)", name: "List \(list)")
            }
        }
        let dense = PhoneTaskBoard(tasks: large, completed: false, now: now, calendar: calendar)
        precondition(dense.groups.count == 14 && dense.groups.reduce(0) { $0 + $1.rows.count } == 157)
        precondition(dense.usesCompactCards && dense.upcoming.isEmpty)
        precondition(dense.groups.first { $0.id == "list-0" }?.rows.count == 40)
    }

}
#endif
