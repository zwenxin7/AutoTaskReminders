import SwiftUI
import AppKit
import EventKit

struct EdgeCalendarPage {
    var day: Date
    var entries: [EdgeCalendarEntry]
}

@MainActor
struct EdgeCalendarWorkspace: View {
    @ObservedObject var presentation: EdgeDeadlinePresentation
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var store = LongTermStore.shared
    @ObservedObject private var plans = DailyPlanManager.shared
    @ObservedObject private var health = AppHealthState.shared
    @ObservedObject private var themes = ListThemeStore.shared
    @StateObject private var feed = EdgeCalendarFeed()
    @State private var selectedIDs = LongTermStore.shared.selectedCalendarIDs
    @State private var revision = 0
    let onStart: (EdgeCalendarEntry) -> Void
    let onClose: () -> Void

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
    private var pages: [EdgeCalendarPage] {
        (-1...1).map { offset in
            let day = Calendar.autoupdatingCurrent.date(byAdding: .day, value: offset, to: presentation.calendarDay)!
            return .init(day: day, entries: health.canUseLocalData ? EdgeCalendarRules.entries(on: day, tasks: health.hasReminderSnapshot ? sync.planningTasks : [],
                blocks: plans.plannedCalendarBlocks, events: store.scheduleEvents, exceptions: store.scheduleExceptions,
                external: health.calendar.isUsable ? feed.events.filter { selectedIDs.contains($0.calendarID) } : [],
                anchors: store.anchors, colors: themes.colors) : [])
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            EdgeCalendarDayView(presentation: presentation, pages: pages,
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

@MainActor
struct EdgeCalendarDayView: View {
    @ObservedObject var presentation: EdgeDeadlinePresentation
    let pages: [EdgeCalendarPage]
    let showsEmptyState: Bool
    let onStart: (EdgeCalendarEntry) -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var sliding = false
    @State private var generation = UUID()
    @State private var position: CGFloat = 8 * 56
    @State private var positionReset = UUID()
    @State private var selectedID: String?
    @State private var groupIDs: Set<String> = []
    @State private var allDayExpanded = false
    private var calendar: Calendar { .autoupdatingCurrent }
    private var current: [EdgeCalendarEntry] { pages.first { calendar.isDate($0.day, inSameDayAs: presentation.calendarDay) }?.entries ?? [] }
    private var selected: EdgeCalendarEntry? { current.first { $0.id == selectedID } }
    private var selectedGroup: [EdgeCalendarEntry] { current.filter { groupIDs.contains($0.id) } }

    init(presentation: EdgeDeadlinePresentation, pages: [EdgeCalendarPage], showsEmptyState: Bool = true,
         onStart: @escaping (EdgeCalendarEntry) -> Void, onClose: @escaping () -> Void) {
        self.presentation = presentation
        self.pages = pages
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
                    position: position, positionReset: positionReset, enabled: presentation.isPresented && selected == nil && selectedGroup.isEmpty,
                    onPosition: { presentation.calendarPosition = $0 }, onPreview: { value in
                        guard !sliding else { return }
                        if value == 0 { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { offset = 0 } }
                        else { offset = value }
                    }, onDay: { move($0, width: geometry.size.width) }) {
                        ZStack(alignment: .topLeading) {
                            ForEach(Array(pages.enumerated()), id: \.element.day) { index, page in
                                EdgeCalendarTimeline(page: page, now: presentation.now,
                                    onSelect: { selectedID = $0.id }, onGroup: { groupIDs = Set($0.map(\.id)) })
                                    .frame(width: geometry.size.width)
                                    .offset(x: CGFloat(index - 1) * geometry.size.width + offset)
                                    .accessibilityHidden(index != 1)
                            }
                        }
                        .frame(width: geometry.size.width, height: CGFloat(EdgeCalendarRules.hours(on: presentation.calendarDay)) * 56 + 20, alignment: .topLeading)
                        .clipped()
                        .focusable()
                        .onMoveCommand(perform: handleMove)
                        .onExitCommand(perform: handleEscape)
                    }
                    .overlay(alignment: .topLeading) {
                        if current.isEmpty && showsEmptyState {
                            Text("No events or tasks").font(.system(size: 11)).foregroundColor(.secondary)
                                .padding(.leading, 42).padding(.top, 20).allowsHitTesting(false)
                                .accessibilityIdentifier("edge-calendar-empty")
                        }
                    }
            }
        }
        .overlay(alignment: .bottom) {
            if let selected {
                detail(selected)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !selectedGroup.isEmpty {
                VStack(spacing: 6) {
                    HStack {
                        Text("\(selectedGroup.count) overlapping items").font(.system(size: 11, weight: .medium))
                        Spacer()
                        Button { groupIDs = [] } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                            .buttonStyle(.plain).accessibilityLabel("Close overlapping items")
                    }
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(selectedGroup) { entry in
                                Button { groupIDs = []; selectedID = entry.id } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.title).font(.system(size: 11)).lineLimit(2)
                                        Text("\(entry.kind) · \(entry.start.formatted(date: .omitted, time: .shortened))")
                                            .font(.system(size: 9)).foregroundColor(.secondary)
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
        .onChange(of: presentation.calendarDay) { _ in selectedID = nil; groupIDs = []; allDayExpanded = false }
        .onChange(of: selectedID) { _ in cancelSwipe() }
        .onChange(of: groupIDs) { _ in cancelSwipe() }
        .onChange(of: presentation.isPresented) { shown in
            if !shown { cancelSwipe(); selectedID = nil; groupIDs = [] }
        }
        .onDisappear { cancelSwipe() }
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            Text(presentation.calendarDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.system(size: 11, weight: .medium)).lineLimit(1)
                .accessibilityIdentifier("edge-calendar-date")
                .accessibilityLabel(presentation.calendarDay.formatted(date: .complete, time: .omitted))
            Spacer(minLength: 2)
            Button { navigate(-1) } label: { Image(systemName: "chevron.left").frame(width: 24, height: 26) }
                .help("Previous day · Left arrow").accessibilityLabel("Previous day").accessibilityIdentifier("edge-calendar-previous")
            Button("Today") {
                cancelSwipe(); presentation.calendarDay = calendar.startOfDay(for: presentation.now)
                let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: presentation.calendarDay)!
                position = CGFloat(morning.timeIntervalSince(presentation.calendarDay) / 3600) * 56
                presentation.calendarPosition = position
                positionReset = UUID(); selectedID = nil; groupIDs = []
            }.font(.system(size: 10)).accessibilityIdentifier("edge-calendar-today")
            Button { navigate(1) } label: { Image(systemName: "chevron.right").frame(width: 24, height: 26) }
                .help("Next day · Right arrow").accessibilityLabel("Next day").accessibilityIdentifier("edge-calendar-next")
        }
        .buttonStyle(.plain).padding(.horizontal, 10).frame(height: 35)
        .help("Swipe horizontally with two fingers to change day; scroll vertically to browse time")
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
                                        if entry.isDeadline { Image(systemName: "diamond").font(.system(size: 8)) }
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

    private func detail(_ entry: EdgeCalendarEntry) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(entry.kind).font(.system(size: 10)).foregroundColor(Color(hex: entry.colorHex))
                Spacer()
                Button { selectedID = nil } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                    .buttonStyle(.plain).accessibilityLabel("Close event details").accessibilityIdentifier("edge-calendar-detail-close")
            }
            Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(3)
            Text(entry.allDay ? "All day" : entry.isDeadline
                 ? entry.start.formatted(date: .abbreviated, time: .shortened)
                 : "\(entry.start.formatted(date: .abbreviated, time: .shortened)) – \(entry.end.formatted(date: calendar.isDate(entry.start, inSameDayAs: entry.end) ? .omitted : .abbreviated, time: .shortened))")
                .font(.system(size: 10)).foregroundColor(.secondary)
            if !entry.detail.isEmpty {
                ScrollView { Text(entry.detail).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 80)
            }
            if entry.canStart {
                Button { onStart(entry) } label: { Label("Start", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityIdentifier("edge-calendar-start")
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func cancelSwipe() { generation = UUID(); sliding = false; offset = 0 }
    private func handleMove(_ direction: MoveCommandDirection) {
        guard selected == nil, selectedGroup.isEmpty else { return }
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
        if selectedID != nil { selectedID = nil }
        else if !groupIDs.isEmpty { groupIDs = [] }
        else { onClose() }
    }
    private func navigate(_ direction: Int) { cancelSwipe(); presentation.moveCalendarDay(direction) }
    private func move(_ direction: Int, width: CGFloat) {
        guard !sliding, selected == nil, selectedGroup.isEmpty else { return }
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

@MainActor
private struct EdgeCalendarTimeline: View {
    let page: EdgeCalendarPage
    let now: Date
    let onSelect: (EdgeCalendarEntry) -> Void
    let onGroup: ([EdgeCalendarEntry]) -> Void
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
                ForEach(0...hours, id: \.self) { hour in
                    HStack(spacing: 4) {
                        Text(day.addingTimeInterval(Double(hour) * 3600).formatted(.dateTime.hour(.defaultDigits(amPM: .abbreviated))))
                            .font(.system(size: 8)).monospacedDigit().foregroundColor(.secondary).frame(width: 30, alignment: .trailing)
                        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5)
                    }.offset(y: CGFloat(hour) * hourHeight).accessibilityHidden(true)
                }
                ForEach(page.entries.filter { !$0.allDay && !groupedIDs.contains($0.id) }) { entry in
                    let column = columns[entry.id] ?? (0, 1)
                    let available = max(1, geometry.size.width - 45)
                    let width = available / CGFloat(column.1)
                    let y = max(0, CGFloat(entry.start.timeIntervalSince(day) / 3600) * hourHeight)
                    let end = min(CGFloat(hours) * hourHeight, CGFloat(entry.end.timeIntervalSince(day) / 3600) * hourHeight)
                    Button { onSelect(entry) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 3) {
                                if entry.isDeadline { Image(systemName: "diamond").font(.system(size: 7)) }
                                Text(entry.title).font(.system(size: 11)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            if !entry.isDeadline && end - y >= 42 {
                                Text("\(entry.start.formatted(date: .omitted, time: .shortened)) – \(entry.end.formatted(date: .omitted, time: .shortened))")
                                    .font(.system(size: 8)).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .frame(width: max(1, width - 3), height: entry.isDeadline ? 26 : max(26, end - y - 2), alignment: .topLeading)
                        .background(Color(hex: entry.colorHex).opacity(entry.isDeadline ? 0.05 : 0.14))
                        .overlay(alignment: .leading) {
                            if !entry.isDeadline { Rectangle().fill(Color(hex: entry.colorHex).opacity(0.7)).frame(width: 2) }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(hex: entry.colorHex).opacity(0.4), style: StrokeStyle(lineWidth: 0.5, dash: entry.isDeadline ? [3, 2] : [])))
                        .clipShape(RoundedRectangle(cornerRadius: 3)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("\(entry.kind): \(entry.title)")
                    .accessibilityLabel("\(entry.kind), \(entry.title), \(entry.start.formatted(date: .omitted, time: .shortened))")
                    .accessibilityIdentifier("edge-calendar-item-\(entry.id)")
                    .offset(x: 37 + CGFloat(column.0) * width, y: min(CGFloat(hours) * hourHeight - 26, y) + 5)
                }
                ForEach(dense, id: \.first!.id) { group in
                    let first = group[0]
                    let y = max(0, CGFloat(first.start.timeIntervalSince(day) / 3600) * hourHeight)
                    Button { onGroup(group) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(group.count) overlapping items").font(.system(size: 11))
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
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .frame(height: CGFloat(hours) * hourHeight + 20)
    }
}
