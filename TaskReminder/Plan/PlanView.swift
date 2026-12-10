import SwiftUI

/// The live Plan window. Reads the existing stores and writes every change back to the store
/// that owns it, so the Calendar, Dashboard and reminders see the same plan.
struct PlanView: View {
    @ObservedObject var model: PlanWindowModel
    @ObservedObject private var dailyPlan = DailyPlanManager.shared
    @ObservedObject private var store = LongTermStore.shared
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var work = WorkHistoryStore.shared
    @ObservedObject private var focus = FocusStore.shared
    @ObservedObject private var preferences = CommitmentPreferencesStore.shared
    @Environment(\.undoManager) private var undoManager
    @State private var creating = false
    @State private var editing: Commitment?

    private var planner: CommitmentPlanner { .shared }
    private var later: SmartLaterCoordinator { .shared }
    private var calendar: Calendar { model.calendar }
    private var tasks: [TaskItem] { sync.topLevelTasks }

    var body: some View {
        let snapshot = makeSnapshot()
        PlanContentView(snapshot: snapshot, model: model, actions: actions(snapshot)) {
            WeeklyCalendarView(navigation: model.hoursNavigation)
        }
        .task(id: model.weekStart) {
            model.weekEvents = (try? await LongTermCoordinator.shared.calendarEvents(for: model.weekStart)) ?? []
        }
        .onAppear { focus.refreshHistory() }
        .sheet(isPresented: $creating) {
            NewCommitmentSheet(tasks: tasks.filter { task in
                !snapshot.commitments.contains { $0.planID != nil && $0.taskID == task.id }
            }, now: snapshot.now, removed: snapshot.removed, onAddBack: addBack) { choice in
                await create(choice)
            }
        }
        .sheet(item: $editing) { commitment in
            EditCommitmentSheet(commitment: commitment) { title, day, effort in
                edit(commitment, title: title, day: day, effort: effort)
            }
        }
    }

    private func makeSnapshot() -> PlanSnapshot {
        let busy = PlanWeek.busyItems(scheduleEvents: store.scheduleEvents, exceptions: store.scheduleExceptions,
                                      externalEvents: model.weekEvents, weekStart: model.weekStart, calendar: calendar)
        return PlanSnapshot.make(now: Date(), weekStart: model.weekStart, plans: store.plans, tasks: tasks,
                                 preferences: preferences.value, blocks: dailyPlan.plannedCalendarBlocks, anchors: store.anchors, busy: busy,
                                 runs: work.runs, capacityMinutes: PlanCapacity.usualMinutesPerDay(focus.history),
                                 calendar: calendar)
    }

    private func actions(_ snapshot: PlanSnapshot) -> PlanActions {
        PlanActions(
            respread: { row in Task { await respread(row.commitment) } },
            setEffort: { row, minutes in setEffort(row.commitment, minutes) },
            newCommitment: { creating = true },
            edit: { editing = $0 },
            remove: { commitment, deleteSessions in remove(commitment, deletingPlannedSessions: deleteSessions) },
            move: { id, day in move(snapshot.session(id: id), to: day) },
            add: { day, commitment in add(on: day, for: commitment, snapshot: snapshot) },
            markDone: markDone,
            delete: delete,
            undoToast: { toast in
                model.toast = nil
                undoManager?.removeAllActions(withTarget: model)
                model.fail(toast.undo?())
            })
    }

    /// Shows a confirmation with Undo, and lets ⌘Z undo it too.
    private func done(_ message: String, undo: @escaping () -> String?) {
        model.report(message, undo: undo)
        undoManager?.registerUndo(withTarget: model) { model in
            model.toast = nil
            model.fail(undo())
        }
        undoManager?.setActionName(message)
    }

    // MARK: Commitments

