import AppKit
import SwiftUI

struct WeeklyCalendarSplitLayout {
    static let defaultSidebarWidth: CGFloat = 300
    static let minimumSidebarWidth: CGFloat = 240
    static let maximumSidebarWidth: CGFloat = 520
    static let minimumCalendarWidth: CGFloat = 720
    static let defaultAllDayHeight: CGFloat = 38
    static let minimumAllDayHeight: CGFloat = 32
    static let maximumAllDayHeight: CGFloat = 220

    static func sidebarWidth(proposed: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let availableMaximum = max(minimumSidebarWidth, availableWidth - minimumCalendarWidth)
        let maximum = min(maximumSidebarWidth, availableMaximum)
        return min(max(proposed, minimumSidebarWidth), maximum)
    }

    static func allDayHeight(proposed: CGFloat) -> CGFloat {
        min(max(proposed, minimumAllDayHeight), maximumAllDayHeight)
    }
}

private enum WeeklyCalendarResizeAxis {
    case horizontal
    case vertical
}

private struct WeeklyCalendarResizeHandle: View {
    let axis: WeeklyCalendarResizeAxis
    let onIncrement: () -> Void
    let onDecrement: () -> Void
    let onReset: () -> Void

    @State private var isHovering = false

    private var helpText: String {
        switch axis {
        case .horizontal:
            return "Drag up or down to resize the all-day area. Double-click to reset."
        case .vertical:
            return "Drag left or right to resize the tasks sidebar. Double-click to reset."
        }
    }

    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(isHovering ? Color.primaryBlue.opacity(0.75) : Color.borderColor)
                .frame(
                    width: axis == .vertical ? 1 : nil,
                    height: axis == .horizontal ? 1 : nil
                )
            Capsule()
                .fill(isHovering ? Color.primaryBlue : Color.textSecondary.opacity(0.65))
                .frame(
                    width: axis == .horizontal ? 38 : 3,
                    height: axis == .vertical ? 38 : 3
                )
                .opacity(isHovering ? 1 : 0.55)
        }
        .frame(
            width: axis == .vertical ? 9 : nil,
            height: axis == .horizontal ? 9 : nil
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                (axis == .horizontal ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .onTapGesture(count: 2, perform: onReset)
        .focusable()
        .onMoveCommand { direction in
            switch (axis, direction) {
            case (.horizontal, .up), (.vertical, .right): onDecrement()
            case (.horizontal, .down), (.vertical, .left): onIncrement()
            default: break
            }
        }
        .help(helpText)
        .accessibilityLabel(axis == .horizontal ? "All-day area height" : "Tasks sidebar width")
        .accessibilityHint(helpText)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onIncrement()
            case .decrement: onDecrement()
            @unknown default: break
            }
        }
    }
}

private struct AvailabilityOccurrence: Identifiable {
    var id: String
    var block: AvailabilityBlock
    var interval: DateInterval
}

struct WeeklyCalendarView: View {
    @ObservedObject private var navigation: CalendarNavigation
    private let usesLiveData: Bool
    @ObservedObject private var dailyPlan = DailyPlanManager.shared
    @ObservedObject private var store = LongTermStore.shared
    @ObservedObject private var coordinator = LongTermCoordinator.shared
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var health = AppHealthState.shared
    @ObservedObject private var listThemes = ListThemeStore.shared
    @StateObject private var browsing = CalendarBrowseState()
    @StateObject private var history = CalendarEditHistory()
    @Environment(\.undoManager) private var undoManager
    @State private var editingDailyBlock: DailyPlanBlock?
    @State private var originalDailyBlock: DailyPlanBlock?
    @State private var editingEvent: ScheduleEvent?
    @State private var editingAvailability: AvailabilityBlock?
    @State private var editingAnchor: LongTermAnchor?
    @State private var editingOccurrenceStart: Date?
    @State private var editingEventOriginal: ScheduleEvent?
    @State private var editScope: RecurringEditScope = .allEvents
    @State private var calendarChoices: [CalendarListSnapshot] = []
    @State private var taskTypeChoices: [ReminderListSnapshot] = []
    @State private var statusMessage: String?
    @State private var showDatePicker = false
    @State private var showLongTerm = false
    @State private var search = ""
    @State private var expandedTaskGroups: Set<String> = ["Overdue", "Upcoming"]
    @State private var expandedAllDayDate: Date?
    @GestureState private var rangePreview: CalendarTimeSelection?
    @State private var sidebarDragOrigin: CGFloat?
    @State private var allDayDragOrigin: CGFloat?
    @AppStorage("weeklyCalendar.sidebarWidth") private var preferredSidebarWidth = Double(WeeklyCalendarSplitLayout.defaultSidebarWidth)
    @AppStorage("weeklyCalendar.allDayHeight") private var preferredAllDayHeight = Double(WeeklyCalendarSplitLayout.defaultAllDayHeight)
    private let calendar = Calendar.autoupdatingCurrent
    private let hourHeight: CGFloat = 64
    private var weekStart: Date { navigation.weekStart }
    private var weekDates: [Date] { navigation.visibleDates }
    private var planningTasks: [TaskItem] { sync.planningTasks.filter { !$0.isCompleted } }

