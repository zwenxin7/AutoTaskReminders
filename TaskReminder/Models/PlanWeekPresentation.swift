import Foundation
import CoreGraphics

/// Colors that stay with a commitment everywhere in the Plan window: its rail row, its flags and
/// its session cards.
enum PlanPalette {
    static let ink = "#1B2A41"
    static let page = "#E7ECF1"
    static let neutral = "#6B7A90"
    static let onPace = (text: "#1E7A72", fill: "#DDF1EE")
    static let short = (text: "#B4532A", fill: "#FBE6D8")
    static let hexes = ["#2F8F86", "#C0612B", "#5468C4", "#B4436C", "#6E8B3D", "#8A5CB8", "#B98A1C", "#2C7DB0"]

    /// Stable across launches and unaffected by other commitments coming and going.
    static func colorHex(for commitmentID: String) -> String {
        let hash = commitmentID.unicodeScalars.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1.value) }
        return hexes[Int(hash % UInt64(hexes.count))]
    }
}

enum PlanText {
    static func duration(_ minutes: Int) -> String {
        let value = max(minutes, 0)
        let hours = value / 60, rest = value % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    static func daysLeft(_ days: Int) -> String {
        switch days {
        case ..<(-1): return "\(-days) days overdue"
        case -1: return "1 day overdue"
        case 0: return "Due today"
        case 1: return "1 day left"
        default: return "\(days) days left"
        }
    }
}

// MARK: Rail

struct PlanRailRow: Identifiable, Equatable {
    enum Status: Equatable {
        case onPace
        case shortBy(Int)
        /// The date has passed with work still left. Re-spread can't place anything.
        case pastDue(Int)
    }

    var id: String { commitment.id }
    var commitment: Commitment
    var colorHex: String
    var daysLeft: Int
    var pace: CommitmentPace
    /// Positions on the 14-day track, from 0 (its first day) to 1 (its end).
    var flagFraction: Double
    var fillFraction: Double
    var todayFraction: Double
    var status: Status
    /// Shown when the date here differs from the task's due date in Reminders.
    var remindersNote: String? = nil

    var title: String { commitment.title }
    var percentText: String { pace.percentDone.map { "\(Int(($0 * 100).rounded()))% done" } ?? "No estimate" }
    var detailText: String { "\(PlanText.daysLeft(daysLeft)) · \(percentText)" }
}

enum PlanRail {
    static let spanDays = 14

    /// The track starts on this week's Monday and runs 14 days.
    static func trackStart(now: Date, calendar: Calendar) -> Date {
        LongTermPlanningRules.mondayStart(for: now, calendar: calendar)
    }

    /// Where a date and today fall on the 14-day track, from 0 to 1. A date off the track pins to
    /// its end.
    static func trackFractions(due: Date?, now: Date, calendar: Calendar) -> (flag: Double?, today: Double) {
        let start = trackStart(now: now, calendar: calendar)
        let span = calendar.date(byAdding: .day, value: spanDays, to: start)!.timeIntervalSince(start)
        func fraction(_ date: Date) -> Double { min(max(date.timeIntervalSince(start) / span, 0), 1) }
        return (due.map(fraction), fraction(now))
    }

