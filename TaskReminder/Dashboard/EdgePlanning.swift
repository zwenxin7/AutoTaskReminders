import Combine
import Foundation

/// Plans tasks from the edge panel. Smart Later finds, checks and saves the times.
@MainActor
final class EdgePlanningModel: ObservableObject {
    static let shared = EdgePlanningModel()

    enum Suggestion: Equatable {
        case checking
        case time(DateInterval, isPartial: Bool, detail: String?)
        case unavailable(String)
    }

    struct Choices: Identifiable, Equatable {
        let id = UUID()
        let taskID: String
        /// The session to move, or nil to plan a new one.
        var block: DailyPlanBlock?
    }

    struct Change {
        enum Action {
            case scheduled(LaterChange), removed(DailyPlanBlock)
            /// Moved or resized in the sidebar Calendar.
            case edited(original: DailyPlanBlock, saved: DailyPlanBlock)
            case editedAnchor(original: LongTermAnchor, saved: LongTermAnchor)
            case addedIdea(ReminderSyncEngine.IdeaChange, week: String)
            /// A task created in the sidebar Calendar, then scheduled.
            case addedTask(TaskItem, LaterChange)
            case createdEvent(ScheduleEvent)
            case editedEvent(original: ScheduleEvent, saved: ScheduleEvent)
            case deletedEvent(ScheduleEvent, popsUp: Bool)
        }
        let taskID: String
        let action: Action
    }

    enum Message: Equatable { case notice(String), error(String) }

    @Published private(set) var choices: Choices?
    @Published private(set) var lastChange: Change?
    @Published private(set) var message: Message?
    @Published private(set) var checkingTaskID: String?

    /// Events and new tasks made in the sidebar Calendar. Tests replace these.
    struct Creation {
        var events: @MainActor () -> [ScheduleEvent] = { LongTermStore.shared.scheduleEvents }
        var saveEvent: @MainActor (ScheduleEvent) -> String? = {
            LongTermStore.shared.saveScheduleEvent($0) ? nil : (LongTermStore.shared.calendarError ?? "The event couldn't be saved.")
        }
        var deleteEvent: @MainActor (UUID) -> String? = {
            LongTermStore.shared.deleteScheduleEvent(id: $0) ? nil : (LongTermStore.shared.calendarError ?? "The event couldn't be deleted.")
        }
        var reminders: @MainActor () -> EventReminderStore = { .shared }
        var defaultListID: @MainActor () async -> String? = { try? await ReminderSyncEngine.shared.newTaskLists().defaultID }
        var addTask: @MainActor (NewTaskDraft) async throws -> NewTaskResult = { try await ReminderSyncEngine.shared.addTask($0) }
        var removeTask: @MainActor (TaskItem) async throws -> Void = { try await ReminderSyncEngine.shared.removeAddedTask($0) }
        /// A task without a rating is reviewed later, as the pill's + does.
        var queueReview: @MainActor (TaskItem) -> Void = {
            TaskScheduler.shared.enqueueNewTask($0, reviewAfter: TaskScheduler.classificationSkipInterval)
        }
        var dropReview: @MainActor (String) -> Void = { TaskScheduler.shared.removeFromReview(taskID: $0) }
        /// Why Undo keeps a new task, matching the pill.
        var keepsTask: @MainActor (TaskItem) -> String? = { task in
            if MiniProgressController.shared.hasMiniWindow(for: task.id) { return "This task has started, so it was kept." }
            if FocusStore.shared.containsAnywhere(task.id) { return "This task is in Focus, so it was kept." }
            return nil
        }
    }

    let coordinator: SmartLaterCoordinator
    var creation = Creation()
    /// Set by Ideas, so the panel has one Undo.
    var undoIdea: (@MainActor (ReminderSyncEngine.IdeaChange) async throws -> Void)?
    private let times = SmartLaterModel()
    private let calendarHealth: @MainActor () -> CapabilityHealth
    private let isReady: @MainActor () -> Bool
    private let planDidChange: @MainActor () -> Void
    private var subscription: AnyCancellable?

