import Foundation

enum SyncOperationKind: String, Codable, CaseIterable, Sendable {
    case reminderState
    case transferredReminderDelete
    case quickTodoCalendarProjection
    case quickTodoCalendarDelete
    case scheduleEventProjection
    case scheduleEventDelete
    case longTermAnchorProjection
    case longTermAnchorDelete
}

enum SyncOperationState: String, Codable, CaseIterable, Sendable {
    case pending
    case inFlight
    case blocked
}

enum ReminderDueDateIntent: Equatable, Sendable {
    case unchanged
    case clear
    case set(Date)
}

extension ReminderDueDateIntent: Codable {
    private enum CodingKeys: String, CodingKey {
        case action
        case date
    }

    private enum Action: String, Codable {
        case unchanged
        case clear
        case set
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Action.self, forKey: .action) {
        case .unchanged:
            self = .unchanged
        case .clear:
            self = .clear
        case .set:
            self = .set(try container.decode(Date.self, forKey: .date))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unchanged:
            try container.encode(Action.unchanged, forKey: .action)
        case .clear:
            try container.encode(Action.clear, forKey: .action)
        case .set(let date):
            try container.encode(Action.set, forKey: .action)
            try container.encode(date, forKey: .date)
        }
    }
}

enum ReminderCompletionIntent: Equatable, Sendable {
    case unchanged
    case set(isCompleted: Bool, completionDate: Date?)
}

enum ReminderAlarmIntent: Equatable, Codable, Sendable {
    case clear
    case set(minutesPrior: Int)

    private enum CodingKeys: String, CodingKey {
        case action
        case minutesPrior
    }

    private enum Action: String, Codable {
        case clear
        case set
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Action.self, forKey: .action) {
        case .clear:
            self = .clear
        case .set:
            self = .set(minutesPrior: try container.decode(Int.self, forKey: .minutesPrior))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .clear:
            try container.encode(Action.clear, forKey: .action)
        case .set(let minutesPrior):
            try container.encode(Action.set, forKey: .action)
            try container.encode(minutesPrior, forKey: .minutesPrior)
        }
    }
}

extension ReminderCompletionIntent: Codable {
    private enum CodingKeys: String, CodingKey {
        case action
        case isCompleted
        case completionDate
    }

    private enum Action: String, Codable {
        case unchanged
        case set
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Action.self, forKey: .action) {
        case .unchanged:
            self = .unchanged
        case .set:
            self = .set(
                isCompleted: try container.decode(Bool.self, forKey: .isCompleted),
                completionDate: try container.decodeIfPresent(Date.self, forKey: .completionDate)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .unchanged:
            try container.encode(Action.unchanged, forKey: .action)
        case .set(let isCompleted, let completionDate):
            try container.encode(Action.set, forKey: .action)
            try container.encode(isCompleted, forKey: .isCompleted)
            try container.encodeIfPresent(completionDate, forKey: .completionDate)
        }
    }
}

struct ReminderStateSyncPayload: Codable, Equatable, Sendable {
    var reminderID: String
    var dueDate: ReminderDueDateIntent
    /// `nil` is the backward-compatible meaning for payloads written before timed due dates.
    var dueDateHasTime: Bool?
    /// `nil` means "leave existing alarms unchanged" so legacy operations are non-destructive.
    var alarm: ReminderAlarmIntent?
    var completion: ReminderCompletionIntent
    var completionCorrelationID: UUID?
    /// nil leaves notes untouched. Detaching keeps the identity with a nil parentID.
    var hierarchy: TaskHierarchyMetadata?

    init(
        reminderID: String,
        dueDate: ReminderDueDateIntent = .unchanged,
        dueDateHasTime: Bool? = nil,
        alarm: ReminderAlarmIntent? = nil,
        completion: ReminderCompletionIntent = .unchanged,
        completionCorrelationID: UUID? = nil,
        hierarchy: TaskHierarchyMetadata? = nil
    ) {
        self.reminderID = reminderID
        self.dueDate = dueDate
        self.dueDateHasTime = dueDateHasTime
        self.alarm = alarm
        self.completion = completion
        self.completionCorrelationID = completionCorrelationID
        self.hierarchy = hierarchy
    }
}