    init(navigation: CalendarNavigation? = nil, usesLiveData: Bool = true) {
        self.navigation = navigation ?? .shared; self.usesLiveData = usesLiveData
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if navigation.mode == .day { dayStrip }
            Divider()
            calendarWorkspace
            Divider()
            HStack {
                Text(history.error ?? statusMessage ?? "Drag tasks to plan · Drag blocks to move · Drag an edge to resize · ⌘Z to undo")
                    .font(.system(size: 11)).foregroundColor(history.error == nil ? .textSecondary : .primaryRed)
                Spacer()
                calendarStatusIcon
            }.padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(Color.appBackground)
        .task(id: weekStart) { await refresh() }
        .onAppear { markDisplayedTodayReviewed() }
        .onChange(of: navigation.selectedDate) { _ in markDisplayedTodayReviewed() }
        .popover(item: $editingEvent) { value in
            ScheduleEventEditor(event: value, isExisting: store.scheduleEvents.contains { $0.id == value.id }, scope: $editScope,
                onSave: { event, scope in
                    let old = scope == .allEvents ? store.scheduleEvents.first { $0.id == event.id } : editingEventOriginal
                    if saveEvent(event, replacing: old, scope: scope, occurrence: editingOccurrenceStart) { editingEvent = nil }
                }, onDelete: { event, scope in
                    if store.deleteScheduleEvent(id: event.id, scope: scope, occurrenceStartDate: editingOccurrenceStart) {
                        editingEvent = nil; Task { await refresh() }
                    } else { currentStatus(store.calendarError) }
                }, onCancel: { editingEvent = nil }, onAvailability: { event in
                    editingEvent = nil
                    DispatchQueue.main.async { createAvailability(start: event.startDate, end: event.endDate) }
                })
        }
        .sheet(item: $editingAvailability) { value in
            AvailabilityBlockEditor(block: value, taskTypes: taskTypeChoices,
                isExisting: store.availabilityBlocks.contains { $0.id == value.id },
                onSave: { block in if saveAvailability(block, replacing: store.availabilityBlocks.first { $0.id == block.id }) { editingAvailability = nil } },
                onDelete: { block in
                    if store.deleteAvailabilityBlock(id: block.id) {
                        history.record("Remove Availability", in: undoManager) { _ = saveAvailability(block, replacing: nil) }
                        editingAvailability = nil
                    } else { currentStatus(store.calendarError) }
                }, onCancel: { editingAvailability = nil })
        }
        .popover(item: $editingAnchor) { anchor in
            CalendarAnchorEditor(anchor: anchor, onSave: { interval in
                if changeAnchor(anchor, to: interval) { editingAnchor = nil }
            }, onClose: { editingAnchor = nil }, error: history.error ?? statusMessage)
        }
        .sheet(item: $editingDailyBlock) { block in
            if let task = planningTasks.first(where: { $0.id == block.taskID }) {
                DailyPlanBlockEditor(task: task, block: block, isExisting: originalDailyBlock != nil,
                    onSave: { value in saveTask(value, replacing: originalDailyBlock) ? nil : history.error },
                    onRemove: { if saveTask(nil, replacing: originalDailyBlock) { editingDailyBlock = nil } },
                    onClose: { editingDailyBlock = nil })
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Text("Calendar").font(.system(size: 24, weight: .bold))
            Button { navigation.move(-1) } label: { Image(systemName: "chevron.left") }
                .help("Previous \(navigation.mode.rawValue.lowercased()) (⌘←)")
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("Today") { navigation.goToToday() }.keyboardShortcut("t", modifiers: .command)
            Button { navigation.move(1) } label: { Image(systemName: "chevron.right") }
                .help("Next \(navigation.mode.rawValue.lowercased()) (⌘→)")
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Button { showDatePicker.toggle() } label: {
                Text(navigation.mode == .day ? navigation.selectedDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()) : weekRangeText)
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 9))
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .popover(isPresented: $showDatePicker) {
                VStack(spacing: 12) {
                    DatePicker("Go to date", selection: $navigation.selectedDate, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                    Button("Done") { showDatePicker = false }
                }.padding(12)
            }
            Spacer(minLength: 0)
            Picker("View", selection: $navigation.mode) {
                ForEach(CalendarDisplayMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
            Button { navigation.showsTasks.toggle() } label: { Image(systemName: "sidebar.right") }
                .help("Show or hide tasks").accessibilityLabel("Show or hide tasks")
            Menu {
                ForEach(calendarChoices) { choice in
                    Button { toggleCalendar(choice.calendarID) } label: {
                        Label(choice.title, systemImage: store.selectedCalendarIDs.contains(choice.calendarID) ? "checkmark.circle.fill" : "circle")
                    }
                }
                if calendarChoices.isEmpty { Text("No external calendars available") }
            } label: { Image(systemName: "calendar.badge.checkmark") }.help("Visible calendars")
            Menu {
                Button("Event…") { createEvent(on: defaultStart) }.keyboardShortcut("n", modifiers: .command)
                Button("Availability…") { createAvailability(start: defaultStart, end: defaultStart.addingTimeInterval(3600)) }
                Button("All-day event…") { createEvent(on: calendar.startOfDay(for: navigation.selectedDate), allDay: true) }
            } label: { Image(systemName: "plus") }.help("New calendar item").disabled(!health.canUseLocalData)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(shortcuts)
    }

    private var shortcuts: some View {
        HStack {
            Button("Day") { navigation.mode = .day }.keyboardShortcut("1", modifiers: .command)
            Button("Week") { navigation.mode = .week }.keyboardShortcut("2", modifiers: .command)
        }.hidden().frame(width: 0, height: 0)
    }

    private var dayStrip: some View {
        HStack(spacing: 6) {
            ForEach(navigation.weekDates, id: \.self) { date in
                Button { navigation.selectedDate = date } label: {
                    HStack(spacing: 5) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated)))
                        Text(date.formatted(.dateTime.day())).fontWeight(.semibold)
                        if !dailyPlan.calendarBlocks(on: date).isEmpty { Circle().fill(Color.primaryBlue).frame(width: 4, height: 4) }
                    }.font(.system(size: 12)).frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(calendar.isDate(date, inSameDayAs: navigation.selectedDate) ? Color.primaryBlue.opacity(0.22) : Color.clear)
                    .cornerRadius(6)
                }.buttonStyle(.plain)
                .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
            }
        }.padding(.horizontal, 70).padding(.bottom, 8)
    }

    private var calendarWorkspace: some View {
        GeometryReader { geometry in
            let sidebarWidth = WeeklyCalendarSplitLayout.sidebarWidth(proposed: CGFloat(preferredSidebarWidth), availableWidth: geometry.size.width)
            HStack(spacing: 0) {
                calendarBody.frame(maxWidth: .infinity, maxHeight: .infinity)
                if navigation.showsTasks {
                    WeeklyCalendarResizeHandle(axis: .vertical,
                        onIncrement: { preferredSidebarWidth = Double(sidebarWidth + 16) },
                        onDecrement: { preferredSidebarWidth = Double(sidebarWidth - 16) },
                        onReset: { preferredSidebarWidth = Double(WeeklyCalendarSplitLayout.defaultSidebarWidth) })
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                            if sidebarDragOrigin == nil { sidebarDragOrigin = sidebarWidth }
                            preferredSidebarWidth = Double(sidebarDragOrigin! - value.translation.width)
                        }.onEnded { _ in sidebarDragOrigin = nil })
                    taskSidebar.frame(width: sidebarWidth)
                }
            }
        }
    }

    private var calendarBody: some View {
        VStack(spacing: 0) {
            if navigation.mode == .week {
              HStack(spacing: 0) {
                Color.clear.frame(width: 54)
                ForEach(weekDates, id: \.self) { date in
                    Button {
                        navigation.selectedDate = date; navigation.mode = .day
                    } label: {
                        VStack(spacing: 3) {
                            Text(date.formatted(.dateTime.weekday(.abbreviated)).uppercased()).font(.system(size: 11))
                            Text(date.formatted(.dateTime.month(.abbreviated).day())).font(.system(size: 14, weight: .semibold))
                                .foregroundColor(calendar.isDateInToday(date) ? .primaryBlue : .textPrimary)
                            let blocks = dailyPlan.calendarBlocks(on: date)
                            Text(blocks.isEmpty ? " " : "\(blocks.reduce(0) { $0 + $1.durationMinutes })m planned")
                                .font(.system(size: 9)).foregroundColor(.textSecondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 7)
                    }.buttonStyle(.plain).help("Focus this day")
                }
              }.frame(height: 66)
            } else {
                let minutes = dailyPlan.calendarBlocks(on: navigation.selectedDate).reduce(0) { $0 + $1.durationMinutes }
                if minutes > 0 {
                    Text("\(minutes)m planned").font(.system(size: 10)).foregroundColor(.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 54).padding(.vertical, 5)
                }
            }
            allDayRow.frame(height: WeeklyCalendarSplitLayout.allDayHeight(proposed: CGFloat(preferredAllDayHeight))).clipped()
            WeeklyCalendarResizeHandle(axis: .horizontal,
                onIncrement: { preferredAllDayHeight += 8 }, onDecrement: { preferredAllDayHeight -= 8 },
                onReset: { preferredAllDayHeight = Double(WeeklyCalendarSplitLayout.defaultAllDayHeight) })
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                    if allDayDragOrigin == nil { allDayDragOrigin = CGFloat(preferredAllDayHeight) }
                    preferredAllDayHeight = Double(WeeklyCalendarSplitLayout.allDayHeight(proposed: allDayDragOrigin! + value.translation.height))
                }.onEnded { _ in allDayDragOrigin = nil })
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        timeLabels
                        ForEach(weekDates, id: \.self) { date in dayColumn(date) }
                    }
                }
                .onChange(of: navigation.scrollRequest) { _ in
                    proxy.scrollTo("hour-\(max(0, calendar.component(.hour, from: navigation.selectedDate) - 1))", anchor: .top)
                }
                .onAppear {
                    let hour = calendar.isDateInToday(navigation.selectedDate) ? max(0, calendar.component(.hour, from: Date()) - 1) : 8
                    proxy.scrollTo("hour-\(hour)", anchor: .top)
                }
            }
        }
    }

    private var allDayRow: some View {
        HStack(alignment: .top, spacing: 0) {
            Text("all-day").font(.system(size: 9)).foregroundColor(.textSecondary).frame(width: 54).padding(.top, 4)
            ForEach(weekDates, id: \.self) { date in
                let local = localOccurrences(on: date).filter(\.event.isAllDay)
                let external = externalEvents(on: date).filter(\.isAllDay)
                let count = local.count + external.count
                let visible = max(1, Int(WeeklyCalendarSplitLayout.allDayHeight(proposed: CGFloat(preferredAllDayHeight)) / 18) - 1)
                VStack(alignment: .leading, spacing: 2) {
                    allDayItems(local: Array(local.prefix(visible)), external: Array(external.prefix(max(0, visible - local.count))))
                    if count > visible {
                        Button("+\(count - visible) more") { expandedAllDayDate = date }
                            .font(.system(size: 9)).buttonStyle(.plain)
                    }
                }.frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading).padding(2)
                .popover(isPresented: Binding(get: { expandedAllDayDate == date }, set: { if !$0 { expandedAllDayDate = nil } })) {
                    ScrollView { VStack(alignment: .leading, spacing: 8) { allDayItems(local: local, external: external) }.padding(14) }
                        .frame(width: 320, height: min(360, CGFloat(count * 28 + 28)))
                }
            }
        }
    }

    private func allDayItems(local: [ScheduleOccurrence], external: [CalendarEventSnapshot]) -> some View {
        Group {
            ForEach(local) { occurrence in
                Button { beginEditing(occurrence) } label: {
                    Text(occurrence.event.title).font(.system(size: 10)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4).background(Color(hex: occurrence.event.colorHex).opacity(0.7)).cornerRadius(3)
                }.buttonStyle(.plain)
            }
            ForEach(external) { event in
                Text(event.title).font(.system(size: 10)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4).background(Color(hex: event.calendarColorHex).opacity(0.4)).cornerRadius(3)
                    .help("Read-only from \(event.calendarTitle)")
            }
        }
    }

    private var timeLabels: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%02d:00", hour)).font(.system(size: 10, design: .monospaced)).foregroundColor(.textSecondary)
                    .frame(width: 48, height: hourHeight, alignment: .topTrailing).padding(.trailing, 6).id("hour-\(hour)")
            }
        }
    }

    private func dayColumn(_ date: Date) -> some View {
        GeometryReader { geometry in
            let events = localOccurrences(on: date).filter { !$0.event.isAllDay }
            let external = externalEvents(on: date).filter { !$0.isAllDay }
            let anchors = anchors(on: date)
            let tasks = dailyPlan.calendarBlocks(on: date)
            let entries = events.map { ("event-" + $0.id, DateInterval(start: $0.startDate, end: $0.endDate)) }
                + external.map { ("external-" + $0.id, DateInterval(start: $0.startDate, end: max($0.startDate.addingTimeInterval(60), $0.endDate))) }
                + anchors.map { ("anchor-" + $0.id.uuidString, DateInterval(start: $0.startDate, end: $0.endDate)) }
                + tasks.map { ("task-" + $0.id, $0.interval) }
            let columns = CalendarGridRules.columns(entries)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { _ in
                        Rectangle().fill(Color.clear).frame(height: hourHeight)
                            .overlay(alignment: .top) { Rectangle().fill(Color.borderColor.opacity(0.6)).frame(height: 0.5) }
                    }
                }
                .background(calendar.isDateInToday(date) ? Color.primaryBlue.opacity(0.025) : Color.clear)
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                    createEvent(on: CalendarGridRules.date(on: date, minute: Double(value.location.y / hourHeight * 60)))
                })
                .onTapGesture { navigation.selection = nil; navigation.selectedDate = date }
                .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .updating($rangePreview) { value, state, transaction in
                        transaction.animation = nil
                        state = timeSelection(date: date, origin: geometry.frame(in: .global).minY, gesture: value, snapping: false)
                    }.onEnded { value in
                        navigation.selectedDate = date
                        let range = timeSelection(date: date, origin: geometry.frame(in: .global).minY, gesture: value)
                        createEvent(on: range.start, end: range.end)
                    })
                .contextMenu {
                    Button("New Event…") { createEvent(on: CalendarGridRules.date(on: date, minute: 9 * 60)) }
                    Button("Add Availability…") { createAvailability(start: CalendarGridRules.date(on: date, minute: 9 * 60), end: CalendarGridRules.date(on: date, minute: 10 * 60)) }
                }
                ForEach(availabilityOccurrences(on: date)) { occurrence in availabilityCard(occurrence, day: date, width: geometry.size.width) }
                ForEach(events) { occurrence in
                    let slot = columns["event-" + occurrence.id] ?? (0, 1)
                    scheduleCard(occurrence, on: date, width: geometry.size.width / CGFloat(slot.1), dayWidth: geometry.size.width)
                        .offset(x: CGFloat(slot.0) * geometry.size.width / CGFloat(slot.1))
                }
                ForEach(external) { event in
                    let slot = columns["external-" + event.id] ?? (0, 1)
                    externalCard(event, on: date, width: geometry.size.width / CGFloat(slot.1))
                        .offset(x: CGFloat(slot.0) * geometry.size.width / CGFloat(slot.1))
                }
                ForEach(anchors) { anchor in
                    let slot = columns["anchor-" + anchor.id.uuidString] ?? (0, 1)
                    anchorCard(anchor, day: date, width: geometry.size.width / CGFloat(slot.1), dayWidth: geometry.size.width)
                        .offset(x: CGFloat(slot.0) * geometry.size.width / CGFloat(slot.1))
                }
                ForEach(tasks) { block in
                    let slot = columns["task-" + block.id] ?? (0, 1)
                    taskCard(block, day: date, width: geometry.size.width / CGFloat(slot.1), dayWidth: geometry.size.width)
                        .offset(x: CGFloat(slot.0) * geometry.size.width / CGFloat(slot.1))
                }
                if let range = rangePreview, calendar.isDate(date, inSameDayAs: range.start) {
                    Rectangle().fill(Color.primaryBlue.opacity(0.25)).frame(height: CGFloat(range.end.timeIntervalSince(range.start) / 3600) * hourHeight)
                        .offset(y: yOffset(for: range.start)).allowsHitTesting(false)
                }
                if calendar.isDateInToday(date) {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Rectangle().fill(Color.primaryRed).frame(height: 1).offset(y: yOffset(for: context.date))
                    }.allowsHitTesting(false)
                }
            }
            .onDrop(of: [.text], delegate: CalendarTaskDropDelegate(day: date, hourHeight: hourHeight, onPlace: placeTask))
            .overlay(alignment: .leading) { Rectangle().fill(Color.borderColor).frame(width: 0.5) }
        }.frame(maxWidth: .infinity).frame(height: 24 * hourHeight)
    }

    private func interaction(_ interval: DateInterval, day: Date, dayWidth: CGFloat, id: String,
                             editable: Bool = true, maximumMinutes: Double = 1440, minimumMinutes: Double = 15, headerOnly: Bool = false,
                             onEdit: @escaping () -> Void, onCommit: @escaping (DateInterval) -> Void) -> CalendarBlockInteraction {
        let index = weekDates.firstIndex { calendar.isDate($0, inSameDayAs: day) } ?? 0
        return CalendarBlockInteraction(interval: interval, dayWidth: dayWidth, dayOffsets: -index...(weekDates.count - index - 1),
            maximumMinutes: maximumMinutes, minimumMinutes: minimumMinutes, editable: editable, headerOnly: headerOnly,
            visibleInterval: clipped(interval, on: day),
            onSelect: { navigation.selection = id; navigation.selectedDate = day }, onEdit: onEdit, onCommit: onCommit)
    }

    private func blockTimes(_ interval: DateInterval, maximum: Int = 1440, minimum: Int = 15, onChange: @escaping (DateInterval) -> Void) -> some View {
        HStack(spacing: 1) {
            CompactHoverTimeWheel(date: Binding(get: { interval.start }, set: { onChange(DateInterval(start: $0, duration: interval.duration)) }),
                                 compactWidth: navigation.mode == .day ? 88 : 68, minuteStep: maximum == 240 ? 15 : 1, showsAdjustmentPanel: false, accessibilityLabel: "Start time")
            let minutes = max(15, Int(interval.duration / 60))
            CompactHoverWheelPicker(selection: Binding(get: { minutes }, set: { onChange(DateInterval(start: interval.start, duration: Double($0 * 60))) }),
                options: Array(Set(stride(from: minimum, through: maximum, by: 15).map { $0 } + [minutes])).sorted().map { HoverWheelOption(value: $0, title: "\($0)m") },
                compactWidth: navigation.mode == .day ? 64 : 43, showsAdjustmentPanel: false, accessibilityLabel: "Duration")
        }.font(.system(size: 9))
    }

    private func taskCard(_ block: DailyPlanBlock, day: Date, width: CGFloat, dayWidth: CGFloat) -> some View {
        let editable = block.state != .started && block.state != .completed
        return VStack(alignment: .leading, spacing: 1) {
            Text(block.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            if block.durationMinutes >= 45 && width >= 120 {
                blockTimes(block.interval, maximum: 240) { interval in changeTask(block, to: interval) }.disabled(!editable)
            }
            if block.state == .needsReplan { Text("Needs replan").font(.system(size: 9)).foregroundColor(.primaryOrange) }
        }
        .padding(.horizontal, 5).padding(.vertical, 4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .listThemeSurface(.outer, radius: 6).listTheme(block.taskTypeListID)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(navigation.selection == "task-" + block.id ? Color.primaryBlue : Color.clear, lineWidth: 2))
        .frame(width: max(18, width - 6))
        .modifier(interaction(block.interval, day: day, dayWidth: dayWidth, id: "task-" + block.id, editable: editable, maximumMinutes: 240,
            onEdit: { editTask(block) }, onCommit: { changeTask(block, to: $0) }))
        .offset(x: 3, y: yOffset(for: block.startDate))
        .contextMenu {
            Button("Edit time…") { editTask(block) }.disabled(!editable)
            Button("Remove from plan") { _ = saveTask(nil, replacing: block) }.disabled(!editable)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(block.title), \(block.startDate.formatted()), \(block.durationMinutes) minutes")
        .accessibilityAction(named: Text("Edit time")) { editTask(block) }
    }

    private func scheduleCard(_ occurrence: ScheduleOccurrence, on day: Date, width: CGFloat, dayWidth: CGFloat) -> some View {
        let interval = DateInterval(start: occurrence.startDate, end: occurrence.endDate)
        return VStack(alignment: .leading, spacing: 1) {
            Text(occurrence.event.title).font(.system(size: 11, weight: .semibold)).lineLimit(2)
            if interval.duration >= 2700 && width >= 120 {
                blockTimes(interval) { changeEvent(occurrence, to: $0) }
            }
        }.foregroundColor(.white).padding(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: occurrence.event.colorHex).opacity(0.85)).cornerRadius(6)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(navigation.selection == "event-" + occurrence.id ? Color.primaryBlue : Color.clear, lineWidth: 2))
        .frame(width: max(18, width - 6))
        .modifier(interaction(interval, day: day, dayWidth: dayWidth, id: "event-" + occurrence.id,
                             onEdit: { beginEditing(occurrence) }, onCommit: { changeEvent(occurrence, to: $0) }))
        .offset(x: 3, y: yOffset(for: max(calendar.startOfDay(for: day), occurrence.startDate)))
        .contextMenu { Button("Edit event…") { beginEditing(occurrence) } }
        .accessibilityLabel("\(occurrence.event.title), \(occurrence.startDate.formatted())")
        .accessibilityAction(named: Text("Edit event")) { beginEditing(occurrence) }
    }

    private func availabilityCard(_ occurrence: AvailabilityOccurrence, day: Date, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Auto reminders").font(.system(size: 9)).foregroundColor(.primaryGreen)
            Spacer(minLength: 0)
        }.padding(4).frame(width: max(18, width - 2), alignment: .topLeading)
        .background(Color.primaryGreen.opacity(0.10))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(navigation.selection == "availability-" + occurrence.id ? Color.primaryGreen : Color.clear))
        .modifier(interaction(occurrence.interval, day: day, dayWidth: width, id: "availability-" + occurrence.id, headerOnly: true,
            onEdit: { editingAvailability = occurrence.block }, onCommit: { interval in
                var value = occurrence.block
                value.startDate = interval.start; value.endDate = interval.end
                _ = saveAvailability(value, replacing: occurrence.block)
            }))
        .offset(x: 1, y: yOffset(for: occurrence.interval.start)).zIndex(1)
        .contextMenu { Button("Edit availability…") { editingAvailability = occurrence.block } }
    }

    private func externalCard(_ event: CalendarEventSnapshot, on day: Date, width: CGFloat) -> some View {
        let start = max(calendar.startOfDay(for: day), event.startDate)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))!
        let end = min(dayEnd, max(start.addingTimeInterval(60), event.endDate))
        return VStack(alignment: .leading, spacing: 1) {
            Text(event.title).font(.system(size: 10, weight: .semibold)).lineLimit(2)
            Text(event.startDate.formatted(date: .omitted, time: .shortened)).font(.system(size: 9))
        }.foregroundColor(.white).padding(4)
        .frame(width: max(18, width - 6), height: max(17, CGFloat(end.timeIntervalSince(start) / 3600) * hourHeight), alignment: .topLeading)
        .background(Color(hex: event.calendarColorHex).opacity(0.5)).cornerRadius(5)
        .offset(x: 3, y: yOffset(for: start)).zIndex(2)
        .help("Read-only from \(event.calendarTitle) · \(event.startDate.formatted())–\(event.endDate.formatted())")
    }

    private func anchorCard(_ anchor: LongTermAnchor, day: Date, width: CGFloat, dayWidth: CGFloat) -> some View {
        let interval = DateInterval(start: anchor.startDate, end: anchor.endDate)
        let suggested = !store.anchors.contains { $0.id == anchor.id }
        let editable = !suggested && [.planned, .needsReplan].contains(anchor.state)
        return VStack(alignment: .leading, spacing: 1) {
            Label(anchor.title, systemImage: "scope").font(.system(size: 10, weight: .bold)).lineLimit(2)
            if interval.duration >= 2700 && width >= 120 {
                blockTimes(interval, minimum: 25) { changeAnchor(anchor, to: $0) }.disabled(!editable)
            }
        }.padding(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .listThemeSurface(.outer, radius: 6)
        .listTheme(store.plans.first { $0.id == anchor.planID }?.taskTypeListIdentifier)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(navigation.selection == "anchor-" + anchor.id.uuidString ? Color.primaryBlue : Color.clear, lineWidth: 2))
        .frame(width: max(18, width - 6))
        .modifier(interaction(interval, day: day, dayWidth: dayWidth, id: "anchor-" + anchor.id.uuidString, editable: editable, minimumMinutes: 25,
            onEdit: { if editable { editingAnchor = anchor } },
            onCommit: { changeAnchor(anchor, to: $0) }))
        .offset(x: 3, y: yOffset(for: max(calendar.startOfDay(for: day), anchor.startDate)))
        .opacity(suggested ? 0.5 : 1)
        .help(suggested ? "Suggested focus block · Apply suggestions to activate" : "Long-term focus block")
        .contextMenu { Button("Edit time…") { editingAnchor = anchor }.disabled(!editable) }
        .accessibilityAction(named: Text("Edit time")) { if editable { editingAnchor = anchor } }
    }

    private var taskSidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tasks").font(.system(size: 17, weight: .bold))
            TextField("Search tasks", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    taskGroup("Overdue", values: sidebarDeadlines.overdue)
                    taskGroup("Upcoming", values: sidebarDeadlines.upcoming)
                    taskGroup("Later · No deadline", values: sidebarTasks.filter { task in !(sidebarDeadlines.overdue + sidebarDeadlines.upcoming).contains { $0.id == task.id } })
                    Divider()
                    DisclosureGroup("Long-term planning", isExpanded: $showLongTerm) { longTermPlanning }
                        .font(.system(size: 12, weight: .semibold))
                }
            }
        }.padding(12).background(Color.cardBackground.opacity(0.3))
    }

    private func familyDeadline(_ task: TaskItem) -> Date? {
        ([task] + task.steps.filter { !$0.isCompleted }).compactMap { DeadlineColumnRules.deadline(for: $0, calendar: calendar) }.min()
    }
    private var sidebarDeadlines: (overdue: [TaskItem], upcoming: [TaskItem]) {
        let now = Date()
        return (sidebarTasks.filter { familyDeadline($0).map { $0 < now } ?? false },
                sidebarTasks.filter { familyDeadline($0).map { $0 >= now && $0 <= taskCutoff } ?? false })
    }
    private var taskCutoff: Date { max(Date().addingTimeInterval(7 * 86400), calendar.date(byAdding: .day, value: 7, to: weekStart)!) }
    private var sidebarTasks: [TaskItem] {
        planningTasks.filter { $0.hierarchy?.parentID == nil && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.steps.contains { $0.title.localizedCaseInsensitiveContains(search) }) }
            .sorted { (familyDeadline($0) ?? .distantFuture) < (familyDeadline($1) ?? .distantFuture) }
    }

    @ViewBuilder private func taskGroup(_ title: String, values: [TaskItem]) -> some View {
        if !values.isEmpty {
            DisclosureGroup(isExpanded: Binding(get: { expandedTaskGroups.contains(title) }, set: {
                if $0 { expandedTaskGroups.insert(title) } else { expandedTaskGroups.remove(title) }
            })) {
                ForEach(values) { task in
                    VStack(alignment: .leading, spacing: 4) {
                        sourceTask(task)
                        if !task.steps.isEmpty {
                            DisclosureGroup(task.stepSummary) {
                                ForEach(task.steps.filter { !$0.isCompleted }) { step in sourceTask(step) }
                            }.font(.system(size: 10))
                        }
                    }.padding(8).listThemeSurface(.outer, radius: 7).listTheme(task.reminderListIdentifier)
                }
            } label: {
                HStack { Text(title); Spacer(); Text("\(values.count)").foregroundColor(.textSecondary) }.font(.system(size: 12, weight: .semibold))
            }
        }
    }

    private func sourceTask(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top) {
                Text(task.title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 3)
                Button { editTask(task) } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Choose a planned date and time")
            }
            if let step = task.steps.filter({ !$0.isCompleted && $0.dueDate != nil }).min(by: { $0.dueDate! < $1.dueDate! }),
               let due = step.dueDate, due < (task.dueDate ?? .distantFuture) {
                Text("Step due \(due.formatted(date: .abbreviated, time: .omitted))").font(.system(size: 10)).foregroundColor(.textSecondary)
            }
            if let planned = dailyPlan.nextPlannedBlock(for: task.id) {
                Text("Planned \(planned.startDate.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 10)).foregroundColor(.primaryBlue)
            }
            HStack {
                if let due = task.dueDate { Text("Due \(due.formatted(date: .abbreviated, time: task.dueDateHasTime ? .shortened : .omitted))") }
                else { Text("No deadline") }
                Spacer(minLength: 0)
                Text("\(task.durationMinutes)m")
            }.font(.system(size: 10)).foregroundColor(.textSecondary)
        }.contentShape(Rectangle())
        .onDrag { NSItemProvider(object: ("taskreminder-plan:" + task.id) as NSString) }
        .contextMenu { Button("Choose time…") { editTask(task) } }
        .accessibilityAction(named: Text("Choose time")) { editTask(task) }
    }

    private var longTermPlanning: some View {
        VStack(alignment: .leading, spacing: 8) {
            if calendar.isDate(weekStart, inSameDayAs: LongTermPlanningRules.mondayStart(for: Date())), let risk = coordinator.weeklyRiskMessage {
                Text(risk).captionStyle().foregroundColor(.primaryOrange)
            }
            Button("Prepare \(weekStart.formatted(.dateTime.month(.abbreviated).day())) Week") {
                do { _ = try coordinator.prepareWeek(containing: navigation.selectedDate, snapshots: browsing.events) }
                catch { currentStatus(error.localizedDescription) }
            }.disabled(!health.canUseLocalData || browsing.health != .synced || calendar.date(byAdding: .day, value: 7, to: weekStart)! <= Date())
            if let proposal = coordinator.currentProposal {
                Text("Suggestions for \(proposal.weekStart.formatted(date: .abbreviated, time: .omitted))").captionStyle()
                ForEach(proposal.anchors) { anchor in
                    Text("\(anchor.startDate.formatted(.dateTime.weekday(.abbreviated).hour().minute())) · \(anchor.title)")
                        .font(.system(size: 10))
                }
                HStack {
                    Button("Discard") { coordinator.discardProposal() }
                    Button("Apply suggestions") {
                        if coordinator.confirmWeek(proposal) { Task { await refresh() } }
                        else { currentStatus(store.calendarError ?? "The suggested plan could not be saved.") }
                    }.buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
                }
            } else {
                ForEach(store.plans.filter { $0.state != .completed }.prefix(6)) { plan in
                    HStack {
                        Text(plan.title).font(.system(size: 11)).lineLimit(2)
                        Spacer()
                        Text("\(plan.desiredAnchorsPerWeek)/wk").captionStyle()
                    }
                }
                if store.plans.isEmpty { Text("Long-term tasks appear here after classification.").captionStyle() }
            }
        }.padding(.top, 8)
    }

    @ViewBuilder private var calendarStatusIcon: some View {
        switch browsing.health {
        case .idle: EmptyView()
        case .syncing: ProgressView().controlSize(.small)
        case .synced: Image(systemName: "checkmark.circle").foregroundColor(.primaryGreen).help("Calendar up to date")
        case let .failed(message): Image(systemName: "exclamationmark.triangle").foregroundColor(.primaryOrange).help(message)
        }
    }

    private var weekRangeText: String {
        let end = calendar.date(byAdding: .day, value: 6, to: weekStart)!
        return "\(weekStart.formatted(.dateTime.month(.abbreviated).day()))–\(end.formatted(.dateTime.month(.abbreviated).day().year()))"
    }
    private var defaultStart: Date {
        let minute = calendar.isDateInToday(navigation.selectedDate) ? CalendarGridRules.minute(Date()) + 15 : 9 * 60
        return CalendarGridRules.date(on: navigation.selectedDate, minute: minute)
    }

    private func markDisplayedTodayReviewed() {
        if usesLiveData && calendar.isDateInToday(navigation.selectedDate) { dailyPlan.markPlanShown() }
    }
    private func refresh() async {
        guard usesLiveData else { return }
        await browsing.load(week: weekStart) { try await coordinator.calendarEvents(for: $0) }
        if let lists = try? await ReminderStore.shared.fetchAllLists() {
            listThemes.receive(lists); taskTypeChoices = lists.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        if let choices = try? await QuickTodoCalendarSyncService.shared.listEventCalendars(selectedIDs: store.selectedCalendarIDs) { calendarChoices = choices }
    }
    private func toggleCalendar(_ id: String) {
        var selected = store.selectedCalendarIDs
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        store.selectedCalendarIDs = selected
        Task { await refresh(); await coordinator.refreshCalendar() }
    }
    private func createEvent(on date: Date, end: Date? = nil, allDay: Bool = false) {
        editingEvent = ScheduleEvent(title: "", startDate: date, endDate: end ?? date.addingTimeInterval(allDay ? 86400 : 3600), isAllDay: allDay)
        editingOccurrenceStart = nil; editingEventOriginal = nil; editScope = .allEvents
    }
    private func createAvailability(start: Date, end: Date) {
        editingAvailability = AvailabilityBlock(startDate: start, endDate: end, taskTypeListIDs: [])
    }
    private func beginEditing(_ occurrence: ScheduleOccurrence) {
        editScope = occurrence.event.recurrence == .weekly ? .thisEvent : .allEvents
        editingOccurrenceStart = occurrence.recurrenceIdentity
        var editable = occurrence.event; editable.startDate = occurrence.startDate; editable.endDate = occurrence.endDate
        editingEventOriginal = editable; editingEvent = editable
    }
    private func editTask(_ task: TaskItem) {
        let existing = dailyPlan.nextPlannedBlock(for: task.id)
        originalDailyBlock = existing
        editingDailyBlock = existing ?? DailyPlanBlock(task: task, startDate: defaultStart, durationMinutes: min(240, max(15, DailyPlanRules.snappedMinutes(Double(task.durationMinutes)))))
    }
    private func editTask(_ block: DailyPlanBlock) {
        guard block.state != .started && block.state != .completed else { return }
        originalDailyBlock = block; editingDailyBlock = block
    }
    @discardableResult private func saveTask(_ value: DailyPlanBlock?, replacing old: DailyPlanBlock?) -> Bool {
        guard health.canUseLocalData, health.hasReminderSnapshot else { history.error = "Wait for Reminders to finish loading before planning."; return false }
        let saved = history.editTask(value, replacing: old, manager: dailyPlan, tasks: { ReminderSyncEngine.shared.allTasks }, undoManager: undoManager)
        if saved { currentStatus(nil); if let value { navigation.selectedDate = value.startDate }; TaskScheduler.shared.evaluateNow() }
        return saved
    }
    private func placeTask(_ id: String, _ start: Date) {
        guard let task = planningTasks.first(where: { $0.id == id }) else { return }
        let old = dailyPlan.nextPlannedBlock(for: id)
        let value = DailyPlanBlock(task: task, startDate: start, durationMinutes: old?.durationMinutes ?? min(240, max(15, DailyPlanRules.snappedMinutes(Double(task.durationMinutes)))))
        _ = saveTask(value, replacing: old)
    }
    private func changeTask(_ block: DailyPlanBlock, to interval: DateInterval) {
        var value = block; value.startDate = interval.start; value.durationMinutes = Int(interval.duration / 60)
        _ = saveTask(value, replacing: block)
    }
    private func changeEvent(_ occurrence: ScheduleOccurrence, to interval: DateInterval) {
        var old = occurrence.event; old.startDate = occurrence.startDate; old.endDate = occurrence.endDate
        var value = old; value.startDate = interval.start; value.endDate = interval.end
        _ = saveEvent(value, replacing: old, scope: old.recurrence == .weekly ? .thisEvent : .allEvents, occurrence: occurrence.recurrenceIdentity)
    }
    @discardableResult private func saveEvent(_ value: ScheduleEvent, replacing old: ScheduleEvent?, scope: RecurringEditScope, occurrence: Date?) -> Bool {
        guard health.canUseLocalData, store.saveScheduleEvent(value, scope: scope, occurrenceStartDate: occurrence) else { currentStatus(store.calendarError); return false }
        currentStatus(nil)
        history.record("Edit Event", in: undoManager) {
            if let old { _ = saveEvent(old, replacing: value, scope: scope, occurrence: occurrence) }
            else if store.deleteScheduleEvent(id: value.id) {
                history.record("Create Event", in: undoManager) { _ = saveEvent(value, replacing: nil, scope: .allEvents, occurrence: nil) }
            }
        }
        Task { await refresh() }; return true
    }
    @discardableResult private func saveAvailability(_ value: AvailabilityBlock, replacing old: AvailabilityBlock?) -> Bool {
        guard health.canUseLocalData, store.saveAvailabilityBlock(value) else { currentStatus(store.calendarError); return false }
        currentStatus(nil)
        history.record("Edit Availability", in: undoManager) {
            if let old { _ = saveAvailability(old, replacing: value) }
            else if store.deleteAvailabilityBlock(id: value.id) {
                history.record("Create Availability", in: undoManager) { _ = saveAvailability(value, replacing: nil) }
            }
        }
        return true
    }
    @discardableResult private func changeAnchor(_ old: LongTermAnchor, to interval: DateInterval, manual: Bool = true) -> Bool {
        guard let current = store.anchors.first(where: { $0.id == old.id }), current == old,
              [.planned, .needsReplan].contains(current.state) else { currentStatus("The focus block changed. Select it again."); return false }
        var value = old; value.startDate = interval.start; value.endDate = interval.end; value.isManuallyScheduled = manual ? true : nil
        value.state = .planned; value.reminderCount = 0; value.lastReminderAt = nil; value.updatedAt = Date()
        guard value.startDate >= Date(), interval.duration >= 25 * 60, store.saveAnchor(value) else { currentStatus(store.calendarError ?? "Choose a future time and at least 25 minutes."); return false }
        currentStatus(nil)
        history.record("Move Focus Block", in: undoManager) {
            if let current = store.anchors.first(where: { $0.id == old.id }),
               current.startDate == value.startDate, current.endDate == value.endDate,
               current.state == value.state, current.reminderCount == value.reminderCount,
               current.lastReminderAt == value.lastReminderAt, current.activeSeconds == value.activeSeconds {
                changeAnchor(current, to: DateInterval(start: old.startDate, end: old.endDate), manual: old.isManuallyScheduled == true)
            } else { currentStatus("End the focus session before undoing this move.") }
        }
        return true
    }
    private func localOccurrences(on date: Date) -> [ScheduleOccurrence] {
        CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date, calendar: calendar)
    }
    private func availabilityOccurrences(on date: Date) -> [AvailabilityOccurrence] {
        store.availabilityBlocks.compactMap { block in
            guard let interval = AvailabilityRules.occurrence(for: block, on: date, calendar: calendar) else { return nil }
            return AvailabilityOccurrence(id: block.id.uuidString + "-\(date.timeIntervalSince1970)", block: block, interval: interval)
        }
    }
    private func externalEvents(on date: Date) -> [CalendarEventSnapshot] {
        let day = calendar.startOfDay(for: date), end = calendar.date(byAdding: .day, value: 1, to: date)!
        return browsing.events.filter { $0.startDate < end && $0.endDate > day }
    }
    private func anchors(on date: Date) -> [LongTermAnchor] {
        let suggestions = coordinator.currentProposal?.anchors ?? []
        return (store.anchors + suggestions).filter { calendar.isDate($0.startDate, inSameDayAs: date) }
    }
    private func clipped(_ interval: DateInterval, on day: Date) -> DateInterval {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start)!
        return DateInterval(start: max(start, interval.start), end: min(end, interval.end))
    }
    private func yOffset(for date: Date) -> CGFloat { CGFloat(CalendarGridRules.minute(date)) / 60 * hourHeight }
    private func currentStatus(_ text: String?) { statusMessage = text; if text == nil { history.error = nil } }
    private func timeSelection(date: Date, origin: CGFloat, gesture: DragGesture.Value, snapping: Bool = true) -> CalendarTimeSelection {
        let lower = min(gesture.startLocation.y, gesture.location.y) - origin
        let upper = max(gesture.startLocation.y, gesture.location.y) - origin
        let start = CalendarGridRules.date(on: date, minute: Double(lower / hourHeight * 60), snapping: snapping)
        let end = max(start.addingTimeInterval(900), CalendarGridRules.date(on: date, minute: Double(upper / hourHeight * 60), snapping: snapping))
        return CalendarTimeSelection(start: start, end: end)
    }
}

