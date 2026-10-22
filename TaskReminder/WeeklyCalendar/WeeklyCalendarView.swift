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
            return "Drag left or right to resize Long-Term Anchors. Double-click to reset."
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
        .accessibilityLabel(axis == .horizontal ? "All-day area height" : "Long-Term Anchors width")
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
    @ObservedObject private var dailyPlan = DailyPlanManager.shared
    @State private var editingDailyBlock: DailyPlanBlock?
    @ObservedObject private var store = LongTermStore.shared
    @ObservedObject private var coordinator = LongTermCoordinator.shared
    @State private var weekStart = LongTermPlanningRules.mondayStart(for: Date())
    @State private var editingEvent: ScheduleEvent?
    @State private var editingAvailability: AvailabilityBlock?
    @State private var editingOccurrenceStart: Date?
    @State private var editScope: RecurringEditScope = .allEvents
    @State private var calendarChoices: [CalendarListSnapshot] = []
    @State private var taskTypeChoices: [ReminderListSnapshot] = []
    @ObservedObject private var listThemes = ListThemeStore.shared
    @State private var isHighlightingAvailability = false
    @State private var statusMessage: String?
    @State private var showsFullDay = false
    @State private var sidebarDragOrigin: CGFloat?
    @State private var allDayDragOrigin: CGFloat?
    @AppStorage("weeklyCalendar.sidebarWidth") private var preferredSidebarWidth = Double(WeeklyCalendarSplitLayout.defaultSidebarWidth)
    @AppStorage("weeklyCalendar.allDayHeight") private var preferredAllDayHeight = Double(WeeklyCalendarSplitLayout.defaultAllDayHeight)

    private let calendar = Calendar.autoupdatingCurrent
    private let lastHour = 23
    private let hourHeight: CGFloat = 64
    private var firstHour: Int { showsFullDay ? 0 : 7 }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            calendarWorkspace
        }
        .background(Color.appBackground)
        .task { await refresh() }
        .sheet(item: $editingEvent) { value in
            ScheduleEventEditor(
                event: value,
                isExisting: store.scheduleEvents.contains { $0.id == value.id },
                scope: $editScope,
                onSave: { event, scope in
                    if store.saveScheduleEvent(
                        event,
                        scope: scope,
                        occurrenceStartDate: editingOccurrenceStart
                    ) {
                        editingEvent = nil
                        Task { await refresh() }
                    } else {
                        currentStatus(store.calendarError ?? "The event could not be saved.")
                    }
                },
                onDelete: { event, scope in
                    if store.deleteScheduleEvent(
                        id: event.id,
                        scope: scope,
                        occurrenceStartDate: editingOccurrenceStart
                    ) {
                        editingEvent = nil
                        Task { await refresh() }
                    } else {
                        currentStatus(store.calendarError ?? "The event could not be deleted.")
                    }
                },
                onCancel: { editingEvent = nil }
            )
        }
        .sheet(item: $editingAvailability) { value in
            AvailabilityBlockEditor(
                block: value,
                taskTypes: taskTypeChoices,
                isExisting: store.availabilityBlocks.contains { $0.id == value.id },
                onSave: { block in
                    if store.saveAvailabilityBlock(block) {
                        editingAvailability = nil
                        Task { await refresh() }
                    } else {
                        currentStatus(store.calendarError ?? "The availability block could not be saved.")
                    }
                },
                onDelete: { block in
                    if store.deleteAvailabilityBlock(id: block.id) {
                        editingAvailability = nil
                        Task { await refresh() }
                    } else {
                        currentStatus(store.calendarError ?? "The availability block could not be deleted.")
                    }
                },
                onCancel: { editingAvailability = nil }
            )
        }
        .sheet(item: $editingDailyBlock) { block in
            if let task = ReminderSyncEngine.shared.allTasks.first(where: { $0.id == block.taskID }) {
                DailyPlanBlockEditor(task: task, block: block, isExisting: true, onSave: { saveDailyBlock($0, on: block.startDate) }, onRemove: {
                    let remaining = dailyPlan.calendarBlocks(on: block.startDate).filter { $0.taskID != block.taskID }
                    let error = dailyPlan.saveCalendarPlan(remaining, on: block.startDate, tasks: ReminderSyncEngine.shared.allTasks)
                    currentStatus(error)
                    if error == nil { editingDailyBlock = nil }
                }, onClose: { editingDailyBlock = nil })
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Weekly Calendar")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(.textPrimary)
                Text(weekRangeText).captionStyle()
            }
            Spacer()
            Button { moveWeek(-1) } label: { Label("Previous", systemImage: "chevron.left") }
            Button("Today") {
                weekStart = LongTermPlanningRules.mondayStart(for: Date())
                Task { await refresh() }
            }
            .help("Return to the current week")
            Button { moveWeek(1) } label: { Label("Next", systemImage: "chevron.right") }
            Button(showsFullDay ? "07–23" : "24 Hours") {
                showsFullDay.toggle()
            }
            .help(showsFullDay ? "Show the compact daytime range" : "Show midnight through 23:00")
            Menu {
                Button("Reset Panel Sizes") { resetPanelSizes() }
                Divider()
                Text("Drag either separator to resize")
            } label: {
                Label("Layout", systemImage: "rectangle.split.3x1")
            }
            Menu {
                if calendarChoices.isEmpty {
                    Text("No calendars available")
                } else {
                    ForEach(calendarChoices) { choice in
                        Button {
                            toggleCalendar(choice.calendarID)
                        } label: {
                            Label(
                                choice.title,
                                systemImage: store.selectedCalendarIDs.contains(choice.calendarID)
                                    ? "checkmark.circle.fill" : "circle"
                            )
                        }
                    }
                }
            } label: {
                Label("Calendars", systemImage: "calendar.badge.checkmark")
            }
            Button {
                createEvent(on: preferredNewEventDate)
            } label: {
                Label("New Event", systemImage: "plus")
            }
            .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            .keyboardShortcut("n", modifiers: .command)
            .help("Create an event in the week currently on screen (⌘N)")
            Button {
                isHighlightingAvailability.toggle()
            } label: {
                Label(
                    isHighlightingAvailability ? "Drag to Highlight" : "Highlight Availability",
                    systemImage: "highlighter"
                )
            }
            .tint(isHighlightingAvailability ? .primaryGreen : .primaryBlue)
            .help("Turn this on, then drag across an empty calendar time span.")
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.md)
    }

    private var calendarWorkspace: some View {
        GeometryReader { geometry in
            let displayedSidebarWidth = WeeklyCalendarSplitLayout.sidebarWidth(
                proposed: CGFloat(preferredSidebarWidth),
                availableWidth: geometry.size.width
            )
            HStack(spacing: 0) {
                calendarBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                WeeklyCalendarResizeHandle(
                    axis: .vertical,
                    onIncrement: { adjustSidebarWidth(by: 16, availableWidth: geometry.size.width) },
                    onDecrement: { adjustSidebarWidth(by: -16, availableWidth: geometry.size.width) },
                    onReset: {
                        preferredSidebarWidth = Double(
                            WeeklyCalendarSplitLayout.sidebarWidth(
                                proposed: WeeklyCalendarSplitLayout.defaultSidebarWidth,
                                availableWidth: geometry.size.width
                            )
                        )
                    }
                )
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { gesture in
                            if sidebarDragOrigin == nil { sidebarDragOrigin = displayedSidebarWidth }
                            let origin = sidebarDragOrigin ?? displayedSidebarWidth
                            preferredSidebarWidth = Double(
                                WeeklyCalendarSplitLayout.sidebarWidth(
                                    proposed: origin - gesture.translation.width,
                                    availableWidth: geometry.size.width
                                )
                            )
                        }
                        .onEnded { _ in sidebarDragOrigin = nil }
                )
                longTermSidebar
                    .frame(width: displayedSidebarWidth)
            }
        }
    }

    private var calendarBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 54)
                ForEach(weekDates, id: \.self) { date in
                    VStack(spacing: 3) {
                        Text(date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                            .font(.system(size: 12, weight: .semibold))
                        Text(date.formatted(.dateTime.month(.abbreviated).day()))
                            .font(.system(size: 14, weight: calendar.isDateInToday(date) ? .bold : .medium))
                            .foregroundColor(calendar.isDateInToday(date) ? .white : .textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(calendar.isDateInToday(date) ? Color.primaryBlue : Color.clear)
                            .clipShape(Capsule())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            }
            .frame(height: 68)
            .background(Color.cardBackground.opacity(0.12))
            allDayRow
                .frame(height: WeeklyCalendarSplitLayout.allDayHeight(proposed: CGFloat(preferredAllDayHeight)))
                .clipped()
            WeeklyCalendarResizeHandle(
                axis: .horizontal,
                onIncrement: { adjustAllDayHeight(by: 8) },
                onDecrement: { adjustAllDayHeight(by: -8) },
                onReset: { preferredAllDayHeight = Double(WeeklyCalendarSplitLayout.defaultAllDayHeight) }
            )
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { gesture in
                        let displayedHeight = WeeklyCalendarSplitLayout.allDayHeight(
                            proposed: CGFloat(preferredAllDayHeight)
                        )
                        if allDayDragOrigin == nil { allDayDragOrigin = displayedHeight }
                        preferredAllDayHeight = Double(
                            WeeklyCalendarSplitLayout.allDayHeight(
                                proposed: (allDayDragOrigin ?? displayedHeight) + gesture.translation.height
                            )
                        )
                    }
                    .onEnded { _ in allDayDragOrigin = nil }
            )
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        timeLabels
                        ForEach(weekDates, id: \.self) { date in
                            dayColumn(date)
                        }
                    }
                }
                .id(firstHour)
                .onAppear { proxy.scrollTo("hour-\(firstHour)", anchor: .top) }
            }
        }
    }

    private var allDayRow: some View {
        HStack(spacing: 0) {
            Text("all-day")
                .font(.system(size: 9))
                .foregroundColor(.textSecondary)
                .frame(width: 54)
            ForEach(weekDates, id: \.self) { date in
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(localOccurrences(on: date).filter(\.event.isAllDay)) { occurrence in
                        Button {
                            beginEditing(occurrence)
                        } label: {
                            Text(occurrence.event.title)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(hex: occurrence.event.colorHex))
                                .cornerRadius(3)
                        }
                        .buttonStyle(.plain)
                        .help("Edit or delete \(occurrence.event.title)")
                    }
                    ForEach(externalEvents(on: date).filter(\.isAllDay)) { event in
                        Text(event.title)
                            .font(.system(size: 9))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(hex: event.calendarColorHex).opacity(0.7))
                            .cornerRadius(3)
                            .help("Read-only from \(event.calendarTitle)")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
                .padding(2)
                .overlay(alignment: .leading) { Rectangle().fill(Color.borderColor).frame(width: 0.5) }
            }
        }
        .frame(minHeight: 32)
    }

    private var timeLabels: some View {
        VStack(spacing: 0) {
            ForEach(firstHour...lastHour, id: \.self) { hour in
                Text(String(format: "%02d:00", hour))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.textSecondary)
                    .frame(width: 48, height: hourHeight, alignment: .topTrailing)
                    .padding(.trailing, 6)
                    .id("hour-\(hour)")
            }
        }
    }

    private func dayColumn(_ date: Date) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if calendar.isDateInToday(date) {
                    Color.primaryBlue.opacity(0.025)
                }
                VStack(spacing: 0) {
                    ForEach(firstHour...lastHour, id: \.self) { _ in
                        Rectangle()
                            .fill(Color.clear)
                            .frame(height: hourHeight)
                            .overlay(alignment: .top) {
                                Rectangle().fill(Color.borderColor.opacity(0.7)).frame(height: 0.5)
                            }
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { gesture in
                            if isHighlightingAvailability {
                                createAvailability(
                                    on: date,
                                    startY: gesture.startLocation.y,
                                    endY: gesture.location.y
                                )
                            } else {
                                let minutes = snapMinutes(gesture.location.y / hourHeight * 60)
                                createEvent(on: date, minutesFromFirstHour: minutes)
                            }
                        }
                )

                ForEach(availabilityOccurrences(on: date)) { occurrence in
                    availabilityCard(occurrence, width: geometry.size.width)
                }
                ForEach(localOccurrences(on: date).filter { !$0.event.isAllDay }) { occurrence in
                    scheduleCard(occurrence, on: date, width: geometry.size.width)
                }
                ForEach(externalEvents(on: date).filter { !$0.isAllDay }) { event in
                    externalCard(event, on: date, width: geometry.size.width)
                }
                ForEach(anchors(on: date)) { anchor in
                    anchorCard(anchor, width: geometry.size.width)
                }
                let plannedBlocks = dailyPlan.calendarBlocks(on: date)
                let columns = DailyPlanRules.columns(for: plannedBlocks)
                ForEach(plannedBlocks) { block in
                    let column = columns[block.id] ?? (index: 0, count: 1)
                    let width = max(20, geometry.size.width - 16) / CGFloat(column.count)
                    DailyPlanTaskBlockView(block: block, height: max(17, CGFloat(block.durationMinutes) / 60 * hourHeight), onEdit: { editingDailyBlock = block }, onMove: { delta in
                        var moved = block; moved.startDate = moved.startDate.addingTimeInterval(Double(delta) * 60)
                        currentStatus(saveDailyBlock(moved, on: date))
                    }, onResize: { delta in
                        var resized = block; resized.durationMinutes += delta
                        currentStatus(saveDailyBlock(resized, on: date))
                    }, onRemove: { editingDailyBlock = block })
                    .frame(width: max(1, width - 2))
                    .offset(x: 8 + CGFloat(column.index) * width, y: yOffset(for: block.startDate))
                }
                if calendar.isDateInToday(date) {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        currentTimeIndicator(at: context.date, width: geometry.size.width)
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.borderColor).frame(width: 0.5)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: CGFloat(lastHour - firstHour + 1) * hourHeight)
    }

    private func scheduleCard(_ occurrence: ScheduleOccurrence, on day: Date, width: CGFloat) -> some View {
        let range = calendar.dateInterval(of: .day, for: day)!
        let visibleStart = max(range.start, occurrence.startDate)
        let visibleEnd = min(range.end, occurrence.endDate)
        let y = yOffset(for: visibleStart)
        let height = max(18, visibleEnd.timeIntervalSince(visibleStart) / 3600 * hourHeight)
        return VStack(alignment: .leading, spacing: 1) {
            Text(occurrence.event.title).font(.system(size: 11, weight: .semibold)).lineLimit(2)
            Text(timeText(occurrence.startDate, occurrence.endDate)).font(.system(size: 9))
            if !occurrence.event.location.isEmpty {
                Text(occurrence.event.location).font(.system(size: 9)).lineLimit(1)
            }
        }
        .foregroundColor(.white)
        .padding(4)
        .frame(width: max(width - 6, 20), height: height, alignment: .topLeading)
        .background(Color(hex: occurrence.event.colorHex).opacity(0.92))
        .cornerRadius(6)
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(Color.white.opacity(0.9))
                .frame(width: 22, height: 3)
                .padding(.bottom, 2)
                .frame(width: 40, height: 14)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3).onEnded { gesture in
                        var resized = occurrence.event
                        resized.startDate = occurrence.startDate
                        let delta = snapMinutes(gesture.translation.height / hourHeight * 60)
                        resized.endDate = max(
                            occurrence.startDate.addingTimeInterval(15 * 60),
                            occurrence.endDate.addingTimeInterval(Double(delta * 60))
                        )
                        let scope: RecurringEditScope = occurrence.event.recurrence == .weekly
                            ? .thisEvent : .allEvents
                        if !store.saveScheduleEvent(
                            resized,
                            scope: scope,
                            occurrenceStartDate: occurrence.startDate
                        ) {
                            currentStatus(store.calendarError ?? "The event could not be resized.")
                        }
                        Task { await refresh() }
                    }
                )
        }
        .offset(x: 3, y: y)
        .contentShape(Rectangle())
        .onTapGesture {
            beginEditing(occurrence)
        }
        .gesture(
            DragGesture(minimumDistance: 6).onEnded { gesture in
                var moved = occurrence.event
                let delta = snapMinutes(gesture.translation.height / hourHeight * 60)
                moved.startDate = occurrence.startDate.addingTimeInterval(Double(delta * 60))
                moved.endDate = occurrence.endDate.addingTimeInterval(Double(delta * 60))
                let scope: RecurringEditScope = occurrence.event.recurrence == .weekly
                    ? .thisEvent : .allEvents
                if !store.saveScheduleEvent(
                    moved,
                    scope: scope,
                    occurrenceStartDate: occurrence.startDate
                ) {
                    currentStatus(store.calendarError ?? "The event could not be moved.")
                }
                Task { await refresh() }
            }
        )
    }

    private func availabilityCard(
        _ occurrence: AvailabilityOccurrence,
        width: CGFloat
    ) -> some View {
        let y = yOffset(for: occurrence.interval.start)
        let height = max(
            18,
            occurrence.interval.duration / 3600 * hourHeight
        )
        return VStack(alignment: .leading, spacing: 1) {
            Label("Available", systemImage: "highlighter")
                .font(.system(size: 10, weight: .semibold))
            HStack(spacing: 4) {
                ForEach(occurrence.block.taskTypeListIDs.sorted(), id: \.self) { id in
                    Circle()
                        .fill(listThemes.colorHex(for: id).map(Color.init(hex:)) ?? .textSecondary)
                        .frame(width: 5, height: 5)
                }
                Text(taskTypeNames(for: occurrence.block).joined(separator: ", "))
                    .font(.system(size: 9))
                    .lineLimit(2)
            }
        }
        .foregroundColor(.textPrimary)
        .padding(4)
        .frame(width: max(width - 4, 20), height: height, alignment: .topLeading)
        .background(Color.primaryGreen.opacity(0.18))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(Color.primaryGreen.opacity(0.8), lineWidth: 1)
        )
        .cornerRadius(5)
        .offset(x: 2, y: y)
        .onTapGesture { editingAvailability = occurrence.block }
        .help("Edit or delete this Availability block")
    }

    private func externalCard(_ event: CalendarEventSnapshot, on day: Date, width: CGFloat) -> some View {
        let range = calendar.dateInterval(of: .day, for: day)!
        let visibleStart = max(range.start, event.startDate)
        let visibleEnd = min(range.end, event.endDate)
        let y = event.isAllDay ? 0 : yOffset(for: visibleStart)
        let height = event.isAllDay ? 22 : max(18, visibleEnd.timeIntervalSince(visibleStart) / 3600 * hourHeight)
        return VStack(alignment: .leading, spacing: 1) {
            Text(event.title).font(.system(size: 10, weight: .semibold)).lineLimit(2)
            if !event.isAllDay { Text(timeText(event.startDate, event.endDate)).font(.system(size: 8)) }
        }
        .foregroundColor(.white)
        .padding(3)
        .frame(width: max(width - 12, 18), height: height, alignment: .topLeading)
        .background(Color(hex: event.calendarColorHex).opacity(0.65))
        .cornerRadius(5)
        .offset(x: 6, y: y)
        .help("Read-only from \(event.calendarTitle)")
    }

    private func anchorCard(_ anchor: LongTermAnchor, width: CGFloat) -> some View {
        let y = yOffset(for: anchor.startDate)
        let height = max(20, anchor.endDate.timeIntervalSince(anchor.startDate) / 3600 * hourHeight)
        let listID = store.plans.first { $0.id == anchor.planID }?.taskTypeListIdentifier
        return VStack(alignment: .leading, spacing: 1) {
            Label(anchor.title, systemImage: "scope").font(.system(size: 10, weight: .bold)).lineLimit(2)
            Text(anchor.state.rawValue.replacingOccurrences(of: "needsReplan", with: "Needs Replan").capitalized)
                .font(.system(size: 8))
        }
        .foregroundColor(.textPrimary)
        .padding(4)
        .frame(width: max(width - 16, 18), height: height, alignment: .topLeading)
        .listThemeSurface(.outer, radius: 6)
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(anchor.state == .needsReplan ? Color.primaryRed : .clear, lineWidth: 2))
        .offset(x: 8, y: y)
        .gesture(
            DragGesture(minimumDistance: 6).onEnded { gesture in
                var moved = anchor
                let delta = snapMinutes(gesture.translation.height / hourHeight * 60)
                moved.startDate = moved.startDate.addingTimeInterval(Double(delta * 60))
                moved.endDate = moved.endDate.addingTimeInterval(Double(delta * 60))
                _ = coordinator.resolveConflict(moved)
                Task { await refresh() }
            }
        )
        .listTheme(listID)
    }

    private var longTermSidebar: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack {
                Text("Long-Term Anchors").font(.system(size: 17, weight: .bold))
                Spacer()
                calendarStatusIcon
            }
            Text("Up to 3 active tasks · 5–7 Anchors · one per day")
                .captionStyle()
            if let risk = coordinator.weeklyRiskMessage {
                Label(risk, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.primaryOrange)
            }
            Button("Prepare This Week") {
                do {
                    currentStatus(nil)
                    _ = try coordinator.prepareWeek()
                } catch {
                    currentStatus(error.localizedDescription)
                }
            }
            .buttonStyle(PrimaryButtonStyle(color: .primaryGreen))

            if let proposal = coordinator.currentProposal {
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        ForEach(proposal.plans) { plan in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plan.title).font(.system(size: 12, weight: .semibold))
                                Text("\(proposal.allocations[plan.id] ?? 0) Anchors · \(plan.minimumFocusMinutes) min")
                                    .captionStyle()
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .listThemeSurface(.inner, radius: 8)
                            .listTheme(plan.taskTypeListIdentifier)
                        }
                        ForEach(proposal.anchors) { anchor in
                            Text("\(anchor.startDate.formatted(.dateTime.weekday(.abbreviated).hour().minute())) · \(anchor.title)")
                                .font(.system(size: 10))
                        }
                    }
                }
                Button("Confirm Weekly Plan") {
                    if coordinator.confirmWeek(proposal) {
                        currentStatus("Weekly plan confirmed and saved durably.")
                        Task { await refresh() }
                    } else {
                        currentStatus(store.calendarError ?? "The weekly plan could not be saved.")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            } else {
                Divider()
                Text("Active pool")
                    .font(.system(size: 13, weight: .semibold))
                if store.plans.isEmpty {
                    Text("Mark a Reminder as Long-Term when it is classified.")
                        .captionStyle()
                } else {
                    ForEach(store.plans.filter { $0.state != .completed }.prefix(6)) { plan in
                        HStack {
                            Circle().fill(listThemes.colorHex(for: plan.taskTypeListIdentifier).map(Color.init(hex:)) ?? .textSecondary).frame(width: 7, height: 7)
                            Text(plan.title).font(.system(size: 11)).lineLimit(2)
                            Spacer()
                            Text("\(plan.desiredAnchorsPerWeek)/wk").captionStyle()
                        }
                    }
                }
            }
            if let statusMessage {
                Text(statusMessage).captionStyle().foregroundColor(.textSecondary)
            }
            Spacer()
        }
        .padding(Spacing.md)
        .background(Color.cardBackground.opacity(0.45))
    }

    @ViewBuilder private var calendarStatusIcon: some View {
        switch coordinator.calendarHealth {
        case .idle: Image(systemName: "circle").foregroundColor(.textSecondary)
        case .syncing: ProgressView().controlSize(.small)
        case .synced: Image(systemName: "checkmark.circle.fill").foregroundColor(.primaryGreen)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.primaryOrange)
        }
    }

    private var weekDates: [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
    }

    private var weekRangeText: String {
        guard let last = weekDates.last else { return "" }
        return "\(weekStart.formatted(date: .abbreviated, time: .omitted)) – \(last.formatted(date: .abbreviated, time: .omitted))"
    }

    private var preferredNewEventDate: Date {
        let now = Date()
        return weekDates.contains { calendar.isDate($0, inSameDayAs: now) } ? now : weekStart
    }

    private func moveWeek(_ amount: Int) {
        weekStart = calendar.date(byAdding: .day, value: amount * 7, to: weekStart) ?? weekStart
        Task { await refresh() }
    }

    private func refresh() async {
        await coordinator.refreshCalendar(for: weekStart)
        if let lists = try? await ReminderStore.shared.fetchAllLists() {
            listThemes.receive(lists)
            taskTypeChoices = lists.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
        do {
            calendarChoices = try await QuickTodoCalendarSyncService.shared.listEventCalendars(
                selectedIDs: store.selectedCalendarIDs
            )
        } catch {
            statusMessage = "External calendars unavailable: \(error.localizedDescription)"
        }
    }

    private func toggleCalendar(_ id: String) {
        var selected = store.selectedCalendarIDs
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        store.selectedCalendarIDs = selected
        Task { await refresh() }
    }

    private func createEvent(on date: Date, minutesFromFirstHour: Int? = nil) {
        let defaultMinutes = max(0, (9 - firstHour) * 60)
        let snapped = max(0, min(minutesFromFirstHour ?? defaultMinutes, (lastHour - firstHour) * 60))
        let start = calendar.date(
            bySettingHour: firstHour + snapped / 60,
            minute: snapped % 60,
            second: 0,
            of: date
        ) ?? date
        editingEvent = ScheduleEvent(
            title: "New event",
            startDate: start,
            endDate: start.addingTimeInterval(60 * 60)
        )
        editingOccurrenceStart = nil
        editScope = .allEvents
    }

    private func createAvailability(on date: Date, startY: CGFloat, endY: CGFloat) {
        let lower = min(startY, endY)
        let upper = max(startY, endY)
        let startMinutes = max(
            0,
            min(
                snapMinutes(lower / hourHeight * 60),
                (lastHour - firstHour) * 60
            )
        )
        let draggedMinutes = snapMinutes((upper - lower) / hourHeight * 60)
        let durationMinutes = max(draggedMinutes, 60)
        let start = calendar.date(
            bySettingHour: firstHour + startMinutes / 60,
            minute: startMinutes % 60,
            second: 0,
            of: date
        ) ?? date
        let endOfGrid = calendar.date(
            bySettingHour: lastHour + 1,
            minute: 0,
            second: 0,
            of: date
        ) ?? start.addingTimeInterval(Double(durationMinutes * 60))
        let end = min(
            start.addingTimeInterval(Double(durationMinutes * 60)),
            endOfGrid
        )
        editingAvailability = AvailabilityBlock(
            startDate: start,
            endDate: end,
            taskTypeListIDs: []
        )
    }

    private func beginEditing(_ occurrence: ScheduleOccurrence) {
        editScope = occurrence.event.recurrence == .weekly ? .thisEvent : .allEvents
        editingOccurrenceStart = occurrence.startDate
        var editable = occurrence.event
        editable.startDate = occurrence.startDate
        editable.endDate = occurrence.endDate
        editingEvent = editable
    }

    private func localOccurrences(on date: Date) -> [ScheduleOccurrence] {
        CalendarScheduleRules.occurrences(events: store.scheduleEvents, exceptions: store.scheduleExceptions, on: date, calendar: calendar)
    }

    private func saveDailyBlock(_ value: DailyPlanBlock, on day: Date) -> String? {
        guard calendar.isDate(value.startDate, inSameDayAs: day) else { return "Keep this task within its planned day." }
        if value.state == .started || value.state == .completed { return "End this task's focus session before editing its plan." }
        var blocks = dailyPlan.calendarBlocks(on: day)
        blocks.removeAll { $0.taskID == value.taskID }; blocks.append(value)
        return dailyPlan.saveCalendarPlan(blocks, on: day, tasks: ReminderSyncEngine.shared.allTasks)
    }

    private func availabilityOccurrences(on date: Date) -> [AvailabilityOccurrence] {
        store.availabilityBlocks.compactMap { block in
            guard let interval = AvailabilityRules.occurrence(
                for: block,
                on: date,
                calendar: calendar
            ) else { return nil }
            return AvailabilityOccurrence(
                id: block.id.uuidString + "-" + String(interval.start.timeIntervalSinceReferenceDate),
                block: block,
                interval: interval
            )
        }
    }

    private func taskTypeNames(for block: AvailabilityBlock) -> [String] {
        let namesByID = Dictionary(
            uniqueKeysWithValues: taskTypeChoices.map {
                ($0.calendarIdentifier, $0.title)
            }
        )
        return block.taskTypeListIDs.sorted().map { namesByID[$0] ?? $0 }
    }

    private func externalEvents(on date: Date) -> [CalendarEventSnapshot] {
        store.externalCalendarEvents.filter { event in
            event.endDate > calendar.startOfDay(for: date) &&
                event.startDate < (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) ?? date)
        }
    }

    private func anchors(on date: Date) -> [LongTermAnchor] {
        store.anchors.filter { calendar.isDate($0.startDate, inSameDayAs: date) }
    }

    private func yOffset(for date: Date) -> CGFloat {
        let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return CGFloat(minutes - firstHour * 60) / 60 * hourHeight
    }

    private func snapMinutes(_ raw: CGFloat) -> Int {
        Int((raw / 15).rounded()) * 15
    }

    private func timeText(_ start: Date, _ end: Date) -> String {
        "\(start.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))"
    }

    private func currentStatus(_ text: String?) { statusMessage = text }

    private func adjustSidebarWidth(by delta: CGFloat, availableWidth: CGFloat) {
        preferredSidebarWidth = Double(
            WeeklyCalendarSplitLayout.sidebarWidth(
                proposed: CGFloat(preferredSidebarWidth) + delta,
                availableWidth: availableWidth
            )
        )
    }

    private func adjustAllDayHeight(by delta: CGFloat) {
        preferredAllDayHeight = Double(
            WeeklyCalendarSplitLayout.allDayHeight(proposed: CGFloat(preferredAllDayHeight) + delta)
        )
    }

    private func resetPanelSizes() {
        preferredSidebarWidth = Double(WeeklyCalendarSplitLayout.defaultSidebarWidth)
        preferredAllDayHeight = Double(WeeklyCalendarSplitLayout.defaultAllDayHeight)
    }

    @ViewBuilder
    private func currentTimeIndicator(at date: Date, width: CGFloat) -> some View {
        let y = yOffset(for: date)
        let gridHeight = CGFloat(lastHour - firstHour + 1) * hourHeight
        if y >= 0, y <= gridHeight {
            HStack(spacing: 0) {
                Circle()
                    .fill(Color.primaryRed)
                    .frame(width: 6, height: 6)
                Rectangle()
                    .fill(Color.primaryRed.opacity(0.9))
                    .frame(height: 1)
            }
            .frame(width: width, alignment: .leading)
            .offset(y: y - 3)
            .accessibilityHidden(true)
        }
    }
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

    @State private var isConfirmingDelete = false

    private let colors = ["#5B8DEF", "#34C759", "#FF9500", "#AF52DE", "#FF3B30", "#00A7A7"]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(isExisting ? "Edit Schedule Event" : "New Schedule Event")
                .font(.system(size: 22, weight: .bold))
            TextField("Title", text: $event.title)
            TextField("Location", text: $event.location)
            TextField("Notes", text: $event.notes, axis: .vertical).lineLimit(2...4)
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
            if let validationMessage = ScheduleEventEditorRules.validationMessage(for: event) {
                Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.primaryRed)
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
        .frame(width: 520)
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
