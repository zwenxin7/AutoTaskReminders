import Combine
import Foundation

/// A reminder in the Ideas list. It isn't a task until it's added to a week.
struct Idea: Identifiable, Equatable {
    let id: String
    let title: String
    let createdAt: Date

    init(id: String, title: String, createdAt: Date) {
        self.id = id; self.title = title; self.createdAt = createdAt
    }

    init(_ reminder: ReminderSnapshot) {
        self.init(id: reminder.id, title: reminder.title, createdAt: reminder.creationDate ?? .distantPast)
    }
}

enum IdeaRules {
    static let shownWhenQuiet = 3
    /// Today and the next 2 days.
    static let quietDays = 3
    static let maximumWeekPriorities = 3
    static let listTitle = "Ideas"
    static let alternateListTitle = "TaskReminder Ideas"

    /// Nothing is late or due soon, and This Week has room for another priority.
    static func isQuiet(_ planner: FocusPlanner, weekChoices: [String]) -> Bool {
        guard let end = planner.calendar.date(byAdding: .day, value: quietDays, to: planner.today.start) else { return false }
        let isBusy = planner.openTasks.contains { task in planner.deadline(task).map { $0 < end } ?? false }
        let priorities = Set(weekChoices + planner.goalIDs(in: planner.thisWeek)).filter(planner.isOpen)
        return !isBusy && priorities.count < maximumWeekPriorities
    }

    /// Moves through the ideas from oldest to newest, so older ones come up again.
    static func picks(_ ideas: [Idea], on date: Date, calendar: Calendar) -> [Idea] {
        guard !ideas.isEmpty else { return [] }
        let sorted = ideas.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        let count = min(shownWhenQuiet, sorted.count)
        let start = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let day = max(0, calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0)
        return (0..<count).map { sorted[(day * count + $0) % sorted.count] }
    }

    /// Splits the Ideas list from tasks. Steps follow their big task, whichever list they're in.
    static func ideaIDs(in reminders: [ReminderSnapshot], listID: String) -> (ideas: Set<String>, steps: Set<String>) {
        let roots = reminders.filter { $0.hierarchy?.parentID == nil }
        let ideas = roots.filter { $0.listIdentifier == listID }
        let taskIdentities = Set(roots.filter { $0.listIdentifier != listID }.compactMap { $0.hierarchy?.id })
        let identities = Set(ideas.compactMap { $0.hierarchy?.id }).subtracting(taskIdentities)
        let steps = reminders.filter { $0.hierarchy?.parentID.map(identities.contains) ?? false }
        return (Set(ideas.map(\.id)), Set(steps.map(\.id)))
    }

    static func isIdea(_ reminder: ReminderSnapshot, listID: String?) -> Bool {
        listID != nil && reminder.listIdentifier == listID && reminder.hierarchy?.parentID == nil
    }
}

enum IdeaError: LocalizedError, Equatable {
    case unavailable, listMissing, needsList, usedByRecurringTask(String), detailsNotSaved
    case moveNotUndone(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "This idea is no longer available."
        case .listMissing: return "Your Ideas list couldn't be found."
        case .needsList: return "Choose a list for this task."
        case .usedByRecurringTask(let title):
            return "“\(title)” repeats in this list. Change that task's list first, or choose another list for Ideas."
        case .detailsNotSaved: return "The idea couldn't be added. It's still in Ideas."
        case .moveNotUndone(let list):
            return "The idea couldn't be added to your week, but it's now in “\(list)” in Reminders. The app will try to finish adding it."
        }
    }
}

/// Keeps track of the Ideas list. The ideas themselves stay in Apple Reminders.
@MainActor
final class IdeasStore: ObservableObject {
    static let shared = IdeasStore()

    struct List: Codable, Equatable {
        var id: String
        var title: String
        var sourceID: String?

        init(_ list: ReminderListSnapshot) {
            id = list.calendarIdentifier; title = list.title; sourceID = list.sourceIdentifier
        }
    }

    /// Saved before an idea moves, so a restart can finish adding it to the week.
    struct Move: Codable, Equatable {
        var reminderID: String
        var title: String
        var createdAt: Date
        var targetListID: String
        var periodID: String
    }

    private struct Settings: Codable {
        var list: List?
        var targetListID: String?
        var move: Move?
    }