private struct CalendarAnchorEditor: View {
    let anchor: LongTermAnchor
    let onSave: (DateInterval) -> Void
    let onClose: () -> Void
    let error: String?
    @State private var start: Date
    @State private var duration: Int
    init(anchor: LongTermAnchor, onSave: @escaping (DateInterval) -> Void, onClose: @escaping () -> Void, error: String?) {
        self.anchor = anchor; self.onSave = onSave; self.onClose = onClose; self.error = error
        _start = State(initialValue: anchor.startDate)
        _duration = State(initialValue: Int(anchor.endDate.timeIntervalSince(anchor.startDate) / 60))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(anchor.title).font(.headline).lineLimit(2)
            HStack { Text("Date"); Spacer(); CompactHoverDateWheel(date: $start, accessibilityLabel: "Focus block date") }.zIndex(3)
            HStack { Text("Start"); Spacer(); CompactHoverTimeWheel(date: $start, accessibilityLabel: "Focus block start") }.zIndex(2)
            HStack {
                Text("Duration"); Spacer()
                CompactHoverDurationWheel(totalMinutes: $duration, minimumMinutes: 25, maximumMinutes: 1440, compactWidth: 108, labelStyle: .duration, accessibilityLabel: "Focus block duration")
            }.zIndex(1)
            if let error { Text(error).captionStyle().foregroundColor(.primaryRed) }
            HStack { Button("Cancel", action: onClose); Spacer(); Button("Save") { onSave(DateInterval(start: start, duration: Double(duration * 60))) } }
        }.padding(16).frame(width: 340)
    }
}

