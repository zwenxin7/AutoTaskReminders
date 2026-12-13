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
        case .achievements: return "Data"
        case .settings: return "Settings"
        }
    }
}

private struct DashboardPresentationKey: EnvironmentKey {
    static let defaultValue = UUID()
}

private struct CompactTaskRowsKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var dashboardPresentationID: UUID {
        get { self[DashboardPresentationKey.self] }
        set { self[DashboardPresentationKey.self] = newValue }
    }
}

extension EnvironmentValues {
    var usesCompactTaskRows: Bool {
        get { self[CompactTaskRowsKey.self] }
        set { self[CompactTaskRowsKey.self] = newValue }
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
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .foregroundColor(selection == section ? .textPrimary : .textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(selection == section ? Color.primaryBlue.opacity(0.09)
                            : hovered == section ? Color.primary.opacity(0.035) : .clear)
                        .cornerRadius(7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: section)
                .accessibilityAddTraits(selection == section ? .isSelected : [])
                .accessibilityIdentifier("dashboard-navigation-\(section.navigationTitle.lowercased())")
                .onHover { inside in
                    if inside { hovered = section }
                    else if hovered == section { hovered = nil }
                }
            }
        }
        .padding(3)
        .frame(minWidth: 270, maxWidth: 430)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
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
    @ObservedObject private var recurringTasks = RecurringTaskStore.shared
    @State private var selectedSection: DashboardSection = .main
    @State private var showsRecurringTasks = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let columnWidth = DashboardWindowLayout.deadlineColumnWidth(in: width)
            let contentWidth = width - (presentation.isDeadlineColumnVisible ? columnWidth + 1 : 0)
            VStack(spacing: 0) {
                toolbar(showsTitle: DashboardWindowLayout.showsToolbarTitle(in: width))
                WorkspaceDivider()
                HStack(spacing: 0) {
                    dashboardContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environment(\.usesCompactTaskRows,
                                     DashboardWindowLayout.usesCompactRows(contentWidth: contentWidth))
                    HStack(spacing: 0) {
                        Divider()
                        DeadlineColumnView {
                            presentation.setDeadlineColumnVisible(false)
                        }
                        .frame(width: columnWidth)
                        .environment(\.usesCompactTaskRows,
                                     DashboardWindowLayout.usesCompactRows(deadlineColumnWidth: columnWidth))
                    }
                    .frame(width: presentation.isDeadlineColumnVisible ? columnWidth + 1 : 0,
                           alignment: .leading)
                    .clipped()
                    .disabled(!presentation.isDeadlineColumnVisible)
                    .accessibilityHidden(!presentation.isDeadlineColumnVisible)
                }
            }
        }
        .background(WorkspaceSurface(kind: .window))
        .environment(\.dashboardPresentationID, presentation.presentationID)
        .workspaceAppearance()
        .onChange(of: presentation.homePresentationID) { _ in selectedSection = .main }
        .sheet(isPresented: $showsRecurringTasks) {
            RecurringTasksView(store: recurringTasks) { syncEngine.requestSync(reason: .taskMutation) }
        }
    }

    private func toolbar(showsTitle: Bool) -> some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 18, weight: .regular))
                .foregroundColor(.primaryBlue)
            if showsTitle {
                Text("TaskReminder")
                    .font(.system(size: 16, weight: .semibold))
                    .fixedSize()
            }
            Spacer(minLength: 0)
            DashboardNavigation(selection: $selectedSection)
            syncStatus
            Button(action: {
                WeeklyCalendarWindowController.shared.showWindow()
            }) {
                Label("Calendar", systemImage: "calendar")
            }
            .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
            .fixedSize()
            Button {
                presentation.setDeadlineColumnVisible(!presentation.isDeadlineColumnVisible)
            } label: {
                Label("Deadlines", systemImage: "sidebar.right")
            }
            .buttonStyle(SecondaryButtonStyle())
            .fixedSize()
            .foregroundColor(presentation.isDeadlineColumnVisible ? .primaryBlue : .textSecondary)
            .accessibilityValue(presentation.isDeadlineColumnVisible ? "Shown" : "Hidden")
            .accessibilityIdentifier("dashboard-deadlines-toggle")
            Menu {
                Button(action: { syncEngine.syncNow() }) {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(syncEngine.isSyncing || !appHealth.storage.isUsable)
                .accessibilityIdentifier("dashboard-sync-now")
                Button { showsRecurringTasks = true } label: {
                    Label("Recurring Tasks", systemImage: "repeat")
                }
                .disabled(!appHealth.storage.isUsable)
                .accessibilityIdentifier("dashboard-recurring-tasks")
                Text(lastSyncHelp)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("More actions · \(lastSyncHelp)")
            .accessibilityLabel("More actions")
            .accessibilityIdentifier("dashboard-more-actions")
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .background(WorkspaceSurface(kind: .toolbar))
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
            } else if recurringTasks.storageError != nil || !recurringTasks.errors.isEmpty {
                Button { showsRecurringTasks = true } label: {
                    statusLabel("Recurring Tasks", icon: "exclamationmark.triangle.fill", color: .primaryOrange)
                }
                .buttonStyle(.plain)
                .help("Review recurring tasks that could not be added.")
            } else {
                EmptyView()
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
        Group {
            switch selectedSection {
            case .main:
                reminderAwareDashboardContent
            case .achievements:
                AchievementsDashboardView()
            case .settings:
                ScrollView { DashboardSettingsView().padding(Spacing.lg) }
            }
        }
        .onChange(of: presentation.presentationID) { _ in AchievementStore.shared.refreshMetrics() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            AchievementStore.shared.refreshMetrics()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            AchievementStore.shared.refreshMetrics()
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

private struct DashboardListIDKey: LayoutValueKey {
    static let defaultValue = ""
}

struct DashboardListInsertion: Equatable {
    var column: Int
    var anchor: String?
    var after = false
}

// Hit testing uses resting slots, never the floating card's animated frame.
// Crossing a neighbor's midpoint keeps unequal-height lists from swapping back
// and forth while the pointer is stationary.
struct DashboardListGeometry {
    var frames: [String: CGRect] = [:]
    var width: CGFloat

    init(columns: [[String]], width: CGFloat, heights: [String: CGFloat], spacing: CGFloat = Spacing.md) {
        self.width = width
        let columnWidth = max(0, (width - spacing) / 2)
        for column in 0..<min(2, columns.count) {
            var y: CGFloat = 0
            for id in columns[column] {
                guard let height = heights[id] else { continue }
                frames[id] = CGRect(x: CGFloat(column) * (columnWidth + spacing), y: y,
                                    width: columnWidth, height: height)
                y += height + spacing
            }
        }
    }

    func destination(for id: String, at point: CGPoint, in layout: DashboardListLayout) -> DashboardListInsertion? {
        guard width > 0, layout.columns.count == 2,
              let source = layout.columns.firstIndex(where: { $0.contains(id) }) else { return nil }
        // A small dead band prevents left/right flicker over the column gutter.
        let column = abs(point.x - width / 2) < 12 ? source : (point.x < width / 2 ? 0 : 1)
        let visible = layout.columns[column].filter { frames[$0] != nil }
        if visible.isEmpty { return .init(column: column, anchor: nil) }
        guard let sourceIndex = layout.columns[source].firstIndex(of: id) else { return nil }
        for anchor in visible where anchor != id {
            guard let frame = frames[anchor], point.y >= frame.minY, point.y <= frame.maxY else { continue }
            if column != source {
                return .init(column: column, anchor: anchor, after: point.y > frame.midY)
            }
            guard let index = layout.columns[column].firstIndex(of: anchor) else { continue }
            if index > sourceIndex, point.y > frame.midY + 6 {
                return .init(column: column, anchor: anchor, after: true)
            }
            if index < sourceIndex, point.y < frame.midY - 6 {
                return .init(column: column, anchor: anchor)
            }
        }
        if let last = visible.last, let frame = frames[last], point.y > frame.maxY + 8 {
            return .init(column: column, anchor: nil)
        }
        if let first = visible.first, first != id, let frame = frames[first], point.y < frame.minY {
            return .init(column: column, anchor: first)
        }
        return nil
    }
}

struct DashboardListDrag {
    var id: String
    var grabOffset: CGSize
    var location: CGPoint

    var origin: CGPoint {
        CGPoint(x: location.x - grabOffset.width, y: location.y - grabOffset.height)
    }
}

private struct DashboardListMeasurements: Equatable {
    var width: CGFloat = 0
    var height: CGFloat = 0
    var heights: [String: CGFloat] = [:]
}

private struct DashboardListMeasurementsKey: PreferenceKey {
    static let defaultValue = DashboardListMeasurements()
    static func reduce(value: inout DashboardListMeasurements, nextValue: () -> DashboardListMeasurements) {
        let next = nextValue()
        if next.width > 0 { value.width = next.width }
        if next.height > 0 { value.height = next.height }
        value.heights.merge(next.heights) { _, new in new }
    }
}

// One stable view hierarchy keeps expanded task editors alive when their list
// moves between columns. Each column lays out independently, without grid gaps.
private struct DashboardListColumns: Layout {
    let spacing: CGFloat = Spacing.md
    var drag: DashboardListDrag?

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
            let resting = CGPoint(x: CGFloat(column) * (width + spacing), y: heights[column])
            let origin: CGPoint
            if let drag, view[DashboardListIDKey.self] == drag.id { origin = drag.origin }
            else { origin = resting }
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                       anchor: .topLeading, proposal: .init(width: width, height: size.height))
            heights[column] += size.height + spacing
        }
    }
}

