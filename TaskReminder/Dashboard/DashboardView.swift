import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum DashboardSection: String, CaseIterable, Identifiable {
    case main = "Main"
    case achievements = "Completion and Achievements"
    case settings = "Settings"

    var id: String { rawValue }

    var navigationTitle: String {
        switch self {
        case .main: return "Dashboard"
        case .achievements: return "Achievements"
        case .settings: return "Settings"
        }
    }
}

private struct DashboardPresentationKey: EnvironmentKey {
    static let defaultValue = UUID()
}

private extension EnvironmentValues {
    var dashboardPresentationID: UUID {
        get { self[DashboardPresentationKey.self] }
        set { self[DashboardPresentationKey.self] = newValue }
    }
}

// Reopening a retained window replays entrances without rebuilding editable rows.
// Ordinary sync updates leave the presentation ID unchanged.
private struct DashboardEntrance: ViewModifier {
    let order: Int
    let pop: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dashboardPresentationID) private var presentationID
    @State private var visible = false
    @State private var lastPresentationID: UUID?

    func body(content: Content) -> some View {
        content
            .opacity(visible || reduceMotion ? 1 : 0)
            .scaleEffect(visible || reduceMotion || !pop ? 1 : 0.975)
            .offset(y: visible || reduceMotion ? 0 : -9)
            .allowsHitTesting(visible || reduceMotion)
            .accessibilityHidden(!visible && !reduceMotion)
            .task(id: presentationID) {
                // Lazy rows can leave and re-enter the viewport. Replay on an
                // explicit window presentation, not on every scroll appearance.
                guard lastPresentationID != presentationID else { return }
                if reduceMotion {
                    visible = true
                    lastPresentationID = presentationID
                    return
                }
                var reset = Transaction(animation: nil)
                reset.disablesAnimations = true
                withTransaction(reset) { visible = false }
                do {
                    // Allow the reset to render before starting even the first row.
                    // Keep initial staggering; late rows use a short local delay
                    // instead of sharing one large synchronized animation burst.
                    let delay = min(max(order, 0), 7) * 85 + (max(order - 7, 0) % 7) * 35
                    try await Task.sleep(nanoseconds: 20_000_000 + UInt64(delay) * 1_000_000)
                } catch { return }
                guard !Task.isCancelled else { return }
                lastPresentationID = presentationID
                withAnimation(.spring(response: 0.46, dampingFraction: 0.8)) {
                    visible = true
                }
            }
    }
}

extension View {
    func dashboardEntrance(order: Int, pop: Bool = true) -> some View {
        modifier(DashboardEntrance(order: order, pop: pop))
    }
}

private struct DashboardNavigation: View {
    @Binding var selection: DashboardSection
    @State private var hovered: DashboardSection?
    @FocusState private var focused: DashboardSection?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DashboardSection.allCases) { section in
                Button {
                    hovered = nil
                    selection = section
                } label: {
                    Text(section.navigationTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(selection == section ? .textPrimary : .textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(selection == section ? Color.primary.opacity(0.20)
                            : hovered == section ? Color.primary.opacity(0.07) : .clear)
                        .cornerRadius(7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: section)
                .accessibilityAddTraits(selection == section ? .isSelected : [])
                .onHover { inside in
                    if inside { hovered = section }
                    else if hovered == section { hovered = nil }
                }
            }
        }
        .padding(3)
        .frame(width: 430)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.borderColor))
        .task(id: hovered) {
            guard let target = hovered, target != selection else { return }
            do { try await Task.sleep(nanoseconds: 300_000_000) }
            catch { return }
            guard !Task.isCancelled, hovered == target else { return }
            selection = target
        }
        .onMoveCommand { direction in
            guard direction == .left || direction == .right else { return }
            let sections = DashboardSection.allCases
            guard let index = sections.firstIndex(of: focused ?? selection) else { return }
            hovered = nil
            let next = sections[(index + (direction == .right ? 1 : sections.count - 1)) % sections.count]
            focused = next
            selection = next
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hovered = nil
        }
        .onDisappear { hovered = nil }
    }
}