private struct CalendarTimeSelection: Identifiable {
    var id: Date { start }
    let start: Date
    let end: Date
}

enum AvailabilityEditorRules {
    static let contentWidth: CGFloat = 520
    // Includes a stable seven-row Task Types viewport. Conditional recurrence
    // controls add space instead of borrowing it from that list.
    static let baseContentHeight: CGFloat = 480

    static func contentHeight(
        recurrence: AvailabilityRecurrence,
        hasRecurrenceEnd: Bool
    ) -> CGFloat {
        var height = baseContentHeight
        if recurrence != .oneDate {
            height += 40
        }
        if recurrence == .weekly {
            height += 62
        }
        if recurrence != .oneDate && hasRecurrenceEnd {
            height += 44
        }
        return height
    }

    static func taskTypeListHeight(count: Int) -> CGFloat {
        min(max(CGFloat(max(count, 1)) * 25, 34), 180)
    }

    static func updatingRecurrence(
        _ recurrence: AvailabilityRecurrence,
        in block: AvailabilityBlock,
        calendar: Calendar = .autoupdatingCurrent
    ) -> AvailabilityBlock {
        var updated = block
        updated.recurrence = recurrence
        if recurrence == .weekly,
           updated.weekdays.isEmpty,
           let weekday = Weekday(rawValue: calendar.component(.weekday, from: updated.startDate)) {
            updated.weekdays = [weekday]
        }
        return updated
    }