private struct DashboardListBoard: View {
    let groups: [DashboardTaskTypeGroup]
    let eligibleIDs: Set<String>
    @AppStorage("dashboardTaskTypeColumns") private var savedLayout = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previewLayout: DashboardListLayout?
    @State private var drag: DashboardListDrag?
    @State private var dragCancelled = false
    @State private var measurements = DashboardListMeasurements()
    @GestureState private var gestureActive = false

    private var layout: DashboardListLayout {
        let saved = savedLayout.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode(DashboardListLayout.self, from: $0) }
        return (saved ?? DashboardListLayout()).reconciled(with: groups.map(\.id))
    }

    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9)
    }

    private var currentLayout: DashboardListLayout { previewLayout ?? layout }

    private var geometry: DashboardListGeometry {
        let visible = Set(groups.map(\.id))
        return DashboardListGeometry(columns: currentLayout.columns.map { $0.filter(visible.contains) },
                                     width: measurements.width, heights: measurements.heights)
    }

    var body: some View {
        let current = currentLayout
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let columns = current.columns.map { $0.compactMap { byID[$0] } }
        let items = columns.enumerated().flatMap { column, groups in
            groups.map { (column: column, group: $0) }
        }
        DashboardListColumns(drag: drag) {
            ForEach(items, id: \.group.id) { item in
                DashboardTaskListCard(
                    group: item.group,
                    eligible: eligibleIDs.contains(item.group.id),
                    isDragging: drag?.id == item.group.id,
                    dragGesture: AnyGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("dashboard-list-board"))
                        .updating($gestureActive) { _, active, _ in active = true }
                        .onChanged { updateDrag(item.group.id, value: $0) }
                        .onEnded { finishDrag(at: $0.location) }),
                    moveAcross: { move(item.group.id, .init(column: 1 - item.column, anchor: nil)) },
                    moveUp: { moveToNeighbor(item.group.id, column: item.column, direction: -1, columns: columns) },
                    moveDown: { moveToNeighbor(item.group.id, column: item.column, direction: 1, columns: columns) }
                )
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: DashboardListMeasurementsKey.self,
                        value: .init(heights: [item.group.id: proxy.size.height.rounded()]))
                })
                .zIndex(drag?.id == item.group.id ? 10 : 0)
                .layoutValue(key: DashboardListColumnKey.self, value: item.column)
                .layoutValue(key: DashboardListIDKey.self, value: item.group.id)
                // The grabbed card follows the pointer without spring lag;
                // only its neighbors animate to their new resting slots.
                .transaction { if drag?.id == item.group.id { $0.animation = nil } }
            }
            ForEach(0..<2, id: \.self) { column in
                ZStack {
                    if columns[column].isEmpty {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.borderColor, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        Text("Drop a list here").captionStyle()
                    }
                    Color.clear
                }
                .frame(height: columns[column].isEmpty ? 100 : 44)
                .layoutValue(key: DashboardListColumnKey.self, value: column)
            }
        }
        .animation(animation, value: current)
        .coordinateSpace(name: "dashboard-list-board")
        .background(alignment: .topLeading) {
            if let drag, let slot = geometry.frames[drag.id] {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.primaryBlue.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.primaryBlue.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                    .frame(width: slot.width, height: slot.height)
                    .offset(x: slot.minX, y: slot.minY)
                    .animation(animation, value: current)
            }
        }
        .background(GeometryReader { proxy in
            Color.clear.preference(key: DashboardListMeasurementsKey.self,
                                   value: .init(width: proxy.size.width.rounded(), height: proxy.size.height.rounded()))
        })
        .onPreferenceChange(DashboardListMeasurementsKey.self) { value in
            if measurements != value { measurements = value }
        }
        .onChange(of: gestureActive) { active in
            // GestureState also resets when macOS cancels a drag (e.g. losing
            // focus). Defer so a normal onEnded can commit first.
            if !active {
                DispatchQueue.main.async {
                    guard !gestureActive else { return }
                    dragCancelled = false
                    if drag != nil { cancelDrag() }
                }
            }
        }
        .onExitCommand { cancelDrag() }
        .onDisappear { cancelDrag() }
        .onAppear { persist(layout) }
        .onChange(of: groups.map(\.id)) { _ in persist(layout) }
    }

    private func updateDrag(_ id: String, value: DragGesture.Value) {
        guard !dragCancelled else { return }
        if drag == nil {
            guard let frame = geometry.frames[id] else { return }
            previewLayout = layout
            drag = DashboardListDrag(id: id,
                grabOffset: CGSize(width: value.startLocation.x - frame.minX, height: value.startLocation.y - frame.minY),
                location: value.location)
            NSCursor.closedHand.set()
        }
        guard drag?.id == id else { return }
        drag?.location = value.location
        guard value.location.x >= 0, value.location.x <= measurements.width,
              let destination = geometry.destination(for: id, at: value.location, in: currentLayout) else { return }
        var updated = currentLayout
        updated.move(id, to: destination.column, relativeTo: destination.anchor, after: destination.after)
        if updated != currentLayout { previewLayout = updated }
    }

    private func finishDrag(at point: CGPoint) {
        if dragCancelled { dragCancelled = false; return }
        guard drag != nil else { return }
        if point.x >= 0, point.x <= measurements.width, point.y >= 0, point.y <= measurements.height {
            let result = currentLayout
            withAnimation(animation) {
                drag = nil
                persist(result)
                previewLayout = nil
            }
            NSCursor.arrow.set()
        } else { cancelDrag() }
    }

    private func cancelDrag() {
        guard drag != nil else { return }
        dragCancelled = gestureActive
        withAnimation(animation) { drag = nil; previewLayout = nil }
        NSCursor.arrow.set()
    }

    private func move(_ id: String, _ destination: DashboardListInsertion) {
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
    let isDragging: Bool
    let dragGesture: AnyGesture<DragGesture.Value>
    let moveAcross: () -> Void
    let moveUp: () -> Void
    let moveDown: () -> Void
    @State private var handleHovered = false
    @State private var isColorPickerPresented = false
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.listTheme) private var theme
    @Environment(\.usesCompactTaskRows) private var compact

    private var counts: some View {
        Text("\(group.tasks.count) tasks · \(eligible ? group.tasks.count : 0) eligible")
            .captionStyle()
            .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(handleHovered ? .textPrimary : .textSecondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
                    .help("Drag to rearrange lists")
                    .onHover { hovered in
                        handleHovered = hovered
                        if isDragging { NSCursor.closedHand.set() }
                        else if hovered { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
                    }
                    .gesture(dragGesture)
                    .accessibilityLabel("Rearrange \(group.name)")
                    .accessibilityAction(named: Text("Move up"), moveUp)
                    .accessibilityAction(named: Text("Move down"), moveDown)
                    .accessibilityAction(named: Text("Move to other column"), moveAcross)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.name)
                        .font(.system(size: 14, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if compact { counts }
                }
                if group.id != "unassigned" {
                    Button { isColorPickerPresented = true } label: {
                        Circle()
                            .fill(listThemes.colorHex(for: group.id).map(Color.init(hex:)) ?? .textSecondary)
                            .frame(width: 16, height: 16)
                            .padding(3)
                            .overlay(Circle().stroke(theme?.accent ?? .borderColor, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(listThemes.lists[group.id]?.isColorEditable != true)
                    .help(listThemes.lists[group.id]?.isColorEditable == true
                          ? "Choose \(group.name) color"
                          : "Apple Reminders does not allow editing this list's color")
                    .accessibilityLabel("Choose \(group.name) color")
                    .popover(isPresented: $isColorPickerPresented) {
                        ListColorPicker(listID: group.id, listName: group.name) {
                            isColorPickerPresented = false
                        }
                    }
                    if listThemes.lists[group.id]?.isColorEditable == false {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.textSecondary)
                            .help("Apple Reminders does not allow editing this list's color")
                            .accessibilityLabel("Apple Reminders does not allow editing this list's color")
                    }
                }
                Spacer(minLength: 4)
                if !compact { counts }
            }
            .dashboardEntrance(order: 3, pop: false)
            ForEach(Array(group.tasks.enumerated()), id: \.element.id) { index, task in
                DashboardTaskRow(task: task)
                    .dashboardEntrance(order: 4 + index)
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listThemeSurface(.outer, radius: 10)
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(isDragging ? (theme?.accent ?? .primaryBlue).opacity(0.6) : .clear))
        .shadow(color: .black.opacity(isDragging ? 0.25 : 0), radius: isDragging ? 16 : 0, y: isDragging ? 8 : 0)
        .onDisappear { if handleHovered { NSCursor.arrow.set() } }
        .listTheme(group.id == "unassigned" ? nil : group.id)
    }
}

private struct MainDashboardView: View {
    @ObservedObject private var syncEngine = ReminderSyncEngine.shared
    @ObservedObject private var longTermStore = LongTermStore.shared
    @ObservedObject private var achievements = AchievementStore.shared
    @ObservedObject private var quickTodos = QuickTodoStore.shared
    @ObservedObject private var health = AppHealthState.shared
    @Environment(\.dashboardPresentationID) private var presentationID

    @State private var now = Date()

    private var incompleteTasks: [TaskItem] {
        TaskRanker.shared.sortTasks(syncEngine.topLevelTasks.filter { !$0.isCompleted })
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

    private var todayBlockRows: [(id: UUID, text: String, listIDs: [String])] {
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
                    "\(interval.end.formatted(date: .omitted, time: .shortened))  \(names)",
                block.taskTypeListIDs.sorted()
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
        ScrollViewReader { scroll in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.lg) {
                DashboardPairLayout(spacing: Spacing.md) {
                    FocusSection(now: now)
                        .dashboardEntrance(order: 0, pop: false)
                    PriorityGraphSection(now: now) { id in
                        scroll.scrollTo(PriorityGraphSection.detailsID(id))
                    }
                    .dashboardEntrance(order: 0, pop: false)
                }

                HStack(alignment: .top, spacing: Spacing.md) {
                    DashboardInformationCard(
                        title: "Current Availability",
                        icon: "clock.badge.checkmark",
                        primaryText: currentAvailabilityText,
                        secondaryLines: [],
                        primaryListIDs: eligibleTypeIDs.sorted()
                    )
                    .dashboardEntrance(order: 0, pop: false)
                    DashboardInformationCard(
                        title: "Today's Blocks",
                        icon: "calendar.day.timeline.left",
                        primaryText: blocks.isEmpty ? "No Availability blocks today." : "",
                        secondaryLines: blocks.map(\.text),
                        secondaryListIDs: blocks.map(\.listIDs)
                    )
                    .dashboardEntrance(order: 0, pop: false)
                }

                HStack(alignment: .top, spacing: Spacing.md) {
                    CurrentFocusStatCards(metrics: achievements.metrics)
                }
                .dashboardEntrance(order: 1)

                HStack {
                    Text("All Tasks by Task Type")
                        .font(.system(size: 16, weight: .semibold))
                        .help("Every incomplete Apple Reminder is shown; eligibility only controls popups.")
                        .accessibilityHint("All incomplete Apple Reminders are included. Eligibility only controls automatic reminders.")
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
        }
        .background(Color.clear)
        .onAppear {
            achievements.refreshMetrics()
            updateFocus(offersPlan: true)
        }
        .onReceive(
            Timer.publish(every: 30, on: .main, in: .common).autoconnect()
        ) { date in
            let isNewDay = !Calendar.autoupdatingCurrent.isDate(date, inSameDayAs: now)
            now = date
            updateFocus(offersPlan: isNewDay)
        }
        .onChange(of: presentationID) { _ in
            now = Date()
            updateFocus(offersPlan: true)
        }
        .onChange(of: health.hasReminderSnapshot) { updateFocus(offersPlan: $0) }
        .onChange(of: syncEngine.allTasks) { _ in FocusStore.shared.refreshPlan() }
        .onChange(of: achievements.metrics) { _ in FocusStore.shared.refreshHistory() }
    }

    /// Suggestions open only when Dashboard opens or a new day starts, not after each sync.
    private func updateFocus(offersPlan: Bool) {
        if offersPlan { FocusStore.shared.refreshHistory() }
        let hasNewPeriod = FocusStore.shared.refreshPlan()
        // Plan Today and Plan Week checklists are retired; the Plan window plans instead.
        if (offersPlan || hasNewPeriod) && !PlannerRetirement.oldFlowsRetired { FocusStore.shared.offerPlan() }
    }
}

/// Places Focus and the priority map side by side with equal heights when both have room.
/// Otherwise they stack, and a section with nothing to show gives the other the full width.
struct DashboardPairLayout: Layout {
    static let minimumColumnWidth: CGFloat = 440
    var spacing: CGFloat

    static func isSideBySide(width: CGFloat, spacing: CGFloat) -> Bool {
        width >= minimumColumnWidth * 2 + spacing
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        let column = (width - spacing) / 2
        let shown = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height > 0 }
        if subviews.count == 2, shown.allSatisfy({ $0 }), Self.isSideBySide(width: width, spacing: spacing) {
            let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
            return [CGRect(x: 0, y: 0, width: column, height: height),
                    CGRect(x: column + spacing, y: 0, width: column, height: height)]
        }
        var y: CGFloat = 0
        return subviews.map { subview in
            let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            defer { if height > 0 { y += height + spacing } }
            return CGRect(x: 0, y: y, width: width, height: height)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? Self.minimumColumnWidth
        return CGSize(width: width, height: frames(subviews, width: width).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }
}

private struct DashboardInformationCard: View {
    let title: String
    let icon: String
    let primaryText: String
    let secondaryLines: [String]
    var primaryListIDs: [String] = []
    var secondaryListIDs: [[String]] = []
    @ObservedObject private var listThemes = ListThemeStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .medium))
            if !primaryText.isEmpty {
                HStack(spacing: 6) {
                    colorDots(for: primaryListIDs)
                    Text(primaryText).bodyStyle()
                }
            }
            ForEach(Array(secondaryLines.enumerated()), id: \.offset) { index, line in
                HStack(spacing: 6) {
                    if secondaryListIDs.indices.contains(index) {
                        colorDots(for: secondaryListIDs[index])
                    }
                    Text(line).font(.system(size: 12)).foregroundColor(.textSecondary)
                }
                .dashboardEntrance(order: index + 1)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .background(WorkspaceSurface())
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }

    private func colorDots(for ids: [String]) -> some View {
        HStack(spacing: 3) {
            ForEach(ids, id: \.self) { id in
                Circle()
                    .fill(listThemes.colorHex(for: id).map(Color.init(hex:)) ?? .textSecondary)
                    .frame(width: 7, height: 7)
                    .help(listThemes.lists[id]?.title ?? id)
            }
        }
    }
}

private struct CurrentFocusStatCards: View {
    let metrics: AchievementMetrics

    var body: some View {
        AchievementStatCard(title: "Focus today", value: ListFocusReport.duration(metrics.todayFocusSeconds))
        AchievementStatCard(title: "Focus this week", value: ListFocusReport.duration(metrics.weekFocusSeconds))
    }
}

private struct AchievementStatCard: View {
    let title: String
    let value: String
    var detail = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.textSecondary)
            Text(value)
                .font(.system(size: 26, weight: .light))
                .monospacedDigit()
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceSurface())
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)")
        .accessibilityHint(detail)
        .help(detail)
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
        .background(WorkspaceSurface())
        .cornerRadius(12)
    }
}