struct DashboardView: View {
    @ObservedObject private var presentation = DashboardWindowController.shared
    @ObservedObject private var syncEngine = ReminderSyncEngine.shared
    @ObservedObject private var appHealth = AppHealthState.shared
    @ObservedObject private var externalSync = ExternalSyncReconciler.shared
    @State private var selectedSection: DashboardSection = .main

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            dashboardContent
        }
        .frame(minWidth: 980, minHeight: 640)
        .background(Color.appBackground)
        .environment(\.dashboardPresentationID, presentation.presentationID)
    }

    private var toolbar: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 24))
                .foregroundColor(.primaryOrange)
            VStack(alignment: .leading, spacing: 1) {
                Text("TaskReminder")
                    .font(.system(size: 18, weight: .bold))
                Text("Tasks, behavior, and settings")
                    .captionStyle()
            }
            Spacer()
            DashboardNavigation(selection: $selectedSection)
            syncStatus
            Button(action: { ReminderSyncEngine.shared.syncNow() }) {
                if syncEngine.isSyncing {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(syncEngine.isSyncing || !appHealth.storage.isUsable)
            Button(action: {
                WeeklyCalendarWindowController.shared.showWindow()
            }) {
                Label("Weekly Calendar", systemImage: "calendar")
            }
            .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .background(Color.cardBackground)
    }

    @ViewBuilder
    private var syncStatus: some View {
        switch appHealth.storage {
        case .starting:
            Label("Loading local data…", systemImage: "internaldrive")
                .captionStyle()
        case .blocked(let message):
            statusLabel(message, icon: "externaldrive.badge.exclamationmark", color: .primaryRed)
        case .degraded(let message, _):
            statusLabel(message, icon: "externaldrive.badge.exclamationmark", color: .primaryOrange)
        case .ready, .syncing:
            reminderSyncStatus
        }
    }

    @ViewBuilder
    private var reminderSyncStatus: some View {
        switch appHealth.reminders {
        case .starting:
            statusLabel("Loading Reminders…", icon: "hourglass", color: .textSecondary)
        case .blocked(let message):
            statusLabel("Blocked", icon: "lock.trianglebadge.exclamationmark", color: .primaryRed)
                .help(message)
        case .degraded(let message, _):
            if externalSync.blockedOperationCount > 0 {
                statusLabel(
                    "Blocked \(externalSync.blockedOperationCount)",
                    icon: "lock.trianglebadge.exclamationmark",
                    color: .primaryRed
                )
                .help(message)
            } else if externalSync.pendingOperationCount > 0 {
                pendingStatus
            } else {
                statusLabel("Degraded", icon: "exclamationmark.triangle.fill", color: .primaryOrange)
                    .help(message)
            }
        case .syncing:
            syncingStatus
        case .ready:
            if externalSync.blockedOperationCount > 0 {
                statusLabel(
                    "Blocked \(externalSync.blockedOperationCount)",
                    icon: "lock.trianglebadge.exclamationmark",
                    color: .primaryRed
                )
            } else if externalSync.isReconciling || syncEngine.isSyncing {
                syncingStatus
            } else if externalSync.pendingOperationCount > 0 {
                pendingStatus
            } else {
                statusLabel("Ready", icon: "checkmark.circle.fill", color: .primaryGreen)
                    .help(lastSyncHelp)
            }
        }
    }

    private var syncingStatus: some View {
        statusLabel("Syncing", icon: "arrow.triangle.2.circlepath", color: .primaryBlue)
    }

    private var pendingStatus: some View {
        statusLabel(
            "Pending \(externalSync.pendingOperationCount)",
            icon: "clock.arrow.circlepath",
            color: .primaryOrange
        )
        .help(externalSync.lastError ?? "Changes are safely stored locally and waiting to sync.")
    }

    private var lastSyncHelp: String {
        guard let lastSync = syncEngine.lastSyncTime else { return "Apple Reminders is ready." }
        return "Last synchronized \(lastSync.formatted(date: .abbreviated, time: .shortened))."
    }

    @ViewBuilder
    private var dashboardContent: some View {
        switch appHealth.storage {
        case .starting:
            healthPlaceholder(
                title: "Loading TaskReminder",
                message: "Preparing your local tasks and history.",
                icon: "internaldrive"
            )
        case .blocked(let message):
            healthPlaceholder(
                title: "Local Data Is Unavailable",
                message: message,
                icon: "externaldrive.badge.exclamationmark"
            )
        case .ready, .syncing:
            selectedDashboardContent
        case .degraded(let message, let lastSuccess):
            if lastSuccess == nil {
                healthPlaceholder(
                    title: "Local Data Is Unavailable",
                    message: message,
                    icon: "externaldrive.badge.exclamationmark"
                )
            } else {
                selectedDashboardContent
            }
        }
    }

    @ViewBuilder
    private var selectedDashboardContent: some View {
        switch selectedSection {
        case .main:
            reminderAwareDashboardContent
        case .achievements:
            AchievementsDashboardView()
        case .settings:
            ScrollView { DashboardSettingsView().padding(Spacing.lg) }
        }
    }

    @ViewBuilder
    private var reminderAwareDashboardContent: some View {
        switch appHealth.reminders {
        case .starting:
            healthPlaceholder(
                title: "Loading Apple Reminders",
                message: "TaskReminder is building the initial task snapshot before showing task results.",
                icon: "arrow.triangle.2.circlepath"
            )
        case .blocked(let message):
            healthPlaceholder(
                title: "Apple Reminders Is Blocked",
                message: "\(message) Small To-Dos, habits, and achievements remain available.",
                icon: "lock.trianglebadge.exclamationmark"
            )
        case .degraded(let message, let lastSuccess):
            if lastSuccess == nil {
                healthPlaceholder(
                    title: "Apple Reminders Is Unavailable",
                    message: "\(message) Small To-Dos, habits, and achievements remain available.",
                    icon: "exclamationmark.triangle.fill"
                )
            } else {
                MainDashboardView()
            }
        case .ready, .syncing:
            MainDashboardView()
        }
    }

    private func healthPlaceholder(title: String, message: String, icon: String) -> some View {
        VStack(spacing: Spacing.md) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 42))
                .foregroundColor(.primaryOrange)
            Text(title).subtitleStyle()
            Text(message)
                .captionStyle()
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func statusLabel(_ message: String, icon: String, color: Color) -> some View {
        Label(message, systemImage: icon)
            .font(.system(size: 11))
            .foregroundColor(color)
            .lineLimit(1)
            .help(message)
    }
}