    static func minutesSinceMidnight(
        in date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    static func replacingTime(
        in date: Date,
        minutesSinceMidnight: Int,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date {
        let normalized = HoverWheelRules.normalizedMinutesSinceMidnight(minutesSinceMidnight)
        return calendar.date(
            bySettingHour: normalized / 60,
            minute: normalized % 60,
            second: 0,
            of: date
        ) ?? date
    }
}

private struct AvailabilitySheetSizeSynchronizer: NSViewRepresentable {
    let contentSize: CGSize

    func makeNSView(context: Context) -> AvailabilitySheetSizeView {
        let view = AvailabilitySheetSizeView()
        view.contentSize = contentSize
        return view
    }

    func updateNSView(_ nsView: AvailabilitySheetSizeView, context: Context) {
        nsView.contentSize = contentSize
        nsView.synchronizeWindowSize()
    }
}

private final class AvailabilitySheetSizeView: NSView {
    var contentSize: CGSize = .zero
    private var lastAppliedSize: CGSize = .zero

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronizeWindowSize()
    }

    func synchronizeWindowSize() {
        guard contentSize.width > 0,
              contentSize.height > 0,
              contentSize != lastAppliedSize else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            guard self.contentSize != self.lastAppliedSize else { return }
            self.lastAppliedSize = self.contentSize
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setContentSize(self.contentSize)
            }
        }
    }
}