enum AchievementPresentation {
    static func featuredRecords(from records: [AchievementRecord]) -> [AchievementRecord] {
        [AchievementMetric.completedTasks, .focusedHours, .completedLongTermTasks].compactMap { metric in
            records.filter { $0.metric == metric }.max {
                $0.value == $1.value ? $0.earnedAt < $1.earnedAt : $0.value < $1.value
            }
        }
    }

    static func label(for record: AchievementRecord) -> String {
        switch record.metric {
        case .completedTasks: return record.value == 1 ? "task completed" : "tasks completed"
        case .focusedHours: return record.value == 1 ? "hour of focus" : "hours of focus"
        case .completedLongTermTasks:
            return record.value == 1 ? "long-term task completed" : "long-term tasks completed"
        case .light: return record.title
        }
    }
}

/// Let the overview grow with expanded task details without reserving another full-width row.
struct AchievementOverviewLayout: Layout {
    private let spacing: CGFloat = 16

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 900
        guard subviews.count == 2 else { return .zero }
        let stacked = width < 620
        let chartWidth = stacked ? width : (width - spacing) * 0.7
        let awardsWidth = stacked ? width : (width - spacing) * 0.3
        let chart = subviews[0].sizeThatFits(ProposedViewSize(width: chartWidth, height: nil))
        let awards = subviews[1].sizeThatFits(ProposedViewSize(width: awardsWidth, height: nil))
        // Beside the chart, the second card takes the chart's height unless it can't shrink that far.
        let awardsMinimum = subviews[1].sizeThatFits(ProposedViewSize(width: awardsWidth, height: 0))
        return CGSize(width: width, height: stacked ? chart.height + spacing + awards.height : max(chart.height, awardsMinimum.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let stacked = bounds.width < 620
        let chartWidth = stacked ? bounds.width : (bounds.width - spacing) * 0.7
        let awardsWidth = stacked ? bounds.width : (bounds.width - spacing) * 0.3
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: chartWidth, height: nil))
        let chartHeight = subviews[0].sizeThatFits(ProposedViewSize(width: chartWidth, height: nil)).height
        let origin = stacked
            ? CGPoint(x: bounds.minX, y: bounds.minY + chartHeight + spacing)
            : CGPoint(x: bounds.minX + chartWidth + spacing, y: bounds.minY)
        // Beside the chart, the second card fills the row's height.
        subviews[1].place(at: origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: awardsWidth, height: stacked ? nil : bounds.height))
    }
}