struct DashboardTaskTypeGroup: Identifiable {
    var id: String
    var name: String
    var tasks: [TaskItem]
}

enum DashboardGrouping {
    static func taskGroups(
        from tasks: [TaskItem],
        listNamesByID: [String: String]
    ) -> [DashboardTaskTypeGroup] {
        Dictionary(grouping: tasks) { $0.reminderListIdentifier ?? "unassigned" }
            .map { id, values in
                DashboardTaskTypeGroup(
                    id: id,
                    name: values.first?.reminderListName ?? listNamesByID[id] ?? "Unassigned",
                    tasks: values
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct DashboardListLayout: Codable, Equatable {
    var columns: [[String]] = [[], []]

    func reconciled(with visibleIDs: [String]) -> Self {
        var result = Self()
        var seen = Set<String>()
        for column in 0..<2 {
            let saved = columns.indices.contains(column) ? columns[column] : []
            result.columns[column] = saved.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        let visible = Set(visibleIDs)
        for id in visibleIDs where seen.insert(id).inserted {
            let counts = result.columns.map { $0.filter(visible.contains).count }
            result.columns[counts[0] <= counts[1] ? 0 : 1].append(id)
        }
        return result
    }

    mutating func move(_ id: String, to column: Int, relativeTo anchor: String?, after: Bool) {
        guard (0..<2).contains(column), columns.count == 2,
              columns.contains(where: { $0.contains(id) }), anchor != id else { return }
        if let anchor, !columns[column].contains(anchor) { return }
        for index in 0..<2 { columns[index].removeAll { $0 == id } }
        let index = anchor.flatMap { columns[column].firstIndex(of: $0) }
            .map { $0 + (after ? 1 : 0) } ?? columns[column].count
        columns[column].insert(id, at: index)
    }
}

private struct DashboardListColumnKey: LayoutValueKey {
    static let defaultValue = 0
}

// One stable view hierarchy keeps expanded task editors alive when their list
// moves between columns. Each column lays out independently, without grid gaps.
private struct DashboardListColumns: Layout {
    let spacing: CGFloat = Spacing.md

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 948
        let columnWidth = max(0, (width - spacing) / 2)
        var heights = [CGFloat.zero, CGFloat.zero]
        for view in subviews {
            let column = view[DashboardListColumnKey.self]
            heights[column] += view.sizeThatFits(.init(width: columnWidth, height: nil)).height + spacing
        }
        return CGSize(width: width, height: max(0, (heights.max() ?? 0) - spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = max(0, (bounds.width - spacing) / 2)
        var heights = [CGFloat.zero, CGFloat.zero]
        for view in subviews {
            let column = view[DashboardListColumnKey.self]
            let size = view.sizeThatFits(.init(width: width, height: nil))
            view.place(at: CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing),
                                   y: bounds.minY + heights[column]),
                       anchor: .topLeading, proposal: .init(width: width, height: size.height))
            heights[column] += size.height + spacing
        }
    }
}

private struct DashboardListDropPosition: Equatable {
    var column: Int
    var anchor: String?
    var after = false
}

private struct DashboardListDropDelegate: DropDelegate {
    static let type = UTType(exportedAs: "com.taskreminder.dashboard-list", conformingTo: .data).identifier
    let position: DashboardListDropPosition
    var cardHeight: CGFloat?
    @Binding var target: DashboardListDropPosition?
    let animation: Animation?
    let move: (String, DashboardListDropPosition) -> Void

    private func destination(_ info: DropInfo) -> DashboardListDropPosition {
        var destination = position
        if let cardHeight { destination.after = info.location.y > cardHeight / 2 }
        return destination
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [Self.type]) }
    func dropEntered(info: DropInfo) { updateTarget(destination(info)) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateTarget(destination(info))
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) {
        if target?.column == position.column && target?.anchor == position.anchor { updateTarget(nil) }
    }
    func performDrop(info: DropInfo) -> Bool {
        guard let provider = info.itemProviders(for: [Self.type]).first else { return false }
        let destination = destination(info)
        updateTarget(nil)
        provider.loadDataRepresentation(forTypeIdentifier: Self.type) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { move(id, destination) }
        }
        return true
    }
    private func updateTarget(_ position: DashboardListDropPosition?) {
        guard target != position else { return }
        withAnimation(animation) { target = position }
    }
}

private struct DashboardListBoard: View {
    let groups: [DashboardTaskTypeGroup]
    let eligibleIDs: Set<String>
    @AppStorage("dashboardTaskTypeColumns") private var savedLayout = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var movement
    @State private var dropTarget: DashboardListDropPosition?

    private var layout: DashboardListLayout {
        let saved = savedLayout.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode(DashboardListLayout.self, from: $0) }
        return (saved ?? DashboardListLayout()).reconciled(with: groups.map(\.id))
    }

    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9)
    }

    var body: some View {
        let current = layout
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let columns = current.columns.map { $0.compactMap { byID[$0] } }
        let items = columns.enumerated().flatMap { column, groups in
            groups.map { (column: column, group: $0) }
        }
        DashboardListColumns {
            ForEach(items, id: \.group.id) { item in
                let position = DashboardListDropPosition(column: item.column, anchor: item.group.id)
                DashboardTaskListCard(
                    group: item.group,
                    eligible: eligibleIDs.contains(item.group.id),
                    position: position,
                    target: $dropTarget,
                    animation: animation,
                    move: move,
                    moveUp: { moveToNeighbor(item.group.id, column: item.column, direction: -1, columns: columns) },
                    moveDown: { moveToNeighbor(item.group.id, column: item.column, direction: 1, columns: columns) }
                )
                .matchedGeometryEffect(id: item.group.id, in: movement, properties: .position)
                // The indicator does not change the hovered card's geometry.
                // Moving that hit target during drag can make insertion flicker.
                .overlay(alignment: .top) {
                    if dropTarget == position { placeholder.allowsHitTesting(false) }
                }
                .overlay(alignment: .bottom) {
                    if dropTarget == DashboardListDropPosition(column: item.column, anchor: item.group.id, after: true) {
                        placeholder.allowsHitTesting(false)
                    }
                }
                .zIndex(dropTarget?.anchor == item.group.id ? 1 : 0)
                .layoutValue(key: DashboardListColumnKey.self, value: item.column)
            }
            ForEach(0..<2, id: \.self) { column in
                let position = DashboardListDropPosition(column: column, anchor: nil)
                ZStack {
                    if dropTarget == position || columns[column].isEmpty {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(dropTarget == position ? Color.primaryBlue : Color.borderColor,
                                    style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        Text("Drop a list here").captionStyle()
                    }
                    Color.clear
                }
                .frame(height: columns[column].isEmpty ? 100 : 44)
                .contentShape(Rectangle())
                .onDrop(of: [DashboardListDropDelegate.type], delegate: DashboardListDropDelegate(
                    position: position, target: $dropTarget, animation: animation, move: move
                ))
                .layoutValue(key: DashboardListColumnKey.self, value: column)
            }
        }
        .onAppear { persist(current) }
        .onChange(of: groups.map(\.id)) { _ in persist(layout) }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primaryBlue, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            )
            .frame(height: 44)
            .overlay(Text("Drop list here").captionStyle())
            .padding(4)
    }

    private func move(_ id: String, _ destination: DashboardListDropPosition) {
        guard groups.contains(where: { $0.id == id }) else { return }
        var updated = layout
        updated.move(id, to: destination.column, relativeTo: destination.anchor, after: destination.after)
        withAnimation(animation) { persist(updated) }
    }

    private func moveToNeighbor(_ id: String, column: Int, direction: Int, columns: [[DashboardTaskTypeGroup]]) {
        guard let index = columns[column].firstIndex(where: { $0.id == id }),
              columns[column].indices.contains(index + direction) else { return }
        move(id, .init(column: column, anchor: columns[column][index + direction].id, after: direction > 0))
    }

    private func persist(_ layout: DashboardListLayout) {
        guard let data = try? JSONEncoder().encode(layout), let value = String(data: data, encoding: .utf8),
              savedLayout != value else { return }
        savedLayout = value
    }
}

