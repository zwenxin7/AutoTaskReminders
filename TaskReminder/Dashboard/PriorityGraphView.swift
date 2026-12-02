import AppKit
import SwiftUI

/// Every unfinished task on the same axes used to review a new task.
struct PriorityGraphSection: View {
    let now: Date
    var isAwaitingReview: (String) -> Bool = { TaskScheduler.shared.isAwaitingReview($0) }
    /// Scrolls Dashboard to an opened task's details.
    let reveal: (String) -> Void
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openIDs: [String] = []
    /// Positions that haven't been saved. Each open task's details own the matching draft.
    @State private var drafts: [String: PriorityAssessment] = [:]
    @State private var unfinishedEditIDs: Set<String> = []
    @State private var showsList = false

    static func detailsID(_ taskID: String) -> String { "priority-graph-details-\(taskID)" }

    var body: some View {
        // Unlike the lists below, the map ignores the reminder filters, so no task is missing.
        let tasks = TaskRanker.shared.ranked(sync.topLevelTasks.filter { !$0.isCompleted }, at: now)
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                header(tasks)
                if showsList {
                    PriorityGraphTaskPicker(groups: listGroups(tasks), now: now, color: color, openIDs: openIDs,
                                            scrollsAfter: 10, height: 330, onOpen: open)
                } else {
                    PriorityGraphPlot(tasks: tasks, drafts: drafts, openIDs: openIDs, now: now, color: color,
                                      isAwaitingReview: isAwaitingReview, onOpen: open, onMove: move)
                }
                ForEach(openIDs.compactMap { id in tasks.first { $0.id == id } }) { task in
                    DashboardTaskRow(task: task, initiallyExpanded: true, onCollapse: { close(task.id) },
                                     mapLink: link(to: task.id))
                        .listTheme(task.reminderListIdentifier)
                        .id(Self.detailsID(task.id))
                }
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(WorkspaceSurface().clipShape(RoundedRectangle(cornerRadius: 12)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
                .allowsHitTesting(false))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dashboard-priority-map")
        }
    }

    private func header(_ tasks: [TaskItem]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
            Text("Priority Map").font(.system(size: 14, weight: .medium)).fixedSize()
            PriorityGraphFlow(spacing: 12, lineSpacing: 3) {
                ForEach(DashboardGrouping.taskGroups(from: tasks, listNamesByID: [:])) { group in
                    HStack(spacing: 5) {
                        Circle().fill(color(group.tasks[0])).frame(width: 7, height: 7)
                        Text(group.name).lineLimit(1)
                    }
                }
            }
            .font(.system(size: 11)).foregroundColor(.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(tasks.count) task\(tasks.count == 1 ? "" : "s")").captionStyle().fixedSize()
            Button(showsList ? "Show map" : "Show list") { showsList.toggle() }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundColor(.primaryBlue).fixedSize()
                .accessibilityIdentifier("priority-graph-toggle")
        }
    }

    private func color(_ task: TaskItem) -> Color {
        listThemes.colorHex(for: task.reminderListIdentifier).map(Color.init(hex:)) ?? .textSecondary
    }

    private func listGroups(_ tasks: [TaskItem]) -> [PriorityGraphTaskPicker.Group] {
        let grouped = Dictionary(grouping: tasks) { task in
            (drafts[task.id] ?? task.priorityAssessment).map(PriorityGraphQuadrant.init)
        }
        let order: [PriorityGraphQuadrant?] = PriorityGraphQuadrant.allCases + [nil]
        return order.compactMap { quadrant in
            grouped[quadrant].map { .init(title: "\(quadrant?.rawValue ?? "Not rated") · \($0.count)", tasks: $0) }
        }
    }

