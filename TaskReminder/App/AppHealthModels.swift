import Foundation
import Combine

enum CapabilityHealth: Equatable {
    case starting
    case ready(lastSuccess: Date?)
    case syncing(lastSuccess: Date?)
    case degraded(message: String, lastSuccess: Date?)
    case blocked(message: String)

    var isUsable: Bool {
        switch self {
        case .ready, .syncing(.some(_)), .degraded(_, .some(_)):
            return true
        case .starting, .syncing(.none), .degraded(_, .none), .blocked:
            return false
        }
    }

    var message: String? {
        switch self {
        case .degraded(let message, _), .blocked(let message):
            return message
        case .starting, .ready, .syncing:
            return nil
        }
    }

    var lastSuccess: Date? {
        switch self {
        case .ready(let date), .syncing(let date), .degraded(_, let date):
            return date
        case .starting, .blocked:
            return nil
        }
    }
}

enum AppLifecyclePhase: Equatable {
    case launching
    case running
    case sleeping
    case terminating
}

@MainActor
final class AppHealthState: ObservableObject {
    static let shared = AppHealthState()

    @Published private(set) var storage: CapabilityHealth = .starting
    @Published private(set) var reminders: CapabilityHealth = .starting
    @Published private(set) var calendar: CapabilityHealth = .starting
    @Published private(set) var lifecycle: AppLifecyclePhase = .launching
    @Published private(set) var isUserSessionAvailable = true

    init(
        storage: CapabilityHealth = .starting,
        reminders: CapabilityHealth = .starting,
        calendar: CapabilityHealth = .starting,
        lifecycle: AppLifecyclePhase = .launching
    ) {
        self.storage = storage
        self.reminders = reminders
        self.calendar = calendar
        self.lifecycle = lifecycle
    }

    var canUseLocalData: Bool { storage.isUsable }
    var hasReminderSnapshot: Bool { reminders.isUsable }
    var canPresentAutomatically: Bool {
        lifecycle == .running && storage.isUsable && isUserSessionAvailable
    }

    func setStorage(_ value: CapabilityHealth) { storage = value }
    func setReminders(_ value: CapabilityHealth) { reminders = value }
    func setCalendar(_ value: CapabilityHealth) { calendar = value }
    func setLifecycle(_ value: AppLifecyclePhase) { lifecycle = value }
    func setUserSessionAvailable(_ value: Bool) { isUserSessionAvailable = value }
}
