import Foundation

public enum WatchProtocolError: Error, Equatable {
    case invalidProgress
    case invalidDate
    case invalidDuration
    case invalidInterval
    case deadlineTimeWithoutDate
    case duplicateCommandID
    case unsupportedOutboxVersion(Int)
    case invalidAcknowledgementRevision
}

/// A projection, not a second EventKit object. UUID mapping is owned by the Mac.
public struct WatchTaskSnapshot: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let progress: Double
    public let deadline: Date?
    public let deadlineHasTime: Bool
    public let isCompleted: Bool
    public let currentStepID: UUID?
    public let revision: UInt64

    public init(id: UUID, title: String, progress: Double, deadline: Date? = nil,
                deadlineHasTime: Bool = false, isCompleted: Bool = false,
                currentStepID: UUID? = nil, revision: UInt64) {
        self.id = id
        self.title = title
        self.progress = progress
        self.deadline = deadline
        self.deadlineHasTime = deadlineHasTime
        self.isCompleted = isCompleted
        self.currentStepID = currentStepID
        self.revision = revision
    }

    /// Call at persistence and transport boundaries, including after decoding.
    public func validate() throws {
        try validateProgress(progress)
        try validateDeadline(deadline, hasTime: deadlineHasTime)
    }
}

public struct WatchPlanBlockSnapshot: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let taskID: UUID
    public let start: Date
    public let end: Date
    public let revision: UInt64

    public init(id: UUID, taskID: UUID, start: Date, end: Date, revision: UInt64) {
        self.id = id
        self.taskID = taskID
        self.start = start
        self.end = end
        self.revision = revision
    }

    public func validate() throws {
        try validateDate(start)
        try validateDate(end)
        guard end > start else { throw WatchProtocolError.invalidInterval }
    }
}

/// Small field intents prevent an old Watch snapshot overwriting an entire task.
public enum WatchAction: Codable, Equatable, Sendable {
    case setProgress(Double)
    case setDeadline(Date?, hasTime: Bool)
    case snooze(blockID: UUID, until: Date)
    case startSession(sessionID: UUID, blockID: UUID?, durationSeconds: Int)
    case pauseSession(sessionID: UUID)
    case resumeSession(sessionID: UUID)
    case endSession(sessionID: UUID)
    case completeStep(stepID: UUID)
    case completeTask

    public func validate() throws {
        switch self {
        case .setProgress(let progress):
            try validateProgress(progress)
        case .setDeadline(let date, let hasTime):
            try validateDeadline(date, hasTime: hasTime)
        case .snooze(_, let until):
            try validateDate(until)
        case .startSession(_, _, let seconds):
            guard (1...10_800).contains(seconds) else {
                throw WatchProtocolError.invalidDuration
            }
        case .pauseSession, .resumeSession, .endSession, .completeStep, .completeTask:
            break
        }
    }
}

public struct WatchCommand: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let taskID: UUID
    public let sourceDeviceID: UUID
    public let baseRevision: UInt64
    public let createdAt: Date
    public let action: WatchAction

    public init(id: UUID = UUID(), taskID: UUID, sourceDeviceID: UUID,
                baseRevision: UInt64, createdAt: Date = Date(), action: WatchAction) {
        self.id = id
        self.taskID = taskID
        self.sourceDeviceID = sourceDeviceID
        self.baseRevision = baseRevision
        self.createdAt = createdAt
        self.action = action
    }

    public func validate() throws {
        try validateDate(createdAt)
        try action.validate()
    }
}

/// This is the Mac's business-level result, not a CloudKit upload receipt.
public struct WatchCommandResult: Codable, Equatable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        case applied(revision: UInt64)
        case conflict(currentRevision: UInt64, reason: String)
        case rejected(reason: String)
    }

    public let commandID: UUID
    public let outcome: Outcome

    public init(commandID: UUID, outcome: Outcome) {
        self.commandID = commandID
        self.outcome = outcome
    }
}

private func validateProgress(_ value: Double) throws {
    guard value.isFinite, (0...1).contains(value) else {
        throw WatchProtocolError.invalidProgress
    }
}

private func validateDate(_ value: Date) throws {
    guard value.timeIntervalSinceReferenceDate.isFinite else {
        throw WatchProtocolError.invalidDate
    }
}

private func validateDeadline(_ date: Date?, hasTime: Bool) throws {
    if let date { try validateDate(date) }
    guard date != nil || !hasTime else { throw WatchProtocolError.deadlineTimeWithoutDate }
}