    static func row(for commitment: Commitment, sessions: [PlanSession], now: Date,
                    calendar: Calendar) -> PlanRailRow {
        let pace = CommitmentPace.make(for: commitment, sessions: sessions, now: now)
        let start = trackStart(now: now, calendar: calendar)
        let span = calendar.date(byAdding: .day, value: spanDays, to: start)!.timeIntervalSince(start)
        func fraction(_ date: Date) -> Double { min(max(date.timeIntervalSince(start) / span, 0), 1) }
        let flag = fraction(commitment.mustBeDoneBy)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: commitment.mustBeDoneBy)).day ?? 0
        let status: PlanRailRow.Status
        if pace.remainingMinutes > 0 && pace.isPastDue { status = .pastDue(pace.remainingMinutes) }
        else if pace.shortByMinutes > 0 { status = .shortBy(pace.shortByMinutes) }
        else { status = .onPace }
        return PlanRailRow(commitment: commitment, colorHex: PlanPalette.colorHex(for: commitment.id),
                           daysLeft: days, pace: pace, flagFraction: flag,
                           fillFraction: flag * (pace.percentDone ?? 0), todayFraction: fraction(now),
                           status: status,
                           remindersNote: commitment.datesDiffer(calendar: calendar) ? commitment.remindersDueDate.map {
                               "Reminders says \($0.formatted(Date.FormatStyle(timeZone: calendar.timeZone).month(.abbreviated).day()))"
                           } : nil)
    }

    /// Rows due within 14 days (overdue included) show; the rest fold under "Later".
    static func rows(commitments: [Commitment], sessions: [PlanSession], now: Date,
                     calendar: Calendar) -> (next: [PlanRailRow], later: [PlanRailRow]) {
        let split = CommitmentProvider.split(commitments, now: now, days: spanDays, calendar: calendar)
        return (split.next.map { row(for: $0, sessions: sessions, now: now, calendar: calendar) },
                split.later.map { row(for: $0, sessions: sessions, now: now, calendar: calendar) })
    }
}

// MARK: Week spread

struct PlanBusyItem: Equatable {
    var title: String
    var interval: DateInterval
}

struct PlanCard: Identifiable, Equatable {
    enum Style: Equatable { case planned, done, missed }
    var id: String { session.id }
    var session: PlanSession
    var title: String
    var colorHex: String
    var style: Style
    var timeText: String
}

struct PlanFlag: Equatable, Identifiable {
    var id: String
    var title: String
    var colorHex: String
}

struct PlanDayColumn: Identifiable, Equatable {
    var id: Date { date }
    var date: Date
    var isToday: Bool
    var loadMinutes: Int
    var capacityMinutes: Int
    var flags: [PlanFlag]
    var busy: [PlanBusyItem]
    var cards: [PlanCard]

    var isOverCapacity: Bool { loadMinutes > capacityMinutes }
    var loadFraction: Double { capacityMinutes > 0 ? min(Double(loadMinutes) / Double(capacityMinutes), 1) : 1 }
}

enum PlanWeek {
    static func days(weekStart: Date, calendar: Calendar) -> [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: weekStart)) }
    }

    static func commitment(for session: PlanSession, in commitments: [Commitment]) -> Commitment? {
        commitments.first { $0.owns(session) }
    }

    static func columns(weekStart: Date, commitments: [Commitment], sessions: [PlanSession],
                        busy: [PlanBusyItem], capacityMinutes: Int, now: Date,
                        calendar: Calendar) -> [PlanDayColumn] {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone)
        return days(weekStart: weekStart, calendar: calendar).map { day in
            let visible = sessions.filter { calendar.isDate($0.start, inSameDayAs: day) && $0.state != .moved }
                .sorted { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
            let cards = visible.map { session -> PlanCard in
                let owner = commitment(for: session, in: commitments)
                let style: PlanCard.Style = session.state == .done ? .done : session.state == .missed ? .missed : .planned
                return PlanCard(session: session,
                                title: style == .missed ? "Missed: \(session.title)" : session.title,
                                colorHex: owner.map { PlanPalette.colorHex(for: $0.id) } ?? PlanPalette.neutral,
                                style: style,
                                timeText: "\(session.start.formatted(time)) · \(PlanText.duration(session.minutes))")
            }
            let load = visible.filter { $0.state == .planned || $0.state == .done }.reduce(0) { $0 + $1.minutes }
            let flags = commitments.filter { calendar.isDate($0.mustBeDoneBy, inSameDayAs: day) }
                .map { PlanFlag(id: $0.id, title: $0.title, colorHex: PlanPalette.colorHex(for: $0.id)) }
            let dayBusy = busy.filter { calendar.isDate($0.interval.start, inSameDayAs: day) }
                .sorted { $0.interval.start < $1.interval.start }
            return PlanDayColumn(date: day, isToday: calendar.isDate(day, inSameDayAs: now), loadMinutes: load,
                                 capacityMinutes: capacityMinutes, flags: flags, busy: dayBusy, cards: cards)
        }
    }

    /// Timed events that take up the day: the user's schedule and calendar events that show as busy.
    static func busyItems(scheduleEvents: [ScheduleEvent], exceptions: [ScheduleEventException],
                          externalEvents: [CalendarEventSnapshot], weekStart: Date,
                          calendar: Calendar) -> [PlanBusyItem] {
        var result: [PlanBusyItem] = []
        for day in days(weekStart: weekStart, calendar: calendar) {
            result += CalendarScheduleRules.occurrences(events: scheduleEvents, exceptions: exceptions, on: day,
                                                        calendar: calendar)
                .filter { !$0.event.isAllDay && calendar.isDate($0.startDate, inSameDayAs: day) }
                .map { PlanBusyItem(title: $0.event.title.isEmpty ? "Event" : $0.event.title,
                                    interval: DateInterval(start: $0.startDate, end: max($0.endDate, $0.startDate))) }
        }
        result += externalEvents.filter { !$0.isAllDay && !$0.isFree && !$0.isOwnedSchedule && !$0.isOwnedAnchor }
            .map { PlanBusyItem(title: $0.title.isEmpty ? "Event" : $0.title,
                                interval: DateInterval(start: $0.startDate, end: max($0.endDate, $0.startDate))) }
        return result.sorted { $0.interval.start < $1.interval.start }
    }

    /// Worked minutes per day this week: timed work, or finished sessions when those add up to more.
    static func doneMinutesByDay(weekStart: Date, runs: [WorkRun], sessions: [PlanSession], now: Date,
                                 calendar: Calendar) -> [(day: Date, minutes: Int)] {
        days(weekStart: weekStart, calendar: calendar).map { day in
            let end = calendar.date(byAdding: .day, value: 1, to: day)!
            let worked = runs.reduce(0.0) { total, run in
                let start = max(run.start, day), finish = min(run.end ?? now, end)
                return total + max(0, finish.timeIntervalSince(start))
            }
            let finished = CommitmentPace.doneMinutes(sessions.filter { calendar.isDate($0.start, inSameDayAs: day) })
            return (day, max(Int(worked / 60), finished))
        }
    }
}

