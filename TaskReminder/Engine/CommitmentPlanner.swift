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
    /// Sessions made longer: as they were, and as saved.
    var extendedBlocks: [(original: DailyPlanBlock, saved: DailyPlanBlock)] = []

    static func == (lhs: RespreadChange, rhs: RespreadChange) -> Bool {
        lhs.commitmentID == rhs.commitmentID &&
            lhs.movedBlocks.map(\.id) == rhs.movedBlocks.map(\.id) &&
            lhs.movedBlocks.map(\.state) == rhs.movedBlocks.map(\.state) &&
            lhs.movedAnchors == rhs.movedAnchors && lhs.addedBlocks == rhs.addedBlocks &&
            lhs.unplacedMinutes == rhs.unplacedMinutes &&
            lhs.extendedBlocks.map(\.saved) == rhs.extendedBlocks.map(\.saved)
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
        for growth in proposal.extended {
            guard case .block(let id) = growth.session.source, let current = plan.scheduledBlock(id: id),
                  current.state == .pending else {
                return fail("A planned session has changed. Nothing was moved.")
            }
            var longer = current
            longer.durationMinutes += growth.extraMinutes
            if let error = plan.editCalendarBlock(longer, replacing: current, tasks: open) { return fail(error) }
            guard let saved = plan.scheduledBlock(id: id) else {
                return fail("The longer session could not be saved. Try again.")
            }
            change.extendedBlocks.append((current, saved))
        }
        return .success(change)
    }

    /// Removes the added sessions and puts each moved session back as it was. Returns a message
    /// for anything that changed since and was left alone.
    @discardableResult
    func undo(_ change: RespreadChange) -> String? {
        var problems: [String] = []
        for (original, saved) in change.extendedBlocks.reversed() {
            if let error = plan.revertCalendarBlock(saved, to: original) { problems.append(error) }
        }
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
        let wasKept = preferences.value.marked.contains(rid)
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
                if !wasKept { $0.marked.remove(rid) }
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
                if !previous.marked.contains(reminderID) { $0.marked.remove(reminderID) }
            }
            return nil
        }
    }

    /// Changes the date, effort and name the Plan window uses. Saved only in TaskReminder: a task
    /// keeping its Reminders date keeps the effort and name as local choices; a new date (or an
    /// item that already has a plan) is saved as its target-date plan. Returns Undo.
    func edit(_ commitment: Commitment, title: String, day: Date, effortMinutes: Int,
              tasks: [TaskItem]) -> Result<() -> String?, LaterError> {
        let rid = commitment.reminderID
        let task = tasks.first { $0.reminderID == rid || $0.id == commitment.taskID }
        let oldPlan = store.plans.first { $0.reminderID == rid }
        let previous = preferences.value
        // The task's own estimate stays the effort unless it was changed.
        let effort: Int? = task.map { $0.durationMinutes == effortMinutes } == true ? nil : effortMinutes
        let keepsRemindersDate = oldPlan == nil && commitment.remindersDueDate.map {
            calendar.isDate($0, inSameDayAs: day)
        } == true
        func restorePreferences() {
            preferences.update {
                $0.titles[rid] = previous.titles[rid]
                $0.efforts[rid] = previous.efforts[rid]
                $0.removed[rid] = previous.removed[rid]
                if !previous.marked.contains(rid) { $0.marked.remove(rid) }
            }
        }
        if keepsRemindersDate {
            preferences.setTitle(title, for: rid, taskTitle: task?.title)
            preferences.update {
                $0.efforts[rid] = effort
                $0.marked.insert(rid)
                $0.removed[rid] = nil
            }
            return .success({ restorePreferences(); return nil })
        }
        // Keep an exact time when the day doesn't change.
        let date = calendar.isDate(day, inSameDayAs: commitment.mustBeDoneBy) ? commitment.mustBeDoneBy
            : DeadlineColumnRules.cutoff(for: .through(day, hasTime: false), now: day, calendar: calendar)
        let planTask = task ?? TaskItem(id: rid, title: oldPlan?.title ?? commitment.title, reminderID: rid,
                                        reminderListIdentifier: oldPlan?.taskTypeListIdentifier,
                                        reminderListName: oldPlan?.taskTypeListName)
        guard let saved = store.saveTargetPlan(for: planTask, by: date, effortMinutes: effort, now: nowProvider()) else {
            return .failure(LaterError(store.calendarError ?? "The changes couldn't be saved."))
        }
        preferences.setTitle(title, for: rid, taskTitle: task?.title ?? oldPlan?.title)
        preferences.update {
            $0.marked.insert(rid)
            $0.efforts[rid] = nil
            $0.removed[rid] = nil
        }
        return .success({ [store] in
            restorePreferences()
            if let oldPlan { return store.restorePlan(oldPlan) ? nil : "The previous date couldn't be restored." }
            return store.deletePlanWithoutAnchors(id: saved.id) ? nil : "The previous date couldn't be restored."
        })
    }

    /// Effort for one item, stored locally. A plan keeps it on the plan; a task with only a
    /// Reminders due date keeps it as a local choice. Returns Undo.
    func setEffort(_ commitment: Commitment, minutes: Int) -> Result<() -> String?, LaterError> {
        let rid = commitment.reminderID
        if let planID = commitment.planID {
            let old = store.plans.first { $0.id == planID }?.effortMinutes
            guard store.setPlanEffort(planID: planID, minutes: minutes, now: nowProvider()) else {
                return .failure(LaterError(store.calendarError ?? "The effort couldn't be saved."))
            }
            return .success({ [store] in
                store.setPlanEffort(planID: planID, minutes: old) ? nil : "The previous effort couldn't be restored."
            })
        }
        let old = preferences.value.efforts[rid]
        let wasMarked = preferences.value.marked.contains(rid)
        preferences.update {
            $0.efforts[rid] = minutes
            $0.marked.insert(rid)
        }
        return .success({ [preferences] in
            preferences.update {
                $0.efforts[rid] = old
                if !wasMarked { $0.marked.remove(rid) }
            }
            return nil
        })
    }

    /// Removes a long-term focus block, including its calendar event. Returns Undo, which puts the
    /// block back as it was.
    func deleteAnchor(id: UUID) -> Result<() -> String?, LaterError> {
        guard let anchor = store.anchors.first(where: { $0.id == id }) else {
            return .failure(LaterError("This focus block changed. Select it again."))
        }
        guard ![.started, .valid, .completed].contains(anchor.state) else {
            return .failure(LaterError("Finished or running focus blocks stay as a record."))
        }
        guard store.deleteAnchor(anchor) else {
            return .failure(LaterError(store.calendarError ?? "The focus block couldn't be removed."))
        }
        return .success({ [store] in
            // A fresh identity gets its own calendar event, so a delete still waiting to reach the
            // calendar can't swallow the restore.
            var restored = anchor
            restored.id = UUID()
            restored.stableIdentity = "taskreminder://long-term-anchor/\(restored.id.uuidString)"
            restored.calendarEventID = nil
            return store.saveAnchor(restored) ? nil : (store.calendarError ?? "The focus block couldn't be put back.")
        })
    }

    // MARK: Runway

    /// Removes a commitment's planned sessions on one day: Plan Today sessions and long-term
    /// focus blocks. Running or finished ones stay. Returns Undo.
    func clearPlanned(_ commitment: Commitment, on day: Date, tasks: [TaskItem]) -> Result<() -> String?, LaterError> {
        let open = tasks.flatMap { [$0] + $0.steps }
        let targets = sessions.filter {
            commitment.owns($0) && $0.state == .planned && calendar.isDate($0.start, inSameDayAs: day)
        }
        guard !targets.isEmpty else { return .failure(LaterError("Nothing planned that day.")) }
        var removedBlocks: [DailyPlanBlock] = []
        var anchorUndos: [() -> String?] = []
        var problems: [String] = []
        for session in targets {
            switch session.source {
            case .block(let id):
                guard let block = plan.scheduledBlock(id: id), block.state == .pending else { continue }
                if let error = plan.editCalendarBlock(nil, replacing: block, tasks: open) { problems.append(error) }
                else { removedBlocks.append(block) }
            case .anchor(let id):
                switch deleteAnchor(id: id) {
                case .success(let undo): anchorUndos.append(undo)
                case .failure(let error): problems.append(error.message)
                }
            }
        }
        guard !removedBlocks.isEmpty || !anchorUndos.isEmpty else {
            return .failure(LaterError(problems.first ?? "Those sessions have started. Nothing was removed."))
        }
        return .success({ [plan] in
            let failed = removedBlocks.filter { plan.restoreCalendarBlock($0) != nil }.count
                + anchorUndos.compactMap { $0() }.count
            return failed == 0 ? nil : "\(failed) session\(failed == 1 ? "" : "s") couldn't be put back."
        })
    }

    /// Adds a session for the commitment in the day's first free time, found the way Later finds
    /// one. Returns Undo.
    func addSession(_ commitment: Commitment, on day: Date, minutes: Int, busy: [LaterBusyTime],
                    hours: [DateInterval], tasks: [TaskItem]) -> Result<() -> String?, LaterError> {
        let open = tasks.flatMap { [$0] + $0.steps }.filter { !$0.isCompleted }
        guard let task = open.first(where: { $0.id == commitment.taskID }) else {
            return .failure(LaterError("This task is no longer available."))
        }
        guard let slot = PlanPlacementRules.firstFreeSlot(on: day, minutes: minutes, busy: busy, hours: hours,
                                                          now: nowProvider(), calendar: calendar) else {
            return .failure(LaterError("No free \(PlanText.duration(minutes)) left that day."))
        }
        let block = DailyPlanBlock(task: task, startDate: slot.start, durationMinutes: minutes)
        if let error = plan.editCalendarBlock(block, replacing: nil, tasks: open) { return .failure(LaterError(error)) }
        guard let saved = plan.scheduledBlock(id: block.id) else {
            return .failure(LaterError("The session could not be saved. Try again."))
        }
        return .success({ [plan] in plan.revertCalendarBlock(saved, to: nil) })
    }

    // MARK: Marking

    /// What the Mark sheet starts with for a task: its Reminders due date (or a week from now) and
    /// its own estimate.
    func markDraft(for task: TaskItem) -> Commitment {
        let due = DeadlineColumnRules.deadline(for: task, calendar: calendar)
        let fallback = DeadlineColumnRules.cutoff(
            for: .through(calendar.date(byAdding: .day, value: 7, to: nowProvider())!, hasTime: false),
            now: nowProvider(), calendar: calendar)
        return Commitment(id: "task:\(task.id)", source: .dueDate,
                          title: preferences.value.titles[task.reminderID] ?? task.title, taskID: task.id,
                          reminderID: task.reminderID, mustBeDoneBy: due ?? fallback, remindersDueDate: due,
                          effortMinutes: task.durationMinutes, sessionTaskIDs: [task.id, task.reminderID])
    }

    /// Puts a task on the must-be-done-by list. Saved only in TaskReminder. Returns Undo.
    func mark(_ task: TaskItem, title: String, day: Date, effortMinutes: Int,
              tasks: [TaskItem]) -> Result<() -> String?, LaterError> {
        edit(markDraft(for: task), title: title, day: day, effortMinutes: effortMinutes,
             tasks: tasks.contains { $0.id == task.id } ? tasks : tasks + [task])
    }

    func isMarked(_ task: TaskItem) -> Bool {
        commitments(tasks: [task]).contains { $0.reminderID == task.reminderID }
    }

    /// Takes a task off the list. A target-date plan is hidden (it can be added back); a marked
    /// task simply stops counting. Returns Undo.
    func unmark(_ commitment: Commitment, tasks: [TaskItem]) -> () -> String? {
        if commitment.planID != nil { return remove(commitment, tasks: tasks) }
        let rid = commitment.reminderID
        let previous = preferences.value
        preferences.update {
            $0.marked.remove(rid)
            if let taskID = commitment.taskID { $0.marked.remove(taskID) }
        }
        return { [preferences] in
            preferences.update { $0.marked = $0.marked.union(previous.marked.intersection([rid, commitment.taskID ?? rid])) }
            return nil
        }
    }

    /// Converts older lists once: items the user touched stay, due-date-only ones drop off.
    func migrateToMarkedOnly() {
        guard preferences.value.version < 2 else { return }
        let touched = Set(plan.plannedCalendarBlocks.filter { $0.label != nil }.map(\.taskID))
        preferences.migrateToMarkedOnly(touched: touched)
    }
}