private struct AvailabilityBlockEditor: View {
    @State private var block: AvailabilityBlock
    @State private var hasRecurrenceEnd: Bool
    @State private var isConfirmingDelete = false

    let taskTypes: [ReminderListSnapshot]
    @ObservedObject private var listThemes = ListThemeStore.shared
    let isExisting: Bool
    let onSave: (AvailabilityBlock) -> Void
    let onDelete: (AvailabilityBlock) -> Void
    let onCancel: () -> Void

    private let calendar = Calendar.autoupdatingCurrent

    init(
        block: AvailabilityBlock,
        taskTypes: [ReminderListSnapshot],
        isExisting: Bool,
        onSave: @escaping (AvailabilityBlock) -> Void,
        onDelete: @escaping (AvailabilityBlock) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _block = State(initialValue: block)
        _hasRecurrenceEnd = State(initialValue: block.recurrenceEndDate != nil)
        self.taskTypes = taskTypes
        self.isExisting = isExisting
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(isExisting ? "Edit Availability" : "New Availability")
                .font(.system(size: 22, weight: .bold))
            Text("Automatic task reminders are limited to the selected Task Types during this time.")
                .captionStyle()
            dateTimeRow(
                title: "Starts",
                date: $block.startDate,
                accessibilityPrefix: "Availability start"
            )
            dateTimeRow(
                title: "Ends",
                date: $block.endDate,
                accessibilityPrefix: "Availability end"
            )
            Picker(
                "Repeat",
                selection: Binding(
                    get: { block.recurrence },
                    set: { recurrence in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                            block = AvailabilityEditorRules.updatingRecurrence(
                                recurrence,
                                in: block,
                                calendar: calendar
                            )
                        }
                    }
                )
            ) {
                Text("One date").tag(AvailabilityRecurrence.oneDate)
                Text("Every day").tag(AvailabilityRecurrence.daily)
                Text("Weekly").tag(AvailabilityRecurrence.weekly)
            }
            .pickerStyle(.segmented)