    /// Opening another task closes details with nothing in progress and keeps the rest open.
    private func open(_ id: String) {
        if !openIDs.contains(id) {
            openIDs = openIDs.filter { unfinishedEditIDs.contains($0) || drafts[$0] != nil } + [id]
            unfinishedEditIDs.formIntersection(openIDs)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000) // Wait for new details to be laid out.
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { reveal(id) }
        }
    }

    private func close(_ id: String) {
        openIDs.removeAll { $0 == id }
        drafts[id] = nil
        unfinishedEditIDs.remove(id)
    }

    private func move(_ id: String, to assessment: PriorityAssessment) {
        // The point is already under the pointer, so it must not animate from its old position.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { drafts[id] = assessment }
        open(id)
    }

    private func link(to id: String) -> DashboardTaskMapLink {
        DashboardTaskMapLink(
            draft: Binding(get: { drafts[id] }, set: { drafts[id] = $0 }),
            onUnfinishedEditsChange: { unfinished in
                if unfinished { unfinishedEditIDs.insert(id) } else { unfinishedEditIDs.remove(id) }
            }
        )
    }
}

/// Connects the map to one open task, so both show the same unsaved position.
struct DashboardTaskMapLink {
    let draft: Binding<PriorityAssessment?>
    let onUnfinishedEditsChange: (Bool) -> Void
}

struct DashboardTaskMapSync: ViewModifier {
    let link: DashboardTaskMapLink?
    @Binding var editor: DashboardTaskEdit
    let hasUnfinishedEdits: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                apply(link?.draft.wrappedValue)
                link?.onUnfinishedEditsChange(hasUnfinishedEdits)
            }
            .onChange(of: link?.draft.wrappedValue) { apply($0) }
            .onChange(of: editor.unsavedAssessment) { value in
                if let link, link.draft.wrappedValue != value { link.draft.wrappedValue = value }
            }
            .onChange(of: hasUnfinishedEdits) { link?.onUnfinishedEditsChange($0) }
    }

    private func apply(_ assessment: PriorityAssessment?) {
        guard let assessment, editor.task.priorityAssessment != assessment else { return }
        editor.task.priorityAssessment = assessment
        editor.task.priority = assessment.priority
    }
}

private struct PriorityGraphPlot: View {
    let tasks: [TaskItem]
    let drafts: [String: PriorityAssessment]
    let openIDs: [String]
    let now: Date
    let color: (TaskItem) -> Color
    let isAwaitingReview: (String) -> Bool
    let onOpen: (String) -> Void
    let onMove: (String, PriorityAssessment) -> Void

    private struct Drag {
        let task: TaskItem
        let isRated: Bool
        let grabOffset: CGSize
        var location: CGPoint
    }

    private struct Card {
        let tasks: [TaskItem]
        let anchor: CGPoint
        var assessment: PriorityAssessment?
        var prompt: String?
    }

    private static let space = "priority-graph"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size = CGSize.zero
    @State private var ringCenters: [String: CGPoint] = [:]
    @State private var hoveredID: String?
    @State private var markerSelection: String?
    @State private var ringSelection: String?
    @State private var choosingID: String?
    @State private var hideCard: Task<Void, Never>?
    @State private var drag: Drag?
    @State private var dragCancelled = false
    @State private var escapeMonitor: Any?
    @GestureState private var gestureActive = false

    private var unrated: [TaskItem] { tasks.filter { drafts[$0.id] == nil && $0.priorityAssessment == nil } }
    private func animation(_ duration: Double) -> Animation? { reduceMotion ? nil : .easeOut(duration: duration) }

