import Foundation

/// What one re-spread changed, so it can be undone.
struct RespreadChange: Equatable {
    var commitmentID: String
    /// Plan Today sessions marked moved, with the state each had before.
    var movedBlocks: [(id: String, state: DailyPlanBlock.State)]
    /// Long-term focus blocks marked moved, as they were before.
    var movedAnchors: [LongTermAnchor]
    var addedBlocks: [DailyPlanBlock]
    var unplacedMinutes: Int

    static func == (lhs: RespreadChange, rhs: RespreadChange) -> Bool {
        lhs.commitmentID == rhs.commitmentID &&
            lhs.movedBlocks.map(\.id) == rhs.movedBlocks.map(\.id) &&
            lhs.movedBlocks.map(\.state) == rhs.movedBlocks.map(\.state) &&
            lhs.movedAnchors == rhs.movedAnchors && lhs.addedBlocks == rhs.addedBlocks &&
            lhs.unplacedMinutes == rhs.unplacedMinutes
    }
}

/// Reads commitments and sessions from the existing stores and writes re-spreads back to the
/// store that owns each session. Never writes to Reminders.
@MainActor
final class CommitmentPlanner {
    static let shared = CommitmentPlanner()

    private let plan: DailyPlanManager
    private let store: LongTermStore
    let preferences: CommitmentPreferencesStore
    private let nowProvider: () -> Date
    private let calendar: Calendar

    init(plan: DailyPlanManager = .shared, store: LongTermStore? = nil,
         preferences: CommitmentPreferencesStore = .shared,
         nowProvider: @escaping () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent) {
        self.plan = plan
        self.store = store ?? .shared
        self.preferences = preferences
        self.nowProvider = nowProvider
        self.calendar = calendar
    }

    func commitments(tasks: [TaskItem]) -> [Commitment] {
        CommitmentProvider.commitments(plans: store.plans, tasks: tasks, preferences: preferences.value,
                                       now: nowProvider(), calendar: calendar)
    }

    var sessions: [PlanSession] {
        PlanSessionReader.sessions(blocks: plan.plannedCalendarBlocks, anchors: store.anchors, now: nowProvider())
    }

    func pace(for commitment: Commitment) -> CommitmentPace {
        CommitmentPace.make(for: commitment, sessions: sessions, now: nowProvider())
    }

    func proposal(for commitment: Commitment, busy: [LaterBusyTime], hours: [DateInterval]) -> RespreadPlan {
        RespreadRules.plan(for: commitment, sessions: sessions, busy: busy, hours: hours,
                           now: nowProvider(), calendar: calendar)
    }

    /// Finds free time with Smart Later's rules and applies the re-spread.
    func respread(_ commitment: Commitment, tasks: [TaskItem], later: SmartLaterCoordinator? = nil,
                  events: [CalendarEventSnapshot]) -> Result<RespreadChange, LaterError> {
        let later = later ?? .shared
        let proposal = proposal(for: commitment,
                                busy: later.busyTimes(events: events, through: commitment.mustBeDoneBy),
                                hours: later.reminderHours(through: commitment.mustBeDoneBy))
        return apply(proposal, for: commitment, tasks: tasks)
    }

    /// Marks missed sessions moved, then adds the new sessions. If any write fails, everything
    /// already written is put back.
    func apply(_ proposal: RespreadPlan, for commitment: Commitment,
               tasks: [TaskItem]) -> Result<RespreadChange, LaterError> {
        var change = RespreadChange(commitmentID: commitment.id, movedBlocks: [], movedAnchors: [],
                                    addedBlocks: [], unplacedMinutes: proposal.unplacedMinutes)
        func fail(_ message: String) -> Result<RespreadChange, LaterError> {
            _ = undo(change)
            return .failure(LaterError(message))
        }
        for session in proposal.moved {
            switch session.source {
            case .block(let id):
                guard let current = plan.scheduledBlock(id: id),
                      [.pending, .needsReplan].contains(current.state) else {
                    return fail("A missed session has changed. Nothing was moved.")
                }
                plan.markScheduledState(blockID: id, state: .moved)
                change.movedBlocks.append((id, current.state))
            case .anchor(let id):
                guard let current = store.anchors.first(where: { $0.id == id }),
                      [.planned, .missed, .needsReplan].contains(current.state) else {
                    return fail("A missed focus block has changed. Nothing was moved.")
                }
                var moved = current
                moved.state = .moved
                moved.updatedAt = nowProvider()
                guard store.saveAnchor(moved, projectToCalendar: false) else {
                    return fail("A missed focus block couldn't be updated. Nothing was moved.")
                }
                change.movedAnchors.append(current)
            }
        }
        let open = tasks.flatMap { [$0] + $0.steps }.filter { !$0.isCompleted }
        for session in proposal.added {
            guard let task = open.first(where: { $0.id == session.taskID || $0.reminderID == session.taskID })
                    ?? commitment.taskID.flatMap({ id in open.first { $0.id == id } }) else {
                return fail("This task is no longer available.")
            }
            var block = DailyPlanBlock(task: task, startDate: session.start, durationMinutes: session.minutes)
            block.label = session.title
            if let error = plan.editCalendarBlock(block, replacing: nil, tasks: open) { return fail(error) }
            guard let saved = plan.scheduledBlock(id: block.id) else {
                return fail("The new sessions could not be saved. Try again.")
            }
            change.addedBlocks.append(saved)
        }
        return .success(change)
    }

