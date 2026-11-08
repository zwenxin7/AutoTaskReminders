import Foundation

public enum LocalWatchError: Error, Equatable {
    case missingTask, missingBlock, missingSession, invalidValue, reminderOutsideBlock, sessionAlreadyRunning
    case unsupportedDocumentVersion(Int)
}

public struct LocalWatchStep: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var completed: Bool
    public init(id: UUID = UUID(), title: String, completed: Bool = false) {
        self.id = id; self.title = title; self.completed = completed
    }
}

public struct LocalWatchTask: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var progress: Double
    public var deadline: Date
    public var durationMinutes: Int
    public var completed: Bool
    public var steps: [LocalWatchStep]
    public var nextStep: LocalWatchStep? { steps.first { !$0.completed } }
    public init(id: UUID = UUID(), title: String, progress: Double = 0, deadline: Date,
                durationMinutes: Int = 25, completed: Bool = false, steps: [LocalWatchStep] = []) {
        self.id = id; self.title = title; self.progress = progress; self.deadline = deadline
        self.durationMinutes = durationMinutes; self.completed = completed; self.steps = steps
    }
}

public struct LocalWatchBlock: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case planned, started, finished }
    public var id: UUID
    public var taskID: UUID
    public var start: Date
    public var durationMinutes: Int
    public var reminderOverride: Date?
    public var state: State
    public var end: Date { start.addingTimeInterval(Double(durationMinutes) * 60) }
    public var reminderDate: Date { reminderOverride ?? start }
    public init(id: UUID = UUID(), taskID: UUID, start: Date, durationMinutes: Int, state: State = .planned) {
        self.id = id; self.taskID = taskID; self.start = start; self.durationMinutes = durationMinutes
        self.state = state
    }
}

/// A timestamp anchor survives suspension; no background ticking is required.
public struct LocalFocusSession: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var taskID: UUID
    public var blockID: UUID?
    public var totalSeconds: Double
    public var remainingAtAnchor: Double
    public var anchor: Date
    public var paused = false
    public var ended = false
    public var reviewed = false
    public func remaining(at now: Date) -> Double {
        if paused || ended { return max(0, remainingAtAnchor) }
        return max(0, remainingAtAnchor - max(0, now.timeIntervalSince(anchor)))
    }
    public func elapsed(at now: Date) -> Double { max(0, totalSeconds - remaining(at: now)) }
    public var notificationDate: Date? {
        paused || ended ? nil : anchor.addingTimeInterval(remainingAtAnchor)
    }
}

public struct LocalWatchDraft: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case progress, duration, snooze, reminder, deadline
    }
    public var taskID: UUID
    public var blockID: UUID?
    public var kind: Kind
    public var value: Double
    public var date: Date
    public init(taskID: UUID, blockID: UUID?, kind: Kind, value: Double, date: Date) {
        self.taskID = taskID; self.blockID = blockID; self.kind = kind; self.value = value; self.date = date
    }
}

public struct LocalNotificationRequest: Equatable, Sendable, Identifiable {
    public let id: String
    public let taskID: UUID
    public let blockID: UUID?
    public let title: String
    public let date: Date
    public let isSessionEnd: Bool
}

public struct LocalWatchState: Codable, Equatable, Sendable {
    public var tasks: [LocalWatchTask]
    public var blocks: [LocalWatchBlock]
    public var session: LocalFocusSession?
    public init(tasks: [LocalWatchTask] = [], blocks: [LocalWatchBlock] = [], session: LocalFocusSession? = nil) {
        self.tasks = tasks; self.blocks = blocks; self.session = session
    }

    public static func examples(at now: Date = Date()) -> Self {
        let econ = LocalWatchTask(title: "ECON 400 复习", progress: 0.4,
                                 deadline: now.addingTimeInterval(4 * 3600), durationMinutes: 25,
                                 steps: [.init(title: "抽样分布"), .init(title: "完成练习题"), .init(title: "整理错题")])
        let phil = LocalWatchTask(title: "PHIL 163H 阅读", progress: 0.2,
                                 deadline: now.addingTimeInterval(24 * 3600),
                                 steps: [.init(title: "阅读与批注"), .init(title: "整理论证")])
        return Self(tasks: [econ, phil], blocks: [
            .init(taskID: econ.id, start: now.addingTimeInterval(5 * 60), durationMinutes: 30),
            .init(taskID: phil.id, start: now.addingTimeInterval(60 * 60), durationMinutes: 25),
            .init(taskID: econ.id, start: now.addingTimeInterval(2 * 3600), durationMinutes: 30)
        ])
    }