private struct DashboardTaskListCard: View {
    let group: DashboardTaskTypeGroup
    let eligible: Bool
    let position: DashboardListDropPosition
    @Binding var target: DashboardListDropPosition?
    let animation: Animation?
    let move: (String, DashboardListDropPosition) -> Void
    let moveUp: () -> Void
    let moveDown: () -> Void
    @State private var handleHovered = false
    @State private var height: CGFloat = 160

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(handleHovered ? .textPrimary : .textSecondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
                    .help("Drag to rearrange lists")
                    .onHover { hovered in
                        handleHovered = hovered
                        if hovered { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
                    }
                    .onDrag {
                        let provider = NSItemProvider()
                        provider.registerDataRepresentation(forTypeIdentifier: DashboardListDropDelegate.type, visibility: .ownProcess) { completion in
                            completion(Data(group.id.utf8), nil)
                            return nil
                        }
                        return provider
                    } preview: {
                        Text(group.name).font(.system(size: 15, weight: .semibold))
                            .padding(16).background(Color.cardBackground).cornerRadius(10)
                            .shadow(radius: 6, y: 3)
                    }
                    .accessibilityLabel("Rearrange \(group.name)")
                    .accessibilityAction(named: Text("Move up"), moveUp)
                    .accessibilityAction(named: Text("Move down"), moveDown)
                    .accessibilityAction(named: Text("Move to other column")) {
                        move(group.id, .init(column: 1 - position.column, anchor: nil))
                    }
                Text(group.name)
                    .font(.system(size: 15, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text("\(group.tasks.count) tasks · \(eligible ? group.tasks.count : 0) eligible")
                    .captionStyle()
                    .fixedSize()
            }
            .dashboardEntrance(order: 3, pop: false)
            ForEach(Array(group.tasks.enumerated()), id: \.element.id) { index, task in
                DashboardTaskRow(task: task)
                    .id("\(task.id)-\(task.lastModifiedAt.timeIntervalSinceReferenceDate)")
                    .dashboardEntrance(order: 4 + index)
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.borderColor))
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { height = geometry.size.height }
                .onChange(of: geometry.size.height) { height = $0 }
        })
        .onDrop(of: [DashboardListDropDelegate.type], delegate: DashboardListDropDelegate(
            position: position, cardHeight: height, target: $target, animation: animation, move: move
        ))
        .onDisappear { if handleHovered { NSCursor.arrow.set() } }
    }
}

