import SwiftUI
import UniformTypeIdentifiers

struct DailyPlanTaskBlockView: View {
    let block: DailyPlanBlock
    let height: CGFloat
    let onEdit: () -> Void
    let onMove: (Int) -> Void
    let onResize: (Int) -> Void
    let onRemove: () -> Void
    @GestureState private var dragY: CGFloat = 0
    @GestureState private var resizeY: CGFloat = 0
    private var editable: Bool { block.state != .started && block.state != .completed }
    private var resizeMinutes: Int { DailyPlanRules.snappedMinutes(Double(resizeY / 64 * 60)) }
    private var preview: DailyPlanBlock {
        var value = block
        value.startDate = value.startDate.addingTimeInterval(Double(DailyPlanRules.snappedMinutes(Double(dragY / 64 * 60))) * 60)
        value.durationMinutes += resizeMinutes
        return value
    }
    private var previewHeight: CGFloat { max(16, height + resizeY) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Text(block.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onEdit) { Image(systemName: "ellipsis") }
                    .buttonStyle(.plain).disabled(!editable).help("Edit planned time and duration")
            }
            if previewHeight >= 30 {
                Text("\(preview.startDate.formatted(date: .omitted, time: .shortened))–\(preview.endDate.formatted(date: .omitted, time: .shortened)) · \(preview.durationMinutes)m" + (block.state == .needsReplan ? " · Needs replan" : ""))
                    .font(.system(size: 9)).foregroundColor(.textSecondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, previewHeight >= 30 ? 3 : 0)
        .frame(maxWidth: .infinity, minHeight: previewHeight, maxHeight: previewHeight, alignment: .topLeading)
        .listThemeSurface(.outer, radius: 6)
        .overlay(alignment: .leading) { Rectangle().fill(block.state == .needsReplan ? Color.primaryRed : Color.accentColor).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .opacity(block.state == .completed ? 0.5 : 1)
        .overlay(alignment: .bottom) {
            if editable {
                Capsule().fill(Color.textSecondary).frame(width: 22, height: 2)
                    .frame(width: 40, height: 8).contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .updating($resizeY) { value, offset, transaction in
                            transaction.animation = nil
                            offset = min(CGFloat(240 - block.durationMinutes) / 60 * 64,
                                         max(CGFloat(15 - block.durationMinutes) / 60 * 64, value.translation.height))
                        }
                        .onEnded { value in
                            let delta = min(240 - block.durationMinutes, max(15 - block.durationMinutes,
                                DailyPlanRules.snappedMinutes(Double(value.translation.height / 64 * 60))))
                            if delta != 0 { onResize(delta) }
                        })
                    .onHover { hover in if hover { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() } }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if editable { onEdit() } }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global).updating($dragY) { value, offset, transaction in
            transaction.animation = nil
            if editable { offset = value.translation.height }
        }.onEnded { value in
            let delta = DailyPlanRules.snappedMinutes(Double(value.translation.height / 64 * 60))
            if editable && delta != 0 { onMove(delta) }
        })
        // Follow every pixel; snap only the saved time when the mouse is released.
        .offset(y: dragY)
        .zIndex(dragY == 0 && resizeY == 0 ? 3 : 10)
        .transaction { $0.animation = nil }
        .onHover { hover in if editable && hover { NSCursor.openHand.set() } else { NSCursor.arrow.set() } }
        .contextMenu {
            Button("Edit time…", action: onEdit).disabled(!editable)
            Button("Remove from plan", action: onRemove).disabled(block.state == .started)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(block.title), \(block.durationMinutes) minutes, \(block.state.rawValue)")
        .listTheme(block.taskTypeListID)
    }
}

