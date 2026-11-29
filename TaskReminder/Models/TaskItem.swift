import Foundation

struct PriorityAssessment: Codable, Equatable {
    let importance: Double
    let urgency: Double
    let assessedAt: Date

    init(importance: Double, urgency: Double, assessedAt: Date = Date()) {
        self.importance = importance.isFinite ? min(max(importance, 0), 1) : 0
        self.urgency = urgency.isFinite ? min(max(urgency, 0), 1) : 0
        self.assessedAt = assessedAt
    }

    var priority: TaskPriority {
        importance < 1.0 / 3 ? .low : importance < 2.0 / 3 ? .medium : .high
    }

    var summary: String {
        let value = importance < 1.0 / 3 ? "Small impact" : importance < 2.0 / 3 ? "Meaningful value" : "Very important"
        let timing = urgency < 1.0 / 3 ? "can wait" : urgency < 2.0 / 3 ? "needs progress soon" : "delaying has consequences"
        return "\(value), \(timing)"
    }

    var explanation: String {
        let value = importance < 1.0 / 3 ? "Doing it has a small impact" : importance < 2.0 / 3 ? "Doing it has clear value or consequences" : "It affects a core goal, or not doing it has a large cost"
        let timing = urgency < 1.0 / 3 ? "it can wait" : urgency < 2.0 / 3 ? "it needs progress in the near term" : "waiting longer could make it too late or have consequences"
        return "\(value); \(timing)."
    }
}

struct ProgressSegment: Codable, Identifiable, Equatable {
    var id = UUID()
    var timestamp: Date
    var progress: Double
    var note: String
}

struct TaskFieldDraft {
    let original: TaskItem
    var edited: TaskItem

    init(_ task: TaskItem) {
        original = task
        edited = task
    }

    func merging(into latest: TaskItem) -> TaskItem {
        var merged = latest
        if edited.priority != original.priority { merged.priority = edited.priority }
        if edited.category != original.category { merged.category = edited.category }
        if edited.priorityAssessment != original.priorityAssessment { merged.priorityAssessment = edited.priorityAssessment }
        if edited.durationMinutes != original.durationMinutes { merged.durationMinutes = edited.durationMinutes }
        if edited.difficulty != original.difficulty { merged.difficulty = edited.difficulty }
        if edited.progress != original.progress { merged.progress = edited.progress }
        if edited.dueDate != original.dueDate || edited.dueDateHasTime != original.dueDateHasTime {
            merged.dueDate = edited.dueDate
            merged.dueDateHasTime = edited.dueDateHasTime
        }
        if edited.reminderMinutesPrior != original.reminderMinutesPrior {
            merged.reminderMinutesPrior = edited.reminderMinutesPrior
        }
        return merged
    }
}

