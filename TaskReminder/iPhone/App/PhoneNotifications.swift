#if os(iOS)
import Foundation
import UserNotifications

@MainActor
enum PhoneNotificationPlan {
    private struct Reminder {
        let id: String
        let date: Date
        let title: String
        let blockID: String?
    }

    private static let prefix = "taskreminder.phone."

    static func replace(plans: [(LocalPhonePlan, String)], session: PhoneFocusSession?) async throws -> String? {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: break
        default:
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier))
            return "Notifications are off. Enable them to receive scheduled reminders."
        }
        let now = Date()
        var wanted = plans.compactMap { block, title -> Reminder? in
            let date = block.snoozedUntil ?? block.time.start
            guard date > now, date < block.time.end else { return nil }
            return Reminder(id: prefix + block.id, date: date, title: title, blockID: block.id)
        }.sorted { $0.date < $1.date }
        wanted = Array(wanted.prefix(59))
        if let session, let end = session.interval?.upperBound, end > now {
            wanted.append(Reminder(id: prefix + "focus-" + session.id.uuidString, date: end, title: "Focus time ended", blockID: nil))
        }
        let identifiers = Set(wanted.map(\.id))
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { !identifiers.contains($0) })
        let previous = Dictionary(uniqueKeysWithValues: pending.map { ($0.identifier, $0) })
        for reminder in wanted {
            let date = reminder.date.timeIntervalSinceReferenceDate
            if let existing = previous[reminder.id], existing.content.title == reminder.title,
               existing.content.userInfo["time"] as? Double == date { continue }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.blockID == nil ? "Open TaskReminder to finish your session." : "Your planned work block is ready."
            content.sound = .default
            content.userInfo["time"] = date
            if let id = reminder.blockID { content.userInfo["block"] = id }
            else { content.userInfo["focus"] = session?.id.uuidString }
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = .gmt
            var components = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.date)
            components.timeZone = .gmt
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            if trigger.nextTriggerDate() != nil {
                try await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
            }
        }
        return plans.filter { ($0.0.snoozedUntil ?? $0.0.time.start) > now }.count > 59
            ? "Reminders are scheduled for the next 59 blocks. Open the app to refresh later reminders." : nil
    }
}
#endif