private struct MainDashboardView: View {
    @ObservedObject private var syncEngine = ReminderSyncEngine.shared
    @ObservedObject private var longTermStore = LongTermStore.shared
    @ObservedObject private var achievements = AchievementStore.shared
    @ObservedObject private var quickTodos = QuickTodoStore.shared

    @State private var now = Date()

    private var incompleteTasks: [TaskItem] {
        TaskRanker.shared.sortTasks(syncEngine.allTasks.filter { !$0.isCompleted })
    }

    private var listNamesByID: [String: String] {
        var result: [String: String] = [:]
        for task in syncEngine.allTasks {
            if let id = task.reminderListIdentifier {
                result[id] = task.reminderListName ?? result[id] ?? "Apple Reminders List"
            }
        }
        for plan in longTermStore.plans {
            if let id = plan.taskTypeListIdentifier {
                result[id] = plan.taskTypeListName ?? result[id] ?? "Apple Reminders List"
            }
        }
        return result
    }

    private var taskGroups: [DashboardTaskTypeGroup] {
        DashboardGrouping.taskGroups(
            from: incompleteTasks,
            listNamesByID: listNamesByID
        )
    }

    private var eligibleTypeIDs: Set<String> {
        AvailabilityRules.eligibleTaskTypeIDs(
            at: now,
            blocks: longTermStore.availabilityBlocks
        )
    }

    private var currentAvailabilityText: String {
        let names = eligibleTypeIDs.map { listNamesByID[$0] ?? "Apple Reminders List" }.sorted()
        return names.isEmpty ? "No Task Types are eligible right now." : names.joined(separator: " • ")
    }

    private var todayBlockRows: [(id: UUID, text: String)] {
        longTermStore.availabilityBlocks.compactMap { block in
            guard let interval = AvailabilityRules.occurrence(for: block, on: now) else {
                return nil
            }
            let names = block.taskTypeListIDs.map {
                listNamesByID[$0] ?? "Apple Reminders List"
            }.sorted().joined(separator: ", ")
            return (
                block.id,
                "\(interval.start.formatted(date: .omitted, time: .shortened))–" +
                    "\(interval.end.formatted(date: .omitted, time: .shortened))  \(names)"
            )
        }.sorted { $0.text < $1.text }
    }

