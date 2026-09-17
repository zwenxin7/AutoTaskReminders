import Foundation

enum ExternalSyncExecutionMode: String, Codable, CaseIterable {
    case legacy
    case shadow
    case active
}

enum SchedulerStateExecutionMode: String, Codable, CaseIterable {
    case memoryOnly
    case dualWrite
    case restore
}

/// Internal rollout controls for reliability work. Command-line arguments using the
/// same keys override persisted defaults automatically through UserDefaults, e.g.
/// `-TaskReminderExternalSyncMode active`.
struct ReliabilityFeatureFlags {
    static let shared = ReliabilityFeatureFlags()

    static let reminderSyncModeKey = "TaskReminderExternalSyncMode"
    static let calendarSyncModeKey = "TaskReminderCalendarSyncMode"
    static let longTermCalendarSyncModeKey = "TaskReminderLongTermCalendarSyncMode"
    static let schedulerStateModeKey = "TaskReminderSchedulerStateMode"
    static let readinessGateKey = "TaskReminderReadinessGateEnabled"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var reminderSyncMode: ExternalSyncExecutionMode {
        mode(forKey: Self.reminderSyncModeKey, default: .shadow)
    }

    var calendarSyncMode: ExternalSyncExecutionMode {
        mode(forKey: Self.calendarSyncModeKey, default: .legacy)
    }

    /// Release 5 begins with recommendation/external-read shadow mode. Local schedule and Anchor
    /// intent is durable, but their dedicated Apple Calendar projection is not enabled until QA.
    var longTermCalendarSyncMode: ExternalSyncExecutionMode {
        mode(forKey: Self.longTermCalendarSyncModeKey, default: .shadow)
    }

    var schedulerStateMode: SchedulerStateExecutionMode {
        guard let raw = defaults.string(forKey: Self.schedulerStateModeKey),
              let value = SchedulerStateExecutionMode(rawValue: raw) else {
            return .dualWrite
        }
        return value
    }

    var readinessGateEnabled: Bool {
        guard defaults.object(forKey: Self.readinessGateKey) != nil else { return true }
        return defaults.bool(forKey: Self.readinessGateKey)
    }

    private func mode(
        forKey key: String,
        default defaultValue: ExternalSyncExecutionMode
    ) -> ExternalSyncExecutionMode {
        guard let raw = defaults.string(forKey: key),
              let value = ExternalSyncExecutionMode(rawValue: raw) else {
            return defaultValue
        }
        return value
    }
}
