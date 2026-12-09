import SwiftUI
import AppKit

final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct MiniProgressPetTaskSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let progress: Double
    let elapsedTime: TimeInterval
    let isPaused: Bool
    let estimatedMinutes: Int
    let type: MiniItemType
    let reminderListIdentifier: String?
    let focusTimer: FocusTimerState?

    init(item: MiniProgressItem) {
        id = item.id
        title = item.title
        progress = min(max(item.progress, 0), 1)
        elapsedTime = max(0, item.elapsedTime)
        isPaused = item.isPaused
        estimatedMinutes = item.estimatedMinutes
        type = item.type
        reminderListIdentifier = item.reminderListIdentifier
        focusTimer = item.focusTimer
    }

    var timerDescription: String {
        if let clock = focusTimer {
            return "\(clock.phase.isRunning && isPaused ? "Paused" : clock.phase.title) · \(timeLabel) remaining"
        }
        let estimate = TimeInterval(estimatedMinutes * 60)
        let remaining = estimate - elapsedTime
        let suffix = estimatedMinutes > 0
            ? " · \(remaining >= 0 ? "estimate remaining" : "over estimate") \(MiniProgressPetState.formatTime(abs(remaining)))" : ""
        return "\(MiniProgressPetState.formatTime(elapsedTime)) elapsed" + suffix
    }

    var ringProgress: Double { focusTimer?.phaseProgress ?? progress }
    var timeLabel: String { MiniProgressPetState.formatTime(focusTimer?.remaining ?? elapsedTime) }

    var isOvertime: Bool {
        focusTimer == nil && estimatedMinutes > 0 && elapsedTime > TimeInterval(estimatedMinutes * 60)
    }
}

struct MiniProgressPetState: Equatable {
    var tasks: [MiniProgressPetTaskSummary]

    static let empty = MiniProgressPetState(tasks: [])

    init(items: [MiniProgressItem]) {
        tasks = Array(items.prefix(3)).map(MiniProgressPetTaskSummary.init)
    }

    init(tasks: [MiniProgressPetTaskSummary]) {
        self.tasks = Array(tasks.prefix(3))
    }

    var timerAlertID: UUID? { tasks.compactMap { $0.focusTimer?.alertID }.first }
    var isOnBreak: Bool { tasks.contains { $0.focusTimer?.phase == .rest && !$0.isPaused } }
    var taskCount: Int { tasks.count }
    var hasRunningTask: Bool { tasks.contains { !$0.isPaused && ($0.focusTimer?.phase.isRunning ?? true) } }
    var allTasksPaused: Bool { !tasks.isEmpty && tasks.allSatisfy(\.isPaused) }
    var hasOvertimeTask: Bool { tasks.contains { $0.isOvertime } }

    var accessibilitySummary: String {
        guard !tasks.isEmpty else { return "No active tasks" }
        return tasks.map { task in
            let paused = task.focusTimer == nil && task.isPaused ? ", paused" : ""
            return "\(task.title), \(task.timerDescription), \(Int(task.progress * 100)) percent\(paused)"
        }.joined(separator: "\n")
    }

    static func formatTime(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%02d:%02d", minutes, remainder)
    }
}

final class MiniProgressPetViewModel: ObservableObject {
    @Published var state: MiniProgressPetState = .empty
    @Published var isSelectorVisible = false
    @Published var isHoverVisible = false
    @Published var appearanceGeneration: UInt = 0

    func announceAppearance() {
        appearanceGeneration &+= 1
    }
}

private struct CompanionIcon: View {
    let systemName: String
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(isSelected ? .white : .primaryBlue)
            .frame(width: 34, height: 34)
            .background(Circle().fill(isSelected ? Color.primaryBlue : Color.primary.opacity(isHovered ? 0.07 : 0)))
            .frame(width: MiniProgressLayout.companionIconWidth, height: MiniProgressLayout.companionHeight)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

struct DesktopCompanionPill<TimerContent: View>: View {
    @ObservedObject private var addTask = AddTaskController.shared
    @ObservedObject private var basket = SmallTodoBasketController.shared
    @ObservedObject private var smallTodos = QuickTodoStore.shared
    var showsTimer = true
    let onOpenDashboard: () -> Void
    @ViewBuilder let timerContent: () -> TimerContent

