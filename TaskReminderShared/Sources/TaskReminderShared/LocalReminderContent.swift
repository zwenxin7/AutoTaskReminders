import Foundation

/// A notification carries enough task context to render on the watch without a network request.
public struct LocalReminderContent: Codable, Equatable, Sendable {
    public static let payloadKey = "local.reminder.v1"
    public let taskID: UUID
    public let blockID: UUID?
    public let title: String
    public let step: String?
    public let progress: Double
    public let durationMinutes: Int
    public let deadline: Date
    public let plannedStart: Date?
    public let plannedEnd: Date?
    public let isSessionEnd: Bool
    public let spentMinutes: Int?

    public init?(state: LocalWatchState, taskID: UUID, blockID: UUID?, isSessionEnd: Bool = false, at now: Date = Date()) {
        guard let task = state.task(taskID), !task.completed else { return nil }
        let block = state.block(blockID)
        if let blockID {
            guard let block, block.id == blockID, block.taskID == taskID else { return nil }
        }
        self.taskID = taskID; self.blockID = blockID
        title = task.title; step = task.nextStep?.title
        progress = task.progress; durationMinutes = task.durationMinutes; deadline = task.deadline
        plannedStart = block?.start; plannedEnd = block?.end
        self.isSessionEnd = isSessionEnd
        spentMinutes = isSessionEnd && state.session?.taskID == taskID
            ? state.session.map { Int($0.elapsed(at: now) / 60) } : nil
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
    public static func decode(_ data: Data) throws -> Self { try JSONDecoder().decode(Self.self, from: data) }
}