    private func respread(_ commitment: Commitment, extraTasks: [TaskItem] = []) async {
        model.isWorking = true
        defer { model.isWorking = false }
        let events = (try? await later.events(through: commitment.mustBeDoneBy)) ?? model.weekEvents
        switch planner.respread(commitment, tasks: tasks + extraTasks, events: events) {
        case .failure(let error):
            model.fail(error.message)
        case .success(let change):
            let minutes = change.addedBlocks.reduce(0) { $0 + $1.durationMinutes }
            var message = change.addedBlocks.isEmpty ? "No free time found before the date"
                : "Added \(change.addedBlocks.count) session\(change.addedBlocks.count == 1 ? "" : "s") · \(PlanText.duration(minutes))"
            if !change.addedBlocks.isEmpty && change.unplacedMinutes > 0 {
                message += " · \(PlanText.duration(change.unplacedMinutes)) didn't fit"
            }
            if change.addedBlocks.isEmpty && change.movedBlocks.isEmpty && change.movedAnchors.isEmpty {
                model.fail(message)
            } else {
                done(message) { planner.undo(change) }
            }
        }
    }

    private func setEffort(_ commitment: Commitment, _ minutes: Int) {
        if let planID = commitment.planID {
            let old = store.plans.first { $0.id == planID }?.effortMinutes
            guard store.setPlanEffort(planID: planID, minutes: minutes) else { return model.fail(store.calendarError ?? "The effort couldn't be saved.") }
            done("Effort set to \(PlanText.duration(minutes))") {
                store.setPlanEffort(planID: planID, minutes: old) ? nil : "The previous effort couldn't be restored."
            }
        } else {
            guard let task = tasks.first(where: { $0.id == commitment.taskID }),
                  let plan = store.saveTargetPlan(for: task, by: commitment.mustBeDoneBy, effortMinutes: minutes) else {
                return model.fail(store.calendarError ?? "The effort couldn't be saved.")
            }
            done("Effort set to \(PlanText.duration(minutes))") {
                store.deletePlanWithoutAnchors(id: plan.id) ? nil : "The previous effort couldn't be restored."
            }
        }
    }

    private func remove(_ commitment: Commitment, deletingPlannedSessions: Bool) {
        let undo = planner.remove(commitment, deletingPlannedSessions: deletingPlannedSessions, tasks: tasks)
        model.selectedSessionID = nil
        done("Removed \(commitment.title) from the list", undo: undo)
    }

    private func addBack(_ reminderID: String) {
        let title = preferences.value.removed[reminderID] ?? "item"
        done("Added \(title) back", undo: planner.addBack(reminderID: reminderID))
    }

    private func edit(_ commitment: Commitment, title: String, day: Date, effort: Int) -> String? {
        switch planner.edit(commitment, title: title, day: day, effortMinutes: effort, tasks: tasks) {
        case .failure(let error): return error.message
        case .success(let undo):
            done("Saved changes to \(title)", undo: undo)
            return nil
        }
    }

    private func create(_ choice: NewCommitmentChoice) async -> String? {
        var task: TaskItem
        switch choice.source {
        case .existing(let existing):
            task = existing
        case .new(let title):
            do {
                let draft = NewTaskDraft(title: title, dueDate: calendar.startOfDay(for: choice.date),
                                         dueDateIsAutomatic: false, durationMinutes: choice.effortMinutes)
                task = try await sync.addTask(draft).task
            } catch {
                return error.localizedDescription
            }
        }
        let deadline = DeadlineColumnRules.cutoff(for: .through(choice.date, hasTime: false), now: choice.date, calendar: calendar)
        // The task's own estimate stays the effort unless it was changed here.
        let effort = choice.effortMinutes == task.durationMinutes ? nil : choice.effortMinutes
        guard let plan = store.saveTargetPlan(for: task, by: deadline, effortMinutes: effort) else {
            return store.calendarError ?? "The must-be-done-by date couldn't be saved."
        }
        // Choosing it here puts back an item that was removed from the list.
        preferences.update { $0.removed[task.reminderID] = nil }
        task.isCompleted = false
        if let commitment = planner.commitments(tasks: tasks + [task]).first(where: { $0.planID == plan.id }) {
            await respread(commitment, extraTasks: [task])
        }
        return nil
    }