// MARK: Placing a session

enum PlanPlacementRules {
    /// Moving a session to another day keeps its time when that time is free, otherwise takes the
    /// day's first free time found the way Later finds one. Nil when nothing fits.
    static func placement(of session: PlanSession, to day: Date, busy: [LaterBusyTime], hours: [DateInterval],
                          now: Date, calendar: Calendar) -> DateInterval? {
        let target = calendar.startOfDay(for: day)
        guard !calendar.isDate(session.start, inSameDayAs: target) else { return nil }
        let others = busy.filter { $0.interval != session.interval }
        let clock = calendar.dateComponents([.hour, .minute], from: session.start)
        if let start = calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: target) {
            let kept = DateInterval(start: start, duration: TimeInterval(session.minutes * 60))
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: target)!
            if kept.start > now, kept.end <= dayEnd,
               !others.contains(where: { $0.interval.start < kept.end && kept.start < $0.interval.end }) {
                return kept
            }
        }
        return firstFreeSlot(on: target, minutes: session.minutes, busy: others, hours: hours, now: now,
                             calendar: calendar)
    }

    /// The day's first free time for a session of this length, inside the hours Later uses.
    static func firstFreeSlot(on day: Date, minutes: Int, busy: [LaterBusyTime], hours: [DateInterval],
                              now: Date, calendar: Calendar) -> DateInterval? {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        let dayHours = hours.compactMap { hour -> DateInterval? in
            let from = max(hour.start, start), to = min(hour.end, end)
            return to > from ? DateInterval(start: from, end: to) : nil
        }
        let found = SmartLaterRules.suggestions(minutes: minutes, now: now, limit: end, busy: busy, hours: dayHours)
        guard !found.isPartial else { return nil }
        return found.slots.first
    }

    /// Length of a session added by hand: what's still short, in quarter hours, up to an hour.
    static func addedMinutes(for pace: CommitmentPace?) -> Int {
        guard let short = pace?.shortByMinutes, short > 0 else { return 30 }
        return min((max(short, 15) + 14) / 15 * 15, RespreadRules.maximumSessionMinutes)
    }
}

