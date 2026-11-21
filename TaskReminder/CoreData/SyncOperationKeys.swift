import Foundation

enum SyncOperationKey {
    static func reminderState(_ reminderID: String) -> String {
        "reminder-state:\(reminderID)"
    }

    static func transferredReminderDelete(_ reminderID: String) -> String {
        "transfer-delete:\(reminderID)"
    }

    static func quickTodoCalendar(_ quickTodoID: UUID) -> String {
        "calendar:\(quickTodoID.uuidString)"
    }

    static func scheduleCalendar(_ scheduleEventID: UUID, occurrence: Date? = nil) -> String {
        let series = "schedule-calendar:\(scheduleEventID.uuidString)"
        guard let occurrence else { return series }
        return series + ":occurrence:" + String(occurrence.timeIntervalSinceReferenceDate)
    }

    static func longTermAnchorCalendar(_ anchorID: UUID) -> String {
        "long-term-anchor-calendar:\(anchorID.uuidString)"
    }
}