            if block.recurrence == .weekly {
                Text("Repeat on").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 5) {
                    ForEach(Weekday.mondayFirst, id: \.self) { day in
                        let isSelected = block.weekdays.contains(day)
                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                                if isSelected {
                                    block.weekdays.remove(day)
                                } else {
                                    block.weekdays.insert(day)
                                }
                            }
                        } label: {
                            Text(shortName(day))
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundColor(isSelected ? .white : .textPrimary)
                                .frame(minWidth: 36, minHeight: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(
                                            isSelected
                                                ? Color.primaryRed.opacity(0.88)
                                                : Color.textSecondary.opacity(0.12)
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(
                                            isSelected
                                                ? Color.primaryRed
                                                : Color.borderColor,
                                            lineWidth: isSelected ? 1.5 : 1
                                        )
                                )
                                .scaleEffect(isSelected ? 1.04 : 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(shortName(day))
                        .accessibilityValue(isSelected ? "Selected" : "Not selected")
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if block.recurrence != .oneDate {
                Toggle(
                    "End recurrence",
                    isOn: Binding(
                        get: { hasRecurrenceEnd },
                        set: { enabled in
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                hasRecurrenceEnd = enabled
                            }
                        }
                    )
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
                if hasRecurrenceEnd {
                    HStack {
                        Text("Repeat until")
                        Spacer()
                        CompactHoverDateWheel(
                            date: recurrenceEndDateBinding,
                            accessibilityLabel: "Availability recurrence end date"
                        )
                    }
                    .transition(
                        .opacity.combined(with: .move(edge: .top))
                    )
                }
            }

            Text("Task Types").font(.system(size: 13, weight: .semibold))
            if taskTypes.isEmpty {
                Text("No Apple Reminders lists are available.")
                    .captionStyle()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        ForEach(taskTypes, id: \.calendarIdentifier) { type in
                            Toggle(
                                isOn: Binding(
                                    get: {
                                        block.taskTypeListIDs.contains(type.calendarIdentifier)
                                    },
                                    set: { selected in
                                        if selected {
                                            block.taskTypeListIDs.insert(type.calendarIdentifier)
                                        } else {
                                            block.taskTypeListIDs.remove(type.calendarIdentifier)
                                        }
                                    }
                                )
                            ) {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(listThemes.colorHex(for: type.calendarIdentifier).map(Color.init(hex:)) ?? Color(hex: type.colorHex))
                                        .frame(width: 9, height: 9)
                                    Text(type.title)
                                }
                            }
                        }
                    }
                }
                .frame(height: AvailabilityEditorRules.taskTypeListHeight(count: taskTypes.count))
            }

            HStack {
                if isExisting {
                    Button("Delete…", role: .destructive) {
                        isConfirmingDelete = true
                    }
                }
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    if block.recurrence == .oneDate || !hasRecurrenceEnd {
                        block.recurrenceEndDate = nil
                    }
                    onSave(block)
                }
                .buttonStyle(PrimaryButtonStyle(color: .primaryGreen))
                .disabled(
                    block.taskTypeListIDs.isEmpty ||
                        block.endDate <= block.startDate
                )
            }
        }
        .padding(Spacing.xl)
        .frame(
            width: AvailabilityEditorRules.contentWidth,
            height: editorHeight,
            alignment: .topLeading
        )
        .background(
            AvailabilitySheetSizeSynchronizer(
                contentSize: CGSize(
                    width: AvailabilityEditorRules.contentWidth,
                    height: editorHeight
                )
            )
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: editorHeight)
        .confirmationDialog(
            "Delete this Availability block?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Availability", role: .destructive) {
                onDelete(block)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tasks will stop using this time block immediately. Future Anchors that no longer fit will need replanning.")
        }
    }

    private var editorHeight: CGFloat {
        AvailabilityEditorRules.contentHeight(
            recurrence: block.recurrence,
            hasRecurrenceEnd: hasRecurrenceEnd
        )
    }

    private var recurrenceEndDateBinding: Binding<Date> {
        Binding(
            get: { block.recurrenceEndDate ?? block.startDate },
            set: { block.recurrenceEndDate = $0 }
        )
    }

    private func dateTimeRow(
        title: String,
        date: Binding<Date>,
        accessibilityPrefix: String
    ) -> some View {
        HStack(spacing: Spacing.sm) {
            Text(title)
            Spacer()
            CompactHoverDateWheel(
                date: date,
                accessibilityLabel: "\(accessibilityPrefix) date"
            )
            CompactHoverTimeWheel(
                minutesSinceMidnight: timeBinding(for: date),
                accessibilityLabel: "\(accessibilityPrefix) time"
            )
        }
    }

    private func timeBinding(for date: Binding<Date>) -> Binding<Int> {
        Binding(
            get: {
                AvailabilityEditorRules.minutesSinceMidnight(
                    in: date.wrappedValue,
                    calendar: calendar
                )
            },
            set: { minutes in
                date.wrappedValue = AvailabilityEditorRules.replacingTime(
                    in: date.wrappedValue,
                    minutesSinceMidnight: minutes,
                    calendar: calendar
                )
            }
        )
    }

    private func shortName(_ day: Weekday) -> String {
        switch day {
        case .monday: return "MON"
        case .tuesday: return "TUE"
        case .wednesday: return "WED"
        case .thursday: return "THU"
        case .friday: return "FRI"
        case .saturday: return "SAT"
        case .sunday: return "SUN"
        }
    }
}