struct TaskItem: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var reminderID: String
    var dueDate: Date?
    var dueDateHasTime: Bool
    var reminderMinutesPrior: Int?
    var isCompleted: Bool
    var priority: TaskPriority
    var category: TaskCategory
    var priorityAssessment: PriorityAssessment?
    private var standaloneDurationMinutes: Int
    /// A project's estimate includes every step, including completed work. Keep its
    /// standalone estimate for when the last step is detached.
    var durationMinutes: Int {
        get { steps.isEmpty ? standaloneDurationMinutes : steps.reduce(0) { $0 + $1.durationMinutes } }
        set { if steps.isEmpty { standaloneDurationMinutes = newValue } }
    }
    var difficulty: Int
    var progress: Double
    var status: TaskStatus
    var createdAt: Date
    var lastModifiedAt: Date
    var reminderListIdentifier: String?
    var reminderListName: String?
    var timeSegments: [ProgressSegment]
    var hierarchy: TaskHierarchyMetadata?
    /// A presentation projection; relationships are persisted in each reminder's notes.
    var steps: [TaskItem] = []
    /// Set only on recently completed tasks. Apple Reminders stores the date, so it isn't saved here.
    var completedAt: Date?
    
    init(
        id: String,
        title: String = "",
        reminderID: String = "",
        dueDate: Date? = nil,
        dueDateHasTime: Bool = false,
        reminderMinutesPrior: Int? = nil,
        isCompleted: Bool = false,
        priority: TaskPriority = .medium,
        category: TaskCategory = .mustDo,
        priorityAssessment: PriorityAssessment? = nil,
        durationMinutes: Int = 30,
        difficulty: Int = 5,
        progress: Double = 0.0,
        status: TaskStatus = .pending,
        createdAt: Date = Date(),
        lastModifiedAt: Date = Date(),
        reminderListIdentifier: String? = nil,
        reminderListName: String? = nil,
        timeSegments: [ProgressSegment] = [],
        hierarchy: TaskHierarchyMetadata? = nil
    ) {
        self.id = id
        self.title = title
        self.reminderID = reminderID
        self.dueDate = dueDate
        self.dueDateHasTime = dueDate != nil && dueDateHasTime
        self.reminderMinutesPrior = Self.normalizedMinutesPrior(
            reminderMinutesPrior,
            hasDueDateAndTime: dueDate != nil && dueDateHasTime
        )
        self.isCompleted = isCompleted
        self.priority = priority
        self.category = category
        self.priorityAssessment = priorityAssessment
        self.standaloneDurationMinutes = durationMinutes
        self.difficulty = min(max(difficulty, 1), 10)
        self.progress = progress
        self.status = status
        self.createdAt = createdAt
        self.lastModifiedAt = lastModifiedAt
        self.reminderListIdentifier = reminderListIdentifier
        self.reminderListName = reminderListName
        self.timeSegments = timeSegments
        self.hierarchy = hierarchy
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, reminderID, dueDate, dueDateHasTime, reminderMinutesPrior
        case isCompleted, priority, category, priorityAssessment, durationMinutes, difficulty, progress, status
        case createdAt, lastModifiedAt, reminderListIdentifier, reminderListName, timeSegments, hierarchy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            title: try container.decodeIfPresent(String.self, forKey: .title) ?? "",
            reminderID: try container.decodeIfPresent(String.self, forKey: .reminderID) ?? "",
            dueDate: try container.decodeIfPresent(Date.self, forKey: .dueDate),
            dueDateHasTime: try container.decodeIfPresent(Bool.self, forKey: .dueDateHasTime) ?? false,
            reminderMinutesPrior: try container.decodeIfPresent(Int.self, forKey: .reminderMinutesPrior),
            isCompleted: try container.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false,
            priority: try container.decodeIfPresent(TaskPriority.self, forKey: .priority) ?? .medium,
            category: try container.decodeIfPresent(TaskCategory.self, forKey: .category) ?? .mustDo,
            priorityAssessment: try container.decodeIfPresent(PriorityAssessment.self, forKey: .priorityAssessment),
            durationMinutes: try container.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 30,
            difficulty: try container.decodeIfPresent(Int.self, forKey: .difficulty) ?? 5,
            progress: try container.decodeIfPresent(Double.self, forKey: .progress) ?? 0,
            status: try container.decodeIfPresent(TaskStatus.self, forKey: .status) ?? .pending,
            createdAt: try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(),
            lastModifiedAt: try container.decodeIfPresent(Date.self, forKey: .lastModifiedAt) ?? Date(),
            reminderListIdentifier: try container.decodeIfPresent(String.self, forKey: .reminderListIdentifier),
            reminderListName: try container.decodeIfPresent(String.self, forKey: .reminderListName),
            timeSegments: try container.decodeIfPresent([ProgressSegment].self, forKey: .timeSegments) ?? [],
            hierarchy: try container.decodeIfPresent(TaskHierarchyMetadata.self, forKey: .hierarchy)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(reminderID, forKey: .reminderID)
        try container.encodeIfPresent(dueDate, forKey: .dueDate)
        try container.encode(dueDateHasTime, forKey: .dueDateHasTime)
        try container.encodeIfPresent(reminderMinutesPrior, forKey: .reminderMinutesPrior)
        try container.encode(isCompleted, forKey: .isCompleted)
        try container.encode(priority, forKey: .priority)
        try container.encode(category, forKey: .category)
        try container.encodeIfPresent(priorityAssessment, forKey: .priorityAssessment)
        try container.encode(standaloneDurationMinutes, forKey: .durationMinutes)
        try container.encode(difficulty, forKey: .difficulty)
        try container.encode(progress, forKey: .progress)
        try container.encode(status, forKey: .status)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(lastModifiedAt, forKey: .lastModifiedAt)
        try container.encodeIfPresent(reminderListIdentifier, forKey: .reminderListIdentifier)
        try container.encodeIfPresent(reminderListName, forKey: .reminderListName)
        try container.encode(timeSegments, forKey: .timeSegments)
        try container.encodeIfPresent(hierarchy, forKey: .hierarchy)
    }

    var nextStep: TaskItem? { steps.first { !$0.isCompleted } }
    var stepSummary: String { "\(steps.filter(\.isCompleted).count)/\(steps.count) steps" }
    var focusTitle: String {
        guard let parent = hierarchy?.parentTitle, hierarchy?.parentID != nil else { return title }
        return "\(parent) › \(title)"
    }

    static func normalizedMinutesPrior(
        _ value: Int?,
        hasDueDateAndTime: Bool
    ) -> Int? {
        guard hasDueDateAndTime, let value else { return nil }
        return min(max(value, 0), 10_080)
    }

    var progressNotes: [ProgressSegment] {
        timeSegments
            .filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.timestamp < $1.timestamp }
    }

    mutating func mergeProgressNotes(_ notes: [ProgressSegment]) {
        var mergedByID: [UUID: ProgressSegment] = [:]
        for segment in timeSegments {
            mergedByID[segment.id] = segment
        }
        for note in notes where !note.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            mergedByID[note.id] = note
        }
        timeSegments = mergedByID.values.sorted { $0.timestamp < $1.timestamp }
    }
}
