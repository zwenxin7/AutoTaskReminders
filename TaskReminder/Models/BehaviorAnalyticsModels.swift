import Foundation

enum BehaviorEventType: String, Codable {
    case snoozed
    case progress
    case taskCompleted
    case quickTodoCompleted
    case quickTodoReopened
}

enum BehaviorItemKind: String, Codable {
    case task
    case quickTodo
}

enum BehaviorEventSource: String, Codable {
    case app
    case appleReminders
    case backfill
}

struct BehaviorEvent: Identifiable, Equatable {
    var id: UUID
    var type: BehaviorEventType
    var occurredAt: Date
    var itemID: String
    var itemKind: BehaviorItemKind
    var title: String
    var difficulty: Int?
    var priority: TaskPriority?
    var category: TaskCategory?
    var estimatedMinutes: Int?
    var progressBefore: Double?
    var progressAfter: Double?
    var creditedProgress: Double
    var activeSeconds: TimeInterval?
    var source: BehaviorEventSource
    var dedupeKey: String?
    var completionCorrelationID: UUID? = nil
    var reminderListIdentifier: String? = nil
    var reminderListName: String? = nil

    var recordedFocusSeconds: TimeInterval? {
        guard itemKind == .task, type == .progress,
              let activeSeconds, activeSeconds.isFinite, activeSeconds > 0 else { return nil }
        return activeSeconds
    }
}