struct DailyPlanCalendarView: View {
    let day: Date
    let context: DailyPlanCalendarContext
    let blocks: [DailyPlanBlock]
    let onPlace: (String, Date) -> Void
    let onEdit: (DailyPlanBlock) -> Void
    let onChange: (DailyPlanBlock, Int, Int) -> Void
    let onRemove: (DailyPlanBlock) -> Void
    @State private var hoverMinute: Int?
    private let calendar = Calendar.autoupdatingCurrent
    private let hourHeight: CGFloat = 64

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("15-minute grid").captionStyle()
            }.padding(8)
            HStack(spacing: 10) {
                legend("Availability", color: .primaryGreen)
                legend("Calendar", color: .textSecondary)
                legend("Tasks", color: .primaryBlue)
                legend("Anchor", color: .purple)
            }.padding(.horizontal, 8).padding(.bottom, 8)
            if !allDayTitles.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Text("all-day").font(.system(size: 9)).foregroundColor(.textSecondary).frame(width: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(allDayTitles, id: \.self) { Text($0).font(.system(size: 10)).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }.padding(6).background(Color.primary.opacity(0.035))
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    GeometryReader { geometry in
                        let columns = DailyPlanRules.columns(for: blocks)
                        ZStack(alignment: .topLeading) {
                            grid
                            availability(width: geometry.size.width)
                            calendarEvents(width: geometry.size.width)
                            ForEach(blocks) { block in
                                let column = columns[block.id] ?? (index: 0, count: 1)
                                let width = max(40, geometry.size.width - 78) / CGFloat(column.count)
                                DailyPlanTaskBlockView(block: block, height: blockHeight(block.startDate, block.endDate), onEdit: { onEdit(block) }, onMove: { onChange(block, $0, 0) }, onResize: { onChange(block, 0, $0) }, onRemove: { onRemove(block) })
                                    .frame(width: max(1, width - 2))
                                    .offset(x: 68 + CGFloat(column.index) * width, y: offset(block.startDate))
                            }
                            if let minute = hoverMinute {
                                HStack {
                                    Text("\(minute / 60):\(String(format: "%02d", minute % 60))").font(.system(size: 10))
                                    Rectangle().fill(Color.primaryBlue).frame(height: 1)
                                }.foregroundColor(.primaryBlue).offset(x: 48, y: CGFloat(minute) / 60 * hourHeight).allowsHitTesting(false)
                            }
                            if calendar.isDateInToday(day) {
                                TimelineView(.periodic(from: .now, by: 30)) { value in
                                    Rectangle().fill(Color.primaryRed).frame(width: max(20, geometry.size.width - 48), height: 1)
                                        .offset(x: 48, y: offset(value.date))
                                }.allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .onDrop(of: [UTType.text], delegate: DailyPlanDropDelegate(day: day, onHover: { hoverMinute = $0 }, onPlace: onPlace))
                    }.frame(height: 24 * hourHeight)
                }
                .onAppear { proxy.scrollTo("plan-hour-\(max(7, calendar.component(.hour, from: Date()) - 1))", anchor: .top) }
            }
        }
        .background(Color.cardBackground.opacity(0.3))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.borderColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("daily-plan-calendar")
    }

    private func legend(_ title: String, color: Color) -> some View {
        HStack(spacing: 3) { Circle().fill(color).frame(width: 5, height: 5); Text(title).font(.system(size: 9)).foregroundColor(.textSecondary) }
    }

    private var allDayTitles: [String] {
        Array(Set(context.events.filter { $0.event.isAllDay }.map { $0.event.title } + context.externalEvents.filter(\.isAllDay).map(\.title))).sorted()
    }

    private var grid: some View {
        VStack(spacing: 0) {
            ForEach(0..<24) { hour in
                HStack(alignment: .top, spacing: 6) {
                    Text(String(format: "%02d:00", hour)).font(.system(size: 10, design: .monospaced)).foregroundColor(.textSecondary).frame(width: 42, alignment: .trailing)
                    Rectangle().fill(Color.borderColor.opacity(0.6)).frame(height: 0.5)
                }.frame(height: hourHeight, alignment: .top).id("plan-hour-\(hour)")
            }
        }
    }

    @ViewBuilder private func availability(width: CGFloat) -> some View {
        ForEach(context.availability) { block in
            if let interval = AvailabilityRules.occurrence(for: block, on: day, calendar: calendar) {
                Rectangle().fill(Color.primaryGreen.opacity(0.12))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.primaryGreen.opacity(0.5)).frame(width: 2) }
                    .overlay(alignment: .topLeading) { Text("Auto reminders").font(.system(size: 9)).foregroundColor(.primaryGreen).padding(4) }
                    .frame(width: max(20, width - 48), height: blockHeight(interval.start, interval.end))
                    .offset(x: 48, y: offset(interval.start)).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private func calendarEvents(width: CGFloat) -> some View {
        ForEach(context.events.filter { !$0.event.isAllDay }) { event in
            eventCard(event.event.title, start: event.startDate, end: event.endDate, width: width, color: Color(hex: event.event.colorHex))
        }
        ForEach(context.externalEvents.filter { !$0.isAllDay }) { event in
            eventCard(event.title, start: event.startDate, end: event.endDate, width: width, color: Color(hex: event.calendarColorHex))
        }
        ForEach(context.anchors) { anchor in
            eventCard("◇ \(anchor.title)", start: anchor.startDate, end: anchor.endDate, width: width, color: .purple)
                .help("Protected Long-Term Anchor · Change it in Weekly Calendar")
        }
    }

    private func eventCard(_ title: String, start: Date, end: Date, width: CGFloat, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
            Text("\(start.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))").font(.system(size: 9)).lineLimit(1)
        }.padding(4).frame(width: max(40, width - 78), height: blockHeight(start, end), alignment: .topLeading)
            .background(color.opacity(0.22)).overlay(RoundedRectangle(cornerRadius: 5).stroke(color.opacity(0.6)))
            .cornerRadius(5).offset(x: 68, y: offset(start)).allowsHitTesting(false)
    }

    private func offset(_ date: Date) -> CGFloat {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        if date <= start { return 0 }
        if date >= end { return 24 * hourHeight }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return CGFloat((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) / 60 * hourHeight
    }
    private func blockHeight(_ start: Date, _ end: Date) -> CGFloat { max(17, offset(end) - offset(start)) }
}