    @Published private(set) var list: List?
    @Published private(set) var catalog = ReminderListCatalog()
    @Published private(set) var isListMissing = false
    private(set) var targetListID: String?
    private(set) var move: Move?

    let choose: @MainActor (_ taskID: String, _ periodID: String) -> Void
    let forget: @MainActor (_ taskID: String) -> Void
    /// Takes a task out of the new-task review queue.
    let skipReview: @MainActor (_ taskID: String) -> Void
    let recurringTitle: @MainActor (_ listID: String) -> String?

    private static let key = "ideas.settings.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard,
         choose: @escaping @MainActor (String, String) -> Void = { FocusStore.shared.choose($0, inPeriodID: $1) },
         forget: @escaping @MainActor (String) -> Void = { FocusStore.shared.forgetTask($0) },
         skipReview: @escaping @MainActor (String) -> Void = { TaskScheduler.shared.removeFromReview(taskID: $0) },
         recurringTitle: @escaping @MainActor (String) -> String? = { listID in
             RecurringTaskStore.shared.load()
             return RecurringTaskStore.shared.rules.first { $0.listID == listID }?.title
         }) {
        self.defaults = defaults
        self.choose = choose; self.forget = forget
        self.skipReview = skipReview; self.recurringTitle = recurringTitle
        let data = defaults.data(forKey: Self.key)
        let saved = data.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        // Keep a copy of data this version can't read, instead of overwriting it.
        if saved == nil, let data { defaults.set(data, forKey: Self.key + ".unreadable") }
        list = saved?.list; targetListID = saved?.targetListID; move = saved?.move
    }

    /// Finds the list again after a rename, or after its ID changes. Never guesses between two lists.
    func receive(_ value: ReminderListCatalog) {
        if catalog != value { catalog = value }
        guard let list else { return }
        let sameName = value.lists.filter { $0.title == list.title && $0.sourceIdentifier == list.sourceID }
        let found = value.lists.first { $0.calendarIdentifier == list.id } ?? (sameName.count == 1 ? sameName[0] : nil)
        if isListMissing != (found == nil) { isListMissing = found == nil }
        if let found, List(found) != list { self.list = List(found); save() }
    }

    func use(_ value: ReminderListSnapshot) throws {
        let id = value.calendarIdentifier
        if let title = recurringTitle(id) { throw IdeaError.usedByRecurringTask(title) }
        list = List(value)
        isListMissing = false
        if targetListID == id { targetListID = nil }
        if !catalog.lists.contains(where: { $0.calendarIdentifier == id }) { catalog.lists.append(value) }
        save()
    }

    // MARK: Choosing lists

    /// Lists an idea can move to.
    var targets: [ReminderListSnapshot] {
        guard let list else { return [] }
        return catalog.lists.filter {
            $0.allowsTaskCreation && $0.calendarIdentifier != list.id && $0.sourceIdentifier == list.sourceID
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The last list chosen, or the default list. Nil means the user needs to choose.
    var target: ReminderListSnapshot? {
        targets.first { $0.calendarIdentifier == targetListID }
            ?? targets.first { $0.calendarIdentifier == catalog.defaultListID }
    }

    func rememberTarget(_ listID: String) {
        guard targetListID != listID else { return }
        targetListID = listID
        save()
    }

    /// Existing lists that could be used for Ideas. They're only used if the user chooses one.
    var existingLists: [ReminderListSnapshot] {
        sameNamedLists.filter(\.allowsTaskCreation)
    }

    /// A name that isn't taken, or nil if both are.
    var newListTitle: String? {
        let used = Set(sameNamedLists.map { $0.title.lowercased() })
        return [IdeaRules.listTitle, IdeaRules.alternateListTitle].first { !used.contains($0.lowercased()) }
    }

    private var sameNamedLists: [ReminderListSnapshot] {
        let names = [IdeaRules.listTitle, IdeaRules.alternateListTitle].map { $0.lowercased() }
        return catalog.lists.filter { names.contains($0.title.lowercased()) }
    }

    // MARK: Moves

    func begin(_ value: Move) { move = value; save() }
    func endMove() { move = nil; save() }

    private func save() {
        guard let data = try? JSONEncoder().encode(Settings(list: list, targetListID: targetListID, move: move)) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