    // MARK: Sessions

    private func move(_ session: PlanSession?, to day: Date) {
        guard let session, session.state != .done, session.state != .moved else { return }
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
        guard let interval = PlanPlacementRules.placement(
            of: session, to: day, busy: later.busyTimes(events: model.weekEvents, through: end),
            hours: later.reminderHours(through: end), now: Date(), calendar: calendar) else {
            if !calendar.isDate(session.start, inSameDayAs: day) { model.fail("No free time fits this session that day.") }
            return
        }
        switch session.source {
        case .block(let id):
            guard let block = dailyPlan.scheduledBlock(id: id) else { return model.fail("This session changed. Select it again.") }
            switch later.edit(block, to: interval) {
            case .success(let saved): done("Moved to \(day.formatted(.dateTime.weekday(.wide)))") { later.revert(saved, to: block) }
            case .failure(let error): model.fail(error.message)
            }
        case .anchor(let id):
            guard let anchor = store.anchors.first(where: { $0.id == id }) else { return model.fail("This focus block changed. Select it again.") }
            switch later.editAnchor(anchor, to: interval) {
            case .success(let saved): done("Moved to \(day.formatted(.dateTime.weekday(.wide)))") { later.restoreAnchor(saved, to: anchor) }
            case .failure(let error): model.fail(error.message)
            }
        }
    }

    private func add(on day: Date, for commitment: Commitment, snapshot: PlanSnapshot) {
        guard let task = sync.planningTasks.first(where: { $0.id == commitment.taskID }) else {
            return model.fail("This task is no longer available.")
        }
        let pace = CommitmentPace.make(for: commitment, sessions: snapshot.sessions, now: snapshot.now)
        let minutes = PlanPlacementRules.addedMinutes(for: pace)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
        guard let slot = PlanPlacementRules.firstFreeSlot(
            on: day, minutes: minutes, busy: later.busyTimes(events: model.weekEvents, through: end),
            hours: later.reminderHours(through: end), now: Date(), calendar: calendar) else {
            return model.fail("No free \(PlanText.duration(minutes)) left that day.")
        }
        let block = DailyPlanBlock(task: task, startDate: slot.start, durationMinutes: minutes)
        if let error = dailyPlan.editCalendarBlock(block, replacing: nil, tasks: sync.planningTasks) { return model.fail(error) }
        guard let saved = dailyPlan.scheduledBlock(id: block.id) else { return }
        model.selectedSessionID = "block:\(saved.id)"
        done("Added \(slot.start.formatted(date: .omitted, time: .shortened)) on \(day.formatted(.dateTime.weekday(.wide)))") {
            dailyPlan.revertCalendarBlock(saved, to: nil)
        }
    }

    private func markDone(_ session: PlanSession) {
        switch session.source {
        case .block(let id):
            guard let block = dailyPlan.scheduledBlock(id: id) else { return }
            dailyPlan.markScheduledState(blockID: id, state: .completed)
            done("Marked done") {
                guard dailyPlan.scheduledBlock(id: id)?.state == .completed else { return "This session changed since." }
                dailyPlan.markScheduledState(blockID: id, state: block.state)
                return nil
            }
        case .anchor(let id):
            guard let anchor = store.anchors.first(where: { $0.id == id }) else { return }
            var value = anchor
            value.state = .completed; value.updatedAt = Date()
            guard store.saveAnchor(value, projectToCalendar: false) else { return model.fail(store.calendarError) }
            done("Marked done") { store.saveAnchor(anchor, projectToCalendar: false) ? nil : store.calendarError }
        }
    }

    private func delete(_ session: PlanSession) {
        guard case .block(let id) = session.source, let block = dailyPlan.scheduledBlock(id: id) else { return }
        if let error = later.remove(block) { return model.fail(error) }
        model.selectedSessionID = nil
        done("Session removed") { later.restore(block) }
    }
}
