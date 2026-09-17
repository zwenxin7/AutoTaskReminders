import Foundation

enum TaskStatus: String, Codable, CaseIterable {
    case pending
    case inProgress
    case paused
    case completed
}
