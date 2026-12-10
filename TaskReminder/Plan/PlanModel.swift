import Foundation
import SwiftUI
import Combine

enum PlanDisplayMode: String, CaseIterable {
    case spread = "Spread"
    case hours = "Hours"
}

/// A short confirmation with an Undo button.
struct PlanToast: Identifiable {
    let id = UUID()
    var message: String
    var undo: (() -> String?)?
}

/// Everything the Plan window shows, built from one snapshot of the stores.
struct PlanSnapshot {
    var now: Date
    var weekStart: Date
    var commitments: [Commitment]
    var sessions: [PlanSession]
    var nextRows: [PlanRailRow]
    var laterRows: [PlanRailRow]
    var columns: [PlanDayColumn]
    var doneByDay: [(day: Date, minutes: Int)]
    var capacityMinutes: Int
    /// Items the user took off the list, by Reminder ID, with their titles. Shown under Add back.
    var removed: [(reminderID: String, title: String)] = []
    /// What to work on next today, for the Up next strip.
    var nextUp: NextUp? = nil

    static func make(now: Date, weekStart: Date, plans: [LongTermPlan], tasks: [TaskItem],
                     preferences: CommitmentPreferences = CommitmentPreferences(),
                     blocks: [DailyPlanBlock], anchors: [LongTermAnchor], busy: [PlanBusyItem],
                     runs: [WorkRun], capacityMinutes: Int, calendar: Calendar) -> PlanSnapshot {
        let commitments = CommitmentProvider.commitments(plans: plans, tasks: tasks, preferences: preferences,
                                                         now: now, calendar: calendar)
        let sessions = PlanSessionReader.sessions(blocks: blocks, anchors: anchors, now: now)
        let rows = PlanRail.rows(commitments: commitments, sessions: sessions, now: now, calendar: calendar)
        return PlanSnapshot(
            now: now, weekStart: weekStart, commitments: commitments, sessions: sessions,
            nextRows: rows.next, laterRows: rows.later,
            columns: PlanWeek.columns(weekStart: weekStart, commitments: commitments, sessions: sessions,
                                      busy: busy, capacityMinutes: capacityMinutes, now: now, calendar: calendar),
            doneByDay: PlanWeek.doneMinutesByDay(weekStart: weekStart, runs: runs, sessions: sessions, now: now,
                                                 calendar: calendar),
            capacityMinutes: capacityMinutes,
            removed: preferences.removed.map { ($0.key, $0.value) }
                .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending })
    }

    func session(id: String?) -> PlanSession? { id.flatMap { id in sessions.first { $0.id == id } } }
    func commitment(for session: PlanSession) -> Commitment? { PlanWeek.commitment(for: session, in: commitments) }
}

@MainActor
final class PlanWindowModel: ObservableObject {
    @Published var weekStart: Date
    @Published var mode: PlanDisplayMode = .spread
    @Published var selectedSessionID: String?
    @Published var showsLater = false
    @Published var toast: PlanToast?
    @Published var error: String?
    @Published var weekEvents: [CalendarEventSnapshot] = []
    @Published var isWorking = false
    /// The item opened from a mark elsewhere. It's highlighted and scrolled into view.
    @Published var focusedCommitmentID: String?
    let hoursNavigation: CalendarNavigation
    let calendar: Calendar
    private var weekSync: AnyCancellable?

    init(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
        weekStart = LongTermPlanningRules.mondayStart(for: now, calendar: calendar)
        hoursNavigation = CalendarNavigation(date: now, mode: .week, calendar: calendar)
        hoursNavigation.showsTasks = false
        // Moving weeks in the Hours toolbar moves the Plan header too.
        weekSync = hoursNavigation.$selectedDate.dropFirst().sink { [weak self] date in
            guard let self else { return }
            let monday = LongTermPlanningRules.mondayStart(for: date, calendar: self.calendar)
            if monday != self.weekStart { self.weekStart = monday }
        }
    }

    func show(weekOf date: Date) {
        weekStart = LongTermPlanningRules.mondayStart(for: date, calendar: calendar)
        hoursNavigation.selectedDate = weekStart
    }

    func moveWeek(_ direction: Int) {
        show(weekOf: calendar.date(byAdding: .day, value: 7 * direction, to: weekStart) ?? weekStart)
    }

    func goToThisWeek() { show(weekOf: Date()) }

    /// Shows one must-be-done-by item: the list is in Spread, which scrolls it into view.
    func focus(commitmentID: String) {
        mode = .spread
        focusedCommitmentID = commitmentID
    }

    func report(_ message: String?, undo: (() -> String?)? = nil) {
        guard let message else { return }
        error = nil
        toast = PlanToast(message: message, undo: undo)
    }

    func fail(_ message: String?) {
        guard let message else { return }
        error = message
    }
}
