import SwiftUI
import AppKit
import EventKit

struct EdgeCalendarPage {
    var day: Date
    var entries: [EdgeCalendarEntry]
}

/// A change made in details. Nothing is saved until Save.
struct EdgeCalendarDraft: Equatable {
    var entry: EdgeCalendarEntry
    var interval: DateInterval
}

@MainActor
struct EdgeCalendarWorkspace: View {
    @ObservedObject var presentation: EdgeDeadlinePresentation
    @ObservedObject var planning: EdgePlanningModel
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var store = LongTermStore.shared
    @ObservedObject private var plans = DailyPlanManager.shared
    @ObservedObject private var health = AppHealthState.shared
    @ObservedObject private var themes = ListThemeStore.shared
    @ObservedObject private var history = WorkHistoryStore.shared
    @ObservedObject private var focus = FocusStore.shared
    @StateObject private var feed = EdgeCalendarFeed()
    @State private var selectedIDs = LongTermStore.shared.selectedCalendarIDs
    @State private var revision = 0
    let onStart: (EdgeCalendarEntry) -> Void
    let onClose: () -> Void

    init(presentation: EdgeDeadlinePresentation, planning: EdgePlanningModel = .shared,
         onStart: @escaping (EdgeCalendarEntry) -> Void, onClose: @escaping () -> Void) {
        self.presentation = presentation
        self.planning = planning
        self.onStart = onStart
        self.onClose = onClose
    }

    private struct Query: Equatable {
        var day: Date
        var calendars: Set<String>
        var revision: Int
        var active: Bool
        var health: CapabilityHealth
    }
    private var query: Query {
        .init(day: presentation.calendarDay, calendars: selectedIDs, revision: revision,
              active: presentation.isPresented && health.canPresentAutomatically, health: health.calendar)
    }
    private var work: EdgeCalendarWork {
        EdgeCalendarWork(
            runs: history.runs, completed: health.hasReminderSnapshot ? sync.recentlyCompletedTasks : [],
            addedStarts: history.addedStarts,
            sessions: history.sessions, now: presentation.now)
    }
    private func pages(_ work: EdgeCalendarWork) -> [EdgeCalendarPage] {
        (-1...1).map { offset in
            let day = Calendar.autoupdatingCurrent.date(byAdding: .day, value: offset, to: presentation.calendarDay)!
            return .init(day: day, entries: health.canUseLocalData ? EdgeCalendarRules.entries(on: day, tasks: health.hasReminderSnapshot ? sync.planningTasks : [],
                blocks: plans.plannedCalendarBlocks, events: store.scheduleEvents, exceptions: store.scheduleExceptions,
                external: health.calendar.isUsable ? feed.events.filter { selectedIDs.contains($0.calendarID) } : [],
                anchors: store.anchors, colors: themes.colors, work: work) : [])
        }
    }
    /// Today's, then this week's tasks that have no upcoming session.
    private var suggested: [String] {
        let now = presentation.now
        let scheduled = Set(plans.plannedCalendarBlocks.filter { [.pending, .started].contains($0.state) && $0.endDate > now }.map(\.taskID))
        return (focus.choices(on: now) + focus.choices(in: focus.period(.week))).filter { !scheduled.contains($0) }
    }

    var body: some View {
        let work = work
        VStack(spacing: 0) {
            EdgeCalendarDayView(presentation: presentation, pages: pages(work),
                summary: health.canUseLocalData ? EdgeCalendarRules.summary(on: presentation.calendarDay, work: work) : (0, 0),
                planning: planning, tasks: health.hasReminderSnapshot ? sync.planningTasks : [], suggested: suggested,
                showsEmptyState: !feed.loading && feed.error == nil && health.calendar.isUsable && health.hasReminderSnapshot,
                onStart: onStart, onClose: onClose)
            if let message = health.storage.message ?? feed.error ?? health.calendar.message {
                HStack(alignment: .top, spacing: 6) {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Retry") {
                        Task {
                            if !health.calendar.isUsable { await AppLifecycleCoordinator.shared.applicationDidBecomeActive() }
                            revision += 1
                        }
                    }.buttonStyle(.plain)
                }
                .font(.system(size: 10)).foregroundColor(.primaryRed).padding(8)
                .accessibilityIdentifier("edge-calendar-error")
            } else if feed.loading || !health.calendar.isUsable {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Loading calendar…")
                    Spacer()
                }.font(.system(size: 9)).foregroundColor(.secondary).padding(8)
            } else if selectedIDs.isEmpty {
                Button("Choose calendars…") {
                    WeeklyCalendarWindowController.shared.showWindow(on: presentation.calendarDay, view: .day)
                }
                .font(.system(size: 10)).buttonStyle(.plain).foregroundColor(.secondary)
                .help("Uses the calendars selected in Calendar. Local events, planned tasks and deadlines are already shown.")
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            // Calendar's own messages are above, so this shows only changes, Undo and errors.
            if EdgePlanningFooter.isNeeded(planning, showsCalendarStatus: false) {
                Divider()
                EdgePlanningFooter(planning: planning, now: presentation.now, onRetry: {},
                                   showsCalendarStatus: false, usesUndoKey: true)
            }
        }
        .task(id: query) {
            guard query.active, query.health.isUsable else { feed.suspend(); return }
            await feed.load(on: query.day, selectedIDs: query.calendars) { range, ids in
                try await QuickTodoCalendarSyncService.shared.fetchCalendarEvents(in: range, selectedCalendarIDs: ids)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            let current = store.selectedCalendarIDs
            if selectedIDs != current { selectedIDs = current }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
        .onChange(of: presentation.now) { _ in revision += 1 }
        .onDisappear { feed.suspend() }
    }
}

private struct EdgeCalendarArrowFrames: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}