    var body: some View {
        let markers = PriorityGraphRules.markers(for: tasks, drafts: drafts, in: size)
        let unrated = unrated
        HStack(alignment: .top, spacing: 4) {
            Text("Urgency →")
                .font(.system(size: 11, weight: .semibold)).foregroundColor(.textSecondary)
                .fixedSize().rotationEffect(.degrees(-90))
                .frame(width: 16, height: max(size.height, PriorityGraphRules.height))
                .help("Further delay could have consequences")
            VStack(alignment: .leading, spacing: 4) {
                plot(markers, hasUnrated: !unrated.isEmpty)
                HStack {
                    Text("Small impact")
                    Spacer()
                    Text("Importance →").fontWeight(.semibold)
                    Spacer()
                    Text("Core goal / large impact")
                }
                .font(.system(size: 11)).foregroundColor(.textSecondary)
                if !unrated.isEmpty { rings(unrated) }
            }
            .overlay(alignment: .topLeading) {
                if let drag { dragMark(drag) }
            }
            .overlay {
                if let card = card(markers, unrated) {
                    PriorityGraphCardLayout(anchor: card.anchor) {
                        PriorityGraphCard(tasks: card.tasks, assessment: card.assessment, prompt: card.prompt,
                                          now: now, color: color)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                }
            }
            .coordinateSpace(name: Self.space)
        }
        .onPreferenceChange(PriorityGraphRingCenters.self) { ringCenters = $0 }
        .onChange(of: gestureActive) { active in
            // GestureState also resets when macOS cancels a drag. Wait, so a normal onEnded runs first.
            guard !active else { return }
            DispatchQueue.main.async {
                guard !gestureActive else { return }
                endDrag()
                dragCancelled = false
            }
        }
        .onChange(of: size) { _ in cancelDrag() }
        .onDisappear { hideCard?.cancel(); endDrag(); NSCursor.arrow.set() }
    }

    // MARK: Map

    private func plot(_ markers: [PriorityGraphMarker], hasUnrated: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.textSecondary.opacity(0.035))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    quadrant(.handleSoon, .topLeading)
                    quadrant(.prioritize, .topTrailing)
                }
                HStack(spacing: 0) {
                    quadrant(.canWait, .topLeading)
                    quadrant(.makeTime, .topTrailing)
                }
            }
            .accessibilityHidden(true)
            Path { path in
                path.move(to: CGPoint(x: 0, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                path.move(to: CGPoint(x: size.width / 2, y: 0))
                path.addLine(to: CGPoint(x: size.width / 2, y: size.height))
            }
            .stroke(Color.borderColor, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if markers.isEmpty, hasUnrated, size.width > 0 {
                Text("Drag a task here to rate it")
                    .font(.system(size: 11)).foregroundColor(.textSecondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.cardBackground).cornerRadius(6)
            }
            ForEach(tasks.filter { drafts[$0.id] != nil && $0.priorityAssessment != nil }) { task in
                Circle().strokeBorder(color(task), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                    .frame(width: 12, height: 12)
                    .position(PriorityGraphRules.point(for: task.priorityAssessment!, in: size))
                    .accessibilityHidden(true)
            }
            ForEach(markers) { marker in
                markerView(marker)
                    .position(marker.point)
                    .zIndex(activeID(markers) == marker.id ? 1 : 0)
            }
            .animation(animation(0.22), value: drafts)
        }
        .frame(minHeight: PriorityGraphRules.height, maxHeight: PriorityGraphRules.maximumHeight)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { size = proxy.size }
                .onChange(of: proxy.size) { size = $0 }
        })
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(isOverMap ? Color.primaryBlue : Color.borderColor).allowsHitTesting(false))
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let marker = PriorityGraphRules.nearest(to: location, in: markers, current: hoveredID)
                if drag == nil { (marker == nil ? NSCursor.arrow : .pointingHand).set() }
                hover(marker?.id, markers)
            case .ended:
                if drag == nil { NSCursor.arrow.set() }
                hover(nil, markers)
            }
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard drag == nil else { return updateDrag(value) }
                let marker = PriorityGraphRules.nearest(to: value.startLocation, in: markers, current: hoveredID)
                if let marker, marker.tasks.count == 1 { startDrag(marker.tasks[0], at: marker.point, value) }
            }
            .onEnded { value in
                finishDrag(value) {
                    PriorityGraphRules.nearest(to: value.startLocation, in: markers, current: hoveredID)
                        .map(activate)
                }
            })
        .modifier(PriorityGraphKeyboard(
            selection: $markerSelection,
            first: markers.first?.id,
            move: {
                hoveredID = nil
                let next = PriorityGraphRules.next(from: markerSelection, $0, in: markers)
                withAnimation(animation(0.16)) { markerSelection = next }
            },
            open: { id in markers.first { $0.id == id }.map(activate) }
        ))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Priority map. Importance increases to the right and urgency toward the top.")
        .accessibilityHint("Use the arrow keys to move between tasks, and Return to open one.")
        .accessibilityIdentifier("priority-graph-plot")
    }

    private func quadrant(_ quadrant: PriorityGraphQuadrant, _ alignment: Alignment) -> some View {
        Text(quadrant.rawValue)
            .font(.system(size: 11, weight: .medium)).foregroundColor(.textSecondary)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    private func markerView(_ marker: PriorityGraphMarker) -> some View {
        let first = marker.tasks[0], count = marker.tasks.count
        let isActive = hoveredID == marker.id || markerSelection == marker.id
        let isOpen = marker.tasks.contains { openIDs.contains($0.id) }
        return ZStack {
            if count > 1 {
                Circle().fill(Color.cardBackground)
                groupRing(marker.tasks)
                Text("\(count)").font(.system(size: count > 99 ? 7 : 10, weight: .semibold)).foregroundColor(.textPrimary)
            } else if drafts[first.id] != nil {
                Circle().fill(Color.cardBackground).frame(width: 12, height: 12)
                Circle().strokeBorder(color(first), lineWidth: 3).frame(width: 12, height: 12)
            } else {
                Circle().fill(color(first)).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 1))
            }
            if isOpen {
                Circle().stroke(Color.primaryBlue, lineWidth: 2)
                    .frame(width: count > 1 ? 27 : 18, height: count > 1 ? 27 : 18)
            }
        }
        .frame(width: 22, height: 22)
        .scaleEffect(isActive ? (count > 1 ? 1.15 : 1.35) : 1)
        .animation(animation(0.16), value: isActive)
        .opacity(drag?.task.id == first.id ? 0.3 : 1)
        .allowsHitTesting(false)
        .popover(isPresented: Binding(get: { choosingID == marker.id && count > 1 },
                                      set: { if !$0, choosingID == marker.id { choosingID = nil } })) {
            PriorityGraphTaskPicker(groups: [.init(title: nil, tasks: marker.tasks)], now: now, color: color,
                                    openIDs: openIDs, scrollsAfter: 6, height: 240, takesFocus: true) { id in
                choosingID = nil
                onOpen(id)
            }
            .padding(6)
            .frame(width: 270)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 1
            ? "\(count) tasks close together: \(marker.tasks.map(\.title).joined(separator: "; "))"
            : description(first))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activate(marker) }
        .accessibilityIdentifier("priority-graph-marker-\(marker.id)")
    }

    private func groupRing(_ tasks: [TaskItem]) -> some View {
        let groups = DashboardGrouping.taskGroups(from: tasks, listNamesByID: [:])
        let ends = groups.reduce(into: [CGFloat(0)]) { $0.append($0.last! + CGFloat($1.tasks.count) / CGFloat(tasks.count)) }
        return ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            Circle().inset(by: 1.5)
                .trim(from: ends[index], to: ends[index + 1])
                .stroke(color(group.tasks[0]), lineWidth: 3)
                .rotationEffect(.degrees(-90))
        }
    }

    // MARK: Not rated

    private func rings(_ unrated: [TaskItem]) -> some View {
        let ids = unrated.map(\.id)
        return PriorityGraphFlow(spacing: 6, lineSpacing: 4) {
            Text("Not rated · \(unrated.count)")
                .font(.system(size: 12)).foregroundColor(.textSecondary)
                .frame(height: 22).padding(.trailing, 4)
            ForEach(unrated) { task in
                let isActive = hoveredID == task.id || ringSelection == task.id
                Circle().strokeBorder(color(task), lineWidth: 2)
                    .frame(width: 11, height: 11)
                    .scaleEffect(isActive ? 1.35 : 1)
                    .animation(animation(0.16), value: isActive)
                    .opacity(drag?.task.id == task.id ? 0.3 : 1)
                    .frame(width: 22, height: 22)
                    .overlay {
                        if openIDs.contains(task.id) {
                            Circle().stroke(Color.primaryBlue, lineWidth: 1.5).frame(width: 17, height: 17)
                        }
                    }
                    .contentShape(Rectangle())
                    .background(GeometryReader { proxy in
                        let frame = proxy.frame(in: .named(Self.space))
                        Color.clear.preference(key: PriorityGraphRingCenters.self,
                                               value: [task.id: CGPoint(x: frame.midX, y: frame.midY)])
                    })
                    .onHover { inside in
                        if drag == nil { (inside ? NSCursor.pointingHand : .arrow).set() }
                        if inside { hover(task.id, []) } else if hoveredID == task.id { hover(nil, []) }
                    }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                        .updating($gestureActive) { _, active, _ in active = true }
                        .onChanged { value in
                            if drag == nil { startDrag(task, at: value.startLocation, value) } else { updateDrag(value) }
                        }
                        .onEnded { value in finishDrag(value) { onOpen(task.id) } })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(description(task))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onOpen(task.id) }
                    .accessibilityIdentifier("priority-graph-unrated-\(task.id)")
            }
        }
        .modifier(PriorityGraphKeyboard(
            selection: $ringSelection,
            first: ids.first,
            move: { direction in
                hoveredID = nil
                let step = direction == .left || direction == .up ? -1 : 1
                withAnimation(animation(0.16)) {
                    ringSelection = PriorityGraphRules.next(from: ringSelection, step: step, in: ids)
                }
            },
            open: onOpen
        ))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Not rated")
    }

    // MARK: Card

    private func activeID(_ markers: [PriorityGraphMarker]) -> String? {
        [hoveredID, markerSelection].compactMap { $0 }.first { id in markers.contains { $0.id == id } }
    }

    private func card(_ markers: [PriorityGraphMarker], _ unrated: [TaskItem]) -> Card? {
        if let drag {
            let onMap = drag.isRated || isOverMap
            return Card(tasks: [drag.task], anchor: dragPoint(drag),
                        assessment: onMap ? PriorityGraphRules.assessment(at: drag.location, in: size) : nil,
                        prompt: onMap ? nil : "Drop on the map to rate it")
        }
        guard !markers.contains(where: { $0.id == choosingID && $0.tasks.count > 1 }),
              let id = hoveredID ?? markerSelection ?? ringSelection else { return nil }
        if let marker = markers.first(where: { $0.id == id }) {
            let task = marker.tasks[0]
            return Card(tasks: marker.tasks, anchor: marker.point, assessment: drafts[task.id] ?? task.priorityAssessment)
        }
        guard let task = unrated.first(where: { $0.id == id }), let center = ringCenters[id] else { return nil }
        return Card(tasks: [task], anchor: center,
                    prompt: isAwaitingReview(id) ? "Waiting for review" : nil)
    }

    private func hover(_ id: String?, _ markers: [PriorityGraphMarker]) {
        guard drag == nil else { return }
        hideCard?.cancel()
        if let id {
            guard hoveredID != id else { return }
            markerSelection = nil
            ringSelection = nil
            withAnimation(animation(hoveredID == nil ? 0.12 : 0.16)) { hoveredID = id }
        } else if hoveredID != nil {
            // Wait briefly, so the card doesn't flash between points.
            hideCard = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: 90_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(animation(0.12)) { hoveredID = nil }
            }
        }
    }

    private func activate(_ marker: PriorityGraphMarker) {
        if marker.tasks.count > 1 { choosingID = marker.id } else { onOpen(marker.id) }
    }

    private func description(_ task: TaskItem) -> String {
        let assessment = drafts[task.id] ?? task.priorityAssessment
        return [
            task.title,
            task.reminderListName,
            assessment.map { "\(PriorityGraphQuadrant($0).rawValue). \($0.summary)" } ?? "Not rated",
            PriorityGraphCard.due(task, now: now),
            task.steps.isEmpty ? nil : task.stepSummary,
            drafts[task.id] == nil ? nil : "Position not saved",
        ].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Drag

    private var isOverMap: Bool {
        drag.map { CGRect(origin: .zero, size: size).contains($0.location) } ?? false
    }

    private func dragPoint(_ drag: Drag) -> CGPoint {
        guard drag.isRated || isOverMap else { return drag.location }
        return PriorityGraphRules.point(for: PriorityGraphRules.assessment(at: drag.location, in: size), in: size)
    }

    private func dragMark(_ drag: Drag) -> some View {
        Circle().fill(color(drag.task)).frame(width: 16, height: 16)
            .overlay(Circle().stroke(Color.cardBackground, lineWidth: 3))
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            .position(dragPoint(drag))
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func startDrag(_ task: TaskItem, at point: CGPoint, _ value: DragGesture.Value) {
        // A new task gets its position during its review.
        guard !dragCancelled, PriorityGraphRules.distance(.zero, CGPoint(x: value.translation.width, y: value.translation.height)) >= 4,
              !isAwaitingReview(task.id) else { return }
        hideCard?.cancel()
        hoveredID = nil
        markerSelection = nil
        ringSelection = nil
        drag = Drag(task: task, isRated: drafts[task.id] != nil || task.priorityAssessment != nil,
                    grabOffset: CGSize(width: value.startLocation.x - point.x, height: value.startLocation.y - point.y),
                    location: point)
        updateDrag(value)
        NSCursor.closedHand.set()
        // Escape cancels the drag even when the map doesn't have keyboard focus.
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            cancelDrag()
            return nil
        }
    }

    private func updateDrag(_ value: DragGesture.Value) {
        guard let current = drag else { return }
        drag?.location = CGPoint(x: value.location.x - current.grabOffset.width,
                                 y: value.location.y - current.grabOffset.height)
    }

    private func finishDrag(_ value: DragGesture.Value, click: () -> Void) {
        if dragCancelled { return }
        guard drag != nil else {
            if PriorityGraphRules.distance(value.startLocation, value.location) < 4 { click() }
            return
        }
        updateDrag(value)
        guard let dropped = drag else { return }
        let overMap = isOverMap
        endDrag()
        if dropped.isRated || overMap {
            onMove(dropped.task.id, PriorityGraphRules.assessment(at: dropped.location, in: size))
        }
    }

    private func cancelDrag() {
        guard drag != nil else { return }
        dragCancelled = gestureActive
        endDrag()
    }

    private func endDrag() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        guard drag != nil else { return }
        drag = nil
        NSCursor.arrow.set()
    }
}

