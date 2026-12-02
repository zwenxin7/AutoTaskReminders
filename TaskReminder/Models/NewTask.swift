import Foundation

/// What the pill's add window saves. Everything but the title is optional to change.
struct NewTaskDraft: Equatable {
    var title = ""
    var listID: String?
    var assessment: PriorityAssessment?
    /// Start of a day. Nil means no deadline, which only an unrated task may have.
    var dueDate: Date?
    /// False once the user picks a date, so later ratings never move it.
    var dueDateIsAutomatic = true
    var durationMinutes = 30
    var difficulty = 5

    var isEmpty: Bool { self == NewTaskDraft(listID: listID) }
}

struct NewTaskResult {
    let task: TaskItem
    /// False if the reminder exists but its rating and estimates couldn't be saved.
    let detailsSaved: Bool
}

enum NewTaskError: LocalizedError, Equatable {
    case emptyTitle, unavailable, changedSinceAdded

    var errorDescription: String? {
        switch self {
        case .emptyTitle: return "Enter a name for the task."
        case .unavailable: return "Apple Reminders isn't available. Your task is still here."
        case .changedSinceAdded: return "This task has changed since it was added, so it was kept."
        }
    }
}

enum NewTaskRules {
    static let durationRange = 5...480
    static let durationStep = 5

    static func choosableLists(_ lists: [ReminderListSnapshot], ideasListID: String?) -> [ReminderListSnapshot] {
        lists.filter { $0.allowsTaskCreation && $0.calendarIdentifier != ideasListID }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func defaultListID(in lists: [ReminderListSnapshot], preferred: String?) -> String? {
        lists.first { $0.calendarIdentifier == preferred }?.calendarIdentifier ?? lists.first?.calendarIdentifier
    }

    /// Rating a task sets its due date from urgency, the same way the new-task review does,
    /// until the user chooses a date.
    static func rating(_ draft: NewTaskDraft, as assessment: PriorityAssessment,
                       now: Date, calendar: Calendar) -> NewTaskDraft {
        var draft = draft
        draft.assessment = assessment
        if draft.dueDateIsAutomatic {
            draft.dueDate = DueDateEditorRules.defaultDueDate(referenceDate: now, calendar: calendar,
                                                              urgency: assessment.urgency)
        }
        return draft
    }

    /// Moves the due date by whole days. Below today comes None, but only for an unrated task;
    /// a rated task always has a date, as in the review.
    static func steppingDueDate(_ draft: NewTaskDraft, by days: Int, now: Date, calendar: Calendar) -> NewTaskDraft {
        var draft = draft
        let today = calendar.startOfDay(for: now)
        let current: Int? = draft.dueDate.map {
            calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: $0)).day ?? 0
        }
        var next: Int?
        if let current { next = current + days } else { next = days > 0 ? days - 1 : nil }
        if let value = next, value < 0 { next = draft.assessment == nil ? nil : 0 }
        guard next != current else { return draft }
        draft.dueDate = next.flatMap { calendar.date(byAdding: .day, value: $0, to: today) }
        draft.dueDateIsAutomatic = next == nil
        return draft
    }

    static func settingDueDate(_ draft: NewTaskDraft, to date: Date?, now: Date, calendar: Calendar) -> NewTaskDraft? {
        var draft = draft
        guard let date else {
            guard draft.assessment == nil else { return nil }
            draft.dueDate = nil
            draft.dueDateIsAutomatic = true
            return draft
        }
        let day = calendar.startOfDay(for: date)
        guard day >= calendar.startOfDay(for: now) else { return nil }
        draft.dueDate = day
        draft.dueDateIsAutomatic = false
        return draft
    }

    static func dueDateTitle(_ date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return "None" }
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        // Another year leaves out the weekday, so the date still fits the field.
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? .dateTime.weekday(.abbreviated).month(.abbreviated).day()
                                       : .dateTime.month(.abbreviated).day().year())
    }

    /// Undo may delete only a task that nobody has touched since it was added.
    static func isUnchanged(_ current: TaskItem, since added: TaskItem) -> Bool {
        current.title == added.title && current.dueDate == added.dueDate &&
            current.dueDateHasTime == added.dueDateHasTime && current.priorityAssessment == added.priorityAssessment &&
            current.durationMinutes == added.durationMinutes && current.difficulty == added.difficulty &&
            current.progress == 0 && current.timeSegments.isEmpty && !current.isCompleted &&
            current.steps.isEmpty && current.hierarchy == nil &&
            current.reminderListIdentifier == added.reminderListIdentifier
    }
}
