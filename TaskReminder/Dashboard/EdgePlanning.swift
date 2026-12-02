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
        }
        let taskID: String
        let action: Action
    }

    enum Message: Equatable { case notice(String), error(String) }

    @Published private(set) var choices: Choices?
    @Published private(set) var lastChange: Change?
    @Published private(set) var message: Message?
    @Published private(set) var checkingTaskID: String?

    let coordinator: SmartLaterCoordinator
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
        }
        finishUndo(error)
    }

    func didAddIdea(_ change: ReminderSyncEngine.IdeaChange, week: String) {
        finish(Change(taskID: change.taskID, action: .addedIdea(change, week: week)))
    }

    func report(_ error: String) { fail(error) }
    func clearMessage() { message = nil }

    private func finishUndo(_ error: String?) {
        if let error { return fail(error) }
        message = .notice("Undone.")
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