/// Keeps one keyboard stop for a group of items. Arrow keys choose an item, and Return opens it.
private struct PriorityGraphKeyboard: ViewModifier {
    @Binding var selection: String?
    let first: String?
    var takesFocus = false
    let move: (MoveCommandDirection) -> Void
    let open: (String) -> Void
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($isFocused)
            .onMoveCommand(perform: move)
            .background {
                if isFocused, let selection {
                    Button("Open") { open(selection) }
                        .keyboardShortcut(.return, modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            .onChange(of: isFocused) { focused in
                // Clicking can also move focus here, but only the keyboard should select an item.
                if !focused { selection = nil }
                else if takesFocus || NSApp.currentEvent?.type == .keyDown { selection = first }
            }
            .onAppear {
                if takesFocus { DispatchQueue.main.async { isFocused = true } }
            }
    }
}

private struct PriorityGraphTaskPicker: View {
    struct Group {
        let title: String?
        let tasks: [TaskItem]
    }

    let groups: [Group]
    let now: Date
    let color: (TaskItem) -> Color
    let openIDs: [String]
    let scrollsAfter: Int
    let height: CGFloat
    var takesFocus = false
    let onOpen: (String) -> Void
    @State private var selection: String?
    @State private var hoveredID: String?

    var body: some View {
        let ids = groups.flatMap { $0.tasks.map(\.id) }
        ScrollViewReader { proxy in
            SwiftUI.Group {
                if ids.count > scrollsAfter {
                    ScrollView { rows }.frame(height: height)
                } else {
                    rows
                }
            }
            .modifier(PriorityGraphKeyboard(
                selection: $selection, first: ids.first, takesFocus: takesFocus,
                move: { direction in
                    let step = direction == .left || direction == .up ? -1 : 1
                    selection = PriorityGraphRules.next(from: selection, step: step, in: ids)
                    if let selection { proxy.scrollTo(selection) }
                },
                open: onOpen
            ))
        }
    }

    private var rows: some View {
        // Not lazy, so VoiceOver and the arrow keys can reach every task.
        PriorityGraphColumns(minimumWidth: 240, spacing: Spacing.md) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 1) {
                    if let title = group.title {
                        Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(.textSecondary)
                            .padding(.horizontal, 6).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(group.tasks) { row($0) }
                }
            }
        }
    }