struct AchievementsDashboardView: View {
    /// Tighter spacing, for the home window's Data page.
    var dense = false
    @ObservedObject private var store = AchievementStore.shared
    @ObservedObject private var statuses = CommitmentStatusStore.shared
    @Environment(\.usesCompactTaskRows) private var compact
    private let columns = [GridItem(.adaptive(minimum: 220), spacing: Spacing.md)]

    @ViewBuilder private var focusStatCards: some View {
        CurrentFocusStatCards(metrics: store.metrics)
        AchievementStatCard(
            title: "Total focus",
            value: ListFocusReport.duration(store.metrics.focusedSeconds),
            detail: "Next celebration at \(store.nextFocusedHourMilestone) hours"
        )
    }

    @ViewBuilder private var completionStatCards: some View {
        AchievementStatCard(
            title: "Tasks + Small To-Dos",
            value: "\(store.metrics.completedTasks)",
            detail: "Next celebration at \(store.nextTaskMilestone)"
        )
        // Replaces "Long-term tasks": what's on the must-be-done-by list now.
        AchievementStatCard(
            title: "Must be done by",
            value: "\(statuses.commitmentCount)",
            detail: statuses.commitmentCount == 1 ? "item on your list" : "items on your list"
        )
    }

    private var featuredRecords: [AchievementRecord] {
        AchievementPresentation.featuredRecords(from: store.records)
    }

    private var earlierRecords: [AchievementRecord] {
        let featuredIDs = Set(featuredRecords.map(\.id))
        return store.records.filter { $0.metric != .light && !featuredIDs.contains($0.id) }
    }

    private var lightRecords: [AchievementRecord] {
        store.records.filter { $0.metric == .light }
    }

