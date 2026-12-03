import SwiftUI

/// Shown when an event made in the sidebar Calendar starts.
struct EventReminderView: View {
    let event: ScheduleEvent
    let onDelay: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "calendar").foregroundColor(.primaryBlue)
                Text("Event starting").font(.system(size: 12, weight: .medium)).foregroundColor(.textSecondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title.isEmpty ? "Untitled event" : event.title)
                    .font(.system(size: 17, weight: .semibold)).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("event-reminder-title")
                Text(LaterText.range(DateInterval(start: event.startDate, end: event.endDate)))
                    .font(.system(size: 13)).foregroundColor(.textSecondary).monospacedDigit()
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Remind in 5 min", action: onDelay)
                    .buttonStyle(ReminderAlertButtonStyle())
                    .accessibilityIdentifier("event-reminder-delay")
                Button("OK", action: onDismiss)
                    .buttonStyle(ReminderAlertButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("event-reminder-ok")
            }
        }
        .padding(18)
        .frame(width: 360, alignment: .leading)
        .solidPanelStyle(cornerRadius: 14, borderWidth: 1)
    }
}