    init(coordinator: SmartLaterCoordinator? = nil,
         calendarHealth: @escaping @MainActor () -> CapabilityHealth = { AppHealthState.shared.calendar },
         isReady: @escaping @MainActor () -> Bool = {
             AppHealthState.shared.canUseLocalData && AppHealthState.shared.hasReminderSnapshot
         },
         // Sets the reminder timer for the new time, as Calendar does.
         planDidChange: @escaping @MainActor () -> Void = { TaskScheduler.shared.evaluateNow() }) {
        self.coordinator = coordinator ?? .shared
        self.calendarHealth = calendarHealth
        self.isReady = isReady
        self.planDidChange = planDidChange
        subscription = times.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: Finding a time

    var events: [CalendarEventSnapshot] { calendarHealth().isUsable ? times.events : [] }

    var calendarFailed: Bool {
        if case .failed = calendarState { return true }
        return false
    }

    private var calendarState: SmartLaterModel.CalendarState {
        let health = calendarHealth()
        guard !health.isUsable else { return times.calendarState }
        switch health {
        case .starting, .syncing: return .loading
        default: return .failed
        }
    }

    /// Never asks for Calendar access.
    func refresh() async {
        guard calendarHealth().isUsable else { return }
        await times.refresh(coordinator)
    }

    func suggestions(for request: LaterRequest) -> LaterSuggestions {
        guard case .ready = calendarState else { return LaterSuggestions() }
        return times.suggestions(for: request, coordinator)
    }

    func suggestion(for taskID: String) -> Suggestion {
        guard checkingTaskID != taskID else { return .checking }
        guard let request = suggestedRequest(for: taskID) else { return .unavailable("This task is no longer available.") }
        return suggestion(for: request)
    }

    /// The next free time for this exact session, however long ago it was missed.
    func freeTime(moving block: DailyPlanBlock) -> (suggestion: Suggestion, request: LaterRequest?) {
        guard checkingTaskID != block.taskID else { return (.checking, nil) }
        guard let request = coordinator.request(forTaskID: block.taskID, moving: block) else {
            return (.unavailable("This task is no longer available."), nil)
        }
        return (suggestion(for: request), request)
    }

    private func suggestion(for request: LaterRequest) -> Suggestion {
        switch calendarState {
        case .loading: return .checking
        case .failed: return .unavailable("Your calendar couldn't be checked.")
        case .ready:
            let found = times.suggestions(for: request, coordinator)
            guard let slot = found.slots.first else {
                return .unavailable(coordinator.hasUpcomingDeadline(request)
                    ? "No free time before the deadline." : "No free time in the next 7 days.")
            }
            return .time(slot, isPartial: found.isPartial, detail: times.notice(for: request, found, coordinator))
        }
    }

    /// Like Later, this moves a missed session so the app doesn't ask about it again.
    private func suggestedRequest(for taskID: String) -> LaterRequest? {
        coordinator.request(forTaskID: taskID, moving: coordinator.missedSession(for: taskID))
    }

    // MARK: Saving

    /// Plans the time shown, after checking the calendar again.
    @discardableResult
    func plan(_ slot: DateInterval, for taskID: String) async -> Bool {
        guard let request = suggestedRequest(for: taskID) else {
            fail("This task is no longer available.")
            return false
        }
        return await schedule(slot, for: request, isSuggested: true)
    }

    /// Times you choose yourself may overlap other plans.
    @discardableResult
    func schedule(_ slot: DateInterval, for request: LaterRequest, isSuggested: Bool) async -> Bool {
        guard checkingTaskID == nil else { return false }
        checkingTaskID = request.taskID
        defer { checkingTaskID = nil }
        message = nil
        var saved: LaterChange?
        let save: () -> String? = { [self] in
            guard isReady() else { return Self.notReady }
            switch coordinator.schedule(slot, for: request, edits: []) {
            case .success(let change): saved = change; return nil
            case .failure(let error): return error.message
            }
        }
        let error = isSuggested ? await times.confirm(slot, for: request, coordinator, save: save) : save()
        guard let saved else {
            fail(error ?? "The new time could not be saved. Try again.")
            return false
        }
        finish(Change(taskID: saved.saved.taskID, action: .scheduled(saved)))
        return true
    }

    // MARK: Creating in the sidebar Calendar

    static let newItemID = "new-calendar-item"

    /// Schedules an existing task at a time chosen by dragging. The deadline doesn't change.
    @discardableResult
    func scheduleTask(_ taskID: String, at slot: DateInterval) async -> Bool {
        guard let request = coordinator.request(forTaskID: taskID) else {
            fail("This task is no longer available."); return false
        }
        return await schedule(slot, for: request, isSuggested: false)
    }

    /// Adds a task to Apple Reminders, then schedules it. If scheduling fails, the task stays.
    @discardableResult
    func addTaskAndSchedule(_ title: String, at slot: DateInterval) async -> Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard checkingTaskID == nil, !name.isEmpty else { return false }
        guard isReady() else { fail(Self.notReady); return false }
        checkingTaskID = Self.newItemID
        message = nil
        var draft = NewTaskDraft(title: name, listID: await creation.defaultListID())
        draft.durationMinutes = Int((slot.duration / 60).rounded())
        let added: NewTaskResult
        do { added = try await creation.addTask(draft) } catch {
            checkingTaskID = nil
            fail((error as? NewTaskError)?.errorDescription ?? "Couldn't add this to Apple Reminders. (\(error.localizedDescription))")
            return false
        }
        creation.queueReview(added.task)
        checkingTaskID = nil
        guard let request = coordinator.request(forTaskID: added.task.id) else {
            fail("The task was added, but its time couldn't be saved. Schedule it again."); return false
        }
        switch coordinator.schedule(slot, for: request, edits: []) {
        case .success(let change):
            finish(Change(taskID: added.task.id, action: .addedTask(added.task, change)))
            return true
        case .failure(let error):
            fail("The task was added, but its time couldn't be saved. \(error.message)")
            return false
        }
    }