private struct DailyPlanDropDelegate: DropDelegate {
    let day: Date
    let onHover: (Int?) -> Void
    let onPlace: (String, Date) -> Void
    func dropUpdated(info: DropInfo) -> DropProposal? {
        onHover(min(1425, max(0, DailyPlanRules.snappedMinutes(Double(info.location.y / 64 * 60)))))
        return DropProposal(operation: .copy)
    }
    func dropExited(info: DropInfo) { onHover(nil) }
    func performDrop(info: DropInfo) -> Bool {
        onHover(nil)
        let minutes = min(1425, max(0, DailyPlanRules.snappedMinutes(Double(info.location.y / 64 * 60))))
        guard let start = Calendar.autoupdatingCurrent.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day),
              let provider = info.itemProviders(for: [UTType.text]).first else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String, text.hasPrefix("taskreminder-plan:") else { return }
            let id = String(text.dropFirst("taskreminder-plan:".count))
            DispatchQueue.main.async { onPlace(id, start) }
        }
        return true
    }
}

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
                Text("Start time")
                Spacer()
                CompactHoverTimeWheel(date: $block.startDate, accessibilityLabel: "Planned start time")
            }
            .zIndex(200)
            HStack {
                Text("Duration")
                Spacer()
                CompactHoverWheelPicker(selection: $block.durationMinutes,
                    options: stride(from: 15, through: 240, by: 15).map {
                        HoverWheelOption(value: $0, title: HoverWheelRules.durationTitle(minutes: $0))
                    }, compactWidth: 108, accessibilityLabel: "Planned duration")
            }
            .zIndex(190)
            Text("\(block.startDate.formatted(date: .abbreviated, time: .shortened))–\(block.endDate.formatted(date: .omitted, time: .shortened))").captionStyle()
            Text("Choose any time in 15-minute increments. Availability and calendar events are shown for reference.").captionStyle()
            if let error { Text(error).font(.system(size: 12)).foregroundColor(.primaryRed) }
            HStack {
                if isExisting { Button("Remove", role: .destructive, action: onRemove) }
                Spacer()
                Button("Cancel", action: onClose)
                Button("Save") { error = onSave(block); if error == nil { onClose() } }
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            }
        }.padding(24).frame(width: 400)
    }
}