    var body: some View {
        HStack(spacing: 0) {
            if showsTimer {
                timerContent()
                Rectangle().fill(Color.borderColor)
                    .frame(width: MiniProgressLayout.companionDivider, height: 26)
                    .accessibilityHidden(true)
            }
            // Basket, Dashboard and +: three equal icons, fixed on the right as the timer grows left.
            Button(action: basket.toggle) {
                CompanionIcon(systemName: "basket", isSelected: basket.isOpen)
                    .overlay(alignment: .topTrailing) {
                        if smallTodos.incompleteItems.count > 0 {
                            BasketCount(count: smallTodos.incompleteItems.count, isSelected: basket.isOpen)
                                .offset(x: -7, y: 9)
                                .accessibilityHidden(true)
                        }
                    }
                    .modifier(BasketShake(nudges: basket.nudges))
            }
            .buttonStyle(.plain)
            .help(basketLabel)
            .accessibilityLabel(basketLabel)
            .accessibilityValue(basket.isOpen ? "Open" : "")
            .accessibilityIdentifier("focus-small-todos")
            Button(action: onOpenDashboard) {
                CompanionIcon(systemName: "rectangle.split.2x1", isSelected: false)
            }
            .buttonStyle(.plain)
            .help("Open Dashboard")
            .accessibilityLabel("Open Dashboard")
            .accessibilityIdentifier("focus-open-dashboard")
            Button(action: addTask.toggle) {
                CompanionIcon(systemName: "plus", isSelected: addTask.isOpen)
                    .overlay(alignment: .topTrailing) {
                        if addTask.hasWaitingDraft {
                            Circle().fill(Color.primaryBlue).frame(width: 7, height: 7)
                                .overlay(Circle().stroke(Color.cardBackground, lineWidth: 1))
                                .offset(x: -12, y: 12)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(.plain)
            .help(addTask.hasWaitingDraft ? "Continue adding your task" : "Add a task")
            .accessibilityLabel(addTask.hasWaitingDraft ? "Continue adding your task" : "Add a task")
            .accessibilityValue(addTask.isOpen ? "Open" : "")
            .accessibilityIdentifier("focus-add-task")
        }
        .solidPanelStyle(cornerRadius: MiniProgressLayout.companionHeight / 2, borderWidth: 0.5, castsShadow: false)
        // Dragging moves the pill; VoiceOver gets the same moves as actions.
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Move pill left") { MiniProgressController.shared.nudgePill(left: 20, up: 0) }
        .accessibilityAction(named: "Move pill right") { MiniProgressController.shared.nudgePill(left: -20, up: 0) }
        .accessibilityAction(named: "Move pill up") { MiniProgressController.shared.nudgePill(left: 0, up: 20) }
        .accessibilityAction(named: "Move pill down") { MiniProgressController.shared.nudgePill(left: 0, up: -20) }
        .accessibilityAction(named: "Reset pill position") { MiniProgressController.shared.resetPillPosition() }
    }
}

extension DesktopCompanionPill {
    var basketLabel: String {
        let count = smallTodos.incompleteItems.count
        return count > 0 ? "Small To-Dos, \(count) left" : "Small To-Dos, empty"
    }
}

/// How many small to-dos are left, on the basket.
private struct BasketCount: View {
    let count: Int
    let isSelected: Bool

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundColor(isSelected ? .primaryBlue : .white)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(isSelected ? Color.cardBackground : Color.primaryBlue))
            .overlay(Capsule().stroke(isSelected ? Color.primaryBlue : Color.cardBackground, lineWidth: 1.5))
    }
}

/// The Small To-Dos reminder: the basket wobbles a few times. With Reduce Motion it glows briefly instead.
private struct BasketShake: ViewModifier {
    let nudges: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotation: Double = 0
    @State private var lift: CGFloat = 0
    @State private var glow = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(rotation), anchor: .bottom)
            .offset(y: lift)
            .background(Circle().fill(Color.primaryBlue.opacity(glow ? 0.18 : 0)).frame(width: 36, height: 36))
            .onChange(of: nudges) { _ in shake() }
    }

    private func shake() {
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.3)) { glow = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation(.easeInOut(duration: 0.3)) { glow = false } }
            return
        }
        // Two wobbles, like the prototype: up and tilt, then settle.
        let steps: [(Double, CGFloat)] = [(-9, -4), (8, 0), (-5, -2), (0, 0), (-9, -4), (8, 0), (-5, -2), (0, 0)]
        for (index, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.13) {
                withAnimation(.easeInOut(duration: 0.12)) { rotation = step.0; lift = step.1 }
            }
        }
    }
}

struct MiniProgressPetView: View {
    @ObservedObject var model: MiniProgressPetViewModel
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme
    let onShowSelector: () -> Void
    let onHideSelector: () -> Void
    let onSelectTask: (String) -> Void
    var onHoverChanged: (Bool) -> Void = { _ in }
    var onOpenDashboard: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var petScale: CGFloat = 1
    @State private var petOpacity: Double = 1
    @State private var isBreathing = false
    @FocusState private var focusedTaskID: String?

