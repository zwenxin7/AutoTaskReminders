import Foundation

enum TaskCategory: String, CaseIterable, Codable {
    case mustDo
    case wantTo
    
    var displayName: String {
        switch self {
        case .mustDo: return "Must Do"
        case .wantTo: return "Want To Do"
        }
    }
    
    var sfSymbolName: String {
        switch self {
        case .mustDo: return "exclamationmark.shield"
        case .wantTo: return "star"
        }
    }
    
    var scoreWeight: Double {
        switch self {
        case .mustDo: return 1.0
        case .wantTo: return 0.5
        }
    }
    
    var allowedPriorities: [TaskPriority] {
        switch self {
        case .mustDo: return [.medium, .high]
        case .wantTo: return TaskPriority.allCases
        }
    }
}