@MainActor
struct EdgeCalendarDayView: View {
    @ObservedObject var presentation: EdgeDeadlinePresentation
    @ObservedObject var planning: EdgePlanningModel
    let pages: [EdgeCalendarPage]
    let summary: (done: Int, focus: TimeInterval)
    var tasks: [TaskItem] = []
    var suggested: [String] = []
    let showsEmptyState: Bool
    let onStart: (EdgeCalendarEntry) -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var dragging = EdgeCalendarDragController()
    @State private var offset: CGFloat = 0
    @State private var sliding = false
    @State private var generation = UUID()
    @State private var position: CGFloat = 8 * 56
    @State private var positionReset = UUID()
    @State private var selectedID: String?
    @State private var groupIDs: Set<String> = []
    @State private var allDayExpanded = false
    @State private var draft: EdgeCalendarDraft?
    @State private var addedStart: Date?
    /// A box drawn on empty time, waiting for the editor.
    @State private var newItem: DateInterval?
    @State private var deleteMonitor: Any?
    /// The key monitor keeps the view as it was when installed, so it only records the press.
    @State private var deleteRequests = 0
    private var calendar: Calendar { .autoupdatingCurrent }
    private var current: [EdgeCalendarEntry] { pages.first { calendar.isDate($0.day, inSameDayAs: presentation.calendarDay) }?.entries ?? [] }
    /// Details stay open while their change previews on another day.
    private var selected: EdgeCalendarEntry? {
        if let draft, draft.entry.id == selectedID { return draft.entry }
        return current.first { $0.id == selectedID }
    }
    private var selectedGroup: [EdgeCalendarEntry] { current.filter { groupIDs.contains($0.id) } }
    private var today: Date { calendar.startOfDay(for: presentation.now) }
    private var holds: Bool { dragging.drag != nil || draft != nil || newItem != nil }