    var body: some View {
        // Snapshot once: accessing taskGroups inside each row used to sort and
        // regroup the entire task collection for every task being rendered.
        let groups = taskGroups
        let eligibleIDs = eligibleTypeIDs
        let taskCount = groups.reduce(0) { $0 + $1.tasks.count }
        let blocks = todayBlockRows
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.lg) {
                HStack(alignment: .top, spacing: Spacing.md) {
                    DashboardInformationCard(
                        title: "Current Availability",
                        icon: "clock.badge.checkmark",
                        primaryText: currentAvailabilityText,
                        secondaryLines: []
                    )
                    .dashboardEntrance(order: 0, pop: false)
                    DashboardInformationCard(
                        title: "Today's Blocks",
                        icon: "calendar.day.timeline.left",
                        primaryText: blocks.isEmpty ? "No Availability blocks today." : "",
                        secondaryLines: blocks.map(\.text)
                    )
                    .dashboardEntrance(order: 0, pop: false)
                }

                HStack(alignment: .top, spacing: Spacing.md) {
                    AchievementStatCard(
                        title: "Tasks + Small To-Dos",
                        value: "\(achievements.metrics.completedTasks)",
                        nextText: "Next celebration at \(achievements.nextTaskMilestone)"
                    )
                    .dashboardEntrance(order: 1)
                    AchievementStatCard(
                        title: "Focused work",
                        value: String(format: "%.1f h", achievements.metrics.focusedHours),
                        nextText: "Next celebration at \(achievements.nextFocusedHourMilestone) hours"
                    )
                    .dashboardEntrance(order: 1)
                    AchievementStatCard(
                        title: "Long-term tasks",
                        value: "\(achievements.metrics.completedLongTermTasks)",
                        nextText: "Next celebration at \(achievements.nextLongTermMilestone)"
                    )
                    .dashboardEntrance(order: 1)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("All Tasks by Task Type")
                            .font(.system(size: 18, weight: .bold))
                        Text("Every incomplete Apple Reminder is shown; eligibility only controls popups.")
                            .captionStyle()
                    }
                    Spacer()
                    Text("\(taskCount) tasks · \(quickTodos.incompleteItems.count) small to-dos")
                        .captionStyle()
                }
                .dashboardEntrance(order: 2, pop: false)

                if groups.isEmpty {
                    DashboardEmptyTaskState()
                } else {
                    DashboardListBoard(groups: groups, eligibleIDs: eligibleIDs)
                }
            }
            .padding(Spacing.lg)
        }
        .background(Color.appBackground)
        .onAppear { achievements.refreshMetrics() }
        .onReceive(
            Timer.publish(every: 30, on: .main, in: .common).autoconnect()
        ) { now = $0 }
    }
}

private struct DashboardInformationCard: View {
    let title: String
    let icon: String
    let primaryText: String
    let secondaryLines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .bold))
            if !primaryText.isEmpty {
                Text(primaryText).bodyStyle()
            }
            ForEach(Array(secondaryLines.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(.system(size: 12))
                    .foregroundColor(.textSecondary)
                    .dashboardEntrance(order: index + 1)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .background(Color.cardBackground)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.borderColor))
    }
}

private struct AchievementStatCard: View {
    let title: String
    let value: String
    let nextText: String

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.textSecondary)
            Text(value)
                .font(.system(size: 26, weight: .semibold))
            Text(nextText)
                .font(.system(size: 12))
                .foregroundColor(.textSecondary)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.borderColor))
    }
}

private struct DashboardEmptyTaskState: View {
    var body: some View {
        VStack(spacing: Spacing.sm) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 36))
                .foregroundColor(.primaryGreen)
            Text("All Caught Up").subtitleStyle()
            Text("No incomplete Apple Reminders.").captionStyle()
        }
        .frame(maxWidth: .infinity)
        .padding(Spacing.xxl)
        .background(Color.cardBackground)
        .cornerRadius(12)
    }
}

private struct AchievementsDashboardView: View {
    @ObservedObject private var store = AchievementStore.shared
    private let columns = [GridItem(.adaptive(minimum: 250), spacing: Spacing.md)]

    private var majorRecords: [AchievementRecord] {
        store.records.filter { $0.metric != .light }
    }

    private var lightRecords: [AchievementRecord] {
        store.records.filter { $0.metric == .light }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Completion and Achievements")
                        .font(.system(size: 20, weight: .bold))
                    Text("Milestones and light celebrations, recorded when they happen.")
                        .captionStyle()
                }
                .dashboardEntrance(order: 0, pop: false)