    private var overview: some View {
        AchievementOverviewLayout {
            ListFocusReviewView()
            FocusDayFoldView()
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dense ? Spacing.md : Spacing.lg) {
                VStack(alignment: .leading, spacing: dense ? 2 : 8) {
                    Text("YOUR DATA")
                        .font(.system(size: 11, weight: .medium))
                        .tracking(1.7)
                        .foregroundColor(.primaryOrange)
                    Text("Look at what you’ve accomplished.")
                        .font(dense ? PlanStyle.display(24) : .system(size: 28, weight: .light))
                    Text("You showed up. You followed through. These wins are yours.")
                        .font(.system(size: 13))
                        .foregroundColor(.textSecondary)
                }
                .dashboardEntrance(order: 0, pop: false)

                Group {
                    if compact {
                        VStack(spacing: Spacing.md) {
                            HStack(alignment: .top, spacing: Spacing.md) { focusStatCards }
                            HStack(alignment: .top, spacing: Spacing.md) { completionStatCards }
                        }
                    } else {
                        HStack(alignment: .top, spacing: Spacing.md) { focusStatCards; completionStatCards }
                    }
                }
                .dashboardEntrance(order: 1, pop: false)

                overview

                if store.records.isEmpty {
                    VStack(spacing: Spacing.sm) {
                        Image(systemName: "trophy")
                            .font(.system(size: 38))
                            .foregroundColor(.primaryOrange)
                        Text("Your next achievement will appear here.").bodyStyle()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(dense ? Spacing.lg : Spacing.xxl)
                    .background(WorkspaceSurface())
                    .cornerRadius(12)
                } else {
                    HStack(alignment: .top, spacing: Spacing.lg) {
                        if !featuredRecords.isEmpty || !earlierRecords.isEmpty {
                            VStack(alignment: .leading, spacing: Spacing.md) {
                                Text("Milestones along the way")
                                    .font(.system(size: 15, weight: .medium))
                                LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.md) {
                                    // The highest of each kind leads, in its own color.
                                    ForEach(featuredRecords) { record in
                                        AchievementMilestoneCard(record: record, compact: true)
                                    }
                                    ForEach(earlierRecords) { record in
                                        AchievementRecordCard(record: record)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !lightRecords.isEmpty {
                            LightCelebrationDeck(records: lightRecords)
                        }
                    }
                    .dashboardEntrance(order: 2, pop: false)
                    Text("One step at a time. Look how far you’ve come.")
                        .font(.system(size: 12))
                        .foregroundColor(.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Spacing.sm)
                }
            }
            .padding(.horizontal, dense ? 22 : Spacing.xl)
            .padding(.top, dense ? 26 : Spacing.xl).padding(.bottom, dense ? 12 : Spacing.xl)
        }
        .background(Color.clear)
        .onAppear { store.refreshMetrics() }
    }
}

private struct AchievementCardFan: View {
    let records: [AchievementRecord]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: UUID?
    @State private var pinnedID: UUID?
    @FocusState private var focusedID: UUID?

    private var activeID: UUID? { hoveredID ?? focusedID ?? pinnedID }

    var body: some View {
        GeometryReader { geometry in
            let cardWidth = min(252, max(200, (geometry.size.width - 96) / 2.65))
            let spread = min(cardWidth * 0.79, max(0, (geometry.size.width - cardWidth - 96) / CGFloat(max(records.count - 1, 1))))
            ZStack {
                ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                    let slot = CGFloat(index) - CGFloat(records.count - 1) / 2
                    let isActive = activeID == record.id
                    Button {
                        pinnedID = pinnedID == record.id ? nil : record.id
                    } label: {
                        AchievementMilestoneCard(record: record, isActive: isActive)
                            .frame(width: cardWidth, height: 324)
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering { hoveredID = record.id }
                        else if hoveredID == record.id { hoveredID = nil }
                    }
                    .focused($focusedID, equals: record.id)
                    .accessibilityLabel("\(record.value.formatted(.number.precision(.fractionLength(0)))) \(AchievementPresentation.label(for: record)), earned \(record.earnedAt.formatted(date: .abbreviated, time: .omitted))")
                    .accessibilityValue(pinnedID == record.id ? "Highlighted" : "")
                    .scaleEffect(isActive && !reduceMotion ? 1.065 : 1)
                    .rotationEffect(.degrees(isActive ? 0 : Double(slot) * 10), anchor: UnitPoint(x: 0.5, y: 0.9))
                    .offset(x: slot * spread, y: isActive && !reduceMotion ? -28 : abs(slot) * 19)
                    .brightness(activeID != nil && !isActive ? -0.07 : 0)
                    .position(x: geometry.size.width / 2, y: 220)
                    .zIndex(isActive ? 20 : (slot == 0 ? 3 : Double(index)))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.85), value: activeID)
        }
        .frame(height: 436)
        .onExitCommand {
            hoveredID = nil
            focusedID = nil
            pinnedID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hoveredID = nil
            focusedID = nil
        }
    }
}

private struct AchievementMilestoneCard: View {
    let record: AchievementRecord
    var isActive = false
    var compact = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var shinePosition: CGFloat = -1

    private var isHighlighted: Bool { isActive || isHovered }

    private var accent: Color {
        switch record.metric {
        case .completedTasks: return Color(hex: colorScheme == .dark ? "#E9C783" : "#926522")
        case .focusedHours: return Color(hex: colorScheme == .dark ? "#97D7B5" : "#42785A")
        case .completedLongTermTasks: return Color(hex: colorScheme == .dark ? "#ADC7F3" : "#527AAA")
        case .light: return .primaryBlue
        }
    }

    private var headline: String {
        switch record.metric {
        case .completedTasks: return "Made it happen"
        case .focusedHours: return "Time well spent"
        case .completedLongTermTasks: return "Went the distance"
        case .light: return record.title
        }
    }

    var body: some View {
        if compact {
            compactContent
        } else {
            fullContent
        }
    }

    private var compactContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(headline)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                Image(systemName: "trophy")
            }
            .foregroundColor(accent)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(record.value.formatted(.number.precision(.fractionLength(0))))
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(accent)
                Text(AchievementPresentation.label(for: record))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(record.earnedAt.formatted(date: .abbreviated, time: .omitted))
                .font(.system(size: 11))
                .foregroundColor(.textSecondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .leading)
        .background(WorkspaceSurface())
        .overlay { shine }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(accent.opacity(isHovered ? 0.30 : 0.12), lineWidth: 0.5))
        .shadow(color: accent.opacity(isHovered ? 0.16 : 0), radius: 12, y: 5)
        .scaleEffect(isHovered && !reduceMotion ? 1.02 : 1)
        .offset(y: isHovered && !reduceMotion ? -3 : 0)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.85), value: isHovered)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onHover { isHovered = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isHovered = false
        }
        .accessibilityElement(children: .combine)
    }

    private var fullContent: some View {
        VStack(spacing: 0) {
            HStack {
                Text(headline)
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Image(systemName: "sparkles")
                    .font(.system(size: 13))
            }
            .foregroundColor(accent)

            Image(systemName: "trophy")
                .font(.system(size: 23))
                .foregroundColor(accent)
                .frame(width: 48, height: 48)
                .background(accent.opacity(0.08), in: Circle())
                .overlay(Circle().stroke(accent.opacity(0.6)))
                .padding(.top, 21)
                .padding(.bottom, 10)

            Text(record.value.formatted(.number.precision(.fractionLength(0))))
                .font(.system(size: 72, weight: .light))
                .tracking(-4)
                .foregroundColor(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(AchievementPresentation.label(for: record))
                .font(.system(size: 15, weight: .semibold))
                .multilineTextAlignment(.center)
                .frame(height: 42)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: "checkmark")
                    .foregroundColor(accent)
                Text("Earned \(record.earnedAt.formatted(date: .abbreviated, time: .omitted))")
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 11))
            .lineLimit(1)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WorkspaceSurface()
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 17)
                        .fill(LinearGradient(colors: [accent.opacity(0.12), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .stroke(accent.opacity(0.12))
                .padding(7)
                .allowsHitTesting(false)
        }
        .overlay { shine }
        .clipShape(RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(accent.opacity(isActive ? 0.30 : 0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.16 : 0.05), radius: isActive ? 12 : 8, y: isActive ? 6 : 3)
        .shadow(color: accent.opacity(isActive ? 0.12 : 0), radius: 18)
    }

    private var shine: some View {
        GeometryReader { geometry in
            if isHighlighted && !reduceMotion {
                Rectangle()
                    .fill(LinearGradient(colors: [.clear, .white.opacity(0.22), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 90, height: geometry.size.height * 2)
                    .rotationEffect(.degrees(-22))
                    .offset(x: shinePosition * geometry.size.width * 1.6, y: -geometry.size.height / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: isHighlighted && !reduceMotion) {
            var reset = Transaction()
            reset.disablesAnimations = true
            withTransaction(reset) { shinePosition = -1 }
            guard isHighlighted, !reduceMotion else { return }
            do { try await Task.sleep(nanoseconds: 40_000_000) }
            catch { return }
            withAnimation(.easeOut(duration: 0.95)) { shinePosition = 1 }
        }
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
                        .font(.system(size: 14, weight: .medium))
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
            if !compact && record.metric == .light {
                Text(record.title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(2)
            }
            if record.metric == .light {
                Text(record.detail)
                    .captionStyle()
                    .lineLimit(2)
            } else {
                Text(record.value.formatted(.number.precision(.fractionLength(0))))
                    .font(.system(size: 40, weight: .light))
                    .foregroundColor(.primaryOrange)
                Text(AchievementPresentation.label(for: record))
                    .font(.system(size: 13, weight: .medium))
            }
            Spacer(minLength: 4)
            Text(record.earnedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11))
                .foregroundColor(.textSecondary)
        }
        .padding(compact ? 12 : Spacing.md)
        .frame(maxWidth: .infinity, minHeight: compact ? 104 : 140, alignment: .topLeading)
        .background(WorkspaceSurface())
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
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
                        WorkspaceSurface()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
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

struct DashboardTaskEdit {
    var task: TaskItem
    private var savedTask: TaskItem
    private(set) var isExpanded = false
    private(set) var saveError: String?

    init(task: TaskItem, initiallyExpanded: Bool = false) {
        let normalized = TaskRanker.shared.normalizedTask(task)
        self.task = normalized
        self.savedTask = normalized
        self.isExpanded = initiallyExpanded
    }

    var preparedTask: TaskItem {
        var updated = TaskRanker.shared.normalizedTask(task)
        updated.dueDateHasTime = updated.dueDate != nil && updated.dueDateHasTime
        updated.reminderMinutesPrior = TaskItem.normalizedMinutesPrior(
            updated.reminderMinutesPrior, hasDueDateAndTime: updated.dueDateHasTime
        )
        return updated
    }

    var hasChanges: Bool { preparedTask != savedTask }

    /// The edited position, or nil when it matches the saved one.
    var unsavedAssessment: PriorityAssessment? {
        task.priorityAssessment == savedTask.priorityAssessment ? nil : task.priorityAssessment
    }

    mutating func resetAssessment() {
        task.priorityAssessment = savedTask.priorityAssessment
        task.priority = savedTask.priority
    }

    mutating func receive(_ latest: TaskItem) {
        // Merge live updates into untouched fields without replacing an unsaved edit.
        var draft = TaskFieldDraft(savedTask)
        draft.edited = task
        savedTask = TaskRanker.shared.normalizedTask(latest)
        task = draft.merging(into: savedTask)
        if !hasChanges { saveError = nil }
    }

    static func applyingEdits(_ edited: TaskItem, to latest: TaskItem) -> TaskItem {
        // Keep synced titles, list associations and notes; this editor only owns these fields.
        var updated = latest
        updated.priority = edited.priority
        updated.category = edited.category
        updated.priorityAssessment = edited.priorityAssessment
        updated.durationMinutes = edited.durationMinutes
        updated.difficulty = edited.difficulty
        updated.progress = edited.progress
        updated.dueDate = edited.dueDate
        updated.dueDateHasTime = edited.dueDateHasTime
        updated.reminderMinutesPrior = edited.reminderMinutesPrior
        return updated
    }

    @discardableResult
    mutating func saveChanges(using save: (TaskItem) -> Bool) -> Bool {
        guard hasChanges else {
            saveError = nil
            return true
        }
        let updated = preparedTask
        guard save(updated) else {
            saveError = "Changes could not be saved. Your edits are still open; please try again."
            return false
        }
        task = updated
        savedTask = updated
        saveError = nil
        return true
    }

    mutating func toggleExpanded(using save: (TaskItem) -> Bool) {
        if isExpanded && !saveChanges(using: save) { return }
        isExpanded.toggle()
    }
}

/// Only planning rows expose the precise "Choose time" action to assistive technology.
struct PlanningChooseTimeAction: ViewModifier {
    let onChooseTime: (() -> Void)?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let onChooseTime {
            content.accessibilityAction(named: Text("Choose time"), onChooseTime)
                .contextMenu { Button("Choose time…", action: onChooseTime) }
        } else {
            content
        }
    }
}

/// Calendar actions remain visible even when task details are collapsed.
struct PlanningTaskButton: View {
    let task: TaskItem
    let onChooseTime: (TaskItem) -> Void

    var body: some View {
        Button { onChooseTime(task) } label: {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 15)).frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundColor(.primaryBlue)
        .help("Choose a planned date and time")
        .accessibilityLabel("Schedule \(task.title)")
        .accessibilityIdentifier("calendar-schedule-\(task.id)")
    }
}

/// Planning sources must not also advertise hierarchy drop targets.
struct TaskHierarchyDropTarget: ViewModifier {
    let enabled: Bool
    let receive: ([NSItemProvider]) -> Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.onDrop(of: [.text], isTargeted: nil, perform: receive) }
        else { content }
    }
}

struct DashboardTaskRow: View {
    enum Presentation { case dashboard, deadlines }
    let task: TaskItem
    private let presentation: Presentation
    /// When set, this row is a planning source: it drags a plan payload onto the
    /// Calendar grid and offers the precise "Choose time" action for itself and its steps.
    private let onChooseTime: ((TaskItem) -> Void)?
    /// Called after the details close and any edits are saved.
    private let onCollapse: (() -> Void)?
    /// Set only for details opened from Dashboard's priority map.
    private let mapLink: DashboardTaskMapLink?
    @Environment(\.usesCompactTaskRows) private var compact
    @Environment(\.listTheme) private var theme
    @ObservedObject private var longTermStore = LongTermStore.shared
    @ObservedObject private var miniProgress = MiniProgressController.shared
    @ObservedObject private var sync = ReminderSyncEngine.shared
    @ObservedObject private var planningManager: DailyPlanManager
    @State private var editor: DashboardTaskEdit
    @State private var secondary: Secondary?
    @State private var showsNoteEditor = false
    @State private var showsOlderNotes = false
    @State private var stepAddRequest = 0
    @State private var noteText = ""
    @State private var noteID = UUID()
    @State private var actionError: String?
    @State private var didSave = false
    private enum Secondary { case priority, settings, goal, reminder }

    init(task: TaskItem, initiallyExpanded: Bool = false, presentation: Presentation = .dashboard,
         onChooseTime: ((TaskItem) -> Void)? = nil, planningManager: DailyPlanManager = .shared,
         onCollapse: (() -> Void)? = nil, mapLink: DashboardTaskMapLink? = nil) {
        self.task = task
        self.onCollapse = onCollapse
        self.mapLink = mapLink
        self.presentation = presentation
        self.onChooseTime = onChooseTime
        self.planningManager = planningManager
        _editor = State(initialValue: DashboardTaskEdit(task: task, initiallyExpanded: initiallyExpanded))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 4) {
                if onChooseTime != nil {
                    taskHeading
                        .contentShape(Rectangle())
                        .onDrag { NSItemProvider(object: (CalendarTaskDragPayload.plan + task.id) as NSString) }
                        .onTapGesture(perform: toggleDetails)
                        .accessibilityIdentifier("calendar-task-drag-\(task.id)")
                    Button(action: toggleDetails) { disclosureIcon }
                        .buttonStyle(.plain)
                        .help(editor.isExpanded ? "Hide task details" : "Edit task details")
                        .accessibilityLabel("Details for \(task.title)")
                        .accessibilityValue(editor.isExpanded ? "Details expanded" : "Details collapsed")
                        .accessibilityIdentifier("dashboard-task-details-\(task.id)")
                } else {
                    Button(action: toggleDetails) {
                        HStack(spacing: 8) { taskHeading; disclosureIcon }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundColor(.textPrimary)
                    .help(editor.isExpanded ? "Hide task details" : "Edit task details")
                    .accessibilityLabel(task.title)
                    .accessibilityValue(editor.isExpanded ? "Details expanded" : "Details collapsed")
                    .accessibilityIdentifier("dashboard-task-details-\(task.id)")
                }
                CommitmentMarker(task: task)
                if let onChooseTime { PlanningTaskButton(task: task, onChooseTime: onChooseTime) }
                FocusMenu(taskID: task.id, title: task.title)
            }
            if onChooseTime != nil {
                if let date = TaskHierarchyRules.rankingTask(task).dueDate,
                   date < (task.dueDate ?? .distantFuture) {
                    Text("Step due \(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                }
                if let planned = planningManager.nextPlannedBlock(for: task.id) {
                    Text("Planned \(planned.startDate.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 10)).foregroundColor(.primaryBlue)
                        .accessibilityIdentifier("calendar-planned-\(task.id)")
                }
            }

            if editor.isExpanded {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        if presentation == .dashboard { priorityMap }
                        routineFields
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        if presentation == .dashboard { priorityMap }
                        routineFields
                    }
                }
                .zIndex(100)
                if task.hierarchy?.parentID == nil,
                   stepAddRequest > 0 || sync.task(withID: task.id)?.steps.isEmpty == false {
                    TaskStepsView(parentID: task.id, addRequest: stepAddRequest,
                        onChooseTime: onChooseTime, planningManager: planningManager)
                }
                notes
                if showsNoteEditor {
                    HStack(spacing: 4) {
                        TextField("Add a progress note…", text: $noteText, axis: .vertical)
                            .lineLimit(1...4).textFieldStyle(.roundedBorder)
                            .onSubmit { saveNote() }
                        Button(action: saveNote) { Image(systemName: "arrow.up.circle.fill") }
                            .buttonStyle(.plain).help("Save note")
                            .accessibilityLabel("Save progress note")
                            .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                actionRow
                secondaryEditor
                if let error = editor.saveError ?? actionError {
                    HStack(alignment: .top) {
                        Text(error).foregroundColor(.primaryRed).fixedSize(horizontal: false, vertical: true)
                        if editor.saveError != nil || !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Retry") {
                                if !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { saveNote() }
                                else { _ = saveEdits() }
                            }
                        }
                    }
                    .font(.system(size: 11))
                }
            } else if let note = task.progressNotes.last {
                notePreview(note)
            }
        }
        .padding(10)
        .listThemeSurface(.inner, radius: 9)
        .modifier(TaskRowContextMenu(task: task, onChooseTime: onChooseTime.map { choose in { choose(task) } }))
        .onDrag {
            NSItemProvider(object: ((onChooseTime == nil ? "taskreminder-task:" : CalendarTaskDragPayload.plan) + task.id) as NSString)
        }
        .modifier(TaskHierarchyDropTarget(enabled: onChooseTime == nil) { providers in
            return TaskStepsView.readTask(providers) { childID in
                actionError = sync.attachStep(childID, to: task.id) ? nil : sync.lastSyncError
            }
        })
        .onChange(of: task) { editor.receive($0) }
        .modifier(DashboardTaskMapSync(link: mapLink, editor: $editor, hasUnfinishedEdits: hasUnfinishedEdits))
        .task(id: didSave) {
            guard didSave else { return }
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            didSave = false
        }
    }

    /// Open tools and steps can hold their own edits, so the map also keeps these details open.
    private var hasUnfinishedEdits: Bool {
        editor.hasChanges || !noteText.isEmpty || showsNoteEditor || secondary != nil || stepAddRequest > 0 || !task.steps.isEmpty
    }

    private var taskHeading: some View {
        HStack(spacing: 8) {
            Image(systemName: editor.task.priority.sfSymbolName)
                .foregroundColor(priorityColor).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.system(size: 13, weight: .regular))
                    .lineLimit(editor.isExpanded ? 3 : onChooseTime != nil || compact ? 2 : 1)
                if let parent = task.hierarchy?.parentTitle, task.hierarchy?.parentID != nil {
                    Text("↳ \(parent)").font(.system(size: 10)).foregroundColor(.textSecondary).lineLimit(1)
                } else if let current = sync.task(withID: task.id), !current.steps.isEmpty, !editor.isExpanded {
                    Text("\(current.stepSummary) · \(current.nextStep.map { "Next: " + $0.title } ?? "Ready to finish")")
                        .font(.system(size: 10)).foregroundColor(.primaryBlue).lineLimit(1)
                }
                if !editor.isExpanded {
                    Group {
                        if compact {
                            ViewThatFits(in: .horizontal) {
                                summaryLine
                                VStack(alignment: .leading, spacing: 2) {
                                    if let date = editor.task.dueDate { compactDueDate(date) }
                                    HStack(spacing: 5) { durationAndProgress }
                                }
                            }
                        } else { summaryLine }
                    }
                    .font(.system(size: 11)).foregroundColor(.textSecondary)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var summaryLine: some View {
        HStack(spacing: 5) {
            if let date = editor.task.dueDate {
                Text(date.formatted(date: .abbreviated, time: editor.task.dueDateHasTime ? .shortened : .omitted))
                    .foregroundColor(dueDateColor)
                Text("·")
            }
            durationAndProgress
        }
    }

    @ViewBuilder private var durationAndProgress: some View {
        Text(HoverWheelRules.durationTitle(minutes: editor.task.durationMinutes))
        Text("·")
        Text("\(Int(editor.task.progress * 100))%").foregroundColor(.primaryGreen)
    }

    /// Leaves out the current year so the time stays visible.
    private func compactDueDate(_ date: Date) -> some View {
        var format = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if !Calendar.autoupdatingCurrent.isDate(date, equalTo: Date(), toGranularity: .year) { format = format.year() }
        if editor.task.dueDateHasTime { format = format.hour().minute() }
        return Text(date.formatted(format)).foregroundColor(dueDateColor)
    }

    private var dueDateColor: Color {
        DeadlineColumnRules.isOverdue(editor.task, now: Date()) ? .primaryRed : .textSecondary
    }

    private var disclosureIcon: some View {
        Image(systemName: editor.isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle")
            .font(.system(size: 19)).foregroundColor(theme?.accent ?? .accentColor)
    }

    private func toggleDetails() {
        if editor.isExpanded, !saveEdits() { return }
        editor.toggleExpanded(using: persistEdits)
        if !editor.isExpanded { onCollapse?() }
    }

    private var priorityMap: some View {
        PriorityMapView(assessment: $editor.task.priorityAssessment, presentation: .compact)
            .onChange(of: editor.task.priorityAssessment) { if let value = $0 { editor.task.priority = value.priority } }
    }

    private var routineFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) { dateFields; durationField(alignment: .trailing) }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) { dateFields }
                    durationField(alignment: .leading)
                }
            }
            .zIndex(100)
            HStack(spacing: 6) {
                Slider(value: $editor.task.progress, in: 0...1)
                .tint(.primaryGreen).frame(minWidth: 65)
                .accessibilityLabel("Task progress")
                .accessibilityValue("\(Int(editor.task.progress * 100)) percent")
                .accessibilityIdentifier("task-progress-\(task.id)")
                Text("\(Int(editor.task.progress * 100))%")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundColor(.primaryGreen).frame(width: 32, alignment: .trailing)
            }
        }
    }

    @ViewBuilder private var dateFields: some View {
        if let date = editor.task.dueDate {
            CompactHoverDateWheel(date: Binding(get: { editor.task.dueDate ?? date }, set: {
                editor.task.dueDate = DueDateEditorRules.selectingDate($0,
                    existingDueDate: editor.task.dueDate, hasSpecificTime: editor.task.dueDateHasTime, calendar: .autoupdatingCurrent)
            }), compactWidth: 84, accessibilityLabel: "Task due date",
                compactTitle: date.formatted(.dateTime.month(.abbreviated).day()), panelAlignment: .leading)
                .help(date.formatted(date: .complete, time: .omitted))
            if editor.task.dueDateHasTime {
                CompactHoverTimeWheel(date: Binding(get: { editor.task.dueDate ?? date },
                    set: { editor.task.dueDate = $0 }), compactWidth: 88, accessibilityLabel: "Task due time")
            }
        } else {
            Button { editor.task.dueDate = DueDateEditorRules.defaultDueDate(referenceDate: Date(), calendar: .autoupdatingCurrent) } label: {
                Label("No date", systemImage: "calendar")
            }
            .buttonStyle(.borderless).font(.system(size: 11))
            .help("Add a due date")
        }
    }

    @ViewBuilder private func durationField(alignment: Alignment) -> some View {
        if editor.task.steps.isEmpty {
            CompactHoverDurationWheel(totalMinutes: $editor.task.durationMinutes,
                minimumMinutes: 5, maximumMinutes: 480, compactWidth: 84,
                labelStyle: .duration, accessibilityLabel: "Task duration", panelAlignment: alignment)
        } else {
            TaskDurationSummary(task: editor.task)
        }
    }

    @ViewBuilder private var notes: some View {
        if let latest = task.progressNotes.last {
            notePreview(latest)
            if task.progressNotes.count > 1 {
                Button(showsOlderNotes ? "Hide earlier notes" : "\(task.progressNotes.count - 1) earlier notes") {
                    showsOlderNotes.toggle()
                }
                .buttonStyle(.plain).font(.system(size: 10)).foregroundColor(.textSecondary)
                if showsOlderNotes {
                    ForEach(task.progressNotes.dropLast().reversed()) { note in notePreview(note) }
                }
            }
        }
    }

    private func notePreview(_ note: ProgressSegment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "text.bubble").accessibilityHidden(true)
            Text(note.note).lineLimit(showsOlderNotes ? nil : 2)
            Spacer(minLength: 0)
            Text(note.timestamp, style: .date).font(.system(size: 9))
        }
        .font(.system(size: 11)).foregroundColor(.textSecondary)
    }

    private var actionRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                taskActionButtons.fixedSize()
                Spacer(minLength: 0)
                saveActionButtons.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                taskActionButtons
                HStack { Spacer(minLength: 0); saveActionButtons }
            }
        }
        .buttonStyle(.borderless).font(.system(size: 11))
    }

    private var taskActionButtons: some View {
        HStack(spacing: 4) {
            Button {
                guard prepareForAction(), let latest = currentTask else { return }
                let accepted: Bool
                if miniProgress.activeItem(for: task.id) != nil {
                    accepted = miniProgress.togglePause(id: task.id)
                } else { accepted = TaskScheduler.shared.startTask(latest) }
                actionError = accepted ? nil : "Could not start or pause the task. Try again."
            } label: {
                let active = miniProgress.activeItem(for: task.id)
                Label(active == nil ? "Start" : active!.isPaused ? "Resume" : "Pause",
                    systemImage: active != nil && active?.isPaused == false ? "pause.fill" : "play.fill")
            }
            .accessibilityIdentifier("task-start-\(task.id)")
            Button {
                guard prepareForAction(), let latest = currentTask else { return }
                actionError = TaskScheduler.shared.completeTask(latest) ? nil
                    : sync.lastSyncError ?? "Could not complete the task. Try again."
            } label: { Image(systemName: "checkmark.circle") }
                .help("Mark complete").accessibilityLabel("Mark complete")
                .accessibilityIdentifier("deadline-task-complete-\(task.id)")
            Button { showsNoteEditor.toggle() } label: { Image(systemName: "square.and.pencil") }
                .help("Add progress note").accessibilityLabel("Add progress note")
            if task.hierarchy?.parentID == nil && sync.task(withID: task.id)?.steps.isEmpty != false {
                AddTaskStepsButton(parentID: task.id) { stepAddRequest += 1 }
            }
        }
    }

    private var saveActionButtons: some View {
        HStack(spacing: 4) {
            if editor.saveError == nil && didSave && !editor.hasChanges {
                Text("Saved")
                    .font(.system(size: 9)).foregroundColor(.textSecondary)
            }
            if mapLink != nil, editor.unsavedAssessment != nil {
                Button("Reset position") { editor.resetAssessment() }
                    .help("Return to the saved position")
                    .accessibilityIdentifier("priority-graph-reset-\(task.id)")
            }
            Button("Save") { _ = saveEdits() }
                .disabled(!editor.hasChanges)
                .help("Save task changes")
                .accessibilityIdentifier("task-save-\(task.id)")
            Menu {
                if let onChooseTime {
                    Button("Choose time…") { onChooseTime(task) }
                    Divider()
                }
                if task.hierarchy?.parentID != nil {
                    Button("Make standalone") { actionError = sync.detachStep(task.id) ? nil : sync.lastSyncError }
                }
                Menu("Move under task") {
                    ForEach(sync.topLevelTasks.filter { $0.id != task.id && $0.hierarchy?.parentID == nil }) { parent in
                        Button(parent.title) { actionError = sync.attachStep(task.id, to: parent.id) ? nil : sync.lastSyncError }
                    }
                }
                Divider()
                if presentation == .deadlines && task.hierarchy?.parentID == nil {
                    Button("Adjust priority") { toggleSecondary(.priority) }
                }
                if editor.task.priorityAssessment == nil && task.hierarchy?.parentID == nil {
                    Picker("Priority", selection: $editor.task.priority) {
                        ForEach(editor.task.category.allowedPriorities, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }
                Button("Task settings") { toggleSecondary(.settings) }
                if task.hierarchy?.parentID == nil {
                    Button(longTermPlan == nil ? "Make long-term goal" : "Edit long-term goal") { toggleSecondary(.goal) }
                }
                Divider()
                Button(editor.task.dueDateHasTime ? "Make all day" : "Set due time") {
                    if editor.task.dueDate == nil { editor.task.dueDate = DueDateEditorRules.defaultDueDate(referenceDate: Date(), calendar: .autoupdatingCurrent) }
                    editor.task.dueDateHasTime.toggle()
                    if editor.task.dueDateHasTime, let date = editor.task.dueDate {
                        editor.task.dueDate = DueDateEditorRules.selectingDate(date, existingDueDate: nil,
                            hasSpecificTime: true, calendar: .autoupdatingCurrent)
                    }
                }
                if editor.task.dueDateHasTime {
                    Button("Reminder lead time") { toggleSecondary(.reminder) }
                }
                if editor.task.dueDate != nil {
                    Button("Remove due date") { editor.task.dueDate = nil }
                }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).fixedSize().help("More task options")
            .accessibilityLabel("More task options")
        }
    }

    @ViewBuilder private var secondaryEditor: some View {
        switch secondary {
        case .priority: priorityMap
        case .settings:
            HStack(spacing: 8) {
                if task.hierarchy?.parentID == nil {
                Picker("Type", selection: $editor.task.category) {
                    ForEach(TaskCategory.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 140)
                }
                CompactHoverWheelPicker(selection: $editor.task.difficulty,
                    options: (1...10).map { HoverWheelOption(value: $0, title: "D\($0)") },
                    compactWidth: 60, accessibilityLabel: "Difficulty", panelAlignment: .trailing)
            }
            .font(.system(size: 11))
            .onChange(of: editor.task.category) { category in
                if editor.task.priorityAssessment == nil, !category.allowedPriorities.contains(editor.task.priority) {
                    editor.task.priority = .medium
                }
            }
        case .goal:
            DashboardLongTermGoalEditor(task: editor.preparedTask, plan: longTermPlan) { secondary = nil }
        case .reminder:
            if editor.task.dueDateHasTime {
                HStack {
                    Text("Remind before").font(.system(size: 11))
                    CompactHoverDurationWheel(totalMinutes: Binding(
                        get: { editor.task.reminderMinutesPrior ?? 0 },
                        set: { editor.task.reminderMinutesPrior = $0 }),
                        compactWidth: 116, accessibilityLabel: "Reminder lead time", panelAlignment: .trailing)
                }
            }
        case nil: EmptyView()
        }
    }

    private func toggleSecondary(_ value: Secondary) {
        secondary = secondary == value ? nil : value
    }

    private var currentTask: TaskItem? { sync.task(withID: task.id) }
    private var longTermPlan: LongTermPlan? { longTermStore.plans.first { $0.reminderID == task.reminderID } }

    @discardableResult private func saveEdits() -> Bool {
        guard editor.hasChanges else { return true }
        guard let latest = currentTask else { return false }
        editor.receive(latest)
        let accepted = editor.saveChanges(using: persistEdits)
        if accepted { didSave = true; actionError = nil }
        return accepted
    }

    private func persistEdits(_ edited: TaskItem) -> Bool {
        guard let latest = currentTask else { return false }
        let updated = DashboardTaskEdit.applyingEdits(edited, to: latest)
        if updated.progress != latest.progress { return TaskScheduler.shared.updateTask(updated, status: latest.status) }
        return ReminderSyncEngine.shared.updateTask(updated, status: latest.status)
    }

    private func prepareForAction() -> Bool {
        guard saveEdits() else { return false }
        if !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { saveNote() }
        return noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveNote() {
        let text = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, saveEdits(), var latest = currentTask else { return }
        var note = ProgressSegment(timestamp: Date(), progress: latest.progress, note: text)
        note.id = noteID
        latest.mergeProgressNotes([note])
        guard ReminderSyncEngine.shared.updateTask(latest, status: latest.status) else {
            actionError = "Could not save the note. Your text is kept; retry to save it."
            return
        }
        noteText = ""; noteID = UUID(); showsNoteEditor = false; actionError = nil; didSave = true
    }

    private var priorityColor: Color {
        switch editor.task.priority {
        case .high: return .primaryRed
        case .medium: return .primaryOrange
        case .low: return .primaryYellow
        }
    }
}

private struct DashboardLongTermGoalEditor: View {
    let task: TaskItem
    let plan: LongTermPlan?

    let onClose: () -> Void
    @State private var draft: LongTermPlanDraft
    @State private var saveError: String?

    init(task: TaskItem, plan: LongTermPlan?, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.task = task
        self.plan = plan
        _draft = State(initialValue: plan.map {
            LongTermPlanDraft(
                horizonKind: $0.horizonKind,
                horizonDate: $0.horizonDate,
                desiredAnchorsPerWeek: $0.desiredAnchorsPerWeek,
                minimumFocusMinutes: $0.minimumFocusMinutes,
                outcomeMode: $0.outcomeMode
            )
        } ?? LongTermPlanDraft(
            horizonDate: Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text(plan == nil ? "Make Long-Term Goal" : "Edit Long-Term Goal")
                .font(.system(size: 12, weight: .semibold))

            Picker("Planning horizon", selection: $draft.horizonKind) {
                Text("Target Date").tag(LongTermHorizonKind.targetDate)
                Text("Review Date").tag(LongTermHorizonKind.reviewDate)
            }
            .pickerStyle(.segmented)
            HStack {
                Text(draft.horizonKind == .targetDate ? "Target Date" : "Review Date")
                Spacer()
                CompactHoverDateWheel(date: $draft.horizonDate, compactWidth: 106, accessibilityLabel: "Goal horizon date")
            }
            .zIndex(200)
            HStack {
                Text("Anchors each week")
                Spacer()
                CompactHoverWheelPicker(selection: $draft.desiredAnchorsPerWeek,
                    options: (1...7).map { HoverWheelOption(value: $0, title: "\($0)") },
                    compactWidth: 50, accessibilityLabel: "Anchors each week", panelAlignment: .trailing)
            }
            .zIndex(190)
            HStack {
                Text("Valid focus")
                Spacer()
                CompactHoverDurationWheel(totalMinutes: $draft.minimumFocusMinutes,
                    minimumMinutes: 5, maximumMinutes: 120, compactWidth: 96,
                    labelStyle: .duration, accessibilityLabel: "Minimum valid focus duration", panelAlignment: .trailing)
            }
            .zIndex(180)
            Picker("Progress evidence", selection: $draft.outcomeMode) {
                Text("Percentage growth").tag(LongTermOutcomeMode.percentage)
                Text("Written milestone").tag(LongTermOutcomeMode.milestone)
            }
            .pickerStyle(.segmented)

            if let saveError {
                Text(saveError).foregroundColor(.primaryRed).captionStyle()
            }
            HStack {
                Spacer()
                Button("Cancel") { onClose() }
                Button("Save Goal") {
                    guard let latest = ReminderSyncEngine.shared.allTasks.first(where: { $0.id == task.id }) else {
                        saveError = "This task is no longer available."
                        return
                    }
                    if ReminderSyncEngine.shared.updateTask(
                        latest, status: latest.status, longTermDraft: draft
                    ) {
                        onClose()
                    } else {
                        saveError = ReminderSyncEngine.shared.lastSyncError
                            ?? "The goal could not be saved locally. Try again."
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .font(.system(size: 11))
    }
}