struct TransferredReminderDeleteSyncPayload: Codable, Equatable, Sendable {
    var reminderID: String
}

struct QuickTodoCalendarProjectionSyncPayload: Codable, Equatable, Sendable {
    var quickTodoID: UUID
    var title: String
    var createdAt: Date
    var completedAt: Date?
    var calendarEventID: String?
    var stableIdentity: String
}

struct QuickTodoCalendarDeleteSyncPayload: Codable, Equatable, Sendable {
    var quickTodoID: UUID
    var calendarEventID: String?
    var stableIdentity: String
}

struct ScheduleEventProjectionSyncPayload: Codable, Equatable, Sendable {
    var event: ScheduleEvent
    var editScope: RecurringEditScope
    var occurrenceStartDate: Date?
}

struct ScheduleEventDeleteSyncPayload: Codable, Equatable, Sendable {
    var scheduleEventID: UUID
    var calendarEventID: String?
    var stableIdentity: String
    var editScope: RecurringEditScope
    var occurrenceStartDate: Date?
}

struct LongTermAnchorProjectionSyncPayload: Codable, Equatable, Sendable {
    var anchor: LongTermAnchor
}

struct LongTermAnchorDeleteSyncPayload: Codable, Equatable, Sendable {
    var anchorID: UUID
    var calendarEventID: String?
    var stableIdentity: String
}

/// A versioned, durable description of desired external state. Executors must treat every
/// case as absolute and idempotent because an operation can be replayed after a crash.
enum SyncOperationPayload: Equatable, Sendable {
    static let currentVersion = 2

    case reminderState(ReminderStateSyncPayload)
    case transferredReminderDelete(TransferredReminderDeleteSyncPayload)
    case quickTodoCalendarProjection(QuickTodoCalendarProjectionSyncPayload)
    case quickTodoCalendarDelete(QuickTodoCalendarDeleteSyncPayload)
    case scheduleEventProjection(ScheduleEventProjectionSyncPayload)
    case scheduleEventDelete(ScheduleEventDeleteSyncPayload)
    case longTermAnchorProjection(LongTermAnchorProjectionSyncPayload)
    case longTermAnchorDelete(LongTermAnchorDeleteSyncPayload)

    var scheduleOccurrence: Date? {
        switch self {
        case .scheduleEventProjection(let payload) where payload.editScope != .allEvents:
            return payload.occurrenceStartDate
        case .scheduleEventDelete(let payload) where payload.editScope != .allEvents:
            return payload.occurrenceStartDate
        default:
            return nil
        }
    }

    var kind: SyncOperationKind {
        switch self {
        case .reminderState: return .reminderState
        case .transferredReminderDelete: return .transferredReminderDelete
        case .quickTodoCalendarProjection: return .quickTodoCalendarProjection
        case .quickTodoCalendarDelete: return .quickTodoCalendarDelete
        case .scheduleEventProjection: return .scheduleEventProjection
        case .scheduleEventDelete: return .scheduleEventDelete
        case .longTermAnchorProjection: return .longTermAnchorProjection
        case .longTermAnchorDelete: return .longTermAnchorDelete
        }
    }
}