    init(presentation: EdgeDeadlinePresentation, pages: [EdgeCalendarPage], summary: (done: Int, focus: TimeInterval) = (0, 0),
         planning: EdgePlanningModel = .shared, tasks: [TaskItem] = [], suggested: [String] = [], showsEmptyState: Bool = true,
         onStart: @escaping (EdgeCalendarEntry) -> Void, onClose: @escaping () -> Void) {
        self.presentation = presentation
        self.planning = planning
        self.pages = pages
        self.summary = summary
        self.tasks = tasks
        self.suggested = suggested
        self.showsEmptyState = showsEmptyState
        self.onStart = onStart
        self.onClose = onClose
        _position = State(initialValue: presentation.calendarPosition)
    }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            Divider()
            allDay
            GeometryReader { geometry in
                EdgeCalendarTimeScroll(contentHeight: CGFloat(EdgeCalendarRules.hours(on: presentation.calendarDay)) * 56 + 20,
                    position: position, positionReset: positionReset,
                    enabled: presentation.isPresented && selected == nil && selectedGroup.isEmpty && dragging.drag == nil,
                    onPosition: { presentation.calendarPosition = $0 }, onPreview: { value in
                        guard !sliding else { return }
                        if value == 0 { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { offset = 0 } }
                        else { offset = value }
                    }, onDay: { move($0, width: geometry.size.width) },
                    onScrollView: { dragging.scrollView = $0 }) {
                        ZStack(alignment: .topLeading) {
                            ForEach(Array(pages.enumerated()), id: \.element.day) { index, page in
                                EdgeCalendarTimeline(page: page, now: presentation.now, ghostID: ghostID, selectedID: selectedID,
                                    onSelect: select, onGroup: { groupIDs = Set($0.map(\.id)) },
                                    onArm: { entry, mode in
                                        // While the editor is open, the timeline only shows the box.
                                        guard newItem == nil else { return }
                                        dragging.arm(entry, mode: mode)
                                    }, consumesClick: { dragging.consumesClick() || newItem != nil },
                                    onNew: openNew)
                                    .frame(width: geometry.size.width)
                                    .offset(x: CGFloat(index - 1) * geometry.size.width + offset)
                                    .accessibilityHidden(index != 1)
                            }
                            preview(width: geometry.size.width)
                        }
                        .frame(width: geometry.size.width, height: CGFloat(EdgeCalendarRules.hours(on: presentation.calendarDay)) * 56 + 20, alignment: .topLeading)
                        .clipped()
                        // Save or cancel first, so a click elsewhere can't lose the change.
                        .allowsHitTesting(draft == nil)
                        .accessibilityAction(named: "New task or event") { openNew(at: nil) }
                        .focusable()
                        .onMoveCommand(perform: handleMove)
                        .onExitCommand(perform: handleEscape)
                    }
                    .overlay(alignment: .topLeading) {
                        if current.isEmpty && showsEmptyState && newItem == nil && dragging.drag == nil {
                            Text("No events or tasks").font(.system(size: 11)).foregroundColor(.secondary)
                                .padding(.leading, 42).padding(.top, 20).allowsHitTesting(false)
                                .accessibilityIdentifier("edge-calendar-empty")
                        }
                    }
                    .background(GeometryReader { proxy in
                        Color.clear.onAppear { dragging.scrollFrame = proxy.frame(in: .global) }
                            .onChange(of: proxy.frame(in: .global)) { dragging.scrollFrame = $0 }
                    })
            }
        }
        .overlay(alignment: .bottom) {
            if newItem != nil {
                EdgeCalendarNewItemView(interval: Binding(get: { newItem ?? DateInterval() }, set: { value in
                        newItem = value
                        if !calendar.isDate(value.start, inSameDayAs: presentation.calendarDay) {
                            presentation.calendarDay = calendar.startOfDay(for: value.start)
                        }
                    }), planning: planning, tasks: tasks, suggested: suggested,
                    entries: current, now: presentation.now, onClose: { newItem = nil })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let selected {
                detail(selected)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !selectedGroup.isEmpty {
                VStack(spacing: 6) {
                    HStack {
                        Text(groupTitle(selectedGroup)).font(.system(size: 11, weight: .medium))
                        Spacer()
                        Button { groupIDs = [] } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                            .buttonStyle(.plain).accessibilityLabel("Close overlapping items")
                    }
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(selectedGroup) { entry in
                                Button { groupIDs = []; selectedID = entry.id } label: {
                                    HStack(spacing: 6) {
                                        if entry.isDone { EdgeCalendarCheck(colorHex: entry.colorHex) }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(entry.title).font(.system(size: 11)).lineLimit(2)
                                            Text("\(entry.kind) · \(entry.start.formatted(date: .omitted, time: .shortened))")
                                                .font(.system(size: 9)).foregroundColor(.secondary)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("edge-calendar-overlap-\(entry.id)")
                                Divider()
                            }
                        }
                    }.frame(maxHeight: 220)
                }.padding(12).background(.regularMaterial).overlay(alignment: .top) { Divider() }
            }
        }
        .focusable()
        .onMoveCommand(perform: handleMove)
        .onExitCommand(perform: handleEscape)
        .onPreferenceChange(EdgeCalendarArrowFrames.self) { dragging.arrowFrames = $0 }
        .onAppear(perform: configureDragging)
        .onAppear(perform: watchDeleteKey)
        .onChange(of: newItem != nil) { presentation.isComposing = $0 }
        .onChange(of: deleteRequests) { _ in if let selected { deleteItem(selected) } }
        .onChange(of: presentation.calendarDay) { _ in
            // A change being previewed on another day keeps its details open.
            guard dragging.drag == nil, draft == nil else { return }
            if let selectedID, !current.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
            groupIDs = []; allDayExpanded = false
        }
        .onChange(of: selectedID) { _ in cancelSwipe(); addedStart = nil }
        .onChange(of: groupIDs) { _ in cancelSwipe() }
        .onChange(of: holds) { presentation.holdsCalendar = $0 }
        .onChange(of: presentation.isPresented) { shown in
            if !shown { dragging.cancel(); discardDraft(); cancelSwipe(); selectedID = nil; groupIDs = []; newItem = nil }
        }
        .onDisappear {
            cancelSwipe(); dragging.cancel(); presentation.holdsCalendar = false; presentation.isComposing = false
            if let deleteMonitor { NSEvent.removeMonitor(deleteMonitor) }
            deleteMonitor = nil
        }
    }

    // MARK: Navigation

    private var navigation: some View {
        let movingBlock = dragging.isMoving && dragging.drag?.mode == .move
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(presentation.calendarDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .accessibilityIdentifier("edge-calendar-date")
                    .accessibilityLabel(presentation.calendarDay.formatted(date: .complete, time: .omitted))
                if movingBlock {
                    Text("Hold on ‹ › to change day").font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
                } else if let text = summaryText {
                    HStack(spacing: 3) {
                        if summary.done > 0 { Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)) }
                        Text(text).monospacedDigit()
                    }
                    .font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
                    .accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityIdentifier("edge-calendar-summary")
                }
            }
            .layoutPriority(-1)
            Spacer(minLength: 2)
            Button { navigate(-1) } label: { Image(systemName: "chevron.left").frame(width: 24, height: 26) }
                .background(arrowBackground(-1, active: movingBlock && presentation.calendarDay > today))
                .background(GeometryReader { Color.clear.preference(key: EdgeCalendarArrowFrames.self, value: [-1: $0.frame(in: .global)]) })
                .help("Previous day · Left arrow").accessibilityLabel("Previous day").accessibilityIdentifier("edge-calendar-previous")
            Button("Today") {
                cancelSwipe(); presentation.calendarDay = calendar.startOfDay(for: presentation.now)
                let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: presentation.calendarDay)!
                position = CGFloat(morning.timeIntervalSince(presentation.calendarDay) / 3600) * 56
                presentation.calendarPosition = position
                positionReset = UUID(); selectedID = nil; groupIDs = []
            }.font(.system(size: 10)).accessibilityIdentifier("edge-calendar-today")
            Button { navigate(1) } label: { Image(systemName: "chevron.right").frame(width: 24, height: 26) }
                .background(arrowBackground(1, active: movingBlock))
                .background(GeometryReader { Color.clear.preference(key: EdgeCalendarArrowFrames.self, value: [1: $0.frame(in: .global)]) })
                .help("Next day · Right arrow").accessibilityLabel("Next day").accessibilityIdentifier("edge-calendar-next")
        }
        .buttonStyle(.plain).padding(.horizontal, 10).frame(height: 35)
        .disabled(draft != nil || newItem != nil)
        .help("Swipe horizontally with two fingers to change day; scroll vertically to browse time")
    }

    private var summaryText: String? {
        let parts = [summary.done > 0 ? "\(summary.done) done" : nil,
                     summary.focus >= 60 ? "\(EdgeCalendarFormat.duration(summary.focus)) focus" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private func arrowBackground(_ direction: Int, active: Bool) -> some View {
        if active {
            RoundedRectangle(cornerRadius: 6)
                .fill(dragging.arrow == direction ? EdgePlanningStyle.accent(colorScheme) : Color.primary.opacity(0.08))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
        }
    }

    @ViewBuilder private var allDay: some View {
        let entries = current.filter(\.allDay)
        if !entries.isEmpty {
            HStack(alignment: .top, spacing: 0) {
                Text("all-day").font(.system(size: 8)).foregroundColor(.secondary).frame(width: 37).padding(.top, 6)
                VStack(spacing: 3) {
                    ScrollView(.vertical) {
                        VStack(spacing: 3) {
                            ForEach(allDayExpanded ? entries : Array(entries.prefix(2))) { entry in
                                Button { selectedID = entry.id } label: {
                                    HStack(spacing: 4) {
                                        if entry.isDeadline {
                                            Image(systemName: entry.status == .done ? "checkmark" : "diamond")
                                                .font(.system(size: 8, weight: entry.status == .done ? .bold : .regular))
                                        }
                                        Text(entry.title).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .font(.system(size: 10)).padding(.horizontal, 6).frame(height: 23)
                                    .background(Color(hex: entry.colorHex).opacity(0.13))
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("\(entry.kind), all-day, \(entry.title)")
                                    .accessibilityIdentifier("edge-calendar-item-\(entry.id)")
                            }
                        }
                    }.frame(height: min(127, CGFloat(min(allDayExpanded ? entries.count : 2, entries.count)) * 26 - 3))
                    if entries.count > 2 {
                        Button(allDayExpanded ? "Show less" : "+\(entries.count - 2) all-day") { allDayExpanded.toggle() }
                            .font(.system(size: 9)).buttonStyle(.plain).foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("edge-calendar-all-day-more")
                    }
                }.padding(.trailing, 8).padding(.vertical, 5)
            }
            Divider()
        }
    }

    // MARK: Moving and editing

    /// The block being moved, or the time being changed in details.
    private var change: (entry: EdgeCalendarEntry, original: DateInterval, interval: DateInterval)? {
        if let drag = dragging.drag, drag.moved { return (drag.entry, drag.original, drag.current) }
        if let draft { return (draft.entry, DateInterval(start: draft.entry.start, end: draft.entry.end), draft.interval) }
        if let newItem { return (EdgeCalendarDragController.newEntry(newItem), newItem, newItem) }
        return nil
    }
    private var ghostID: String? {
        guard let change, change.original != change.interval else { return nil }
        return change.entry.id
    }

    @ViewBuilder private func preview(width: CGFloat) -> some View {
        if let change, calendar.isDate(change.interval.start, inSameDayAs: presentation.calendarDay) {
            let day = calendar.startOfDay(for: presentation.calendarDay)
            let y = CGFloat(change.interval.start.timeIntervalSince(day) / 3600) * 56
            let height = max(26, CGFloat(change.interval.duration / 3600) * 56 - 2)
            let entry = moved(change.entry, to: change.interval)
            EdgeCalendarBlock(entry: entry, height: height, now: presentation.now, moving: true,
                              note: EdgeCalendarEditRules.conflict(change.interval, in: current, excluding: entry.id))
                .frame(width: max(1, width - 48), height: height, alignment: .topLeading)
                .offset(x: 37, y: y + 5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .zIndex(10)
        }
    }

    private func moved(_ entry: EdgeCalendarEntry, to interval: DateInterval) -> EdgeCalendarEntry {
        var value = entry
        value.start = interval.start; value.end = interval.end
        return value
    }

    private func configureDragging() {
        dragging.calendar = calendar
        dragging.day = { [presentation] in presentation.calendarDay }
        dragging.now = { [presentation] in presentation.now }
        dragging.turn = { [presentation] direction in
            let today = Calendar.autoupdatingCurrent.startOfDay(for: presentation.now)
            guard direction > 0 || presentation.calendarDay > today else { return false }
            presentation.moveCalendarDay(direction)
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: presentation.calendarDay.formatted(date: .complete, time: .omitted), .priority: NSAccessibilityPriorityLevel.high.rawValue])
            return true
        }
        dragging.restore = { day, scroll in
            presentation.calendarDay = day
            position = scroll; presentation.calendarPosition = scroll; positionReset = UUID()
        }
        dragging.commit = { drag in _ = save(drag.entry, from: drag.original, to: drag.current) }
        dragging.noRoom = { planning.report("There's no room left that day, so it wasn't moved.") }
        dragging.create = { interval in
            selectedID = nil; groupIDs = []; planning.clearMessage()
            newItem = interval
        }
        dragging.noRoomToCreate = { planning.report("There's no time left today.") }
    }

    /// Double-click, or the VoiceOver action, opens a 30-minute box. Nil starts at the next quarter hour.
    private func openNew(at start: Date?) {
        guard newItem == nil, draft == nil, dragging.drag == nil else { return }
        let day = calendar.startOfDay(for: presentation.calendarDay)
        let first = start ?? (calendar.isDate(day, inSameDayAs: presentation.now)
            ? EdgeCalendarEditRules.nextQuarter(after: presentation.now) : day.addingTimeInterval(9 * 3600))
        let end = first.addingTimeInterval(30 * 60)
        guard let box = EdgeCalendarEditRules.created(from: first, to: end, on: day, now: presentation.now, calendar: calendar) else {
            return planning.report("There's no time left today.")
        }
        selectedID = nil; groupIDs = []; planning.clearMessage()
        newItem = box
    }

    /// Delete or Backspace removes the selected item, unless a text field is being edited.
    private func watchDeleteKey() {
        guard deleteMonitor == nil else { return }
        deleteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard [51, 117].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                      let window = dragging.scrollView?.window, event.window === window,
                      !Self.isTyping(in: window), newItem == nil, draft == nil, dragging.drag == nil,
                      selectedID != nil else { return false }
                deleteRequests += 1
                return true
            }
            return handled ? nil : event
        }
    }

    /// A field is being edited only while it is still on screen.
    static func isTyping(in window: NSWindow) -> Bool {
        guard let text = window.firstResponder as? NSTextView else { return false }
        guard text.isFieldEditor else { return true }
        return (text.delegate as? NSView)?.window === window
    }

    /// A session leaves the plan and its task stays. Only TaskReminder's own one-time events can be deleted.
    @discardableResult
    private func deleteItem(_ entry: EdgeCalendarEntry) -> Bool {
        if case .planned(_, let blockID) = entry.source, entry.editable, let block = planning.coordinator.session(id: blockID) {
            planning.remove(block)
        } else if let id = entry.eventID {
            planning.deleteEvent(id)
        } else {
            return false
        }
        selectedID = nil
        return true
    }

    /// Saves a drag or a change in details through the panel's shared Undo.
    @discardableResult
    private func save(_ entry: EdgeCalendarEntry, from original: DateInterval, to interval: DateInterval) -> Bool {
        let changed = "This session has changed. Try again."
        switch entry.source {
        case .planned(_, let blockID):
            guard let block = planning.coordinator.session(id: blockID),
                  block.startDate == original.start, block.endDate == original.end else { planning.report(changed); return false }
            return planning.edit(block, to: interval)
        case .anchor(_, let anchorID):
            guard let anchor = planning.coordinator.anchor(id: anchorID),
                  anchor.startDate == original.start, anchor.endDate == original.end else { planning.report(changed); return false }
            return planning.edit(anchor, to: interval)
        case .event:
            guard let id = entry.eventID else { return false }
            return planning.editEvent(id, from: original, to: interval)
        default:
            return false
        }
    }

    private func select(_ entry: EdgeCalendarEntry) { selectedID = entry.id }

    private func updateDraft(_ entry: EdgeCalendarEntry, _ interval: DateInterval) {
        let original = DateInterval(start: entry.start, end: entry.end)
        draft = interval == original ? nil : EdgeCalendarDraft(entry: entry, interval: interval)
        // The preview follows the date.
        let day = calendar.startOfDay(for: interval.start)
        if !calendar.isDate(day, inSameDayAs: presentation.calendarDay) { presentation.calendarDay = day }
    }

    private func discardDraft() {
        guard let draft else { return }
        self.draft = nil
        presentation.calendarDay = calendar.startOfDay(for: draft.entry.start)
    }

    // MARK: Details

    @ViewBuilder private func detail(_ entry: EdgeCalendarEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(entry.kind).font(.system(size: 10, weight: entry.status == .missed ? .semibold : .regular))
                    .foregroundColor(entry.status == .missed ? EdgeCalendarFormat.replan(colorScheme) : Color(hex: entry.colorHex))
                if entry.isDone { EdgeCalendarCheck(colorHex: entry.colorHex) }
                Spacer()
                Button { closeDetails() } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).accessibilityLabel("Close details").accessibilityIdentifier("edge-calendar-detail-close")
            }
            Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(3)
            if entry.editable { editor(entry) } else { information(entry) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .environment(\.hoverWheelFont, .system(size: 11, weight: .medium))
    }

    private func closeDetails() {
        discardDraft()
        selectedID = nil
    }

    @ViewBuilder private func information(_ entry: EdgeCalendarEntry) -> some View {
        if entry.isWork {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(entry.runs.enumerated()), id: \.offset) { index, run in
                    let open = index == entry.runs.count - 1 && entry.status == .live(running: true)
                    row(index == 0 ? "Worked" : "", open ? "\(LaterText.time(run.start)) – now" : LaterText.range(run))
                }
                if let finished = entry.completedAt { row("Finished", LaterText.time(finished)) }
                if let focus = entry.focus, focus >= 1 { row("Focus", EdgeCalendarFormat.duration(focus)) }
                else if entry.id.hasSuffix(":added") { row("Start time", "Added by you") }
                else if entry.status == .finished { row("Start time", "Not recorded") }
            }
            .font(.system(size: 10)).accessibilityElement(children: .contain)
            if entry.status == .finished, let finished = entry.completedAt, let taskID = entry.taskID { addStart(taskID, finished: finished) }
        } else {
            Text(entry.allDay ? "All day" : entry.isDeadline
                 ? entry.start.formatted(date: .abbreviated, time: .shortened)
                 : "\(entry.start.formatted(date: .abbreviated, time: .shortened)) – \(entry.end.formatted(date: calendar.isDate(entry.start, inSameDayAs: entry.end) ? .omitted : .abbreviated, time: .shortened))")
                .font(.system(size: 10)).foregroundColor(.secondary)
            if !entry.detail.isEmpty {
                ScrollView { Text(entry.detail).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 80)
            }
            if entry.canStart { startButton(entry) }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundColor(.secondary)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
        }
    }

    /// Only a missing start can be added. It shows the time but never counts as focus.
    @ViewBuilder private func addStart(_ taskID: String, finished: Date) -> some View {
        if let start = addedStart {
            let binding = Binding(get: { start }, set: { addedStart = min($0, finished.addingTimeInterval(-60)) })
            HStack(spacing: 6) {
                Text("Started").font(.system(size: 10)).foregroundColor(.secondary)
                Spacer()
                CompactHoverTimeWheel(date: binding, compactWidth: 66, minuteStep: 5, panelAlignment: .bottom,
                                      accessibilityLabel: "Start time")
            }
            HStack {
                Button("Cancel") { addedStart = nil }
                Spacer()
                Button("Save") {
                    WorkHistoryStore.shared.addStart(start, for: taskID)
                    addedStart = nil
                    selectedID = "work:\(taskID):added"
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("edge-calendar-save-start")
            }.controlSize(.small)
        } else {
            Button("Add start time") {
                let minutes = (finished.addingTimeInterval(-30 * 60).timeIntervalSinceReferenceDate / 300).rounded(.down) * 300
                addedStart = max(calendar.startOfDay(for: finished), Date(timeIntervalSinceReferenceDate: minutes))
            }
            .controlSize(.small).help("Shows when you started. It doesn't add focus time.")
            .accessibilityIdentifier("edge-calendar-add-start")
        }
    }

    private func startButton(_ entry: EdgeCalendarEntry) -> some View {
        Button { onStart(entry) } label: { Label("Start", systemImage: "play.fill").frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.small)
            .accessibilityIdentifier("edge-calendar-start")
    }

    /// Date, start and length. A change previews on the timeline and waits for Save.
    @ViewBuilder private func editor(_ entry: EdgeCalendarEntry) -> some View {
        let original = DateInterval(start: entry.start, end: entry.end)
        let value = draft?.interval ?? original
        let problem = draft.flatMap { EdgeCalendarEditRules.problem($0.interval, original: original, minimum: entry.minimumMinutes,
                                                                     maximum: entry.maximumMinutes, now: presentation.now) }
        let isCurrent = original.start <= presentation.now && original.end > presentation.now
        if entry.status == .missed, draft == nil, case .planned(_, let blockID) = entry.source { quickMove(blockID) }
        VStack(spacing: 2) {
            field("Date") {
                CompactHoverDateWheel(date: Binding(get: { value.start }, set: { day in
                    let offset = value.start.timeIntervalSince(calendar.startOfDay(for: value.start))
                    updateDraft(entry, DateInterval(start: calendar.startOfDay(for: day).addingTimeInterval(offset), duration: value.duration))
                }), minimumDate: presentation.now, compactWidth: 92, accessibilityLabel: "Date",
                    compactTitle: value.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()), panelAlignment: .bottom)
            }
            field("Start") {
                CompactHoverTimeWheel(date: Binding(get: { value.start }, set: {
                    updateDraft(entry, DateInterval(start: $0, duration: value.duration))
                }), compactWidth: 92, minuteStep: 15, panelAlignment: .bottom, accessibilityLabel: "Start")
            }
            field("Length") {
                let minutes = Int((value.duration / 60).rounded())
                let options = Set(EdgeCalendarEditRules.lengthOptions(minimum: entry.minimumMinutes, maximum: entry.maximumMinutes) + [minutes]).sorted()
                CompactHoverWheelPicker(selection: Binding(get: { minutes }, set: { length in
                    // A session that has started keeps its start.
                    updateDraft(entry, DateInterval(start: value.start, duration: TimeInterval(length * 60)))
                }), options: options.map { HoverWheelOption(value: $0, title: HoverWheelRules.durationTitle(minutes: $0)) },
                    compactWidth: 92, accessibilityLabel: "Length", panelAlignment: .bottom)
            }
        }
        .font(.system(size: 10.5))
        if let problem {
            Text(problem).font(.system(size: 10)).foregroundColor(EdgeCalendarFormat.replan(colorScheme))
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("edge-calendar-edit-problem")
        } else if draft != nil, let deadline = entry.deadline, deadline > presentation.now, value.end > deadline {
            Text("After its deadline, \(EdgeDeadlineRules.deadlineLabel(deadline))").font(.system(size: 10))
                .foregroundColor(EdgeCalendarFormat.replan(colorScheme)).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 6) {
            if let draft {
                Button("Cancel") { discardDraft() }.accessibilityIdentifier("edge-calendar-cancel-edit")
                Spacer()
                Button("Save") {
                    if save(entry, from: original, to: draft.interval) { self.draft = nil; selectedID = nil }
                }
                .buttonStyle(.borderedProminent).disabled(problem != nil || planning.checkingTaskID != nil)
                .accessibilityIdentifier("edge-calendar-save-edit")
            } else {
                if case .planned = entry.source {
                    Button("Remove from plan") { deleteItem(entry) }
                    .foregroundColor(.primaryRed).help("Keeps the task and its deadline · Delete")
                    .accessibilityIdentifier("edge-calendar-remove")
                } else if entry.eventID != nil {
                    Button("Delete event") { deleteItem(entry) }
                    .foregroundColor(.primaryRed).help("Delete")
                    .accessibilityIdentifier("edge-calendar-delete-event")
                }
                Spacer()
                if entry.canStart, entry.status != .missed, calendar.isDate(entry.start, inSameDayAs: presentation.now) {
                    Button { onStart(entry) } label: { Label("Start", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("edge-calendar-start")
                }
            }
        }
        .controlSize(.small)
        .help(isCurrent ? "This session has started, so its start can't move earlier." : "")
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label).foregroundColor(.secondary)
            Spacer(minLength: 6)
            content()
        }.frame(minHeight: 26)
    }

    /// For a missed session: its next free time, using Later's rules. It moves this session, not a copy.
    @ViewBuilder private func quickMove(_ blockID: String) -> some View {
        if let block = planning.coordinator.session(id: blockID) {
            let found = planning.freeTime(moving: block)
            switch found.suggestion {
            case .time(let slot, let isPartial, let detail):
                Button {
                    guard let request = found.request else { return }
                    Task {
                        if await planning.schedule(slot, for: request, isSuggested: true) {
                            selectedID = nil
                            presentation.calendarDay = calendar.startOfDay(for: slot.start)
                        }
                    }
                } label: {
                    Text("Move to \(EdgeDeadlineRules.sessionTime(slot.start, now: presentation.now))" +
                         (isPartial ? " · \(Int(slot.duration / 60)) min" : ""))
                        .monospacedDigit().lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(planning.checkingTaskID != nil)
                .help("Moves this session to \(LaterText.day(slot.start, now: presentation.now)), \(LaterText.range(slot))" + (detail.map { ". \($0)" } ?? ""))
                .accessibilityIdentifier("edge-calendar-move-free")
            case .checking:
                Text("Checking your calendar…").font(.system(size: 10)).foregroundColor(.secondary)
            case .unavailable(let reason):
                Text("\(reason) You can still choose a time.").font(.system(size: 10)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("edge-calendar-no-free-time")
            }
        }
    }

    private func groupTitle(_ group: [EdgeCalendarEntry]) -> String {
        group.allSatisfy(\.isDone) ? "\(group.count) tasks done" : "\(group.count) overlapping items"
    }

    // MARK: Keys and swipes

    private func cancelSwipe() { generation = UUID(); sliding = false; offset = 0 }
    private func handleMove(_ direction: MoveCommandDirection) {
        guard selected == nil, selectedGroup.isEmpty, dragging.drag == nil else { return }
        switch direction {
        case .left: navigate(-1)
        case .right: navigate(1)
        case .up, .down:
            position = max(0, presentation.calendarPosition + (direction == .up ? -56 : 56))
            presentation.calendarPosition = position; positionReset = UUID()
        @unknown default: break
        }
    }
    private func handleEscape() {
        if dragging.drag != nil { dragging.cancel() }
        else if newItem != nil { newItem = nil }
        else if selectedID != nil { closeDetails() }
        else if !groupIDs.isEmpty { groupIDs = [] }
        else { onClose() }
    }
    private func navigate(_ direction: Int) { cancelSwipe(); presentation.moveCalendarDay(direction) }
    private func move(_ direction: Int, width: CGFloat) {
        guard !sliding, selected == nil, selectedGroup.isEmpty, dragging.drag == nil else { return }
        guard !reduceMotion else { navigate(direction); return }
        sliding = true
        let request = UUID(); generation = request
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.22)) { offset = -CGFloat(direction) * width }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            guard generation == request, presentation.isPresented else { return }
            var transaction = Transaction(); transaction.disablesAnimations = true
            withTransaction(transaction) { presentation.moveCalendarDay(direction); offset = 0; sliding = false }
        }
    }
}