    /// Saves an event that pops up when it starts.
    @discardableResult
    func createEvent(_ title: String, at slot: DateInterval) -> Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard checkingTaskID == nil, !name.isEmpty else { return false }
        let event = ScheduleEvent(title: name, startDate: slot.start, endDate: slot.end)
        if let error = creation.saveEvent(event) { fail(error); return false }
        creation.reminders().add(event.id)
        finish(Change(taskID: event.id.uuidString, action: .createdEvent(event)))
        return true
    }

    /// Moves or resizes one of TaskReminder's own one-time events.
    @discardableResult
    func editEvent(_ id: UUID, from original: DateInterval, to interval: DateInterval) -> Bool {
        guard checkingTaskID == nil else { return false }
        guard let current = creation.events().first(where: { $0.id == id }), current.recurrence == .none,
              current.startDate == original.start, current.endDate == original.end else {
            fail("This event has changed. Try again."); return false
        }
        var saved = current
        saved.startDate = interval.start; saved.endDate = interval.end; saved.updatedAt = Date()
        if let error = creation.saveEvent(saved) { fail(error); return false }
        finish(Change(taskID: id.uuidString, action: .editedEvent(original: current, saved: saved)))
        return true
    }

    @discardableResult
    func deleteEvent(_ id: UUID) -> Bool {
        guard checkingTaskID == nil else { return false }
        guard let event = creation.events().first(where: { $0.id == id }), event.recurrence == .none else {
            fail("This event can't be deleted here."); return false
        }
        if let error = creation.deleteEvent(id) { fail(error); return false }
        let popsUp = creation.reminders().includes(id)
        creation.reminders().remove(id)
        finish(Change(taskID: id.uuidString, action: .deletedEvent(event, popsUp: popsUp)))
        return true
    }

    private func undoAddedTask(_ task: TaskItem, _ change: LaterChange) {
        if let error = coordinator.undo(change) { return finishUndo(error) }
        if let reason = creation.keepsTask(task) { return finishUndo(nil, notice: "Removed its time. \(reason)") }
        checkingTaskID = task.id
        Task {
            var failure: String?
            do {
                try await creation.removeTask(task)
                creation.dropReview(task.id)
            } catch {
                failure = "Removed its time, but kept the task. " +
                    ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            checkingTaskID = nil
            finishUndo(failure)
        }
    }

    private func undoEvent(_ action: Change.Action) -> String? {
        switch action {
        case .createdEvent(let event):
            if let error = creation.deleteEvent(event.id) { return error }
            creation.reminders().remove(event.id)
        case .editedEvent(let original, let saved):
            guard let current = creation.events().first(where: { $0.id == saved.id }),
                  current.startDate == saved.startDate, current.endDate == saved.endDate else {
                return "This event has changed, so it can't be undone."
            }
            return creation.saveEvent(original)
        case .deletedEvent(let event, let popsUp):
            if let error = creation.saveEvent(event) { return error }
            if popsUp { creation.reminders().add(event.id) }
        default: break
        }
        return nil
    }

    /// Times chosen by hand may overlap other plans.
    @discardableResult
    func edit(_ block: DailyPlanBlock, to interval: DateInterval) -> Bool {
        guard checkingTaskID == nil else { return false }
        guard isReady() else { fail(Self.notReady); return false }
        switch coordinator.edit(block, to: interval) {
        case .success(let saved):
            finish(Change(taskID: block.taskID, action: .edited(original: block, saved: saved)))
            return true
        case .failure(let error):
            fail(error.message)
            return false
        }
    }

    @discardableResult
    func edit(_ anchor: LongTermAnchor, to interval: DateInterval) -> Bool {
        guard checkingTaskID == nil else { return false }
        guard isReady() else { fail(Self.notReady); return false }
        switch coordinator.editAnchor(anchor, to: interval) {
        case .success(let saved):
            finish(Change(taskID: anchor.reminderID, action: .editedAnchor(original: anchor, saved: saved)))
            return true
        case .failure(let error):
            fail(error.message)
            return false
        }
    }

    func remove(_ block: DailyPlanBlock) {
        guard checkingTaskID == nil else { return }
        guard isReady() else { return fail(Self.notReady) }
        if let error = coordinator.remove(block) { return fail(error) }
        finish(Change(taskID: block.taskID, action: .removed(block)))
    }

    /// Undoes only the last change made here.
    func undo() {
        guard checkingTaskID == nil, let change = lastChange else { return }
        guard isReady() else { message = .error(Self.notReady); return }
        lastChange = nil
        let error: String?
        switch change.action {
        case .scheduled(let value): error = coordinator.undo(value)
        case .removed(let block): error = coordinator.restore(block)
        case .edited(let original, let saved): error = coordinator.revert(saved, to: original)
        case .editedAnchor(let original, let saved): error = coordinator.restoreAnchor(saved, to: original)
        case .addedIdea(let idea, _):
            checkingTaskID = change.taskID
            Task {
                var failure: String?
                do { try await undoIdea?(idea) } catch { failure = error.localizedDescription }
                checkingTaskID = nil
                finishUndo(failure)
            }
            return
        case .addedTask(let task, let value):
            undoAddedTask(task, value)
            return
        case .createdEvent, .editedEvent, .deletedEvent:
            error = undoEvent(change.action)
        }
        finishUndo(error)
    }

    func didAddIdea(_ change: ReminderSyncEngine.IdeaChange, week: String) {
        finish(Change(taskID: change.taskID, action: .addedIdea(change, week: week)))
    }

    func report(_ error: String) { fail(error) }
    func clearMessage() { message = nil }

    private func finishUndo(_ error: String?, notice: String = "Undone.") {
        if let error { return fail(error) }
        message = .notice(notice)
        planDidChange()
    }

    private static let notReady = "Tasks are not ready yet. Try again after loading finishes."

    private func finish(_ change: Change) {
        choices = nil
        message = nil
        lastChange = change
        planDidChange()
    }

    private func fail(_ text: String) {
        lastChange = nil
        message = .error(text)
    }

    // MARK: Choosing a time

    func showChoices(for taskID: String, blockID: String? = nil) {
        guard checkingTaskID == nil else { return }
        message = nil
        guard let blockID else {
            choices = Choices(taskID: taskID, block: coordinator.missedSession(for: taskID))
            return
        }
        guard let block = coordinator.session(id: blockID) else {
            return fail("This session has changed. Try again.")
        }
        choices = Choices(taskID: block.taskID, block: block)
    }

    /// Plans another session and leaves the current one alone.
    func showNewSessionChoices(for taskID: String) {
        guard checkingTaskID == nil else { return }
        message = nil
        choices = Choices(taskID: taskID)
    }

    func changeLast() {
        guard case .scheduled(let change)? = lastChange?.action else { return }
        showChoices(for: change.saved.taskID, blockID: change.saved.id)
    }

    func closeChoices() {
        choices = nil
        message = nil
    }

    /// A save already in progress can still finish. Its result appears when the panel opens again.
    func panelDidClose() {
        choices = nil
        lastChange = nil
        message = nil
    }
}