    public func task(_ id: UUID) -> LocalWatchTask? { tasks.first { $0.id == id } }
    public func block(_ id: UUID?) -> LocalWatchBlock? { blocks.first { $0.id == id } }
    public var currentTask: LocalWatchTask? { session.flatMap { task($0.taskID) } }

    public mutating func start(taskID: UUID, blockID: UUID?, at now: Date) throws {
        guard let task = task(taskID), !task.completed else { throw LocalWatchError.missingTask }
        if let active = session, !active.ended { throw LocalWatchError.sessionAlreadyRunning }
        if let blockID {
            guard let index = blocks.firstIndex(where: { $0.id == blockID && $0.taskID == taskID }),
                  blocks[index].state != .finished else { throw LocalWatchError.missingBlock }
            blocks[index].state = .started
        }
        let seconds = Double(task.durationMinutes * 60)
        session = LocalFocusSession(taskID: taskID, blockID: blockID, totalSeconds: seconds,
                                    remainingAtAnchor: seconds, anchor: now)
    }

    public mutating func pause(at now: Date) throws {
        guard var value = session, !value.ended else { throw LocalWatchError.missingSession }
        value.remainingAtAnchor = value.remaining(at: now); value.anchor = now; value.paused = true
        session = value
    }

    public mutating func resume(at now: Date) throws {
        guard var value = session, !value.ended else { throw LocalWatchError.missingSession }
        guard value.paused else { return }
        value.anchor = now; value.paused = false; session = value
    }

    public mutating func end(at now: Date) throws {
        guard var value = session, !value.ended else { throw LocalWatchError.missingSession }
        value.remainingAtAnchor = value.remaining(at: now); value.anchor = now
        value.paused = true; value.ended = true; session = value
    }

    @discardableResult
    public mutating func recover(at now: Date) -> Bool {
        guard let session, !session.ended, session.remaining(at: now) <= 0 else { return false }
        try? end(at: now)
        return true
    }

    public mutating func continueFiveMinutes(at now: Date) throws {
        guard var value = session, value.ended else { throw LocalWatchError.missingSession }
        let elapsed = value.elapsed(at: now)
        value.totalSeconds = elapsed + 300; value.remainingAtAnchor = 300; value.anchor = now
        value.paused = false; value.ended = false; value.reviewed = false; session = value
    }

    public mutating func setDuration(taskID: UUID, minutes: Int, at now: Date) throws {
        guard (1...180).contains(minutes), let index = tasks.firstIndex(where: { $0.id == taskID }) else {
            throw LocalWatchError.invalidValue
        }
        if var value = session, value.taskID == taskID, !value.ended {
            let elapsed = value.elapsed(at: now), total = Double(minutes * 60)
            guard total > elapsed else { throw LocalWatchError.invalidValue }
            value.totalSeconds = total; value.remainingAtAnchor = total - elapsed; value.anchor = now
            session = value
        } else { tasks[index].durationMinutes = minutes }
    }

    public mutating func setProgress(taskID: UUID, progress: Double) throws {
        guard progress.isFinite, (0...1).contains(progress),
              let index = tasks.firstIndex(where: { $0.id == taskID }) else { throw LocalWatchError.invalidValue }
        tasks[index].progress = progress
    }

    public mutating func setDeadline(taskID: UUID, date: Date) throws {
        guard date.timeIntervalSinceReferenceDate.isFinite,
              let index = tasks.firstIndex(where: { $0.id == taskID }) else { throw LocalWatchError.invalidValue }
        tasks[index].deadline = date
    }

    public mutating func setReminder(blockID: UUID, date: Date, at now: Date) throws {
        guard let index = blocks.firstIndex(where: { $0.id == blockID && $0.state == .planned }) else {
            throw LocalWatchError.missingBlock
        }
        guard date > now, date < blocks[index].end else { throw LocalWatchError.reminderOutsideBlock }
        blocks[index].reminderOverride = date
    }