enum EdgeCalendarFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
    static func range(_ entry: EdgeCalendarEntry) -> String {
        LaterText.range(DateInterval(start: entry.start, end: max(entry.start, entry.end)))
    }
    static func replan(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#F2BD69" : "#835000") }
}

/// A check in the task's color, dark enough to read against its fill.
struct EdgeCalendarCheck: View {
    let colorHex: String
    var size: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        ZStack {
            Circle().fill(Color(hex: colorHex))
            Circle().fill(colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.18))
            Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .bold))
                .foregroundColor(colorScheme == .dark ? .black : .white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// How one item looks on the timeline. Work is filled; plans are lighter; a finish without the timer is an outline.
struct EdgeCalendarBlock: View {
    let entry: EdgeCalendarEntry
    let height: CGFloat
    let now: Date
    var wide = true
    var moving = false
    var note: String?
    @Environment(\.colorScheme) private var colorScheme

    private var color: Color { Color(hex: entry.colorHex) }
    private var workOpacity: Double { colorScheme == .dark ? 0.38 : 0.27 }
    private var isWorkFill: Bool {
        switch entry.status { case .worked, .done: return entry.isWork; default: return false }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if case .live = entry.status {
                // Work so far is filled to now. The rest of the planned time is only outlined.
                Rectangle().fill(color.opacity(workOpacity))
                    .frame(height: max(0, min(height, CGFloat(min(now, entry.end).timeIntervalSince(entry.start) / 3600) * 56)))
                    .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    if entry.isDeadline {
                        Image(systemName: entry.status == .done ? "checkmark" : "diamond")
                            .font(.system(size: 7, weight: entry.status == .done ? .bold : .regular))
                    }
                    Text(entry.title).font(.system(size: 11)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let short { Text(short).font(.system(size: 8)).monospacedDigit().foregroundColor(.secondary).lineLimit(1).layoutPriority(-1) }
                    if entry.isDone && !entry.isDeadline { EdgeCalendarCheck(colorHex: entry.colorHex) }
                }
                if showsSubtitle { subtitle.font(.system(size: 8)).monospacedDigit().lineLimit(wide ? 1 : 2) }
                if let note, height >= 54 { Text(note).font(.system(size: 8)).foregroundColor(.primary).lineLimit(1) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, entry.status == .finished ? 4 : 5)
        }
        .frame(height: height, alignment: .topLeading)
        .background(fill)
        .overlay(alignment: .leading) { bar }
        .overlay(border)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .shadow(color: moving ? .black.opacity(0.2) : .clear, radius: 8, y: 4)
    }

    private var showsSubtitle: Bool { !entry.isDeadline && entry.status != .finished && height >= 42 }

    /// Short blocks put their time beside the title.
    private var short: String? {
        guard !showsSubtitle, wide || moving else { return nil }
        switch entry.status {
        case .finished: return entry.completedAt.map { "Done \(LaterText.time($0))" }
        case .missed: return "Needs replan"
        default: return entry.isDeadline ? nil : EdgeCalendarFormat.range(entry)
        }
    }

    @ViewBuilder private var subtitle: some View {
        let time = EdgeCalendarFormat.range(entry)
        switch entry.status {
        case .missed:
            (Text("Needs replan").fontWeight(.semibold).foregroundColor(EdgeCalendarFormat.replan(colorScheme))
             + Text(" · \(time)").foregroundColor(.secondary))
        case .done:
            (Text("Done").fontWeight(.semibold) + Text(" · \(time)")).foregroundColor(.primary.opacity(0.82))
        case .worked:
            Text("Worked · \(time)").foregroundColor(.primary.opacity(0.82))
        case .live(let running):
            Text(running ? "In progress since \(LaterText.time(entry.start))" : "Paused · \(LaterText.range(entry.runs.last ?? DateInterval(start: entry.start, end: entry.end)))")
                .foregroundColor(.primary.opacity(0.82))
        default:
            Text(time).foregroundColor(moving ? .primary : .secondary)
        }
    }

    @ViewBuilder private var fill: some View {
        switch entry.status {
        case .finished: Color.clear
        case .live: color.opacity(0.05)
        default:
            if moving { color.opacity(0.24) }
            else { color.opacity(isWorkFill ? workOpacity : entry.isDeadline ? 0.05 : 0.14) }
        }
    }

    @ViewBuilder private var bar: some View {
        if !entry.isDeadline, entry.status != .finished {
            Rectangle().fill(isWorkFill || moving ? color : color.opacity(0.7)).frame(width: isWorkFill ? 3 : 2)
        }
    }

    @ViewBuilder private var border: some View {
        if moving {
            RoundedRectangle(cornerRadius: 3).stroke(EdgePlanningStyle.accent(colorScheme), lineWidth: 1)
        } else if entry.status == .finished {
            RoundedRectangle(cornerRadius: 3).stroke(color.opacity(0.7), lineWidth: 0.75)
        } else {
            RoundedRectangle(cornerRadius: 3).stroke(color.opacity(isWorkFill ? 0.55 : 0.4),
                style: StrokeStyle(lineWidth: 0.5, dash: entry.isDeadline ? [3, 2] : []))
        }
    }
}

@MainActor
private struct EdgeCalendarTimeline: View {
    let page: EdgeCalendarPage
    let now: Date
    /// The block being moved. Its old place is outlined, so nothing else moves.
    var ghostID: String?
    var selectedID: String?
    let onSelect: (EdgeCalendarEntry) -> Void
    let onGroup: ([EdgeCalendarEntry]) -> Void
    var onArm: (EdgeCalendarEntry, EdgeCalendarDragController.Mode) -> Void = { _, _ in }
    var consumesClick: () -> Bool = { false }
    /// Double-click on empty time.
    var onNew: (Date) -> Void = { _ in }
    private let hourHeight: CGFloat = 56
    private var calendar: Calendar { .autoupdatingCurrent }

    var body: some View {
        let day = calendar.startOfDay(for: page.day)
        let hours = EdgeCalendarRules.hours(on: day)
        let columns = EdgeCalendarRules.layout(page.entries, on: day)
        GeometryReader { geometry in
            let dense = EdgeCalendarRules.clusters(page.entries).filter { group in
                CGFloat(group.compactMap { columns[$0.id]?.1 }.max() ?? 1) * 68 > geometry.size.width - 45
            }
            let groupedIDs = Set(dense.flatMap { $0.map(\.id) })
            ZStack(alignment: .topLeading) {
                // Empty time: press and drag to draw a new box, or double-click.
                Color.clear.contentShape(Rectangle())
                    .frame(width: geometry.size.width, height: CGFloat(hours) * hourHeight + 20)
                    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
                        onArm(EdgeCalendarDragController.newEntry(DateInterval(start: day, duration: 600)), .create)
                    })
                    .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                        onNew(CalendarGridRules.date(on: day, minute: Double((value.location.y - 5) / hourHeight * 60), calendar: calendar))
                    })
                    .accessibilityHidden(true)
                ForEach(0...hours, id: \.self) { hour in
                    HStack(spacing: 4) {
                        Text(day.addingTimeInterval(Double(hour) * 3600).formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated))))
                            .font(.system(size: 8)).monospacedDigit().foregroundColor(.secondary).frame(width: 30, alignment: .trailing)
                        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5)
                    }.offset(y: CGFloat(hour) * hourHeight).accessibilityHidden(true)
                    // Labels only. Otherwise a press near each hour misses the empty time beneath.
                    .allowsHitTesting(false)
                }
                ForEach(page.entries.filter { !$0.allDay && !groupedIDs.contains($0.id) }) { entry in
                    let column = columns[entry.id] ?? (0, 1)
                    let available = max(1, geometry.size.width - 45)
                    let width = available / CGFloat(column.1)
                    let y = max(0, CGFloat(entry.start.timeIntervalSince(day) / 3600) * hourHeight)
                    let end = min(CGFloat(hours) * hourHeight, CGFloat(max(entry.end, entry.plannedEnd ?? entry.end).timeIntervalSince(day) / 3600) * hourHeight)
                    let height = entry.isDeadline || entry.status == .finished ? 26 : max(26, end - y - 2)
                    item(entry, width: max(1, width - 3), height: height, wide: column.1 == 1)
                        .offset(x: 37 + CGFloat(column.0) * width, y: min(CGFloat(hours) * hourHeight - 26, y) + 5)
                        .zIndex(entry.status == .live(running: true) || entry.status == .live(running: false) ? 4 : 1)
                }
                ForEach(dense, id: \.first!.id) { group in
                    let first = group[0]
                    let y = max(0, CGFloat(first.start.timeIntervalSince(day) / 3600) * hourHeight)
                    let done = group.filter(\.isDone).count
                    Button { onGroup(group) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                if done == group.count { EdgeCalendarCheck(colorHex: first.colorHex) }
                                Text(done == group.count ? "\(done) tasks done"
                                     : "\(group.count) overlapping items" + (done > 0 ? " · \(done) done" : "")).font(.system(size: 11))
                            }
                            Text(group.map(\.title).joined(separator: " · ")).font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
                        }
                        .padding(6).frame(width: max(1, geometry.size.width - 45), alignment: .leading)
                        .background(Color.primary.opacity(0.055)).clipShape(RoundedRectangle(cornerRadius: 3))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Show every item in this overlapping group")
                        .accessibilityIdentifier("edge-calendar-cluster-\(first.id)")
                        .offset(x: 37, y: min(CGFloat(hours) * hourHeight - 42, y) + 5)
                }
                if calendar.isDate(now, inSameDayAs: day) {
                    HStack(spacing: 0) {
                        Circle().fill(Color.red.opacity(0.85)).frame(width: 4, height: 4)
                        Rectangle().fill(Color.red.opacity(0.65)).frame(height: 0.5)
                    }.padding(.leading, 33).offset(y: CGFloat(now.timeIntervalSince(day) / 3600) * hourHeight + 5)
                        .allowsHitTesting(false).accessibilityHidden(true).zIndex(3)
                }
            }
        }
        .frame(height: CGFloat(hours) * hourHeight + 20)
    }

    @ViewBuilder private func item(_ entry: EdgeCalendarEntry, width: CGFloat, height: CGFloat, wide: Bool) -> some View {
        if entry.id == ghostID {
            RoundedRectangle(cornerRadius: 3)
                .stroke(Color(hex: entry.colorHex).opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                .opacity(0.6)
                .frame(width: width, height: height)
                .accessibilityHidden(true)
        } else {
            Button { if !consumesClick() { onSelect(entry) } } label: {
                EdgeCalendarBlock(entry: entry, height: height, now: now, wide: wide)
                    .frame(width: width, height: height, alignment: .topLeading)
                    .overlay {
                        if entry.id == selectedID {
                            RoundedRectangle(cornerRadius: 3).stroke(Color.primaryBlue, lineWidth: 1.5).allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help(entry))
            .accessibilityLabel(accessibilityLabel(entry))
            .accessibilityHint(entry.editable ? "Opens the time to change it. You can also drag it." : "")
            .accessibilityAction(named: "Edit time") { if entry.editable { onSelect(entry) } }
            .accessibilityIdentifier("edge-calendar-item-\(entry.id)")
            .accessibilityValue(entry.id == selectedID ? "Selected" : "")
            .modifier(EdgeCalendarDragHandles(entry: entry, now: now, onArm: onArm))
        }
    }

    private func help(_ entry: EdgeCalendarEntry) -> String {
        let label = "\(entry.kind): \(entry.title)"
        guard entry.editable else {
            switch entry.source {
            case .event: return label + "\nFrom another calendar or repeating, so it can't be changed here"
            case .anchor: return label + "\nLong-term session · Change it in Calendar"
            default: return label
            }
        }
        return label + (entry.status == .missed ? "\nDrag to move · Click for its next free time"
            : "\nDrag to move · Drag an edge to change its length · Click to edit · Delete to remove")
    }

    private func accessibilityLabel(_ entry: EdgeCalendarEntry) -> String {
        let time: String
        switch entry.status {
        case .finished: time = entry.completedAt.map(LaterText.time) ?? ""
        case .live(true): time = "since \(LaterText.time(entry.start))"
        default: time = entry.isDeadline ? LaterText.time(entry.start) : EdgeCalendarFormat.range(entry)
        }
        return "\(entry.kind), \(entry.title), \(time)"
    }
}

/// Pressing a planned block starts a possible move. Its top and bottom edges change its length.
private struct EdgeCalendarDragHandles: ViewModifier {
    let entry: EdgeCalendarEntry
    let now: Date
    let onArm: (EdgeCalendarEntry, EdgeCalendarDragController.Mode) -> Void
    @State private var hovering = false

    func body(content: Content) -> some View {
        if entry.editable {
            content
                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in onArm(entry, .move) })
                .overlay(alignment: .top) {
                    // A start that has passed can't change, and a missed session keeps its length.
                    if entry.status != .missed, entry.start > now { edge(.top) }
                }
                .overlay(alignment: .bottom) { if entry.status != .missed { edge(.bottom) } }
                .onHover { hovering = $0 }
        } else {
            content
        }
    }

    private func edge(_ mode: EdgeCalendarDragController.Mode) -> some View {
        Capsule().fill(Color.primary.opacity(hovering ? 0.5 : 0)).frame(width: 22, height: 2)
            .frame(maxWidth: .infinity).frame(height: 7).contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() } }
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in onArm(entry, mode) })
            .accessibilityHidden(true)
    }
}
