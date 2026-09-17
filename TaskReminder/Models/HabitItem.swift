import Foundation

struct HabitItem: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var category: HabitCategory
    var frequency: HabitFrequency
    var preferredTimeStartMinutes: Int
    var preferredTimeEndMinutes: Int
    var durationMinutes: Int
    var currentStreak: Int
    var longestStreak: Int
    var totalCompletions: Int
    var lastCompletedDate: Date?
    var completions: [Date]
    var isArchived: Bool
    var createdAt: Date
    
    static func == (lhs: HabitItem, rhs: HabitItem) -> Bool {
        lhs.id == rhs.id
    }
    
    init(
        id: UUID = UUID(),
        name: String = "",
        category: HabitCategory = .other,
        frequency: HabitFrequency = .daily,
        preferredTimeStartMinutes: Int = 1200,
        preferredTimeEndMinutes: Int = 1260,
        durationMinutes: Int = 30,
        currentStreak: Int = 0,
        longestStreak: Int = 0,
        totalCompletions: Int = 0,
        lastCompletedDate: Date? = nil,
        completions: [Date] = [],
        isArchived: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.frequency = frequency
        self.preferredTimeStartMinutes = preferredTimeStartMinutes
        self.preferredTimeEndMinutes = preferredTimeEndMinutes
        self.durationMinutes = durationMinutes
        self.currentStreak = currentStreak
        self.longestStreak = longestStreak
        self.totalCompletions = totalCompletions
        self.lastCompletedDate = lastCompletedDate
        self.completions = completions
        self.isArchived = isArchived
        self.createdAt = createdAt
    }
}