    var body: some View {
        Group {
            if let onOpenDashboard {
                VStack(alignment: .trailing, spacing: MiniProgressLayout.companionPanelSpacing) {
                    if model.isSelectorVisible { selector }
                    else if model.isHoverVisible, model.state.taskCount > 0 { hoverSummary }
                    DesktopCompanionPill(showsTimer: model.state.taskCount > 0, onOpenDashboard: onOpenDashboard) {
                        petButton.padding(.horizontal, MiniProgressLayout.companionRingPadding)
                            .onHover(perform: onHoverChanged)
                    }
                }
                .padding(MiniProgressLayout.companionInset)
            } else if model.isSelectorVisible {
                selector
                    .transition(.scale(scale: reduceMotion ? 1 : 0.94, anchor: .bottomTrailing).combined(with: .opacity))
            } else {
                VStack(alignment: .trailing, spacing: 8) {
                    if model.isHoverVisible { hoverSummary }
                    petButton.padding(10)
                }
                    .transition(.scale(scale: reduceMotion ? 1 : 0.85).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .onHover { if onOpenDashboard == nil { onHoverChanged($0) } }
        .onAppear {
            updateBreathing(
                for: model.state.hasRunningTask,
                overtime: model.state.hasOvertimeTask
            )
        }
        .onChange(of: model.state.hasRunningTask) { running in
            updateBreathing(for: running, overtime: model.state.hasOvertimeTask)
        }
        .onChange(of: model.state.hasOvertimeTask) { overtime in
            updateBreathing(for: model.state.hasRunningTask, overtime: overtime)
        }
        .onChange(of: model.appearanceGeneration) { _ in
            animateAppearance()
        }
        .onChange(of: model.isSelectorVisible) { visible in
            guard visible else {
                focusedTaskID = nil
                return
            }
            DispatchQueue.main.async {
                focusedTaskID = model.state.tasks.first?.id
            }
        }
        .onExitCommand(perform: onHideSelector)
    }

    // Inside the pill the ring must fit within the pill's height.
    private var petSize: CGFloat {
        onOpenDashboard == nil ? MiniProgressLayout.petIconSize.width : MiniProgressLayout.companionPetSize
    }

    private var petButton: some View {
        Button(action: model.isSelectorVisible ? onHideSelector : onShowSelector) {
            ZStack {
                Circle().fill(Color.cardBackground)
                segmentedProgressRing
                if model.state.taskCount == 1, let task = model.state.tasks.first, model.state.timerAlertID == nil {
                    VStack(spacing: 1) {
                        Text(task.timeLabel)
                            .font(.system(size: task.timeLabel.count > 5 ? 10 : 14, weight: .medium, design: .monospaced))
                            .fixedSize()
                        Text(task.isPaused ? "Paused" : (task.focusTimer?.phase == .rest ? "Break" : (task.focusTimer == nil ? "Elapsed" : "Focus")))
                            .font(.system(size: 9)).foregroundColor(.secondary)
                    }
                } else {
                    Image(systemName: model.state.allTasksPaused ? "bell.slash.fill" : "bell.badge.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(centerColor)
                        .modifier(TimerBellShake(alertID: model.state.timerAlertID))
                        .scaleEffect(shouldBreathe && isBreathing ? 1.06 : 0.98)
                }
            }
            .frame(width: petSize, height: petSize)
            .overlay(alignment: .topTrailing) {
                if model.state.taskCount > 1 {
                    Text("\(model.state.taskCount)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .frame(width: 16, height: 16)
                        .foregroundColor(.textPrimary)
                        .background(Color.cardBackground)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.borderColor, lineWidth: 0.5))
                        .offset(x: 2, y: -2)
                }
            }
            .scaleEffect(model.state.timerAlertID != nil && !reduceMotion && onOpenDashboard == nil ? 1.28 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(PetPressButtonStyle(reduceMotion: reduceMotion))
        .accessibilityHint(model.state.timerAlertID != nil ? "Open timer alert" :
                           (model.state.taskCount == 1 ? "Open the timer strip" : "Choose an active task"))
        .accessibilityLabel(model.isSelectorVisible ? "Collapse active task selector" : "TaskReminder active task companion")
        .accessibilityIdentifier("focus-open-ring")
        .accessibilityValue(model.state.accessibilitySummary)
        .scaleEffect(petScale)
        .opacity(petOpacity)
        .shadow(color: onOpenDashboard == nil ? .black.opacity(0.20) : .clear, radius: 8, x: 0, y: 4)
    }

    private var segmentedProgressRing: some View {
        ZStack {
            ForEach(Array(model.state.tasks.enumerated()), id: \.element.id) { index, task in
                let count = max(model.state.tasks.count, 1)
                let segmentLength = 1.0 / Double(count)
                let gap = min(0.018, segmentLength * 0.10)
                let start = Double(index) * segmentLength + gap
                let available = max(0, segmentLength - gap * 2)

                Circle()
                    .trim(from: start, to: start + available)
                    .stroke(Color.borderColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle()
                    .trim(from: start, to: start + available * task.ringProgress)
                    .stroke(color(for: task), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .animation(reduceMotion ? .linear(duration: 0.1) : .easeInOut(duration: 0.25), value: task.ringProgress)
            }
        }
        .frame(width: petSize - 4, height: petSize - 4)
        .rotationEffect(.degrees(-90))
    }

    private var selector: some View {
        VStack(spacing: Spacing.sm) {
            HStack {
                Label("Active Tasks", systemImage: "bell.badge.fill")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onHideSelector) {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.plain)
                .help("Collapse to companion")
                .accessibilityLabel("Collapse active task selector")
            }

            ForEach(model.state.tasks) { task in
                Button(action: { onSelectTask(task.id) }) {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: task.isPaused ? "pause.circle.fill" : "timer.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(color(for: task))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Text(task.timerDescription)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.textSecondary)
                    }
                    .padding(.horizontal, Spacing.sm)
                    .frame(height: MiniProgressLayout.petSelectorRowHeight)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: CornerRadius.button))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedTaskID, equals: task.id)
                .accessibilityLabel("Open \(task.title)")
                .accessibilityValue("\(MiniProgressPetState.formatTime(task.elapsedTime)), \(Int(task.progress * 100)) percent")
            }
        }
        .padding(Spacing.md)
        .frame(width: MiniProgressLayout.petSelectorWidth)
        .solidPanelStyle(cornerRadius: CornerRadius.card, borderWidth: 0.5, castsShadow: onOpenDashboard == nil)
    }

    private var hoverSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.state.tasks) { task in
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(task.timerDescription).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                    Text(task.focusTimer.map { "Cycle \($0.completedCycles + 1) · \(Int(task.progress * 100))% task complete" }
                         ?? "\(Int(task.progress * 100))% task complete")
                        .font(.system(size: 10)).foregroundColor(.textSecondary)
                }
            }
        }
        .padding(8).frame(width: 280, alignment: .leading)
        .solidPanelStyle(cornerRadius: 10, borderWidth: 1, castsShadow: onOpenDashboard == nil)
        .accessibilityElement(children: .combine)
    }

    private var shouldBreathe: Bool {
        model.state.hasRunningTask && !reduceMotion
    }

    private var centerColor: Color {
        if model.state.timerAlertID != nil || model.state.hasOvertimeTask { return .primaryRed }
        if model.state.allTasksPaused { return .primaryOrange }
        if model.state.isOnBreak { return .primaryGreen }
        return .secondary
    }

    private func color(for task: MiniProgressPetTaskSummary) -> Color {
        if task.focusTimer?.alertID != nil || task.isOvertime { return .primaryRed }
        if task.focusTimer?.phase == .rest && !task.isPaused { return .primaryGreen }
        if task.isPaused { return .primaryOrange }
        guard task.type == .task else { return .primaryGreen }
        return listThemes.colorHex(for: task.reminderListIdentifier)
            .map { ListThemeTokens(colorHex: $0, colorScheme: colorScheme).accent } ?? .primaryBlue
    }

    private func updateBreathing(for running: Bool, overtime: Bool) {
        guard running, !reduceMotion else {
            withAnimation(.easeOut(duration: 0.12)) { isBreathing = false }
            return
        }
        isBreathing = false
        DispatchQueue.main.async {
            let duration = overtime ? 2.4 : 1.6
            withAnimation(.easeInOut(duration: duration).repeatForever(autoreverses: true)) {
                isBreathing = true
            }
        }
    }

    private func animateAppearance() {
        petScale = reduceMotion ? 1 : 0.85
        petOpacity = 0
        let animation: Animation = reduceMotion
            ? .linear(duration: 0.1)
            : .interpolatingSpring(stiffness: 260, damping: 20)
        withAnimation(animation) {
            petScale = 1
            petOpacity = 1
        }
    }
}

private struct PetPressButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.07), value: configuration.isPressed)
    }
}

/// A short, cancellable shake shared by the collapsed bell and the expanded phase alert.
struct TimerBellShake: ViewModifier {
    let alertID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotation: Double = 0
    @State private var generation = UUID()

    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(rotation), anchor: .top)
            .onAppear(perform: animate)
            .onChange(of: alertID) { _ in animate() }
            .onChange(of: reduceMotion) { _ in animate() }
            .onDisappear { generation = UUID(); rotation = 0 }
    }

    private func animate() {
        generation = UUID()
        let current = generation
        rotation = 0
        guard alertID != nil, !reduceMotion else { return }
        for step in 0..<12 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.15) {
                guard current == generation else { return }
                withAnimation(.easeInOut(duration: 0.12)) {
                    rotation = step == 11 ? 0 : (step.isMultiple(of: 2) ? -16 : 16)
                }
            }
        }
    }
}