enum PlanLayout {
    static let sectionSpacing: CGFloat = 8
    static let modeSwitchHeight: CGFloat = 30
    static let railRowHeight: CGFloat = 40
    static let runwayCellHeight: CGFloat = 26
    static let nameWidth: CGFloat = 320

    /// Height for the must-be-done-by list above the hour grid: about a third of the space, so the
    /// grid always keeps most of the window.
    static func hoursRailHeight(available: CGFloat) -> CGFloat {
        min(max(available * 0.32, 120), 280)
    }
}

// MARK: Marks in other task lists

/// How a task shows that it's on the must-be-done-by list, in the Dashboard, the deadline column
/// and the sidebar.
struct CommitmentBadge: Equatable {
    var commitmentID: String
    var title: String
    var mustBeDoneBy: Date
    /// Work still uncovered by planned sessions. Nil when on pace.
    var shortByMinutes: Int?
    var isPastDue: Bool

    var label: String? {
        guard let shortByMinutes else { return nil }
        return isPastDue ? "past due · \(PlanText.duration(shortByMinutes)) left"
            : "short by \(PlanText.duration(shortByMinutes))"
    }

    /// One badge per task, keyed by the task's ID and its Reminder ID.
    static func badges(commitments: [Commitment], sessions: [PlanSession], now: Date) -> [String: CommitmentBadge] {
        var result: [String: CommitmentBadge] = [:]
        for commitment in commitments {
            let pace = CommitmentPace.make(for: commitment, sessions: sessions, now: now)
            let behind = pace.isPastDue ? pace.remainingMinutes : pace.shortByMinutes
            let badge = CommitmentBadge(commitmentID: commitment.id, title: commitment.title,
                                        mustBeDoneBy: commitment.mustBeDoneBy,
                                        shortByMinutes: behind > 0 ? behind : nil, isPastDue: pace.isPastDue)
            for key in [commitment.taskID, commitment.reminderID].compactMap({ $0 }) where !key.isEmpty {
                result[key] = badge
            }
        }
        return result
    }
}

// MARK: Runway

/// One day of one commitment on the runway.
struct RunwayCell: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Only finished time: solid.
        case done
        /// Planned time ahead (finished time may be shown with it): tinted.
        case planned
        /// Missed time and nothing planned: orange dashes.
        case missed
        /// Nothing yet, and a session can still be added: "+".
        case open
        /// Before today or after the must-be-done-by day.
        case closed
    }

    var id: Date { day }
    var day: Date
    var kind: Kind
    var doneMinutes: Int
    var plannedMinutes: Int
    var missedMinutes: Int
    var isFlag: Bool
    var isToday: Bool
    var isAfterFlag: Bool

    var text: String {
        switch kind {
        case .done: return "✓ \(PlanText.duration(doneMinutes))"
        case .planned: return PlanText.duration(plannedMinutes)
        case .missed: return PlanText.duration(missedMinutes)
        case .open: return "+"
        case .closed: return ""
        }
    }
}

struct RunwayRow: Identifiable, Equatable {
    var id: String { commitment.id }
    var commitment: Commitment
    var colorHex: String
    var status: PlanRailRow.Status
    var cells: [RunwayCell]

    var isBehind: Bool { status != .onPace }

    var statusText: String {
        switch status {
        case .onPace: return "On pace"
        case .shortBy(let minutes): return "Short by \(PlanText.duration(minutes))"
        case .pastDue(let minutes): return "Past due · \(PlanText.duration(minutes)) left"
        }
    }
}

struct RunwayDayLoad: Identifiable, Equatable {
    var id: Date { day }
    var day: Date
    var minutes: Int
    var isOver: Bool
}

/// Two weeks, every deadline: one row per must-be-done-by item, one column per day.
struct RunwayPresentation: Equatable {
    static let dayCount = 14
    /// More rows than this scroll inside the section.
    static let visibleRows = 8

    var days: [Date]
    var rows: [RunwayRow]
    var load: [RunwayDayLoad]
    var capacityMinutes: Int