    private func row(_ task: TaskItem) -> some View {
        Button { onOpen(task.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(color(task)).frame(width: 8, height: 8)
                Text(task.title)
                    .fontWeight(openIDs.contains(task.id) ? .semibold : .regular)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let date = PriorityGraphCard.date(task) {
                    Text(date).font(.system(size: 11)).fixedSize()
                        .foregroundColor(DeadlineColumnRules.isOverdue(task, now: now) ? .primaryRed : .textSecondary)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(Color.primary.opacity(selection == task.id || hoveredID == task.id ? 0.08 : 0))
            .cornerRadius(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredID = $0 ? task.id : hoveredID == task.id ? nil : hoveredID }
        .accessibilityIdentifier("priority-graph-row-\(task.id)")
        .id(task.id)
    }
}

/// The name and details shown while hovering over a point or selecting it with the keyboard.
private struct PriorityGraphCard: View {
    let tasks: [TaskItem]
    let assessment: PriorityAssessment?
    let prompt: String?
    let now: Date
    let color: (TaskItem) -> Color

    static func date(_ task: TaskItem) -> String? {
        task.dueDate?.formatted(date: .abbreviated, time: task.dueDateHasTime ? .shortened : .omitted)
    }

    static func due(_ task: TaskItem, now: Date) -> String? {
        date(task).map { "\(DeadlineColumnRules.isOverdue(task, now: now) ? "Overdue" : "Due") \($0)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if tasks.count > 1 {
                ForEach(tasks.prefix(10)) { task in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(color(task)).frame(width: 7, height: 7)
                        Text(task.title).lineLimit(2)
                    }
                }
                if tasks.count > 10 { Text("\(tasks.count - 10) more").foregroundColor(.textSecondary) }
            } else if let task = tasks.first {
                Text(task.title).fontWeight(.semibold)
                HStack(spacing: 6) {
                    Circle().fill(color(task)).frame(width: 7, height: 7)
                    Text(task.reminderListName ?? "Unassigned")
                }
                .foregroundColor(.textSecondary)
                Text(prompt ?? assessment?.summary ?? "Not rated")
                let details = [Self.due(task, now: now), task.steps.isEmpty ? nil : task.stepSummary].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .foregroundColor(DeadlineColumnRules.isOverdue(task, now: now) ? .primaryRed : .textSecondary)
                }
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 230, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.borderColor, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }
}

/// Measures and places the card in one pass, so it never appears in the wrong place first.
private struct PriorityGraphCardLayout: Layout {
    let anchor: CGPoint

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The card may cover the map's header, but stays inside its surface.
        let area = CGRect(x: 0, y: -30, width: bounds.width, height: bounds.height + 36)
        for subview in subviews {
            let origin = PriorityGraphRules.cardOrigin(for: subview.sizeThatFits(.unspecified), marker: anchor, in: area)
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }
}

private struct PriorityGraphRingCenters: PreferenceKey {
    static var defaultValue: [String: CGPoint] = [:]
    static func reduce(value: inout [String: CGPoint], nextValue: () -> [String: CGPoint]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Places each item in the shortest column.
private struct PriorityGraphColumns: Layout {
    let minimumWidth: CGFloat
    let spacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let count = max(1, Int((width + spacing) / (minimumWidth + spacing)))
        let columnWidth = max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
        var heights = [CGFloat](repeating: 0, count: count)
        let frames = subviews.map { subview -> CGRect in
            let column = heights.indices.min { heights[$0] < heights[$1] }!
            let height = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
            let frame = CGRect(x: CGFloat(column) * (columnWidth + spacing), y: heights[column],
                               width: columnWidth, height: height)
            heights[column] += height + spacing
            return frame
        }
        return (frames, max(0, (heights.max() ?? 0) - spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: minimumWidth, height: 0)).width
        guard width.isFinite else { return CGSize(width: minimumWidth, height: arrange(subviews, width: minimumWidth).height) }
        return CGSize(width: width, height: arrange(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// Places items in rows and starts a new row when the next item doesn't fit.
private struct PriorityGraphFlow: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, used: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            used = max(used, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (points, CGSize(width: used, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = arrange(subviews, width: bounds.width).points
        for (subview, point) in zip(subviews, points) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
