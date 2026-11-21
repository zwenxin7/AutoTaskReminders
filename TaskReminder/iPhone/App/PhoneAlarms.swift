#if os(iOS)
import AlarmKit
import AppIntents
import CryptoKit
import Foundation
import SwiftUI

@MainActor
enum PhoneAlarmRoute {
    static let notification = Notification.Name("TaskReminderPhoneAlarmRoute")
    private static var pending: (String, Date)?

    static func open(_ id: String, at date: Date) {
        pending = (id, date)
        NotificationCenter.default.post(name: notification, object: nil)
    }

    static func deliver(to store: PhoneStore) {
        guard store.remindersAccess, !store.tasks.isEmpty, let (id, date) = pending else { return }
        pending = nil
        store.openPlan(id, delivery: date)
    }
}

@available(iOS 26.0, *)
struct OpenPhonePlanIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Open Planned Task"
    static let openAppWhenRun = true
    @Parameter(title: "Plan") var blockID: String
    @Parameter(title: "Scheduled time") var delivery: Date

    init() {}
    init(id: String, delivery: Date) { blockID = id; self.delivery = delivery }

    @MainActor func perform() async throws -> some IntentResult {
        PhoneAlarmRoute.open(blockID, at: delivery)
        return .result()
    }
}

@available(iOS 26.0, *)
@MainActor
enum PhoneAlarms {
    private struct Metadata: AlarmMetadata {}
    private static let titlesKey = "plannedAlarmTitles.v1"

    static var permission: AlarmManager.AuthorizationState { AlarmManager.shared.authorizationState }

    static func authorize() async throws -> Bool {
        try await AlarmManager.shared.requestAuthorization() == .authorized
    }

    /// The app owns only one family of alarms. Return the IDs that remain handled by
    /// AlarmKit so the notification fallback does not queue the same block twice.
    static func reconcile(_ plans: [(LocalPhonePlan, String)], enabled: Bool) async -> (handled: Set<String>, issue: String?) {
        let manager = AlarmManager.shared
        var issue: String?
        let existing: [UUID: Alarm]
        do { existing = Dictionary(try manager.alarms.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        catch {
            let saved = UserDefaults.standard.dictionary(forKey: titlesKey) ?? [:]
            let known = Set(plans.compactMap { saved[identifier($0.0.id).uuidString] == nil ? nil : $0.0.id })
            return (known, "Could not verify system alarms. Check notification settings.")
        }

        let allowed = enabled && manager.authorizationState == .authorized
        if enabled && !allowed { issue = "System alarms are off. Using standard notifications." }
        let now = Date()
        let wanted = plans.compactMap { plan, title -> (id: UUID, plan: LocalPhonePlan, date: Date, title: String)? in
            let date = plan.snoozedUntil ?? plan.time.start
            guard date > now, date < plan.time.end else { return nil }
            return (identifier(plan.id), plan, date, String(title.prefix(100)))
        }.sorted { $0.date < $1.date }.prefix(32)
        let desired = allowed ? Dictionary(uniqueKeysWithValues: wanted.map { ($0.id, $0) }) : [:]
        let aliases = Dictionary(uniqueKeysWithValues: plans.map { (identifier($0.0.id), $0.0.id) })
        var titles = UserDefaults.standard.dictionary(forKey: titlesKey) as? [String: String] ?? [:]
        var handled = Set<String>()
        var cannotReplace = Set<UUID>()
        for (id, alarm) in existing {
            let next = desired[id]
            if let next, alarm.schedule == .fixed(next.date), titles[id.uuidString] == next.title {
                handled.insert(next.plan.id)
                continue
            }
            // A due alarm is left alone while its planned window remains active.
            if allowed, alarm.state == .alerting, let blockID = aliases[id],
               let plan = plans.first(where: { $0.0.id == blockID })?.0,
               case let .fixed(date) = alarm.schedule,
               abs(date.timeIntervalSince(plan.snoozedUntil ?? plan.time.start)) < 1, now < plan.time.end {
                handled.insert(blockID)
                continue
            }
            do { try manager.cancel(id: id); titles[id.uuidString] = nil }
            catch {
                issue = "A scheduled system alarm could not be updated."
                cannotReplace.insert(id)
                if let block = aliases[id] { handled.insert(block) }
            }
        }

        for (id, value) in desired where !handled.contains(value.plan.id) && !cannotReplace.contains(id) {
            let open = AlarmButton(text: "Open Task", textColor: .white, systemImageName: "arrow.up.right")
            let title = LocalizedStringResource(stringLiteral: value.title)
            let alert: AlarmPresentation.Alert
            if #available(iOS 26.1, *) {
                alert = AlarmPresentation.Alert(title: title, secondaryButton: open, secondaryButtonBehavior: .custom)
            } else {
                let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
                alert = AlarmPresentation.Alert(title: title, stopButton: stop, secondaryButton: open, secondaryButtonBehavior: .custom)
            }
            let attrs = AlarmAttributes(presentation: AlarmPresentation(alert: alert), metadata: Metadata(), tintColor: .blue)
            let config = AlarmManager.AlarmConfiguration.alarm(schedule: .fixed(value.date), attributes: attrs,
                secondaryIntent: OpenPhonePlanIntent(id: value.plan.id, delivery: value.date))
            do {
                _ = try await manager.schedule(id: id, configuration: config)
                handled.insert(value.plan.id)
                titles[id.uuidString] = value.title
            } catch {
                issue = "Some system alarms could not be scheduled. Standard notifications are used for those plans."
            }
        }
        titles = titles.filter { key, _ in
            guard let id = UUID(uuidString: key) else { return false }
            return desired[id] != nil || cannotReplace.contains(id)
        }
        UserDefaults.standard.set(titles, forKey: titlesKey)
        return (handled, issue)
    }

    private static func identifier(_ block: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("TaskReminderAlarm:" + block).utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
#endif