    static func make(start: Date, commitments: [Commitment], sessions: [PlanSession], capacityMinutes: Int,
                     now: Date, calendar: Calendar) -> RunwayPresentation {
        let first = calendar.startOfDay(for: start)
        let days = (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
        let today = calendar.startOfDay(for: now)
        // Soonest date first, the order the rail uses.
        let rows = commitments.sorted {
            $0.mustBeDoneBy != $1.mustBeDoneBy ? $0.mustBeDoneBy < $1.mustBeDoneBy : $0.id < $1.id
        }.map { commitment -> RunwayRow in
            let owned = sessions.filter(commitment.owns)
            let flagDay = calendar.startOfDay(for: commitment.mustBeDoneBy)
            let cells = days.map { day -> RunwayCell in
                let onDay = owned.filter { calendar.isDate($0.start, inSameDayAs: day) }
                func minutes(_ state: PlanSession.State) -> Int {
                    state == .done ? CommitmentPace.doneMinutes(onDay)
                        : onDay.filter { $0.state == state }.reduce(0) { $0 + $1.minutes }
                }
                let done = minutes(.done), planned = minutes(.planned), missed = minutes(.missed)
                let afterFlag = day > flagDay
                let kind: RunwayCell.Kind
                if planned > 0 { kind = .planned }
                else if missed > 0 { kind = .missed }
                else if done > 0 { kind = .done }
                else if day >= today && !afterFlag && commitment.taskID != nil { kind = .open }
                else { kind = .closed }
                return RunwayCell(day: day, kind: kind, doneMinutes: done, plannedMinutes: planned,
                                  missedMinutes: missed, isFlag: day == flagDay, isToday: day == today,
                                  isAfterFlag: afterFlag)
            }
            let rail = PlanRail.row(for: commitment, sessions: sessions, now: now, calendar: calendar)
            return RunwayRow(commitment: commitment, colorHex: rail.colorHex, status: rail.status, cells: cells)
        }
        // Only must-be-done-by time counts here; the week below shows everything else.
        let committed = sessions.filter { session in commitments.contains { $0.owns(session) } }
        let load = days.map { day -> RunwayDayLoad in
            let minutes = committed.filter {
                calendar.isDate($0.start, inSameDayAs: day) && ($0.state == .planned || $0.state == .done)
            }.reduce(0) { $0 + $1.minutes }
            return RunwayDayLoad(day: day, minutes: minutes, isOver: minutes > capacityMinutes)
        }
        return RunwayPresentation(days: days, rows: rows, load: load, capacityMinutes: capacityMinutes)
    }
}

// MARK: Sheet choices

enum PlanSheetChoices {
    static let efforts = [30, 60, 120, 240]

    /// Quick dates for the done-by field: this coming Friday, next Monday, a week and two weeks
    /// from today. Each is a day; the deadline is its end.
    static func quickDates(now: Date, calendar: Calendar) -> [(title: String, day: Date)] {
        let today = calendar.startOfDay(for: now)
        func next(_ weekday: Int) -> Date {
            calendar.nextDate(after: today, matching: DateComponents(weekday: weekday), matchingPolicy: .nextTime)!
        }
        return [("Fri", next(6)), ("Next Mon", next(2)),
                ("+1 wk", calendar.date(byAdding: .day, value: 7, to: today)!),
                ("+2 wks", calendar.date(byAdding: .day, value: 14, to: today)!)]
    }

    /// "3 days left · about 1h 20m/day needed", counting today as a working day.
    static func preview(day: Date, effortMinutes: Int, doneMinutes: Int = 0, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: day)).day ?? 0
        let remaining = max(0, effortMinutes - doneMinutes)
        guard days >= 0 else { return "\(PlanText.daysLeft(days)) · \(PlanText.duration(remaining)) left" }
        guard remaining > 0 else { return "\(PlanText.daysLeft(days)) · nothing left to do" }
        let perDay = Int((Double(remaining) / Double(days + 1) / 5).rounded(.up)) * 5
        return "\(PlanText.daysLeft(days)) · about \(PlanText.duration(perDay))/day needed"
    }
}

// MARK: Hours

/// One block on the Plan window's hour grid.
struct PlanHourBlock: Identifiable, Equatable {
    enum Style: Equatable {
        /// A must-be-done-by session that's finished: solid, white text, ✓.
        case done
        /// A must-be-done-by session ahead: tinted with a colored border.
        case planned
        /// A missed session: orange dashes.
        case missed
        /// Any other task's session: neutral grey.
        case neutral
        /// A class, shift or calendar event: grey hatching.
        case event
    }