extension SyncOperationPayload: Codable {
    private enum CodingKeys: String, CodingKey {
        case version
        case kind
        case reminderState
        case transferredReminderDelete
        case quickTodoCalendarProjection
        case quickTodoCalendarDelete
        case scheduleEventProjection
        case scheduleEventDelete
        case longTermAnchorProjection
        case longTermAnchorDelete
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard (1...Self.currentVersion).contains(version) else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Unsupported sync payload version \(version)"
            )
        }

        switch try container.decode(SyncOperationKind.self, forKey: .kind) {
        case .reminderState:
            self = .reminderState(
                try container.decode(ReminderStateSyncPayload.self, forKey: .reminderState)
            )
        case .transferredReminderDelete:
            self = .transferredReminderDelete(
                try container.decode(
                    TransferredReminderDeleteSyncPayload.self,
                    forKey: .transferredReminderDelete
                )
            )
        case .quickTodoCalendarProjection:
            self = .quickTodoCalendarProjection(
                try container.decode(
                    QuickTodoCalendarProjectionSyncPayload.self,
                    forKey: .quickTodoCalendarProjection
                )
            )
        case .quickTodoCalendarDelete:
            self = .quickTodoCalendarDelete(
                try container.decode(
                    QuickTodoCalendarDeleteSyncPayload.self,
                    forKey: .quickTodoCalendarDelete
                )
            )
        case .scheduleEventProjection:
            self = .scheduleEventProjection(
                try container.decode(
                    ScheduleEventProjectionSyncPayload.self,
                    forKey: .scheduleEventProjection
                )
            )
        case .scheduleEventDelete:
            self = .scheduleEventDelete(
                try container.decode(
                    ScheduleEventDeleteSyncPayload.self,
                    forKey: .scheduleEventDelete
                )
            )
        case .longTermAnchorProjection:
            self = .longTermAnchorProjection(
                try container.decode(
                    LongTermAnchorProjectionSyncPayload.self,
                    forKey: .longTermAnchorProjection
                )
            )
        case .longTermAnchorDelete:
            self = .longTermAnchorDelete(
                try container.decode(
                    LongTermAnchorDeleteSyncPayload.self,
                    forKey: .longTermAnchorDelete
                )
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(kind, forKey: .kind)
        switch self {
        case .reminderState(let payload):
            try container.encode(payload, forKey: .reminderState)
        case .transferredReminderDelete(let payload):
            try container.encode(payload, forKey: .transferredReminderDelete)
        case .quickTodoCalendarProjection(let payload):
            try container.encode(payload, forKey: .quickTodoCalendarProjection)
        case .quickTodoCalendarDelete(let payload):
            try container.encode(payload, forKey: .quickTodoCalendarDelete)
        case .scheduleEventProjection(let payload):
            try container.encode(payload, forKey: .scheduleEventProjection)
        case .scheduleEventDelete(let payload):
            try container.encode(payload, forKey: .scheduleEventDelete)
        case .longTermAnchorProjection(let payload):
            try container.encode(payload, forKey: .longTermAnchorProjection)
        case .longTermAnchorDelete(let payload):
            try container.encode(payload, forKey: .longTermAnchorDelete)
        }
    }
}

struct SyncOperationRecord: Identifiable, Equatable, Sendable {
    var id: UUID
    var coalescingKey: String
    var targetID: String
    var kind: SyncOperationKind
    var payload: SyncOperationPayload
    var generation: Int64
    var state: SyncOperationState
    var attemptCount: Int64
    var createdAt: Date
    var updatedAt: Date
    var nextAttemptAt: Date?
    var inFlightAt: Date?
    var lastError: String?
}

struct SyncRetryPolicy: Equatable, Sendable {
    var initialDelay: TimeInterval = 5
    var maximumDelay: TimeInterval = 15 * 60
    var maximumJitterFraction: Double = 0.2

    func nextAttemptDate(
        afterAttempt attempt: Int64,
        now: Date,
        jitterFraction: Double
    ) -> Date {
        let exponent = max(0, min(attempt - 1, 62))
        let delay = min(maximumDelay, initialDelay * pow(2, Double(exponent)))
        let boundedJitter = min(
            max(jitterFraction, 0),
            max(maximumJitterFraction, 0)
        )
        return now.addingTimeInterval(
            min(maximumDelay, delay * (1 + boundedJitter))
        )
    }
}
