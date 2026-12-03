import SwiftUI

struct DailyPlanBlockEditor: View {
    let task: TaskItem
    let isExisting: Bool
    let onSave: (DailyPlanBlock) -> String?
    let onRemove: () -> Void
    let onClose: () -> Void
    @State private var block: DailyPlanBlock
    @State private var error: String?

    init(task: TaskItem, block: DailyPlanBlock, isExisting: Bool, onSave: @escaping (DailyPlanBlock) -> String?, onRemove: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.task = task; self.isExisting = isExisting; self.onSave = onSave
        self.onRemove = onRemove; self.onClose = onClose; _block = State(initialValue: block)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isExisting ? "Edit planned task" : "Schedule task").font(.system(size: 20, weight: .bold))
            Text(task.title).font(.system(size: 15, weight: .semibold))
            Text("\(task.reminderListName ?? "Task Type") · Estimated \(task.durationMinutes) min").captionStyle()
            HStack {
                Text("Date")
                Spacer()
                CompactHoverDateWheel(date: $block.startDate, accessibilityLabel: "Planned date")
            }.zIndex(210)
            HStack {
                Text("Start time")
                Spacer()
                CompactHoverTimeWheel(date: $block.startDate, minuteStep: 15, accessibilityLabel: "Planned start time")
            }
            .zIndex(200)
            HStack {
                Text("Duration")
                Spacer()
                CompactHoverWheelPicker(selection: $block.durationMinutes,
                    options: EdgeCalendarEditRules.lengthOptions(minimum: DailyPlanRules.minimumMinutes, maximum: 1_440, including: block.durationMinutes).map {
                        HoverWheelOption(value: $0, title: HoverWheelRules.durationTitle(minutes: $0))
                    }, compactWidth: 108, accessibilityLabel: "Planned duration")
            }
            .zIndex(190)
            Text("\(block.startDate.formatted(date: .abbreviated, time: .shortened))–\(block.endDate.formatted(date: .omitted, time: .shortened))").captionStyle()
            Text("Choose any time in 15-minute increments. Availability and calendar events are shown for reference.").captionStyle()
            if let error { Text(error).font(.system(size: 12)).foregroundColor(.primaryRed) }
            HStack {
                if isExisting { Button("Remove", role: .destructive, action: onRemove).accessibilityIdentifier("calendar-plan-remove") }
                Spacer()
                Button("Cancel", action: onClose).accessibilityIdentifier("calendar-plan-cancel")
                Button("Save") { error = onSave(block); if error == nil { onClose() } }
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
                    .accessibilityIdentifier("calendar-plan-save")
            }
        }.padding(24).frame(width: 400)
    }
}
