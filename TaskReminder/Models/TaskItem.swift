import Foundation

struct ProgressSegment: Codable, Identifiable, Equatable {
    var id = UUID()
    var timestamp: Date
    var progress: Double
    var note: String
}

struct TaskItem: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var reminderID: String
    var dueDate: Date?
    var isCompleted: Bool
    var priority: TaskPriority
    var category: TaskCategory
    var durationMinutes: Int
    var difficulty: Int
    var progress: Double
    var status: TaskStatus
    var createdAt: Date
    var lastModifiedAt: Date
    var reminderListIdentifier: String?
    var reminderListName: String?
    var timeSegments: [ProgressSegment]
    
    init(
        id: String,
        title: String = "",
        reminderID: String = "",
        dueDate: Date? = nil,
        isCompleted: Bool = false,
        priority: TaskPriority = .medium,
        category: TaskCategory = .mustDo,
        durationMinutes: Int = 30,
        difficulty: Int = 5,
        progress: Double = 0.0,
        status: TaskStatus = .pending,
        createdAt: Date = Date(),
        lastModifiedAt: Date = Date(),
        reminderListIdentifier: String? = nil,
        reminderListName: String? = nil,
        timeSegments: [ProgressSegment] = []
    ) {
        self.id = id
        self.title = title
        self.reminderID = reminderID
        self.dueDate = dueDate
        self.isCompleted = isCompleted
        self.priority = priority
        self.category = category
        self.durationMinutes = durationMinutes
        self.difficulty = min(max(difficulty, 1), 10)
        self.progress = progress
        self.status = status
        self.createdAt = createdAt
        self.lastModifiedAt = lastModifiedAt
        self.reminderListIdentifier = reminderListIdentifier
        self.reminderListName = reminderListName
        self.timeSegments = timeSegments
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