    var id: String
    var session: PlanSession?
    var title: String
    var start: Date
    var end: Date
    var style: Style
    var colorHex: String
    var timeText: String
    /// Side-by-side placement when blocks overlap.
    var column = 0
    var columnCount = 1

    var isEditable: Bool { session != nil && (style == .planned || style == .missed || style == .neutral) }
}

struct PlanHoursDay: Identifiable, Equatable {
    var id: Date { date }
    var date: Date
    var isToday: Bool
    var loadMinutes: Int
    var flags: [PlanFlag]
    var blocks: [PlanHourBlock]
}

/// The week as hours: the user's day, every session and event, and the must-be-done-by flags.
struct PlanHoursPresentation: Equatable {
    var days: [PlanHoursDay]
    /// Hours shown, from the start of `firstHour` to the end of `lastHour - 1`.
    var firstHour: Int
    var lastHour: Int

    var title: String = ""

    /// The user's day from Active Hours; the whole day means 8 AM to 10 PM. Widened to fit any
    /// block outside it.
    static func hourRange(activeStartMinutes: Int?, activeEndMinutes: Int?, blocks: [PlanHourBlock],
                          calendar: Calendar) -> (first: Int, last: Int) {
        var start = activeStartMinutes ?? 0
        var end = activeEndMinutes ?? 1_439
        if start == 0 && end >= 1_439 || end <= start { start = 8 * 60; end = 22 * 60 - 1 }
        var first = start / 60
        var last = Int((Double(end + 1) / 60).rounded(.up))
        for block in blocks {
            let startHour = calendar.component(.hour, from: block.start)
            let endParts = calendar.dateComponents([.hour, .minute], from: block.end)
            let endHour = (endParts.hour ?? 0) + ((endParts.minute ?? 0) > 0 ? 1 : 0)
            first = min(first, startHour)
            if calendar.isDate(block.start, inSameDayAs: block.end) { last = max(last, endHour) } else { last = 24 }
        }
        return (max(0, first), min(24, max(last, first + 1)))
    }

    static func make(weekStart: Date, commitments: [Commitment], sessions: [PlanSession], busy: [PlanBusyItem],
                     activeStartMinutes: Int?, activeEndMinutes: Int?, now: Date,
                     calendar: Calendar) -> PlanHoursPresentation {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone)
        var all: [PlanHourBlock] = []
        let days = PlanWeek.days(weekStart: weekStart, calendar: calendar).map { day -> PlanHoursDay in
            var blocks: [PlanHourBlock] = sessions.filter {
                calendar.isDate($0.start, inSameDayAs: day) && $0.state != .moved
            }.map { session in
                let owner = PlanWeek.commitment(for: session, in: commitments)
                let style: PlanHourBlock.Style
                switch session.state {
                case .done: style = owner == nil ? .neutral : .done
                case .missed: style = .missed
                default: style = owner == nil ? .neutral : .planned
                }
                return PlanHourBlock(
                    id: session.id, session: session,
                    title: style == .missed ? "Missed: \(session.title)" : style == .done ? "✓ \(session.title)" : session.title,
                    start: session.start, end: session.end, style: style,
                    colorHex: owner.map { PlanPalette.colorHex(for: $0.id) } ?? PlanPalette.neutral,
                    timeText: "\(session.start.formatted(time)) · \(PlanText.duration(session.minutes))")
            }
            blocks += busy.filter { calendar.isDate($0.interval.start, inSameDayAs: day) }.enumerated().map { index, item in
                PlanHourBlock(id: "event-\(item.title)-\(item.interval.start.timeIntervalSinceReferenceDate)-\(index)",
                              session: nil, title: item.title, start: item.interval.start, end: item.interval.end,
                              style: .event, colorHex: PlanPalette.neutral,
                              timeText: "\(item.interval.start.formatted(time))–\(item.interval.end.formatted(time))")
            }
            let columns = CalendarGridRules.columns(blocks.map { ($0.id, DateInterval(start: $0.start, end: max($0.end, $0.start))) })
            for index in blocks.indices {
                if let placement = columns[blocks[index].id] {
                    blocks[index].column = placement.0
                    blocks[index].columnCount = placement.1
                }
            }
            blocks.sort { $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id }
            all += blocks
            let load = sessions.filter {
                calendar.isDate($0.start, inSameDayAs: day) && ($0.state == .planned || $0.state == .done)
            }.reduce(0) { $0 + $1.minutes }
            let flags = commitments.filter { calendar.isDate($0.mustBeDoneBy, inSameDayAs: day) }
                .map { PlanFlag(id: $0.id, title: $0.title, colorHex: PlanPalette.colorHex(for: $0.id)) }
            return PlanHoursDay(date: day, isToday: calendar.isDate(day, inSameDayAs: now), loadMinutes: load,
                                flags: flags, blocks: blocks)
        }
        let range = hourRange(activeStartMinutes: activeStartMinutes, activeEndMinutes: activeEndMinutes,
                              blocks: all, calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let format = Date.FormatStyle(timeZone: calendar.timeZone).month(.abbreviated).day()
        return PlanHoursPresentation(days: days, firstHour: range.first, lastHour: range.last,
                                     title: "Week of \(weekStart.formatted(format)) – \(end.formatted(format))")
    }

