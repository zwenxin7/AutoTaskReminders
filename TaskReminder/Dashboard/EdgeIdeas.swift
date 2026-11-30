import AppKit
import Combine
import Foundation

/// Saves ideas and adds them to a week from the edge panel. Shares the panel's one Undo with planning.
@MainActor
final class EdgeIdeasModel: ObservableObject {
    static let shared = EdgeIdeasModel()

    enum Prompt: Equatable { case setup, lists(Idea, FocusPeriod), delete(Idea) }

    /// Kept when the panel closes, so nothing typed is lost.
    @Published var draft = ""
    @Published var isTyping = false { didSet { updateHold() } }
    @Published private(set) var prompt: Prompt? { didSet { updateHold() } }
    @Published private(set) var isWorking = false { didSet { updateHold() } }
    @Published private(set) var isMenuOpen = false { didSet { updateHold() } }
    /// Keeps the panel open while something in it is being used.
    @Published private(set) var holdsOpen = false
    /// Shown with the open question. Other errors go in the footer.
    @Published private(set) var error: String?
    /// Chosen when the panel opens, so rows don't move until it closes.
    @Published private(set) var picks: [Idea] = []
    /// Ideas added since the panel opened, with the name of their week.
    @Published private(set) var added: [String: (idea: Idea, week: String)] = [:]

    let sync: ReminderSyncEngine
    let store: IdeasStore
    private let planning: EdgePlanningModel
    private let focus: FocusStore
    private let isReady: @MainActor () -> Bool
    private let nowProvider: () -> Date
    private let calendar: Calendar
    private(set) var isPresented = false
    private var subscriptions = Set<AnyCancellable>()

    init(sync: ReminderSyncEngine? = nil, store: IdeasStore? = nil, planning: EdgePlanningModel? = nil,
         focus: FocusStore? = nil, nowProvider: @escaping () -> Date = { Date() },
         calendar: Calendar = .autoupdatingCurrent,
         isReady: @escaping @MainActor () -> Bool = {
             AppHealthState.shared.canUseLocalData && AppHealthState.shared.hasReminderSnapshot
         }) {
        self.sync = sync ?? .shared
        self.store = store ?? .shared
        self.planning = planning ?? .shared
        self.focus = focus ?? .shared
        self.isReady = isReady
        self.nowProvider = nowProvider
        self.calendar = calendar
        self.planning.undoIdea = { [weak self] change in
            guard let self else { throw IdeaError.unavailable }
            try await undo(change)
        }
        self.sync.$ideas.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        self.store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        self.planning.$choices.filter { $0 != nil }.sink { [weak self] _ in self?.prompt = nil }.store(in: &subscriptions)
        // A menu can extend past the panel. Moving into it isn't leaving the panel.
        for (name, isOpen) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isMenuOpen != (isOpen && self.isPresented) else { return }
                    self.isMenuOpen = isOpen && self.isPresented
                }
            }.store(in: &subscriptions)
        }
    }

    /// Newest first. Added ideas keep their place until the panel closes.
    var rows: [Idea] {
        let current = sync.ideas
        let ids = Set(current.map(\.id))
        return (current + added.values.map(\.idea).filter { !ids.contains($0.id) })
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }
    var count: Int { sync.ideas.count }
    var thisWeek: FocusPeriod { focus.period(.week) }
    var nextWeek: FocusPeriod { focus.period(.week, offset: 1) }
    func weekName(_ period: FocusPeriod) -> String { focus.name(of: period) }
    func taskCount(in listID: String) -> Int {
        sync.allTasks.filter { $0.reminderListIdentifier == listID }.count
    }

    func panelWillOpen() {
        guard !isPresented else { return }
        isPresented = true
        added = [:]
        picks = isReady() && !store.isListMissing &&
            IdeaRules.isQuiet(focus.planner(), weekChoices: focus.choices(in: thisWeek))
            ? IdeaRules.picks(sync.ideas, on: nowProvider(), calendar: calendar) : []
    }

    func panelDidClose() {
        isPresented = false
        isTyping = false
        isMenuOpen = false
        prompt = nil
        error = nil
        picks = []
        added = [:]
    }

    // MARK: Actions

    /// Enter can also be choosing characters in an input method.
    func submit() async {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() { return }
        await saveDraft()
    }

    private func saveDraft() async {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        await work { [self] in
            switch try await sync.addIdea(title: title) {
            // Keep anything typed while this was saving.
            case .added: if draft.trimmingCharacters(in: .whitespacesAndNewlines) == title { draft = "" }
            case .needsSetup: show(.setup)
            }
        }
    }

    /// Nil creates a new list. The idea being typed is saved once the list is ready.
    func setUp(listID: String?) async {
        let isSetUp = await work { [self] in
            try await sync.setUpIdeas(listID: listID)
            prompt = nil
        }
        if isSetUp { await saveDraft() }
    }

    func add(_ idea: Idea, to period: FocusPeriod, listID: String? = nil) async {
        guard added[idea.id] == nil else { return }
        guard listID != nil || store.target != nil else { return show(.lists(idea, period)) }
        await work { [self] in
            let change = try await sync.addIdeaToWeek(idea.id, periodID: period.id, listID: listID)
            prompt = nil
            if isPresented { added[idea.id] = (idea, weekName(period)) }
            planning.didAddIdea(change, week: weekName(period))
        }
    }

    func delete(_ idea: Idea) async {
        await work { [self] in
            try await sync.deleteIdea(idea.id)
            prompt = nil
            picks.removeAll { $0.id == idea.id }
        }
    }

    private func undo(_ change: ReminderSyncEngine.IdeaChange) async throws {
        let restored = try await sync.undoIdea(change)
        added[change.idea.id] = nil
        // Moving it back can change its ID.
        if let index = picks.firstIndex(where: { $0.id == change.idea.id }) { picks[index] = restored }
    }

    func show(_ value: Prompt) {
        // Saving can finish after the panel closes. A question left open would hold it open next time.
        guard isPresented else { return }
        planning.closeChoices()
        error = nil
        prompt = value
    }

    func closePrompt() {
        prompt = nil
        error = nil
    }

    /// Closes the question, then leaves the text field. Returns false when there's nothing to do.
    func handleEscape() -> Bool {
        if prompt != nil { closePrompt() }
        else if isTyping { isTyping = false }
        else { return false }
        return true
    }

    private func report(_ text: String) {
        if prompt == nil { planning.report(text) } else { error = text }
    }

    @discardableResult
    private func work(_ action: () async throws -> Void) async -> Bool {
        guard !isWorking, planning.checkingTaskID == nil else { return false }
        guard isReady() else {
            report("Tasks are not ready yet. Try again after loading finishes.")
            return false
        }
        isWorking = true
        error = nil
        planning.clearMessage()
        defer { isWorking = false }
        do {
            try await action()
            return true
        } catch {
            report(error.localizedDescription)
            return false
        }
    }

    private func updateHold() {
        let value = isTyping || prompt != nil || isWorking || isMenuOpen
        if value != holdsOpen { holdsOpen = value }
    }
}
