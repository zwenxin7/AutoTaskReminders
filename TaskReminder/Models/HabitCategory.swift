import Foundation

enum HabitCategory: String, CaseIterable, Codable {
    case reading
    case exercise
    case meditation
    case study
    case creative
    case other
    
    var displayName: String {
        switch self {
        case .reading: return "Reading"
        case .exercise: return "Exercise"
        case .meditation: return "Meditation"
        case .study: return "Study"
        case .creative: return "Creative"
        case .other: return "Other"
        }
    }
    
    var sfSymbolName: String {
        switch self {
        case .reading: return "book"
        case .exercise: return "figure.run"
        case .meditation: return "leaf"
        case .study: return "pencil"
        case .creative: return "paintbrush"
        case .other: return "ellipsis"
        }
    }
}