    /// Where a dragged block lands: whole days across, quarter hours down, kept inside its day.
    static func moved(_ block: PlanHourBlock, days: Int, minutes: Double, calendar: Calendar) -> DateInterval {
        CalendarGridRules.moved(DateInterval(start: block.start, end: block.end), days: days, minutes: minutes,
                                calendar: calendar)
    }

    /// A block's new length after dragging its bottom edge, in quarter hours, at least 15 minutes.
    static func resized(_ block: PlanHourBlock, minutes: Double, calendar: Calendar) -> DateInterval {
        CalendarGridRules.resized(DateInterval(start: block.start, end: block.end), top: false, minutes: minutes,
                                  calendar: calendar)
    }

    /// The time at a point in a day column, snapped to quarter hours.
    static func time(on day: Date, offsetMinutes: Double, firstHour: Int, calendar: Calendar) -> Date {
        CalendarGridRules.date(on: day, minute: Double(firstHour * 60) + offsetMinutes, calendar: calendar)
    }
}

// MARK: Compact list

/// One must-be-done-by item as a small chip: the essentials only.
struct CompactCommitmentChip: Identifiable, Equatable {
    enum Status: Equatable {
        case pastDue
        /// Short by this many minutes; clicking re-spreads.
        case short(Int)
        case onPace
    }

    var id: String { row.id }
    var row: PlanRailRow
    var daysText: String
    var isLate: Bool
    var progress: Double
    var status: Status
    /// Full name and date, for hover and VoiceOver.
    var help: String

    var statusText: String {
        switch status {
        case .pastDue: return "Past due"
        case .short(let minutes): return "−\(PlanText.compactDuration(minutes)) ↻"
        case .onPace: return "✓ pace"
        }
    }

    static func make(_ row: PlanRailRow, calendar: Calendar) -> CompactCommitmentChip {
        let days = row.daysLeft
        let daysText = days < 0 ? "\(-days)d over" : days == 0 ? "today" : "\(days)d"
        let status: Status
        switch row.status {
        case .pastDue: status = .pastDue
        case .shortBy(let minutes): status = .short(minutes)
        case .onPace: status = .onPace
        }
        let date = row.commitment.mustBeDoneBy.formatted(
            Date.FormatStyle(timeZone: calendar.timeZone).weekday(.abbreviated).month(.abbreviated).day())
        return CompactCommitmentChip(row: row, daysText: daysText, isLate: days < 0, progress: row.pace.percentDone ?? 0,
                                     status: status, help: "\(row.title) · must be done by \(date) · \(row.detailText)")
    }
}

extension PlanText {
    /// "1h30", "1h", "45m": the shortest form, for chips.
    static func compactDuration(_ minutes: Int) -> String {
        let value = max(minutes, 0), hours = value / 60, rest = value % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h\(String(format: "%02d", rest))"
    }
}
