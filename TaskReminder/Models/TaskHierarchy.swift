import Foundation

/// App-managed relationships, persisted in TaskHierarchyStore on this Mac. The legacy
/// notes decoder below remains available to migrate existing reminders without changing IDs.
struct TaskHierarchyMetadata: Codable, Equatable, Sendable {
    var id: UUID
    var parentID: UUID?
    var order: Double
    var parentTitle: String?

    init(id: UUID = UUID(), parentID: UUID? = nil, order: Double = 0, parentTitle: String? = nil) {
        self.id = id
        self.parentID = parentID
        self.order = order
        self.parentTitle = parentTitle
    }
}

enum TaskHierarchyNotes {
    static let opening = "[TaskReminder linkage v1]"
    static let closing = "[/TaskReminder linkage]"

    static func read(_ notes: String?) -> TaskHierarchyMetadata? {
        guard let notes, let range = section(in: notes),
              let data = notes[range].data(using: .utf8),
              let value = try? JSONDecoder().decode(TaskHierarchyMetadata.self, from: data),
              value.order.isFinite, value.parentID != value.id else { return nil }
        return value
    }

    /// Replace only our section, preserving user notes, URLs and attachments managed by Apple.
    static func writing(_ value: TaskHierarchyMetadata, into notes: String?) throws -> String {
        guard value.order.isFinite, value.parentID != value.id else { throw TaskHierarchyError.invalidRelationship }
        let data = try JSONEncoder().encode(value)
        let json = String(decoding: data, as: UTF8.self)
        var text = notes ?? ""
        if let range = section(in: text) {
            // A malformed or newer section is user data until it can be understood safely.
            guard read(text) != nil else { throw TaskHierarchyError.invalidNotes }
            text.replaceSubrange(range, with: json)
            return text
        }
        guard !text.contains(opening), !text.contains(closing) else { throw TaskHierarchyError.invalidNotes }
        return text + (text.isEmpty ? "" : "\n\n") + opening + "\n" + json + "\n" + closing
    }

    private static func section(in notes: String) -> Range<String.Index>? {
        guard let start = notes.range(of: opening + "\n"),
              let end = notes.range(of: "\n" + closing, range: start.upperBound..<notes.endIndex) else { return nil }
        return start.upperBound..<end.lowerBound
    }
}

enum TaskHierarchyError: LocalizedError {
    case invalidRelationship, unavailable, invalidNotes, notesChanged, parentHasSteps, unfinishedSteps
    var errorDescription: String? {
        switch self {
        case .invalidRelationship: return "Choose an available big task. Only one level of steps is supported."
        case .unavailable: return "This reminder is no longer available, or Reminders access is unavailable."
        case .invalidNotes: return "The TaskReminder linkage section in Apple Reminders notes could not be read. Your notes were preserved."
        case .notesChanged: return "This reminder's notes changed during sync. Sync again to keep the latest notes."
        case .parentHasSteps: return "A task with steps or a long-term goal cannot be moved under another task."
        case .unfinishedSteps: return "Finish or detach the remaining steps before completing the big task."
        }
    }
}

enum TaskHierarchyRules {
    /// Ranking can use a child's earlier deadline without rewriting the parent's real date.
    static func rankingTask(_ task: TaskItem) -> TaskItem {
        let dated = ([task] + task.steps.filter { !$0.isCompleted }).filter { $0.dueDate != nil }
        guard let earliest = dated.min(by: {
            DeadlineColumnRules.deadline(for: $0)! < DeadlineColumnRules.deadline(for: $1)!
        }) else { return task }
        var result = task
        result.dueDate = earliest.dueDate
        result.dueDateHasTime = earliest.dueDateHasTime
        return result
    }

    static func grouped(_ tasks: [TaskItem], completed: [TaskItem] = []) -> [TaskItem] {
        let all = tasks + completed.filter { done in !tasks.contains { $0.id == done.id } }
        // Copied reminders may carry the same notes. Do not guess which copy owns the children.
        let identities = Dictionary(grouping: all.filter { $0.hierarchy != nil }, by: { $0.hierarchy!.id })
        func parent(of task: TaskItem) -> TaskItem? {
            guard let id = task.hierarchy?.parentID, let matches = identities[id], matches.count == 1,
                  let parent = matches.first, parent.id != task.id, parent.hierarchy?.parentID == nil else { return nil }
            return parent
        }
        return tasks.filter { !$0.isCompleted && parent(of: $0).map { !$0.isCompleted } != true }.map { task in
            var root = task
            guard let id = root.hierarchy?.id, identities[id]?.count == 1,
                  root.hierarchy?.parentID == nil else { return root }
            root.steps = all.filter { $0.hierarchy?.parentID == id && $0.id != root.id }
                .sorted { lhs, rhs in
                    let a = lhs.hierarchy?.order ?? 0, b = rhs.hierarchy?.order ?? 0
                    return a == b ? lhs.id < rhs.id : a < b
                }.map { inheriting(task: $0, from: root) }
            return root
        }
    }

    static func inheriting(task: TaskItem, from parent: TaskItem) -> TaskItem {
        var child = task
        child.priority = parent.priority
        child.category = parent.category
        child.priorityAssessment = parent.priorityAssessment
        child.reminderListIdentifier = parent.reminderListIdentifier
        child.reminderListName = parent.reminderListName
        child.hierarchy?.parentTitle = parent.title
        return child
    }

    static func automaticRoots(_ tasks: [TaskItem], completed: [TaskItem] = []) -> [TaskItem] {
        let closedIDs = Set(completed.compactMap { $0.hierarchy?.id })
        return grouped(tasks, completed: completed).filter {
            $0.hierarchy?.parentID.map { !closedIDs.contains($0) } ?? true
        }
    }
}