                if store.records.isEmpty {
                    VStack(spacing: Spacing.sm) {
                        Image(systemName: "trophy")
                            .font(.system(size: 38))
                            .foregroundColor(.primaryOrange)
                        Text("Your next achievement will appear here.").bodyStyle()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(Spacing.xxl)
                    .background(Color.cardBackground)
                    .cornerRadius(12)
                } else {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        Text("Milestones")
                            .font(.system(size: 16, weight: .bold))
                            .dashboardEntrance(order: 1, pop: false)
                        HStack(alignment: .top, spacing: Spacing.lg) {
                            if !majorRecords.isEmpty {
                                LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.md) {
                                    ForEach(Array(majorRecords.enumerated()), id: \.element.id) { index, record in
                                        AchievementRecordCard(record: record)
                                            .dashboardEntrance(order: 2 + index)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if !lightRecords.isEmpty {
                                LightCelebrationDeck(records: lightRecords)
                                    .dashboardEntrance(order: 2, pop: false)
                            }
                        }
                    }
                }
            }
            .padding(Spacing.lg)
        }
        .background(Color.appBackground)
    }

}

private struct AchievementRecordCard: View {
    let record: AchievementRecord
    var stackCount: Int? = nil
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : Spacing.sm) {
            HStack {
                if compact {
                    Text(record.title)
                        .font(.system(size: 15, weight: .bold))
                        .lineLimit(1)
                    Spacer()
                }
                Image(systemName: record.metric == .light ? "sparkles" : "trophy.fill")
                    .foregroundColor(record.metric == .light ? .primaryBlue : .primaryOrange)
                if !compact { Spacer() }
                if let stackCount {
                    Text("Light Celebrations · \(stackCount)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.textSecondary)
                }
            }
            if !compact {
                Text(record.title)
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(2)
            }
            Text(record.detail)
                .captionStyle()
                .lineLimit(2)
            Spacer(minLength: 4)
            Text(record.earnedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11))
                .foregroundColor(.textSecondary)
        }
        .padding(compact ? 12 : Spacing.md)
        .frame(maxWidth: .infinity, minHeight: compact ? 104 : 140, alignment: .topLeading)
        .background(Color.cardBackground)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.borderColor))
    }
}

private struct LightCelebrationDeck: View {
    let records: [AchievementRecord]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isPinned = false
    @State private var isHovered = false

    private var shownRecords: [AchievementRecord] {
        isExpanded ? records : Array(records.prefix(1))
    }

    private var deckHeight: CGFloat {
        isExpanded ? CGFloat(min(records.count, 4) * 116 - 12 + 2) : 162
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                isPinned.toggle()
                setExpanded(isPinned)
            } label: {
                HStack(spacing: 8) {
                    Label("Light Celebrations", systemImage: "sparkles")
                    Text("\(records.count)")
                        .foregroundColor(.textSecondary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .foregroundColor(.textSecondary)
                }
                .font(.system(size: 13, weight: .semibold))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(records.count < 2)
            .accessibilityValue(isExpanded ? "Expanded" : "Stacked")

            ZStack(alignment: .top) {
                if !isExpanded {
                    ForEach((0..<min(max(records.count - 1, 0), 2)).reversed(), id: \.self) { index in
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.cardBackground)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.borderColor))
                            .frame(height: 140)
                            .scaleEffect(1 - CGFloat(index + 1) * 0.035, anchor: .bottom)
                            .offset(y: CGFloat(index + 1) * 10)
                            .accessibilityHidden(true)
                    }
                }

                ScrollView(.vertical, showsIndicators: isExpanded && records.count > 4) {
                    LazyVStack(spacing: 12) {
                        ForEach(shownRecords) { record in
                            AchievementRecordCard(record: record, compact: isExpanded)
                                .frame(height: isExpanded ? 104 : 140)
                                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(.horizontal, 1)
                    .padding(.bottom, isExpanded ? 1 : 20)
                }
                .frame(height: deckHeight)
            }
        }
        .frame(width: 400)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            if !hovering && !isPinned { setExpanded(false) }
        }
        .task(id: isHovered) {
            guard isHovered, records.count > 1 else { return }
            do { try await Task.sleep(nanoseconds: 300_000_000) }
            catch { return }
            guard !Task.isCancelled, isHovered else { return }
            setExpanded(true)
        }
        .onExitCommand {
            isPinned = false
            setExpanded(false)
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.85)) {
            isExpanded = expanded
        }
    }
}

private struct DashboardTaskRow: View {
    let task: TaskItem