    /// Removes the added sessions and puts each moved session back as it was. Returns a message
    /// for anything that changed since and was left alone.
    @discardableResult
    func undo(_ change: RespreadChange) -> String? {
        var problems: [String] = []
        for block in change.addedBlocks.reversed() {
            if let error = plan.revertCalendarBlock(block, to: nil) { problems.append(error) }
        }
        for (id, state) in change.movedBlocks where plan.scheduledBlock(id: id)?.state == .moved {
            plan.markScheduledState(blockID: id, state: state)
        }
        for original in change.movedAnchors {
            guard store.anchors.first(where: { $0.id == original.id })?.state == .moved else { continue }
            if !store.saveAnchor(original, projectToCalendar: false) {
                problems.append("A focus block couldn't be restored.")
            }
        }
        return problems.isEmpty ? nil : problems.joined(separator: " ")
    }

    // MARK: Removing, editing and adding back

    /// Takes a commitment off the list. Its Reminder is never changed. Planned sessions stay unless
    /// `deletingPlannedSessions`, which removes its upcoming Plan Today sessions. Returns Undo.
    func remove(_ commitment: Commitment, deletingPlannedSessions: Bool = false,
                tasks: [TaskItem]) -> () -> String? {
        let rid = commitment.reminderID
        let wasKept = preferences.value.kept.contains(rid)
        preferences.remove(reminderID: rid, title: commitment.title)
        var removedBlocks: [DailyPlanBlock] = []
        if deletingPlannedSessions {
            let open = tasks.flatMap { [$0] + $0.steps }
            for session in sessions where commitment.owns(session) && session.state == .planned && session.start > nowProvider() {
                guard case .block(let id) = session.source, let block = plan.scheduledBlock(id: id),
                      block.state == .pending,
                      plan.editCalendarBlock(nil, replacing: block, tasks: open) == nil else { continue }
                removedBlocks.append(block)
            }
        }
        return { [plan, preferences] in
            preferences.update {
                $0.removed[rid] = nil
                if !wasKept { $0.kept.remove(rid) }
            }
            let failed = removedBlocks.filter { plan.restoreCalendarBlock($0) != nil }
            return failed.isEmpty ? nil : "\(failed.count) session\(failed.count == 1 ? "" : "s") couldn't be put back."
        }
    }

    /// Puts a removed item back. A past-due task stays on the list because the user asked for it.
    func addBack(reminderID: String) -> () -> String? {
        let previous = preferences.value
        preferences.addBack(reminderID: reminderID)
        return { [preferences] in
            preferences.update {
                $0.removed[reminderID] = previous.removed[reminderID]
                if !previous.kept.contains(reminderID) { $0.kept.remove(reminderID) }
            }
            return nil
        }
    }

    /// Changes the date, effort and name the Plan window uses. Saved only in TaskReminder: the
    /// date and effort as the task's target-date plan, the name as a local title. Returns Undo.
    func edit(_ commitment: Commitment, title: String, day: Date, effortMinutes: Int,
              tasks: [TaskItem]) -> Result<() -> String?, LaterError> {
        let rid = commitment.reminderID
        let task = tasks.first { $0.reminderID == rid || $0.id == commitment.taskID }
        let oldPlan = store.plans.first { $0.reminderID == rid }
        let oldTitle = preferences.value.titles[rid]
        let wasKept = preferences.value.kept.contains(rid)
        // Keep an exact time when the day doesn't change.
        let date = calendar.isDate(day, inSameDayAs: commitment.mustBeDoneBy) ? commitment.mustBeDoneBy
            : DeadlineColumnRules.cutoff(for: .through(day, hasTime: false), now: day, calendar: calendar)
        let planTask = task ?? TaskItem(id: rid, title: oldPlan?.title ?? commitment.title, reminderID: rid,
                                        reminderListIdentifier: oldPlan?.taskTypeListIdentifier,
                                        reminderListName: oldPlan?.taskTypeListName)
        // The task's own estimate stays the effort unless it was changed.
        let effort: Int? = task.map { $0.durationMinutes == effortMinutes } == true ? nil : effortMinutes
        guard let saved = store.saveTargetPlan(for: planTask, by: date, effortMinutes: effort, now: nowProvider()) else {
            return .failure(LaterError(store.calendarError ?? "The changes couldn't be saved."))
        }
        preferences.setTitle(title, for: rid, taskTitle: task?.title ?? oldPlan?.title)
        preferences.update { $0.kept.insert(rid) }
        return .success({ [store, preferences] in
            preferences.update {
                $0.titles[rid] = oldTitle
                if !wasKept { $0.kept.remove(rid) }
            }
            if let oldPlan { return store.restorePlan(oldPlan) ? nil : "The previous date couldn't be restored." }
            return store.deletePlanWithoutAnchors(id: saved.id) ? nil : "The previous date couldn't be restored."
        })
    }
}