enum ScheduleEventEditorRules {
    static func updatingRecurrence(
        _ recurrence: ScheduleRecurrence,
        in event: ScheduleEvent,
        calendar: Calendar = .autoupdatingCurrent
    ) -> ScheduleEvent {
        var updated = event
        updated.recurrence = recurrence
        if recurrence == .weekly,
           updated.weekdays.isEmpty,
           let weekday = Weekday(rawValue: calendar.component(.weekday, from: updated.startDate)) {
            updated.weekdays = [weekday]
        }
        return updated
    }

    static func updatingWeekday(
        _ weekday: Weekday,
        isSelected: Bool,
        in event: ScheduleEvent
    ) -> ScheduleEvent {
        var updated = event
        if isSelected {
            updated.weekdays.insert(weekday)
        } else {
            updated.weekdays.remove(weekday)
        }
        return updated
    }

    static func validationMessage(for event: ScheduleEvent) -> String? {
        if event.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter an event title."
        }
        if event.endDate <= event.startDate {
            return "End must be after Start."
        }
        if event.recurrence == .weekly && event.weekdays.isEmpty {
            return "Select at least one repeat day."
        }
        return nil
    }
}

private struct ScheduleEventEditor: View {
    @State var event: ScheduleEvent
    let isExisting: Bool
    @Binding var scope: RecurringEditScope
    let onSave: (ScheduleEvent, RecurringEditScope) -> Void
    let onDelete: (ScheduleEvent, RecurringEditScope) -> Void
    let onCancel: () -> Void
    var onAvailability: ((ScheduleEvent) -> Void)? = nil

    @State private var isConfirmingDelete = false
    @State private var showsDetails = false

    private let colors = ["#5B8DEF", "#34C759", "#FF9500", "#AF52DE", "#FF3B30", "#00A7A7"]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(isExisting ? "Edit event" : "New event")
                .font(.system(size: 22, weight: .bold))
            TextField("Title", text: $event.title)
            Toggle("All day", isOn: $event.isAllDay)
            HStack {
                Text("Starts")
                Spacer()
                CompactHoverDateWheel(date: $event.startDate, accessibilityLabel: "Event start date")
                if !event.isAllDay {
                    CompactHoverTimeWheel(date: $event.startDate, accessibilityLabel: "Event start time")
                }
            }
            .zIndex(200)
            HStack {
                Text("Ends")
                Spacer()
                CompactHoverDateWheel(date: $event.endDate, accessibilityLabel: "Event end date")
                if !event.isAllDay {
                    CompactHoverTimeWheel(date: $event.endDate, accessibilityLabel: "Event end time")
                }
            }
            .zIndex(190)
            DisclosureGroup("More details", isExpanded: $showsDetails) {
                TextField("Location", text: $event.location)
                TextField("Notes", text: $event.notes, axis: .vertical).lineLimit(2...4)
                Picker(
                    "Repeat",
                    selection: Binding(
                        get: { event.recurrence },
                        set: {
                            event = ScheduleEventEditorRules.updatingRecurrence($0, in: event)
                        }
                    )
                ) {
                    Text("One time").tag(ScheduleRecurrence.none)
                    Text("Every week").tag(ScheduleRecurrence.weekly)
                }
                .pickerStyle(.segmented)
                if event.recurrence == .weekly {
                    Text("Repeat on").font(.system(size: 12, weight: .semibold))
                    HStack(spacing: 5) {
                        ForEach(Weekday.mondayFirst, id: \.self) { day in
                            Toggle(
                                shortName(day),
                                isOn: Binding(
                                    get: { event.weekdays.contains(day) },
                                    set: {
                                        event = ScheduleEventEditorRules.updatingWeekday(
                                            day,
                                            isSelected: $0,
                                            in: event
                                        )
                                    }
                                )
                            )
                            .toggleStyle(.button)
                            .tint(.primaryBlue)
                            .accessibilityValue(event.weekdays.contains(day) ? "Selected" : "Not selected")
                        }
                    }
                }
                HStack {
                    Text("Apple Calendar alert")
                    Spacer()
                    CompactHoverWheelPicker(selection: $event.alertOffsetMinutes,
                        options: [HoverWheelOption(value: Int?.none, title: "None")] + [5, 10, 15, 30].map {
                            HoverWheelOption(value: Int?.some($0), title: "\($0) min before")
                        }, compactWidth: 116, accessibilityLabel: "Apple Calendar alert")
                }
                .zIndex(180)
                HStack {
                    Text("Color")
                    ForEach(colors, id: \.self) { hex in
                        Button {
                            event.colorHex = hex
                        } label: {
                            Circle().fill(Color(hex: hex)).frame(width: 22, height: 22)
                                .overlay(Circle().stroke(Color.primary, lineWidth: event.colorHex == hex ? 2 : 0))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Use color \(hex)")
                        .accessibilityValue(event.colorHex == hex ? "Selected" : "Not selected")
                    }
                }
            }
            if let validationMessage = ScheduleEventEditorRules.validationMessage(for: event) {
                Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.primaryRed)
            }
            if !isExisting, let onAvailability {
                Button("Use this time as availability…") { onAvailability(event) }.font(.system(size: 11))
            }
            if event.recurrence == .weekly && isExisting {
                Picker("Apply to", selection: $scope) {
                    Text("This Event").tag(RecurringEditScope.thisEvent)
                    Text("This and Future").tag(RecurringEditScope.thisAndFutureEvents)
                    Text("All Events").tag(RecurringEditScope.allEvents)
                }
            }
            HStack {
                if isExisting {
                    Button("Delete…", role: .destructive) { isConfirmingDelete = true }
                }
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") { onSave(event, scope) }
                    .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
                    .disabled(ScheduleEventEditorRules.validationMessage(for: event) != nil)
                    .opacity(ScheduleEventEditorRules.validationMessage(for: event) == nil ? 1 : 0.45)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 460)
        .confirmationDialog(
            "Delete “\(event.title)”?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button(deleteActionTitle, role: .destructive) { onDelete(event, scope) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteConfirmationMessage)
        }
    }

    private var deleteActionTitle: String {
        guard event.recurrence == .weekly else { return "Delete Event" }
        switch scope {
        case .thisEvent: return "Delete This Event"
        case .thisAndFutureEvents: return "Delete This and Future Events"
        case .allEvents: return "Delete All Events"
        }
    }

    private var deleteConfirmationMessage: String {
        guard event.recurrence == .weekly else {
            return "This removes the event from TaskReminder and its linked Apple Calendar event."
        }
        switch scope {
        case .thisEvent:
            return "Only this occurrence will be removed."
        case .thisAndFutureEvents:
            return "This occurrence and every later occurrence will be removed."
        case .allEvents:
            return "The entire recurring series will be removed."
        }
    }

    private func shortName(_ day: Weekday) -> String {
        switch day {
        case .monday: return "MON"
        case .tuesday: return "TUE"
        case .wednesday: return "WED"
        case .thursday: return "THU"
        case .friday: return "FRI"
        case .saturday: return "SAT"
        case .sunday: return "SUN"
        }
    }
}