    @State private var isExpanded = false
    @State private var priority: TaskPriority
    @State private var category: TaskCategory
    @State private var durationMinutes: Int
    @State private var difficulty: Int
    @State private var progress: Double
    @State private var dueDate: Date?

    init(task: TaskItem) {
        self.task = task
        _priority = State(initialValue: task.category == .mustDo && task.priority == .low ? .medium : task.priority)
        _category = State(initialValue: task.category)
        _durationMinutes = State(initialValue: task.durationMinutes)
        _difficulty = State(initialValue: task.difficulty)
        _progress = State(initialValue: task.progress)
        _dueDate = State(initialValue: task.dueDate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: priority.sfSymbolName)
                    .foregroundColor(priorityColor)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(isExpanded ? 3 : 1)
                    HStack(spacing: 5) {
                        Text(category.displayName)
                        Text("·")
                        Text("\(Int(progress * 100))%")
                            .foregroundColor(.primaryGreen)
                        Text("·")
                        Text("D\(difficulty)")
                            .foregroundColor(.primaryOrange)
                        if let dueDate {
                            Text("·")
                            Text(dueDate.formatted(date: .abbreviated, time: .omitted))
                                .foregroundColor(dueDate < Date() ? .primaryRed : .textSecondary)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.textSecondary)
                }
                Spacer()
                Button(action: { withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() } }) {
                    Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle")
                        .font(.system(size: 19))
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Hide task details" : "Edit task details")
            }

            ProgressNotesHistoryView(
                notes: task.progressNotes,
                maximumCount: isExpanded ? 6 : 1,
                showEmptyState: isExpanded,
                compact: !isExpanded
            )

            if isExpanded {
                Divider()
                HStack(alignment: .top, spacing: Spacing.md) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Priority").captionStyle()
                        Picker("Priority", selection: $priority) {
                            ForEach(category.allowedPriorities, id: \.self) { value in
                                Text(value.displayName).tag(value)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Type").captionStyle()
                        Picker("Type", selection: $category) {
                            ForEach(TaskCategory.allCases, id: \.self) { value in
                                Text(value.displayName).tag(value)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .onChange(of: category) { _ in
                            if !category.allowedPriorities.contains(priority) { priority = .medium }
                        }
                    }
                }

                DueDateEditor(dueDate: $dueDate)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Spacing.lg) { durationEditor; difficultyEditor }
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        durationEditor
                        difficultyEditor
                    }
                }
                .font(.system(size: 12))

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Progress: \(Int(progress * 100))%").captionStyle()
                    Slider(value: $progress, in: 0...1)
                        .tint(.primaryGreen)
                }

                ViewThatFits(in: .horizontal) {
                    HStack {
                        reminderTierLabel
                        Spacer()
                        taskActionButtons
                    }
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        reminderTierLabel
                        HStack { taskActionButtons }
                    }
                }
            }
        }
        .padding(Spacing.md)
        .background(Color.cardBackground)
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.borderColor, lineWidth: 1))
    }

    private var updatedTask: TaskItem {
        var updated = task
        updated.priority = priority
        updated.category = category
        updated.durationMinutes = durationMinutes
        updated.difficulty = difficulty
        updated.progress = progress
        updated.dueDate = dueDate
        return updated
    }

    private var durationEditor: some View {
        HStack {
            Text("Time Duration").fixedSize()
            CompactHoverWheelPicker(
                selection: $durationMinutes,
                options: stride(from: 5, through: 480, by: 5).map {
                    HoverWheelOption(value: $0, title: HoverWheelRules.durationTitle(minutes: $0))
                },
                compactWidth: 104, accessibilityLabel: "Time duration"
            )
        }
    }

    private var difficultyEditor: some View {
        HStack {
            Text("Difficulty").fixedSize()
            CompactHoverWheelPicker(
                selection: $difficulty,
                options: (1...10).map { HoverWheelOption(value: $0, title: "\($0) / 10") },
                compactWidth: 86, accessibilityLabel: "Difficulty"
            )
        }
    }

    private var reminderTierLabel: some View {
        Label(TaskRanker.shared.reminderTier(for: updatedTask).displayName, systemImage: "bell.badge")
            .captionStyle()
    }

    @ViewBuilder private var taskActionButtons: some View {
        Button(action: { TaskScheduler.shared.startTask(updatedTask) }) {
            Label("Start Task", systemImage: "play.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
        Button(action: { TaskScheduler.shared.updateTask(updatedTask) }) {
            Label("Update Progress", systemImage: "arrow.up.circle.fill")
        }
        .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
    }

    private var priorityColor: Color {
        switch priority {
        case .high: return .primaryRed
        case .medium: return .primaryOrange
        case .low: return .primaryYellow
        }
    }
}
