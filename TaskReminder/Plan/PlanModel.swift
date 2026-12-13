import Foundation
import SwiftUI
import Combine

enum PlanDisplayMode: String, CaseIterable {
    case spread = "Spread"
    case hours = "Hours"

    static let storageKey = "plan.displayMode"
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
    /// Two weeks from the shown week's Monday: only must-be-done-by items and their sessions.
    var runway: RunwayPresentation? = nil
    /// The shown week as hours, for the Hours view.
    var hours: PlanHoursPresentation? = nil
    /// Tasks offered when adding on the hour grid: must-be-done-by items first.
    var addChoices: [PlanTaskChoice] = []
    /// Unmarked tasks offered to mark, under the must-be-done-by rows.
    var suggestions: [PlanSuggestion] = []
    var suggestionSettings = SuggestionSettings()

    static func make(now: Date, weekStart: Date, plans: [LongTermPlan], tasks: [TaskItem],
                     preferences: CommitmentPreferences = CommitmentPreferences(),
                     blocks: [DailyPlanBlock], anchors: [LongTermAnchor], busy: [PlanBusyItem],
                     runs: [WorkRun], capacityMinutes: Int, activeStartMinutes: Int? = nil,
                     activeEndMinutes: Int? = nil, calendar: Calendar) -> PlanSnapshot {
        let commitments = CommitmentProvider.commitments(plans: plans, tasks: tasks, preferences: preferences,
                                                         now: now, calendar: calendar)
        let sessions = PlanSessionReader.sessions(blocks: blocks, anchors: anchors, now: now)
        let rows = PlanRail.rows(commitments: commitments, sessions: sessions, now: now, calendar: calendar)
        var snapshot = PlanSnapshot(
            now: now, weekStart: weekStart, commitments: commitments, sessions: sessions,
            nextRows: rows.next, laterRows: rows.later,
            columns: PlanWeek.columns(weekStart: weekStart, commitments: commitments, sessions: sessions,
                                      busy: busy, capacityMinutes: capacityMinutes, now: now, calendar: calendar),
            doneByDay: PlanWeek.doneMinutesByDay(weekStart: weekStart, runs: runs, sessions: sessions, now: now,
                                                 calendar: calendar),
            capacityMinutes: capacityMinutes,
            removed: preferences.removed.map { ($0.key, $0.value) }
                .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending })
        snapshot.runway = RunwayPresentation.make(start: weekStart, commitments: commitments, sessions: sessions,
                                                  capacityMinutes: capacityMinutes, now: now, calendar: calendar)
        snapshot.hours = PlanHoursPresentation.make(weekStart: weekStart, commitments: commitments, sessions: sessions,
                                                    busy: busy, activeStartMinutes: activeStartMinutes,
                                                    activeEndMinutes: activeEndMinutes, now: now, calendar: calendar)
        return snapshot
    }

    func session(id: String?) -> PlanSession? { id.flatMap { id in sessions.first { $0.id == id } } }
    func commitment(for session: PlanSession) -> Commitment? { PlanWeek.commitment(for: session, in: commitments) }
}

struct PlanTaskChoice: Identifiable, Equatable {
    var id: String
    var title: String
    var colorHex: String?

    /// Must-be-done-by tasks first, in list order, then other open tasks by title, at most `limit`.
    static func make(commitments: [Commitment], tasks: [TaskItem], limit: Int = 12) -> [PlanTaskChoice] {
        var seen = Set<String>()
        var result: [PlanTaskChoice] = []
        for commitment in commitments {
            guard let id = commitment.taskID, seen.insert(id).inserted else { continue }
            result.append(PlanTaskChoice(id: id, title: commitment.title, colorHex: PlanPalette.colorHex(for: commitment.id)))
        }
        for task in tasks.filter({ !$0.isCompleted }).sorted(by: {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }) where result.count < limit && seen.insert(task.id).inserted {
            result.append(PlanTaskChoice(id: task.id, title: task.title.isEmpty ? "Untitled task" : task.title, colorHex: nil))
        }
        return result
    }
}

@MainActor
final class PlanWindowModel: ObservableObject {
    @Published var weekStart: Date
    @Published var mode: PlanDisplayMode {
        didSet { defaults.set(mode.rawValue, forKey: PlanDisplayMode.storageKey) }
    }
    private let defaults: UserDefaults
    @Published var selectedSessionID: String?
    @Published var showsLater = false
    @Published var toast: PlanToast?
    @Published var error: String?
    @Published var weekEvents: [CalendarEventSnapshot] = []
    @Published var isWorking = false
    /// The item opened from a mark elsewhere. It's highlighted and scrolled into view.
    @Published var focusedCommitmentID: String?
    /// The home window's section.
    @Published var page: PlanHomePage = .plan
    /// Must be done by as compact chips (marked items only) instead of full rows. Remembered.
    @Published var compactList: Bool {
        didSet { defaults.set(compactList, forKey: Self.compactListKey) }
    }
    static let compactListKey = "plan.mustBeDoneByCompact"
    /// A task waiting for the Mark sheet, from a context menu elsewhere.
    @Published var markingTask: TaskItem?
    let hoursNavigation: CalendarNavigation
    let calendar: Calendar
    private var weekSync: AnyCancellable?

    init(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, defaults: UserDefaults = .standard) {
        self.calendar = calendar
        self.defaults = defaults
        // The last view chosen opens again.
        mode = defaults.string(forKey: PlanDisplayMode.storageKey).flatMap(PlanDisplayMode.init(rawValue:)) ?? .spread
        compactList = defaults.bool(forKey: Self.compactListKey)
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