    public mutating func completeStep(taskID: UUID) throws {
        guard let taskIndex = tasks.firstIndex(where: { $0.id == taskID }),
              let stepIndex = tasks[taskIndex].steps.firstIndex(where: { !$0.completed }) else {
            throw LocalWatchError.missingTask
        }
        tasks[taskIndex].steps[stepIndex].completed = true
    }

    public mutating func completeTask(taskID: UUID, at now: Date) throws {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { throw LocalWatchError.missingTask }
        tasks[index].completed = true; tasks[index].progress = 1
        for i in blocks.indices where blocks[i].taskID == taskID { blocks[i].state = .finished }
        if session?.taskID == taskID {
            if session?.ended == false { try end(at: now) }
            session?.reviewed = true
        }
    }

    public mutating func reviewSession() {
        guard let value = session, value.ended else { return }
        if let index = blocks.firstIndex(where: { $0.id == value.blockID }) { blocks[index].state = .finished }
        session?.reviewed = true
    }

    public func notificationRequests(at now: Date) -> [LocalNotificationRequest] {
        var requests = blocks.compactMap { block -> LocalNotificationRequest? in
            guard block.state == .planned, let task = task(block.taskID), !task.completed,
                  block.reminderDate > now, block.reminderDate < block.end else { return nil }
            return .init(id: "local.plan.\(block.id)", taskID: task.id, blockID: block.id,
                         title: task.title, date: block.reminderDate, isSessionEnd: false)
        }
        if let session, let date = session.notificationDate, date > now, let task = task(session.taskID) {
            requests.append(.init(id: "local.session.\(session.id)", taskID: task.id, blockID: session.blockID,
                                  title: task.title, date: date, isSessionEnd: true))
        }
        return requests.sorted { $0.date < $1.date }
    }

    public func validate() throws {
        guard Set(tasks.map(\.id)).count == tasks.count,
              Set(blocks.map(\.id)).count == blocks.count else { throw LocalWatchError.invalidValue }
        for task in tasks {
            guard task.progress.isFinite, (0...1).contains(task.progress),
                  (1...180).contains(task.durationMinutes), task.deadline.timeIntervalSinceReferenceDate.isFinite,
                  Set(task.steps.map(\.id)).count == task.steps.count else { throw LocalWatchError.invalidValue }
        }
        for block in blocks {
            guard task(block.taskID) != nil, (1...1440).contains(block.durationMinutes),
                  block.start.timeIntervalSinceReferenceDate.isFinite else { throw LocalWatchError.invalidValue }
            if let date = block.reminderOverride {
                guard date.timeIntervalSinceReferenceDate.isFinite, date < block.end else { throw LocalWatchError.invalidValue }
            }
        }
        if let session {
            guard task(session.taskID) != nil, session.totalSeconds.isFinite, session.totalSeconds > 0,
                  session.remainingAtAnchor.isFinite, (0...session.totalSeconds).contains(session.remainingAtAnchor),
                  session.anchor.timeIntervalSinceReferenceDate.isFinite else { throw LocalWatchError.invalidValue }
            if let blockID = session.blockID {
                guard block(blockID)?.taskID == session.taskID else { throw LocalWatchError.invalidValue }
            }
        }
    }
}

/// Local-only envelope. Draft/Undo are persisted without changing task fields.
public struct LocalWatchDocument: Codable, Equatable, Sendable {
    public var version = 1
    public var state: LocalWatchState
    public var draft: LocalWatchDraft?
    public var undo: LocalWatchState?
    public init(state: LocalWatchState = .init(), draft: LocalWatchDraft? = nil, undo: LocalWatchState? = nil) {
        self.state = state; self.draft = draft; self.undo = undo
    }
    public static func load(from url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard value.version == 1 else { throw LocalWatchError.unsupportedDocumentVersion(value.version) }
        try value.validate()
        return value
    }
    public func save(to url: URL) throws {
        try validate()
        let data = try JSONEncoder().encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func validate() throws {
        try state.validate()
        try undo?.validate()
        if let draft {
            guard state.task(draft.taskID) != nil, draft.value.isFinite,
                  draft.date.timeIntervalSinceReferenceDate.isFinite else { throw LocalWatchError.invalidValue }
        }
    }
}
