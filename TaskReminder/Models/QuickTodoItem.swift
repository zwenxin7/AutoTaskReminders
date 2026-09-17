import Foundation

struct QuickTodoItem: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var createdAt: Date
    var completedAt: Date?
    var archivedAt: Date?
    var calendarEventID: String?
    var sourceReminderID: String?
    var sourceReminderCleanupPending: Bool?

    var isCompleted: Bool {
        completedAt != nil
    }

    var needsSourceReminderCleanup: Bool {
        sourceReminderID != nil && sourceReminderCleanupPending != false
    }

    func shouldArchive(before startOfDay: Date) -> Bool {
        guard archivedAt == nil, let completedAt else { return false }
        return completedAt < startOfDay
    }

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        archivedAt: Date? = nil,
        calendarEventID: String? = nil,
        sourceReminderID: String? = nil,
        sourceReminderCleanupPending: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.archivedAt = archivedAt
        self.calendarEventID = calendarEventID
        self.sourceReminderID = sourceReminderID
        self.sourceReminderCleanupPending = sourceReminderCleanupPending
    }
}
